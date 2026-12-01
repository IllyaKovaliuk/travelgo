import XCTest
import CoreLocation
@testable import NomadTerminal

final class CourseFilterTests: XCTestCase {
    func testFirstCourseIsTakenAsIs() {
        var f = CourseFilter()
        XCTAssertEqual(f.update(course: 90, speed: 10), 90)
    }

    func testSlowOrInvalidCourseHoldsTheLastValue() {
        var f = CourseFilter()
        _ = f.update(course: 90, speed: 10)
        XCTAssertEqual(f.update(course: 270, speed: 0.3), 90)
        XCTAssertEqual(f.update(course: -1, speed: 10), 90)
    }

    func testNothingBeforeMoving() {
        var f = CourseFilter()
        XCTAssertNil(f.update(course: 45, speed: 0.2))
    }

    func testSmoothsJitter() {
        var f = CourseFilter()
        _ = f.update(course: 100, speed: 10)
        let v = f.update(course: 140, speed: 10)!
        XCTAssertEqual(v, 110, accuracy: 1)   // a quarter of the way, not a jump
    }

    func testWrapsAroundNorthTheShortWay() {
        var f = CourseFilter()
        _ = f.update(course: 350, speed: 10)
        let v = f.update(course: 10, speed: 10)!
        XCTAssertTrue(v > 350 || v < 5, "got \(v)")   // ~355°, never via 180°
    }
}

final class GeoResampleTests: XCTestCase {
    func testEvenSpacingAlongALine() {
        let a = CLLocationCoordinate2D(latitude: 49.0, longitude: 24.0)
        let b = CLLocationCoordinate2D(latitude: 49.0 + 1_000 / 111_320, longitude: 24.0)
        let pts = Geo.resample([a, b], every: 50)
        XCTAssertEqual(pts.count, 21)   // 0, 50, …, 1000 m
        for (p, q) in zip(pts, pts.dropFirst()) { XCTAssertEqual(Geo.distance(p, q), 50, accuracy: 1) }
    }

    func testCarriesAcrossSegments() {
        let a = CLLocationCoordinate2D(latitude: 49.0, longitude: 24.0)
        let b = CLLocationCoordinate2D(latitude: 49.0 + 30 / 111_320, longitude: 24.0)
        let c = CLLocationCoordinate2D(latitude: 49.0 + 130 / 111_320, longitude: 24.0)
        let pts = Geo.resample([a, b, c], every: 50)
        XCTAssertEqual(pts.count, 4)    // 0, 50, 100, end at 130
        XCTAssertEqual(Geo.distance(pts[0], pts[1]), 50, accuracy: 1)
    }
}
