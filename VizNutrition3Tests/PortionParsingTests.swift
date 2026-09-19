import XCTest
@testable import VizNutrition3

/// Pins `PortionEstimationService.parsePortionResponse`: Gemini-envelope
/// unwrapping, fence stripping, index/name alignment, and rejection of absurd
/// entries. Data-in/data-out — no network.
final class PortionParsingTests: XCTestCase {

    private let names = ["fried egg", "steamed white rice"]

    /// Wraps a model answer in the Gemini REST envelope the parser walks.
    private func envelope(_ text: String) -> Data {
        let payload: [String: Any] = [
            "candidates": [
                ["content": ["parts": [["text": text]]]]
            ]
        ]
        return try! JSONSerialization.data(withJSONObject: payload)
    }

    func testHappyPath() throws {
        let data = envelope(#"{"portions": [{"index": 0, "name": "fried egg", "grams": 55, "grams_low": 40, "grams_high": 75}, {"index": 1, "name": "steamed white rice", "grams": 180, "grams_low": 120, "grams_high": 260}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertEqual(slots.count, 2)
        XCTAssertEqual(slots[0]?.grams, 55)
        XCTAssertEqual(slots[0]?.gramsLow, 40)
        XCTAssertEqual(slots[1]?.grams, 180)
    }

    func testFencedJSONIsStripped() throws {
        let data = envelope("```json\n{\"portions\": [{\"index\": 0, \"grams\": 62}]}\n```")
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertEqual(slots[0]?.grams, 62)
        XCTAssertNil(slots[1])
    }

    func testShuffledIndicesAlign() throws {
        let data = envelope(#"{"portions": [{"index": 1, "grams": 200}, {"index": 0, "grams": 50}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertEqual(slots[0]?.grams, 50)
        XCTAssertEqual(slots[1]?.grams, 200)
    }

    func testInvalidIndexFallsBackToNameMatch() throws {
        let data = envelope(#"{"portions": [{"index": 7, "name": "Steamed White Rice", "grams": 150}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertNil(slots[0])
        XCTAssertEqual(slots[1]?.grams, 150)
    }

    func testCountMismatchLeavesMissingSlotsNil() throws {
        let data = envelope(#"{"portions": [{"index": 0, "grams": 44}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertNotNil(slots[0])
        XCTAssertNil(slots[1])
    }

    func testAbsurdGramsRejected() throws {
        let data = envelope(#"{"portions": [{"index": 0, "grams": 5000}, {"index": 1, "grams": -20}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertNil(slots[0])
        XCTAssertNil(slots[1])
    }

    func testInvertedRangeRejected() throws {
        let data = envelope(#"{"portions": [{"index": 0, "grams": 60, "grams_low": 90, "grams_high": 40}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertNil(slots[0])
    }

    func testMissingRangeDefaultsToPointEstimate() throws {
        let data = envelope(#"{"portions": [{"index": 0, "grams": 70}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertEqual(slots[0]?.gramsLow, 70)
        XCTAssertEqual(slots[0]?.gramsHigh, 70)
    }

    func testDuplicateIndexSecondEntryDropped() throws {
        let data = envelope(#"{"portions": [{"index": 0, "grams": 50}, {"index": 0, "grams": 90}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names)
        XCTAssertEqual(slots[0]?.grams, 50)
        XCTAssertNil(slots[1])
    }

    func testDuplicateNamedItemsEachClaimOwnSlot() throws {
        // Two items with the SAME name (Gemini legitimately returns e.g. two
        // fried eggs) and entries whose indices are unusable: the name fallback
        // must advance to the next unclaimed slot, not drop the second entry.
        let eggs = ["fried egg", "fried egg"]
        let data = envelope(#"{"portions": [{"index": 7, "name": "fried egg", "grams": 50}, {"index": 7, "name": "Fried Egg", "grams": 62}]}"#)
        let slots = try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: eggs)
        XCTAssertEqual(slots[0]?.grams, 50)
        XCTAssertEqual(slots[1]?.grams, 62)
    }

    func testProseAnswerThrows() {
        let data = envelope("The egg looks like about 55 grams and the rice about 180 grams.")
        XCTAssertThrowsError(try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names))
    }

    func testEmptyEnvelopeThrows() {
        let data = try! JSONSerialization.data(withJSONObject: ["candidates": []])
        XCTAssertThrowsError(try PortionEstimationService.parsePortionResponse(data, itemCount: 2, itemNames: names))
    }
}

/// Pins `PieceCountService.parseResponse` and `buildPrompt`: envelope
/// unwrapping, fence and string tolerance, index/name alignment, the 0…500
/// band, half-piece rounding, and never throwing. Data-in/data-out — no network.
final class PieceCountParsingTests: XCTestCase {

    private let names = ["chocolate chip cookies", "bagel"]

    private func envelope(_ text: String) -> Data {
        let payload: [String: Any] = [
            "candidates": [
                ["content": ["parts": [["text": text]]]]
            ]
        ]
        return try! JSONSerialization.data(withJSONObject: payload)
    }

    func testHappyPath() {
        let data = envelope(#"{"counts": [{"index": 0, "name": "chocolate chip cookies", "count": 6}, {"index": 1, "name": "bagel", "count": 1}]}"#)
        XCTAssertEqual(PieceCountService.parseResponse(data, itemCount: 2, itemNames: names), [6, 1])
    }

    func testFencedAndStringNumbers() {
        let data = envelope("```json\n{\"counts\": [{\"index\": \"0\", \"count\": \"2\"}]}\n```")
        XCTAssertEqual(PieceCountService.parseResponse(data, itemCount: 2, itemNames: names), [2, nil])
        let prose = envelope("Here you go:\n{\"counts\": [{\"index\": 1, \"count\": 3}]}\nLet me know if you need more.")
        XCTAssertEqual(PieceCountService.parseResponse(prose, itemCount: 2, itemNames: names), [nil, 3])
    }

    func testShuffledIndicesAlign() {
        let data = envelope(#"{"counts": [{"index": 1, "count": 1}, {"index": 0, "count": 5}]}"#)
        XCTAssertEqual(PieceCountService.parseResponse(data, itemCount: 2, itemNames: names), [5, 1])
        // An unusable index falls back to the first unclaimed case-insensitive name.
        let named = envelope(#"{"counts": [{"index": 9, "name": "Bagel", "count": 2}]}"#)
        XCTAssertEqual(PieceCountService.parseResponse(named, itemCount: 2, itemNames: names), [nil, 2])
        // A duplicate index cannot overwrite a claimed slot.
        let dup = envelope(#"{"counts": [{"index": 0, "count": 4}, {"index": 0, "count": 9}]}"#)
        XCTAssertEqual(PieceCountService.parseResponse(dup, itemCount: 2, itemNames: names), [4, nil])
    }

    func testZeroValidNegativeOrAbsurdRejected() {
        let data = envelope(#"{"counts": [{"index": 0, "count": 0}, {"index": 1, "count": -1}, {"index": 2, "count": 501}]}"#)
        XCTAssertEqual(PieceCountService.parseResponse(data, itemCount: 3, itemNames: names + ["chips"]), [0, nil, nil])
        let edge = envelope(#"{"counts": [{"index": 0, "count": 500}, {"index": 1, "count": "lots"}]}"#)
        XCTAssertEqual(PieceCountService.parseResponse(edge, itemCount: 2, itemNames: names), [500, nil])
    }

    func testHalvesRound() {
        let data = envelope(#"{"counts": [{"index": 0, "count": 2.3}, {"index": 1, "count": 2.2}, {"index": 2, "count": 0.4}, {"index": 3, "count": 1.5}]}"#)
        XCTAssertEqual(PieceCountService.parseResponse(data, itemCount: 4, itemNames: names + ["a", "b"]), [2.5, 2, 0.5, 1.5])
    }

    func testProseGivesAllNil() {
        let prose = envelope("I can see about six cookies and one bagel on the plate.")
        XCTAssertEqual(PieceCountService.parseResponse(prose, itemCount: 2, itemNames: names), [nil, nil])
        let noCounts = envelope(#"{"portions": [{"index": 0, "grams": 55}]}"#)
        XCTAssertEqual(PieceCountService.parseResponse(noCounts, itemCount: 2, itemNames: names), [nil, nil])
        let empty = try! JSONSerialization.data(withJSONObject: ["candidates": []])
        XCTAssertEqual(PieceCountService.parseResponse(empty, itemCount: 2, itemNames: names), [nil, nil])
        XCTAssertEqual(PieceCountService.parseResponse(Data("garbage".utf8), itemCount: 1, itemNames: ["x"]), [nil])
    }

    func testPromptListsUnitsBoxesAndServingCounts() {
        let items = [
            PieceCountService.Item(name: "chocolate chip cookies", unit: "cookies",
                                   bbox: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4), servingCount: 3),
            PieceCountService.Item(name: "bagel", unit: "bagel",
                                   bbox: CGRect(x: 0, y: 0, width: 1, height: 1), servingCount: 1),
        ]
        let prompt = PieceCountService.buildPrompt(items: items)
        XCTAssertTrue(prompt.contains("0: chocolate chip cookies, count in cookies (one label serving = 3 cookies), bbox [200, 100, 600, 600]"), prompt)
        XCTAssertTrue(prompt.contains("1: bagel, count in bagels (one label serving = 1 bagel), bbox [0, 0, 1000, 1000]"), prompt)
        XCTAssertTrue(prompt.contains("[y1, x1, y2, x2]"), "same bbox convention as the portion prompt")
        XCTAssertTrue(prompt.contains("\"counts\""))
        XCTAssertTrue(prompt.contains("0.5"), "halves are allowed")
        XCTAssertTrue(prompt.contains("already been identified"))
    }
}
