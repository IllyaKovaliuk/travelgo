import XCTest
@testable import NomadTerminal

final class EmergencyNumberTests: XCTestCase {
    func testRegions() {
        XCTAssertEqual(EmergencyNumber.number(forCountry: "US"), "911")
        XCTAssertEqual(EmergencyNumber.number(forCountry: "ca"), "911")
        XCTAssertEqual(EmergencyNumber.number(forCountry: "DE"), "112")
        XCTAssertEqual(EmergencyNumber.number(forCountry: "UA"), "112")
        XCTAssertEqual(EmergencyNumber.number(forCountry: "GB"), "999")
        XCTAssertEqual(EmergencyNumber.number(forCountry: "AU"), "000")
        XCTAssertEqual(EmergencyNumber.number(forCountry: nil), "112")
    }
}
