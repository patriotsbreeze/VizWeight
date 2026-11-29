import Foundation

/// Shared Gemini `generateContent` client for the provenance-era services
/// (nutrition-label reading, web-search grounding).
///
/// The three original clients — `FoodIdentificationService`,
/// `PortionEstimationService`, `FoodMatchService` — keep their own hand-rolled
/// requests on purpose: their prompts, budgets and retry behaviour are pinned
/// by validation runs and must not shift under a refactor. New callers use this.
struct GeminiClient {
    struct Options {
        var temperature: Double = 0.1
        /// gemini-3.x bills hidden reasoning against this budget and rejects
        /// `thinkingBudget: 0`, so keep answer room generous and thinking low
        /// (see the rationale in FoodIdentificationService).
        var maxOutputTokens: Int = 4096
        var thinkingLevel: String = "low"
        var timeout: TimeInterval = 45
        var attempts: Int = 2
        /// Tool declarations, e.g. `[["google_search": [String: Any]()]]` to
        /// enable Google Search grounding. Grounding is incompatible with a
        /// JSON `responseMimeType`, which is why this client never sets one and
        /// callers parse fenced JSON out of the text instead.
        var tools: [[String: Any]]? = nil
    }

    private let session = URLSession.shared

    /// The sentinel key documented in README makes every Gemini service run in
    /// mock/offline mode; the new services simply report "not configured".
    static var isConfigured: Bool { APIConfig.geminiAPIKey != "YOUR_GEMINI_KEY_HERE" }

    /// POSTs one prompt (optionally with a JPEG) and returns the raw response
    /// body on HTTP 200. One retry on 5xx / request timeout, like the original
    /// clients — a real scan once died on a momentary 503.
    func generate(prompt: String, imageJPEG: Data? = nil, options: Options = Options()) async throws -> Data {
        guard Self.isConfigured else { throw GeminiClientError.notConfigured }

        var parts: [[String: Any]] = [["text": prompt]]
        if let imageJPEG {
            parts.append(["inline_data": ["mime_type": "image/jpeg", "data": imageJPEG.base64EncodedString()]])
        }
        var body: [String: Any] = [
            "contents": [["parts": parts]],
            "generationConfig": [
                "temperature": options.temperature,
                "maxOutputTokens": options.maxOutputTokens,
                "thinkingConfig": ["thinkingLevel": options.thinkingLevel]
            ]
        ]
        if let tools = options.tools, !tools.isEmpty {
            body["tools"] = tools
        }

        guard let url = URL(string: "\(APIConfig.geminiBaseURL)?key=\(APIConfig.geminiAPIKey)") else {
            throw GeminiClientError.apiError(statusCode: 0, body: "invalid Gemini URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Lets the Google Cloud key be restricted to this iOS app.
        request.setValue(Bundle.main.bundleIdentifier ?? "", forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = options.timeout

        let attempts = max(options.attempts, 1)
        for attempt in 1...attempts {
            do {
                let (data, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 { return data }
                let text = String(data: data, encoding: .utf8) ?? "(no body)"
                print("[Gemini] \(code): \(text.prefix(300))")
                if code >= 500, attempt < attempts {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    print("[Gemini] retrying after \(code)…")
                    continue
                }
                throw GeminiClientError.apiError(statusCode: code, body: text)
            } catch let error as URLError where error.code == .timedOut && attempt < attempts {
                print("[Gemini] request timed out — retrying…")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        throw GeminiClientError.apiError(statusCode: 0, body: "retries exhausted")
    }

    // MARK: - Response helpers (pure, unit-tested through the services)

    /// All text parts of the first candidate, concatenated. A grounded answer
    /// can arrive split across several text parts; thoughts are not returned
    /// unless requested, so concatenation is safe.
    static func responseText(in body: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else { return nil }
        let texts = parts.compactMap { $0["text"] as? String }
        return texts.isEmpty ? nil : texts.joined()
    }

    /// Same fence handling as the original clients.
    static func stripFences(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The outermost `{…}` object in a model reply, tolerant of fences and
    /// prose around it. Nil when there is no parseable object.
    static func jsonObject(in text: String) -> [String: Any]? {
        let cleaned = stripFences(text)
        if let data = cleaned.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        guard let open = cleaned.firstIndex(of: "{"),
              let close = cleaned.lastIndex(of: "}"),
              open < close else { return nil }
        let span = String(cleaned[open...close])
        guard let data = span.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    /// Google Search grounding citations:
    /// `candidates[0].groundingMetadata.groundingChunks[].web.{uri,title}`.
    /// Gemini puts the source DOMAIN in `title` and a redirect in `uri`.
    static func groundingSources(in body: Data) -> [(uri: String, title: String)] {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let meta = first["groundingMetadata"] as? [String: Any],
              let chunks = meta["groundingChunks"] as? [[String: Any]] else { return [] }
        return chunks.compactMap { chunk in
            guard let web = chunk["web"] as? [String: Any] else { return nil }
            let uri = web["uri"] as? String ?? ""
            let title = web["title"] as? String ?? ""
            if uri.isEmpty && title.isEmpty { return nil }
            return (uri: uri, title: title)
        }
    }

    /// Reads a number that the model may have emitted as a number or a string.
    static func number(_ any: Any?) -> Double? {
        if let d = any as? Double { return d.isFinite ? d : nil }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String {
            let cleaned = s.replacingOccurrences(of: ",", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: " gGkcalKCALmlML"))
            return Double(cleaned)
        }
        return nil
    }
}

enum GeminiClientError: Error, LocalizedError {
    case notConfigured
    case apiError(statusCode: Int, body: String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Gemini API key not configured"
        case .apiError(let code, let body):
            let snippet = body.prefix(200)
            return "Gemini API \(code)\(snippet.isEmpty ? "" : ": \(snippet)")"
        case .emptyResponse: return "Gemini returned no usable text"
        }
    }
}
