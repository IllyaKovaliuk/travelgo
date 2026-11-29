import XCTest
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
