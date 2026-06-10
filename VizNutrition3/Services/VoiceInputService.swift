import Foundation
import Speech
import AVFoundation

@MainActor
final class VoiceInputService: ObservableObject {
    @Published var isListening = false
    @Published var transcribedText = ""
    @Published var parsedWeight: Double? = nil
    @Published var error: String? = nil

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()

    init() {
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func startListening() {
        guard !isListening else { return }

        Task {
            let authorized = await requestAuthorization()
            guard authorized else {
                self.error = "Speech recognition not authorized"
                return
            }
            await self.beginRecognition()
        }
    }

    private func beginRecognition() async {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            request = SFSpeechAudioBufferRecognitionRequest()
            guard let request else { return }
            request.shouldReportPartialResults = true

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)

            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                request.append(buffer)
            }

            audioEngine.prepare()
            try audioEngine.start()
            isListening = true

            task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
                guard let self else { return }
                Task { @MainActor in
                    if let result {
                        self.transcribedText = result.bestTranscription.formattedString
                        if let weight = self.parseWeight(from: result.bestTranscription.formattedString) {
                            self.parsedWeight = weight
                        }
                    }
                    if error != nil || result?.isFinal == true {
                        self.stopListening()
                    }
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stopListening() {
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isListening = false
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    func parseWeight(from text: String) -> Double? {
        let lower = text.lowercased()

        let unitMultipliers: [(keywords: [String], multiplier: Double)] = [
            (["kilogram", "kilograms", "kg"], 1000.0),
            (["gram", "grams", "g"], 1.0),
            (["pound", "pounds", "lb", "lbs"], 453.592),
            (["ounce", "ounces", "oz"], 28.3495),
            (["milligram", "milligrams", "mg"], 0.001)
        ]

        let numberPattern = "(\\d+(?:\\.\\d+)?)"
        for (keywords, multiplier) in unitMultipliers {
            for keyword in keywords {
                let pattern = "\(numberPattern)\\s*\(keyword)"
                if let range = lower.range(of: pattern, options: .regularExpression),
                   let numRange = lower[range].range(of: numberPattern, options: .regularExpression),
                   let value = Double(lower[range][numRange]) {
                    return value * multiplier
                }
            }
        }

        if let range = lower.range(of: numberPattern, options: .regularExpression),
           let value = Double(lower[range]) {
            let isWeightContext = lower.contains("weigh") || lower.contains("gram") ||
                                  lower.contains("pound") || lower.contains("ounce") ||
                                  lower.contains("scale") || lower.contains("kilo")
            if isWeightContext || (value > 0 && value < 5000) {
                return value
            }
        }

        let wordsToNumbers: [String: Double] = [
            "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
            "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
            "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
            "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
            "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70,
            "eighty": 80, "ninety": 90, "hundred": 100, "thousand": 1000
        ]

        var accumulated = 0.0
        var current = 0.0
        let words = lower.components(separatedBy: CharacterSet.alphanumerics.inverted)

        for word in words {
            if let num = wordsToNumbers[word] {
                if num == 100 {
                    current = current == 0 ? 100 : current * 100
                } else if num == 1000 {
                    accumulated += (current == 0 ? 1 : current) * 1000
                    current = 0
                } else {
                    current += num
                }
            }
        }
        accumulated += current

        if accumulated > 0 && accumulated < 5000 {
            if lower.contains("kg") || lower.contains("kilo") {
                return accumulated * 1000
            }
            if lower.contains("lb") || lower.contains("pound") {
                return accumulated * 453.592
            }
            if lower.contains("oz") || lower.contains("ounce") {
                return accumulated * 28.3495
            }
            return accumulated
        }

        return nil
    }
}
