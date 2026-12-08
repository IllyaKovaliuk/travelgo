import Foundation
import CoreLocation
import SwiftUI

/// Meteo-Terminal data layer: hourly forecast per sample point along a
/// route. Nothing is stored server-side.

enum StormRisk: Int, Comparable {
    case clear = 0, caution, danger
    static func < (a: StormRisk, b: StormRisk) -> Bool { a.rawValue < b.rawValue }

    var color: Color {
        switch self {
        case .clear: return Color(hex: 0x00E676)    // vivid green
        case .caution: return Color(hex: 0xFFD60A)  // bright yellow
        case .danger: return Color(hex: 0xFF2D2D)   // hot red
        }
    }
    var emoji: String {
        switch self {
        case .clear: return "🟢"
        case .caution: return "🟡"
        case .danger: return "🔴"
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .clear: return "OK"
        case .caution: return "CAUTION"
        case .danger: return "DANGER"
        }
    }

    /// 🟢 ok · 🟡 caution (steady rain, wind 30+, snow) · 🔴 danger
    /// (thunderstorm that is actually likely, gusts 50+, downpour, heavy
    /// snow). Light drizzle and a stray 20% chance are deliberately
    /// green — crying wolf on every cloud teaches people to ignore the
    /// app before the real storm. Returns the level and human reasons.
    static func assess(code: Int, gust: Double, precip: Double, probability: Double) -> (risk: StormRisk, reasons: [String]) {
        var risk = StormRisk.clear
        var reasons: [String] = []
        func add(_ r: StormRisk, _ text: String) { risk = max(risk, r); reasons.append(text) }
        let pct = Int(probability.rounded())

        if (95...99).contains(code) {
            if probability >= 40 { add(.danger, String(localized: "Thunderstorm \(pct)%")) }
            else { add(.caution, String(localized: "Thunderstorm possible")) }
        }
        if gust >= 50 { add(.danger, String(localized: "Gusts \(Units.speed(kmh: gust).lowercased())")) }
        else if gust >= 30 { add(.caution, String(localized: "Gusts \(Units.speed(kmh: gust).lowercased())")) }

        if precip >= 5 { add(.danger, String(localized: "Downpour \(String(format: "%.1f", precip)) mm/h")) }
        else if precip >= 1 && probability >= 40 { add(.caution, String(localized: "Rain \(String(format: "%.1f", precip)) mm/h")) }

        if probability >= 40 {
            if code == 75 || code == 86 { add(.danger, String(localized: "Heavy snow")) }
            else if [71, 73, 77, 85].contains(code) { add(.caution, String(localized: "Snow")) }
        }
        return (risk, reasons)
    }

    static func classify(code: Int, gust: Double, precip: Double, probability: Double) -> StormRisk {
        assess(code: code, gust: gust, precip: precip, probability: probability).risk
    }
}

/// Weather at one place and instant.
struct WeatherPoint {
    var temperature: Double
    var wind: Double
    var gust: Double
    var probability: Double
    var precip: Double
    var code: Int
    var elevationM: Double
    private var assessment: (risk: StormRisk, reasons: [String]) {
        StormRisk.assess(code: code, gust: gust, precip: precip, probability: probability)
    }
    var risk: StormRisk { assessment.risk }
    /// e.g. "Thunderstorm 70%, Gusts 55 km/h" — empty when clear.
    var reason: String { assessment.reasons.joined(separator: ", ") }

    var symbol: String {
        switch code {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...57: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.fill"
        }
    }
}

/// A forecast sampled at one point along the route.
struct MeteoStation {
    let fraction: Double              // 0…1 along the route
    let coordinate: CLLocationCoordinate2D
    let elevationM: Double            // terrain elevation; temperatures are already adjusted to it
    let hourZero: Date                // time of index 0 (UTC)
    let temperature: [Double]
    let wind: [Double]
    let gust: [Double]
    let probability: [Double]
    let precip: [Double]
    let code: [Int]

    func at(_ date: Date) -> WeatherPoint {
        let n = temperature.count
        guard n > 0 else { return WeatherPoint(temperature: 0, wind: 0, gust: 0, probability: 0, precip: 0, code: 0, elevationM: elevationM) }
        let x = max(0, min(Double(n - 1), date.timeIntervalSince(hourZero) / 3600))
        let i0 = Int(x.rounded(.down)), i1 = min(n - 1, i0 + 1), f = x - Double(i0)
        func lerp(_ a: [Double]) -> Double { a[i0] + (a[i1] - a[i0]) * f }
        return WeatherPoint(
            temperature: lerp(temperature), wind: lerp(wind), gust: lerp(gust),
            probability: lerp(probability), precip: lerp(precip),
            code: code[f < 0.5 ? i0 : i1], elevationM: elevationM
        )
    }
}
