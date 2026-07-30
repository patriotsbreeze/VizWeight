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
