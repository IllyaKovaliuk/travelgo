import XCTest
import CoreLocation
import WeatherKit
@testable import NomadTerminal

@MainActor
final class MeteoTests: XCTestCase {
    func testRiskClassification() {
        // False-alarm regression: light drizzle, 21% chance, calm wind is just fine.
        XCTAssertEqual(StormRisk.classify(code: 51, gust: 14, precip: 0.7, probability: 21), .clear)
        XCTAssertEqual(StormRisk.classify(code: 0, gust: 10, precip: 0, probability: 0), .clear)
        // Yellow: wind 30+, steady rain
        XCTAssertEqual(StormRisk.classify(code: 3, gust: 35, precip: 0, probability: 0), .caution)
        XCTAssertEqual(StormRisk.classify(code: 61, gust: 20, precip: 1.5, probability: 60), .caution)
        XCTAssertEqual(StormRisk.classify(code: 96, gust: 20, precip: 0, probability: 10), .caution) // unlikely thunder
        // Red: likely thunderstorm, gusts 50+, downpour
        XCTAssertEqual(StormRisk.classify(code: 96, gust: 20, precip: 0, probability: 70), .danger)
        XCTAssertEqual(StormRisk.classify(code: 0, gust: 55, precip: 0, probability: 0), .danger)
        XCTAssertEqual(StormRisk.classify(code: 65, gust: 10, precip: 6, probability: 90), .danger)
    }

    func testReasonNamesTheCause() {
        let w = WeatherPoint(temperature: 10, wind: 20, gust: 55, probability: 70, precip: 1, code: 96, elevationM: 100)
        XCTAssertEqual(w.risk, .danger)
        XCTAssertTrue(w.reason.contains("55"), w.reason)
        XCTAssertTrue(w.reason.contains("70"), w.reason)
        let calm = WeatherPoint(temperature: 10, wind: 5, gust: 10, probability: 0, precip: 0, code: 0, elevationM: 100)
        XCTAssertEqual(calm.reason, "")
    }

    private func line(km: Double) -> [TrackPoint] {
        // ~km of straight east-west track at 50°N (1° lng ≈ 71.5 km)
        let steps = 20
        return (0...steps).map { TrackPoint(lat: 50, lng: 28 + km / 71.5 * Double($0) / Double(steps)) }
    }

    func testFootEtaIncludesClimbing() {
        let flat = MeteoViewModel(trackPoints: line(km: 10), transport: .foot, ascentM: 0)
        let hilly = MeteoViewModel(trackPoints: line(km: 10), transport: .foot, ascentM: 600)
        XCTAssertEqual(flat.durationHours, 2.0, accuracy: 0.1)      // 10 km @ 5 km/h
        XCTAssertEqual(hilly.durationHours, 3.0, accuracy: 0.1)     // + 1 h per 600 m (Naismith)
        let car = MeteoViewModel(trackPoints: line(km: 10), transport: .overland)
        XCTAssertLessThan(car.durationHours, 0.5)
    }

    private func station(code: Int, probability: Double) -> MeteoStation {
        var zero = Calendar(identifier: .gregorian)
        zero.timeZone = TimeZone(identifier: "UTC")!
        let start = zero.startOfDay(for: Date())
        let n = 72
        return MeteoStation(fraction: 0, coordinate: .init(latitude: 50, longitude: 28), elevationM: 100, hourZero: start,
                            temperature: Array(repeating: 10, count: n), wind: Array(repeating: 5, count: n),
                            gust: Array(repeating: 10, count: n), probability: Array(repeating: probability, count: n),
                            precip: Array(repeating: 0, count: n), code: Array(repeating: code, count: n))
    }

    func testBestWindowClearAndDanger() {
        let vm = MeteoViewModel(trackPoints: line(km: 10), transport: .foot)
        let a = station(code: 0, probability: 0), b = MeteoStation(fraction: 1, coordinate: a.coordinate, elevationM: 100, hourZero: a.hourZero,
            temperature: a.temperature, wind: a.wind, gust: a.gust, probability: a.probability, precip: a.precip, code: a.code)
        vm.apply(stations: [a, b])
        let clear = vm.bestWindow
        XCTAssertEqual(clear?.risk, .clear)
        XCTAssertTrue((5...18).contains(Calendar.current.component(.hour, from: clear!.start)))

        let s1 = station(code: 96, probability: 90)
        let s2 = MeteoStation(fraction: 1, coordinate: s1.coordinate, elevationM: 100, hourZero: s1.hourZero,
            temperature: s1.temperature, wind: s1.wind, gust: s1.gust, probability: s1.probability, precip: s1.precip, code: s1.code)
        vm.apply(stations: [s1, s2])
        XCTAssertEqual(vm.bestWindow?.risk, .danger)
    }

    func testStationInterpolatesBetweenHours() {
        let zero = Date(timeIntervalSince1970: 1_800_000_000)
        let st = MeteoStation(fraction: 0, coordinate: .init(latitude: 50, longitude: 28), elevationM: 500, hourZero: zero,
                              temperature: [10, 20], wind: [0, 10], gust: [0, 0], probability: [0, 100], precip: [0, 0], code: [0, 61])
        let mid = st.at(zero.addingTimeInterval(1800))
        XCTAssertEqual(mid.temperature, 15, accuracy: 0.001)
        XCTAssertEqual(mid.probability, 50, accuracy: 0.001)
        // Past the end clamps to the last hour instead of crashing.
        XCTAssertEqual(st.at(zero.addingTimeInterval(99 * 3600)).temperature, 20, accuracy: 0.001)
    }

    /// Late-evening departure: at 23:00 UTC the 00:00-UTC-anchored series has
    /// already used 23 h, the slider can add 36 h more, and a long route up to
    /// 24 h on top — ~83 h. A 72 h forecast clamped the tail to hour 71.
    func testLateEveningDepartureStaysInsideForecastWindow() {
        let worstCaseHours = 23 + MeteoViewModel.maxDepartureOffsetH + Int(MeteoViewModel.maxDurationHours)
        XCTAssertGreaterThan(worstCaseHours, 72, "this scenario is the reason 3 days wasn't enough")
        XCTAssertLessThanOrEqual(worstCaseHours, MeteoService.forecastHours)

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let midnight = utc.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let n = MeteoService.forecastHours
        // temperature == hour index, so a clamped read is obvious.
        let st = MeteoStation(fraction: 0, coordinate: .init(latitude: 50, longitude: 28), elevationM: 100, hourZero: midnight,
                              temperature: (0..<n).map(Double.init), wind: Array(repeating: 5, count: n),
                              gust: Array(repeating: 10, count: n), probability: Array(repeating: 0, count: n),
                              precip: Array(repeating: 0, count: n), code: Array(repeating: 0, count: n))
        let departure = midnight.addingTimeInterval(Double(23 + MeteoViewModel.maxDepartureOffsetH) * 3600)
        let arrival = departure.addingTimeInterval(MeteoViewModel.maxDurationHours * 3600)
        XCTAssertEqual(st.at(departure).temperature, 59, accuracy: 0.001)
        XCTAssertEqual(st.at(arrival).temperature, 83, accuracy: 0.001)   // real hour 83, not clamped to 71
    }

    func testRouteFractionCoordinate() {
        let pts = [TrackPoint(lat: 50, lng: 28), TrackPoint(lat: 50, lng: 28.1), TrackPoint(lat: 50, lng: 28.2)]
        let vm = MeteoViewModel(trackPoints: pts, transport: .foot)
        XCTAssertEqual(vm.coordinate(atFraction: 0.5)!.longitude, 28.1, accuracy: 1e-6)
        XCTAssertEqual(vm.coordinate(atFraction: 0.25)!.longitude, 28.05, accuracy: 1e-6)
        XCTAssertEqual(vm.coordinate(atFraction: 1)!.longitude, 28.2, accuracy: 1e-6)
    }

    // MARK: WeatherKit condition mapping (safety)

    /// Conditions that must never read as clear when they are likely.
    private let thunder: [WeatherCondition] = [.isolatedThunderstorms, .scatteredThunderstorms, .thunderstorms,
                                               .strongStorms, .hail, .tropicalStorm, .hurricane]
    private let heavyWinter: [WeatherCondition] = [.heavySnow, .blizzard, .freezingRain]
    private let winter: [WeatherCondition] = [.snow, .flurries, .sunFlurries, .blowingSnow, .sleet, .wintryMix, .freezingDrizzle]
    /// Benign on their own — the anti-false-alarm side.
    private let benign: [WeatherCondition] = [.clear, .mostlyClear, .partlyCloudy, .mostlyCloudy, .cloudy,
                                              .foggy, .haze, .drizzle, .breezy, .hot, .frigid]

    private func risk(_ c: WeatherCondition, probability: Double, gust: Double = 10, precip: Double = 0) -> StormRisk {
        StormRisk.classify(code: WeatherCodeMap.wmo(c), gust: gust, precip: precip, probability: probability)
    }

    func testThunderstormConditionsAreDangerWhenLikely() {
        for c in thunder {
            XCTAssertTrue((95...99).contains(WeatherCodeMap.wmo(c)), "\(c) must use the thunderstorm branch")
            XCTAssertEqual(risk(c, probability: 70), .danger, "\(c) at 70%")
            XCTAssertEqual(risk(c, probability: 40), .danger, "\(c) at 40%")
            XCTAssertEqual(risk(c, probability: 15), .caution, "\(c) unlikely is still a heads-up, never clear")
        }
    }

    func testHeavySnowAndIceAreDangerWhenLikely() {
        for c in heavyWinter { XCTAssertEqual(risk(c, probability: 70), .danger, "\(c)") }
    }

    func testSnowAndSleetAreCautionWhenLikely() {
        for c in winter { XCTAssertEqual(risk(c, probability: 70), .caution, "\(c)") }
    }

    func testNoSevereConditionMapsToClear() {
        for c in thunder + heavyWinter + winter {
            XCTAssertNotEqual(risk(c, probability: 60), .clear, "\(c) would hide a storm")
            XCTAssertNotEqual(WeatherPoint(temperature: 0, wind: 0, gust: 0, probability: 60, precip: 0,
                                           code: WeatherCodeMap.wmo(c), elevationM: 0).symbol, "sun.max.fill", "\(c)")
        }
    }

    func testRainIsJudgedOnAmount() {
        XCTAssertEqual(risk(.heavyRain, probability: 90, precip: 6), .danger)
        XCTAssertEqual(risk(.rain, probability: 70, precip: 1.5), .caution)
        XCTAssertEqual(risk(.drizzle, probability: 30, precip: 0.3), .clear)   // no crying wolf
    }

    func testBenignConditionsStayGreen() {
        for c in benign { XCTAssertEqual(risk(c, probability: 70), .clear, "\(c) false alarm") }
        XCTAssertEqual(risk(.windy, probability: 0, gust: 55), .danger)  // wind still counts via gusts
    }

    /// Every condition the SDK knows is in exactly one bucket above or is
    /// knowingly amount-driven, so a new SDK case shows up here.
    func testEveryConditionIsCategorised() {
        let amountDriven: [WeatherCondition] = [.rain, .heavyRain, .sunShowers, .windy, .smoky, .blowingDust]
        let known = Set(thunder + heavyWinter + winter + benign + amountDriven)
        for c in WeatherCondition.allCases { XCTAssertTrue(known.contains(c), "uncategorised condition \(c)") }
    }

    func testStationFromWeatherKitHours() {
        let zero = MeteoService.currentUTCHour(Date(timeIntervalSince1970: 1_800_000_123))
        XCTAssertEqual(zero.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600), 0)
        func h(_ i: Int, chance: Double = 0.7) -> MeteoService.HourSample {
            .init(date: zero.addingTimeInterval(Double(i) * 3600), temperatureC: Double(i), windKmh: 12, gustKmh: 0,
                  chance: chance, precipMm: 0.4, condition: .thunderstorms)
        }
        // Out of order with a gap at hour 2.
        let st = MeteoService.makeStation(fraction: 0.5, coordinate: .init(latitude: 46, longitude: 7), elevationM: 2100,
                                          hourZero: zero, hours: [h(3), h(0), h(1)])!
        XCTAssertEqual(st.temperature, [0, 1, 1, 3])           // gap carried, nothing invented past hour 3
        XCTAssertEqual(st.probability.first!, 70, accuracy: 0.001)  // 0…1 → %
        XCTAssertEqual(st.gust.first!, 12)                     // missing gust never below wind
        XCTAssertEqual(st.code.first!, 95)
        XCTAssertEqual(st.elevationM, 2100)
        XCTAssertEqual(st.at(zero).risk, .danger)
        XCTAssertNil(MeteoService.makeStation(fraction: 0, coordinate: .init(latitude: 0, longitude: 0), elevationM: 0,
                                              hourZero: zero, hours: []))
    }

    func testForecastCacheExpires() async {
        let cache = ForecastCache()
        let t0 = Date()
        await cache.put("k", [], now: t0)
        let fresh = await cache.get("k", now: t0.addingTimeInterval(60))
        let stale = await cache.get("k", now: t0.addingTimeInterval(ForecastCache.ttl + 1))
        XCTAssertNotNil(fresh)
        XCTAssertNil(stale)
    }
}
