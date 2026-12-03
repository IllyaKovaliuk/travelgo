import XCTest
@testable import NomadTerminal

final class UnitsTests: XCTestCase {
    private var saved: UnitSystem?
    private var savedTemp: TemperatureUnit?
    override func setUp() { saved = UnitSettings.shared.choice; savedTemp = UnitSettings.shared.temperatureChoice }
    override func tearDown() { UnitSettings.shared.choice = saved; UnitSettings.shared.temperatureChoice = savedTemp }

    func testMetric() {
        UnitSettings.shared.choice = .metric
        UnitSettings.shared.temperatureChoice = .celsius
        XCTAssertEqual(Units.distance(km: 12.44), "12.4 KM")
        XCTAssertEqual(Units.distance(meters: 420), "420 M")
        XCTAssertEqual(Units.distance(meters: 1_450), "1.4 KM")
        XCTAssertEqual(Units.elevation(m: 2061), "2061 M")
        XCTAssertEqual(Units.speed(kmh: 48), "48 KM/H")
        XCTAssertEqual(Units.temperature(c: 12, signed: true), "+12°C")
        XCTAssertEqual(Units.km(fromDisplayed: 10), 10)
    }

    func testImperial() {
        UnitSettings.shared.choice = .imperial
        UnitSettings.shared.temperatureChoice = .fahrenheit
        XCTAssertEqual(Units.distance(km: 16.09344), "10.0 MI")
        XCTAssertEqual(Units.distance(meters: 100), "328 FT")          // under 0.1 mi → feet
        XCTAssertEqual(Units.distance(meters: 1_609.344), "1.0 MI")
        XCTAssertEqual(Units.elevation(m: 1000), "3281 FT")
        XCTAssertEqual(Units.speed(kmh: 100), "62 MPH")
        XCTAssertEqual(Units.temperature(c: 0), "32°F")
        XCTAssertEqual(Units.degrees(c: 100), "212°")
        XCTAssertEqual(Units.km(fromDisplayed: 10), 16.09344, accuracy: 1e-9)   // typed miles are stored as km
    }

    func testDistanceAndTemperatureAreIndependent() {
        UnitSettings.shared.choice = .imperial
        UnitSettings.shared.temperatureChoice = .celsius
        XCTAssertEqual(Units.distance(km: 16.09344), "10.0 MI")
        XCTAssertEqual(Units.temperature(c: 20), "20°C")
        UnitSettings.shared.choice = .metric
        UnitSettings.shared.temperatureChoice = .fahrenheit
        XCTAssertEqual(Units.distance(km: 10), "10.0 KM")
        XCTAssertEqual(Units.temperature(c: 20), "68°F")
    }
}
