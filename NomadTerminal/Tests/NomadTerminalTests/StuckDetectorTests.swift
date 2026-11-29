import XCTest
import CoreLocation
@testable import NomadTerminal

final class StuckDetectorTests: XCTestCase {
    private let here = CLLocationCoordinate2D(latitude: 49.9, longitude: 28.6)
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ min: Double) -> Date { t0.addingTimeInterval(min * 60) }
    private func north(_ m: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: here.latitude + m / 111_320, longitude: here.longitude)
    }

    /// Still for `minutes` with the group `apart` metres away, polled every minute; returns every action.
    private func run(_ d: inout StuckDetector, from: Double = 0, to minutes: Double, apart: Double?) -> [StuckDetector.Action] {
        var out: [StuckDetector.Action] = []
        var m = from
        while m <= minutes {
            if let a = d.update(position: north(Double(Int(m) % 3) * 10), nearestOther: apart, now: at(m)) { out.append(a) }
            m += 1
        }
        return out
    }

    func testStillAndApartAsksThenEscalates() {
        var d = StuckDetector()
        XCTAssertEqual(run(&d, to: 9, apart: 4_000), [])
        XCTAssertEqual(run(&d, from: 10, to: 10, apart: 4_000), [.ask])
        XCTAssertEqual(run(&d, from: 11, to: 14, apart: 4_000), [])
        XCTAssertEqual(run(&d, from: 15, to: 15, apart: 4_000), [.escalate(help: false, minutes: 15)])
        XCTAssertEqual(run(&d, from: 16, to: 30, apart: 4_000), [])  // once, not every tick
    }

    func testWholeConvoyStoppedTogetherIsNotNews() {
        var d = StuckDetector()
        XCTAssertEqual(run(&d, to: 60, apart: 200), [])
    }

    func testAloneOnTheMapIsNotNews() {
        var d = StuckDetector()
        XCTAssertEqual(run(&d, to: 60, apart: nil), [])
    }

    func testImFineStopsTheQuestions() {
        var d = StuckDetector()
        _ = run(&d, to: 10, apart: 4_000)
        XCTAssertNil(d.answer(fine: true, now: at(11)))
        XCTAssertEqual(run(&d, from: 12, to: 60, apart: 4_000), [])
    }

    func testINeedHelpEscalatesRightAway() {
        var d = StuckDetector()
        _ = run(&d, to: 10, apart: 4_000)
        XCTAssertEqual(d.answer(fine: false, now: at(11)), .escalate(help: true, minutes: 11))
    }

    func testMovingAgainClearsAnEscalation() {
        var d = StuckDetector()
        _ = run(&d, to: 15, apart: 4_000)
        XCTAssertEqual(d.update(position: north(400), nearestOther: 4_000, now: at(16)), .clear)
        XCTAssertEqual(d.phase, .idle)
    }

    func testMovingAgainWithdrawsTheQuestion() {
        var d = StuckDetector()
        _ = run(&d, to: 10, apart: 4_000)
        XCTAssertEqual(d.update(position: north(400), nearestOther: 4_000, now: at(11)), .cancelAsk)
    }

    func testGroupCatchingUpAnswersIt() {
        var d = StuckDetector()
        _ = run(&d, to: 10, apart: 4_000)
        XCTAssertEqual(d.update(position: here, nearestOther: 50, now: at(12)), .cancelAsk)
        XCTAssertEqual(run(&d, from: 13, to: 60, apart: 4_000), [])
    }

    func testGPSJitterIsStillStill() {
        var d = StuckDetector()
        // ±20 m wander around the stop never resets the clock
        XCTAssertEqual(run(&d, to: 10, apart: 4_000), [.ask])
    }

    func testFineAfterEscalationClearsIt() {
        var d = StuckDetector()
        _ = run(&d, to: 15, apart: 4_000)
        XCTAssertEqual(d.answer(fine: true, now: at(16)), .clear)
    }
}
