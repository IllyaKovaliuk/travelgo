import Foundation
import CoreLocation
import WeatherKit

/// Forecast source for Meteo-Terminal: Apple WeatherKit, one call per sample
/// point, fetched concurrently and cached. Output is the same `MeteoStation`
/// the rest of Meteo was built on (hourly arrays + WMO weather codes), so
/// `StormRisk.assess`, `MeteoStation.at` and `MeteoViewModel` don't know or
/// care where the numbers came from.
enum MeteoService {
    enum MeteoError: Error { case badResponse }

    /// The hourly series starts at the current UTC hour. Worst case the app
    /// has to cover: the departure slider at its far end
    /// (`maxDepartureOffsetH`) plus the longest route the ETA allows.
    /// 96 h leaves room for both with margin.
    static let forecastDays = 4
    static var forecastHours: Int { forecastDays * 24 }

    /// Forecast for each sample point, in the order given. Throws if any
    /// point fails: a missing station would silently stretch its neighbours'
    /// weather over a stretch of route that might hold the storm.
    static func fetchStations(coordinates: [CLLocationCoordinate2D], fractions: [Double]) async throws -> [MeteoStation] {
        precondition(coordinates.count == fractions.count)
        let zero = currentUTCHour()
        return try await withThrowingTaskGroup(of: (Int, MeteoStation).self) { group in
            for (i, c) in coordinates.enumerated() {
                group.addTask {
                    async let hours = cachedHours(at: c, from: zero)
                    async let elevation = TerrainElevation.meters(at: c)
                    let samples = try await hours
                    guard let station = makeStation(fraction: fractions[i], coordinate: c, elevationM: await elevation,
                                                    hourZero: zero, hours: samples) else { throw MeteoError.badResponse }
                    return (i, station)
                }
            }
            var out = [MeteoStation?](repeating: nil, count: coordinates.count)
            for try await (i, s) in group { out[i] = s }
            return out.compactMap { $0 }
        }
    }

    // MARK: Hourly samples

    /// One forecast hour, already in the units Meteo uses.
    struct HourSample {
        let date: Date
        let temperatureC: Double
        let windKmh: Double
        let gustKmh: Double
        let chance: Double        // 0…1, as WeatherKit reports it
        let precipMm: Double      // liquid-equivalent mm in that hour
        let condition: WeatherCondition
    }

    /// Lays samples onto an hourly grid starting at `hourZero`. Interior gaps
    /// carry the previous hour forward; the series ends at the last hour
    /// WeatherKit actually returned (never padded with invented data —
    /// `MeteoStation.at` clamps past the end instead).
    static func makeStation(fraction: Double, coordinate: CLLocationCoordinate2D, elevationM: Double,
                            hourZero: Date, hours: [HourSample]) -> MeteoStation? {
        let n = forecastHours
        var slots = [HourSample?](repeating: nil, count: n)
        for h in hours {
            let i = Int((h.date.timeIntervalSince(hourZero) / 3600).rounded())
            if (0..<n).contains(i) { slots[i] = h }
        }
        guard let firstIndex = slots.firstIndex(where: { $0 != nil }),
              let lastIndex = slots.lastIndex(where: { $0 != nil }) else { return nil }
        var filled: [HourSample] = []
        var carry = slots[firstIndex]!
        for i in 0...lastIndex {
            if let s = slots[i] { carry = s }
            filled.append(carry)
        }
        return MeteoStation(
            fraction: fraction, coordinate: coordinate, elevationM: elevationM, hourZero: hourZero,
            temperature: filled.map(\.temperatureC),
            wind: filled.map(\.windKmh),
            gust: filled.map { max($0.gustKmh, $0.windKmh) },
            probability: filled.map { $0.chance * 100 },
            precip: filled.map(\.precipMm),
            code: filled.map { WeatherCodeMap.wmo($0.condition) }
        )
    }

    static func currentUTCHour(_ now: Date = Date()) -> Date {
        Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 3600).rounded(.down) * 3600)
    }

    // MARK: WeatherKit + cache

    private static func cachedHours(at c: CLLocationCoordinate2D, from zero: Date) async throws -> [HourSample] {
        let key = ForecastCache.key(c, zero)
        if let hit = await ForecastCache.shared.get(key) { return hit }
        let forecast = try await WeatherService.shared.weather(
            for: CLLocation(latitude: c.latitude, longitude: c.longitude),
            including: .hourly(startDate: zero, endDate: zero.addingTimeInterval(Double(forecastHours) * 3600))
        )
        let samples = forecast.forecast.map(sample)
        guard !samples.isEmpty else { throw MeteoError.badResponse }
        await ForecastCache.shared.put(key, samples)
        return samples
    }

    private static func sample(_ h: HourWeather) -> HourSample {
        let wind = h.wind.speed.converted(to: .kilometersPerHour).value
        let precip = h.precipitationAmount
        return HourSample(
            date: h.date,
            temperatureC: h.temperature.converted(to: .celsius).value,
            windKmh: wind,
            gustKmh: h.wind.gust?.converted(to: .kilometersPerHour).value ?? wind,
            chance: h.precipitationChance,
            precipMm: precip.converted(to: .millimeters).value,
            condition: h.condition
        )
    }
}

/// Keeps WeatherKit calls well inside the 500k/month allowance: the same
/// ~1 km cell in the same UTC hour is served from memory for 45 minutes,
/// so reopening the map, retrying or scrubbing doesn't refetch.
actor ForecastCache {
    static let shared = ForecastCache()
    static let ttl: TimeInterval = 45 * 60

    private var entries: [String: (stored: Date, hours: [MeteoService.HourSample])] = [:]

    static func key(_ c: CLLocationCoordinate2D, _ hour: Date) -> String {
        String(format: "%.2f,%.2f|%.0f", c.latitude, c.longitude, hour.timeIntervalSince1970)
    }

    func get(_ key: String, now: Date = Date()) -> [MeteoService.HourSample]? {
        guard let e = entries[key], now.timeIntervalSince(e.stored) < Self.ttl else { return nil }
        return e.hours
    }

    func put(_ key: String, _ hours: [MeteoService.HourSample], now: Date = Date()) {
        entries = entries.filter { now.timeIntervalSince($0.value.stored) < Self.ttl }
        entries[key] = (now, hours)
    }
}

/// Ground elevation for the ALT readout. WeatherKit doesn't report one, so
/// it comes from Mapbox's terrain contours (10 m steps) at the point.
/// Best effort: 0 when unavailable — it is display only and never feeds
/// the risk assessment.
enum TerrainElevation {
    private static let cache = ElevationCache()

    static func meters(at c: CLLocationCoordinate2D) async -> Double {
        let key = String(format: "%.3f,%.3f", c.latitude, c.longitude)
        if let hit = await cache.get(key) { return hit }
        guard let token = Bundle.main.object(forInfoDictionaryKey: "MBXAccessToken") as? String,
              var comps = URLComponents(string: "https://api.mapbox.com/v4/mapbox.mapbox-terrain-v2/tilequery/\(c.longitude),\(c.latitude).json")
        else { return 0 }
        comps.queryItems = [.init(name: "layers", value: "contour"), .init(name: "limit", value: "50"),
                            .init(name: "access_token", value: token)]
        struct Response: Decodable {
            struct Feature: Decodable { struct P: Decodable { let ele: Double? }; let properties: P }
            let features: [Feature]
        }
        guard let url = comps.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let r = try? JSONDecoder().decode(Response.self, from: data) else { return 0 }
        let ele = max(0, r.features.compactMap(\.properties.ele).max() ?? 0)
        await cache.put(key, ele)
        return ele
    }

    private actor ElevationCache {
        private var values: [String: Double] = [:]
        func get(_ k: String) -> Double? { values[k] }
        func put(_ k: String, _ v: Double) { values[k] = v }
    }
}

/// WeatherKit `WeatherCondition` → WMO weather code, the vocabulary
/// `StormRisk.assess` and `WeatherPoint.symbol` speak.
///
/// SAFETY: every case is listed on purpose — no catch-all that could turn a
/// storm into "clear". Codes that matter to `assess`:
///   95…99  thunderstorm branch (danger at ≥ 40 %, caution below)
///   75, 86 heavy snow (danger at ≥ 40 %)
///   71, 73, 77, 85 snow (caution at ≥ 40 %)
/// Everything else is judged on gusts and precipitation amounts alone, which
/// keeps drizzle and passing cloud green (no crying wolf).
enum WeatherCodeMap {
    static func wmo(_ c: WeatherCondition) -> Int {
        switch c {
        // Sky
        case .clear: return 0
        case .mostlyClear: return 1
        case .partlyCloudy: return 2
        case .mostlyCloudy, .cloudy: return 3
        // Visibility
        case .foggy, .haze, .smoky, .blowingDust: return 45
        // Wind and temperature only — the gust/precip numbers carry the risk
        case .breezy, .windy: return 3
        case .hot, .frigid: return 1
        // Rain: amount-driven thresholds in `assess` (≥ 1 mm/h caution, ≥ 5 danger)
        case .drizzle: return 53
        case .rain: return 63
        case .heavyRain: return 65
        case .sunShowers: return 80
        // Ice: treated as snow so it is never green when likely
        case .freezingDrizzle: return 77     // caution
        case .freezingRain: return 75        // danger — glaze ice
        case .sleet, .wintryMix: return 73   // caution
        // Snow
        case .flurries, .sunFlurries: return 71   // caution
        case .snow, .blowingSnow: return 73       // caution
        case .heavySnow, .blizzard: return 75     // danger
        // Thunderstorms and convective severe weather
        case .isolatedThunderstorms, .scatteredThunderstorms, .thunderstorms: return 95
        case .hail: return 96
        case .strongStorms, .tropicalStorm, .hurricane: return 99
        @unknown default:
            // A condition added in a future SDK. Not assumed clear: shown as
            // overcast, and gusts/precip still drive the risk.
            return 3
        }
    }
}
