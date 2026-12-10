import XCTest
import CoreLocation
@testable import NomadTerminal

final class TrailTurnsTests: XCTestCase {
    /// A point `north`/`east` metres from a fixed origin in the Carpathians.
    private func p(_ north: Double, _ east: Double) -> CLLocationCoordinate2D {
        let lat0 = 48.16, lng0 = 24.5
        return CLLocationCoordinate2D(latitude: lat0 + north / 110_540,
                                      longitude: lng0 + east / (111_320 * cos(lat0 * .pi / 180)))
    }

    func testStraightLineHasNoTurns() {
        XCTAssertTrue(TrailTurns.detect([p(0, 0), p(500, 0), p(1000, 0)]).isEmpty)
    }

    func testRightAngleRightTurn() {
        // 300 m north, then 300 m east: one right turn at ~300 m.
        let turns = TrailTurns.detect([p(0, 0), p(300, 0), p(300, 300)])
        XCTAssertEqual(turns.count, 1)
        XCTAssertEqual(turns[0].along, 300, accuracy: 15)
        XCTAssertEqual(turns[0].kind, .right)
        XCTAssertEqual(turns[0].angle, 90, accuracy: 10)
    }

    func testLeftAndSlightTurns() {
        // north, then left (west), then a slight right (north-west).
        let turns = TrailTurns.detect([p(0, 0), p(300, 0), p(300, -300), p(500, -500)])
        XCTAssertEqual(turns.map(\.kind), [.left, .slightRight])
    }

    func testHairpinIsUTurn() {
        let turns = TrailTurns.detect([p(0, 0), p(300, 0), p(300, 15), p(0, 15)])
        XCTAssertEqual(turns.count, 1)
        XCTAssertTrue([.uTurn, .sharpRight].contains(turns[0].kind))
    }

    func testGentleCurveIsNotATurn() {
        // A 90° bend spread over a ~800 m arc never bends 40° within 30 m.
        let r = 500.0
        let arc = (0...45).map { i -> CLLocationCoordinate2D in
            let a = Double(i) / 45 * .pi / 2
            return p(r * sin(a), r - r * cos(a))
        }
        XCTAssertTrue(TrailTurns.detect(arc).isEmpty)
    }

    func testNextSkipsTurnsBehind() {
        let turns = [TrailTurn(along: 100, angle: 90), TrailTurn(along: 400, angle: -90)]
        XCTAssertEqual(TrailTurns.next(turns, after: 50)?.along, 100)
        XCTAssertEqual(TrailTurns.next(turns, after: 95)?.along, 400)
        XCTAssertNil(TrailTurns.next(turns, after: 400))
    }

    func testNavigatorZoomStepsAndCourseHysteresis() {
        XCTAssertEqual(NavigatorCamera.zoomStep(speed: 1.2), 0)     // walking
        XCTAssertEqual(NavigatorCamera.zoomStep(speed: 8), 1)       // ~29 km/h
        XCTAssertEqual(NavigatorCamera.zoomStep(speed: 25), 3)      // 90 km/h
        XCTAssertFalse(NavigatorCamera.usesCourse(speed: 1.2, wasUsing: false))
        XCTAssertTrue(NavigatorCamera.usesCourse(speed: 1.2, wasUsing: true))
        XCTAssertFalse(NavigatorCamera.usesCourse(speed: 0.3, wasUsing: true))
    }
}
