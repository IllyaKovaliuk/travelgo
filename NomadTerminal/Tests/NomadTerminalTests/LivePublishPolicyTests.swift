import XCTest
import CoreLocation
@testable import NomadTerminal

final class LivePublishPolicyTests: XCTestCase {
    private let base = CLLocationCoordinate2D(latitude: 49.9, longitude: 28.6)
    private let now = Date()

    private func fix(_ c: CLLocationCoordinate2D? = nil, accuracy: Double = 8, speed: Double = 10, age: TimeInterval = 0) -> CLLocation {
        CLLocation(coordinate: c ?? base, altitude: 0, horizontalAccuracy: accuracy, verticalAccuracy: 5,
                   course: 0, speed: speed, timestamp: now.addingTimeInterval(-age))
    }

    private func north(_ m: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: base.latitude + m / 111_320, longitude: base.longitude)
    }

    // MARK: accuracy gate

    func testGoodFixAccepted() {
        XCTAssertTrue(LivePublishPolicy.accepts(fix(accuracy: 20), lastGoodFixAt: now, now: now))
    }

    func testPoorFixDroppedWhileGoodOnesArrive() {
        XCTAssertFalse(LivePublishPolicy.accepts(fix(accuracy: 80), lastGoodFixAt: now.addingTimeInterval(-10), now: now))
    }

    func testPoorFixAcceptedAfterAMinuteWithoutGoodOnes() {
        XCTAssertTrue(LivePublishPolicy.accepts(fix(accuracy: 80), lastGoodFixAt: now.addingTimeInterval(-90), now: now))
    }

    func testTerribleOrInvalidOrCachedFixesDropped() {
        XCTAssertFalse(LivePublishPolicy.accepts(fix(accuracy: 500), lastGoodFixAt: .distantPast, now: now))
        XCTAssertFalse(LivePublishPolicy.accepts(fix(accuracy: -1), lastGoodFixAt: .distantPast, now: now))
        XCTAssertFalse(LivePublishPolicy.accepts(fix(age: 120), lastGoodFixAt: .distantPast, now: now))
    }

    // MARK: throttle

    func testFirstFixGoesOutRightAway() {
        XCTAssertTrue(LivePublishPolicy.shouldPublish(fix(), lastAt: .distantPast, lastCoord: nil, lowPower: false, now: now))
    }

    func testMovingEveryTenSeconds() {
        let moving = fix(north(40))
        XCTAssertFalse(LivePublishPolicy.shouldPublish(moving, lastAt: now.addingTimeInterval(-6), lastCoord: base, lowPower: false, now: now))
        XCTAssertTrue(LivePublishPolicy.shouldPublish(moving, lastAt: now.addingTimeInterval(-10), lastCoord: base, lowPower: false, now: now))
    }

    func testBigJumpGoesOutEarly() {
        XCTAssertTrue(LivePublishPolicy.shouldPublish(fix(north(120)), lastAt: now.addingTimeInterval(-5), lastCoord: base, lowPower: false, now: now))
        XCTAssertFalse(LivePublishPolicy.shouldPublish(fix(north(120)), lastAt: now.addingTimeInterval(-2), lastCoord: base, lowPower: false, now: now))
    }

    func testStandingStillOncePerMinute() {
        let still = fix(north(5), speed: 0)
        XCTAssertFalse(LivePublishPolicy.shouldPublish(still, lastAt: now.addingTimeInterval(-30), lastCoord: base, lowPower: false, now: now))
        XCTAssertTrue(LivePublishPolicy.shouldPublish(still, lastAt: now.addingTimeInterval(-60), lastCoord: base, lowPower: false, now: now))
    }

    func testLowPowerEveryTwoMinutes() {
        let moving = fix(north(300))
        XCTAssertFalse(LivePublishPolicy.shouldPublish(moving, lastAt: now.addingTimeInterval(-60), lastCoord: base, lowPower: true, now: now))
        XCTAssertTrue(LivePublishPolicy.shouldPublish(moving, lastAt: now.addingTimeInterval(-120), lastCoord: base, lowPower: true, now: now))
    }

    // MARK: realtime timestamps

    func testPostgresTextTimestamps() {
        let expected = ISO8601DateFormatter().date(from: "2026-11-30T10:00:00Z")!
        for raw in ["2026-11-30 10:00:00+00", "2026-11-30T10:00:00+00:00", "2026-11-30T10:00:00.000000+00:00",
                    "2026-11-30 12:00:00.123456+02"] {
            let d = CrewLiveRealtime.parseTimestamp(raw)
            XCTAssertNotNil(d, raw)
            XCTAssertEqual(d!.timeIntervalSince(expected), raw.hasSuffix("+02") ? 0.123 : 0, accuracy: 0.001, raw)
        }
    }
}
