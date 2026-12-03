import Foundation
import Observation

/// Metric or imperial, everywhere a number has a unit (app, widgets, Live Activity).
///
/// Data stays metric (km, m, km/h, °C) in the database and the models; only what's
/// shown changes. The default follows the phone's region (US → imperial; the UK and
/// the rest of the world → metric, as their trail maps are); Settings can override.
enum UnitSystem: String, CaseIterable, Identifiable {
    case metric, imperial
    var id: String { rawValue }
}

/// The chosen system, observable: any view that formats a number through `Units` reads
/// this while rendering, so switching it in Settings redraws every number at once.
@Observable
final class UnitSettings {
    static let shared = UnitSettings()
    private static let key = "io.nomadterminal.unitSystem"
    private static var defaults: UserDefaults { UserDefaults(suiteName: SharedDefaults.appGroupID) ?? .standard }

    /// nil = follow the phone's region.
    var choice: UnitSystem? {
        didSet { Self.defaults.set(choice?.rawValue, forKey: Self.key) }
    }

    var system: UnitSystem { choice ?? (Locale.current.measurementSystem == .us ? .imperial : .metric) }

    private init() {
        choice = Self.defaults.string(forKey: Self.key).flatMap(UnitSystem.init(rawValue:))
    }
}

enum Units {
    static var system: UnitSystem { UnitSettings.shared.system }

    static var isImperial: Bool { system == .imperial }

    private static let kmPerMile = 1.609_344
    private static let feetPerMetre = 3.280_84

    // MARK: Distance

    /// "KM" / "MI"
    static var distanceUnit: String { isImperial ? "MI" : "KM" }

    /// A route length in the user's unit, as a number.
    static func distanceAmount(km: Double) -> Double { isImperial ? km / kmPerMile : km }

    /// "12.4" (km or mi), no unit.
    static func distanceValue(km: Double, decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f", distanceAmount(km: km))
    }

    /// "12.4 KM" / "7.7 MI"
    static func distance(km: Double, decimals: Int = 1) -> String {
        "\(distanceValue(km: km, decimals: decimals)) \(distanceUnit)"
    }

    /// A short distance that may be under a kilometre: "420 M" / "1.4 KM" — "0.3 MI" / "900 FT".
    static func distance(meters: Double) -> String {
        if isImperial {
            let miles = meters / 1_000 / kmPerMile
            return miles >= 0.1 ? String(format: "%.1f MI", miles) : "\(Int((meters * feetPerMetre).rounded())) FT"
        }
        return meters >= 1_000 ? String(format: "%.1f KM", meters / 1_000) : "\(Int(meters.rounded())) M"
    }

    /// The other way: what the user typed or picked (km or mi) back to km.
    static func km(fromDisplayed value: Double) -> Double { isImperial ? value * kmPerMile : value }

    // MARK: Elevation

    /// "M" / "FT"
    static var elevationUnit: String { isImperial ? "FT" : "M" }

    static func elevationValue(m: Double) -> String {
        "\(Int((isImperial ? m * feetPerMetre : m).rounded()))"
    }

    /// "1200 M" / "3937 FT"
    static func elevation(m: Double) -> String { "\(elevationValue(m: m)) \(elevationUnit)" }

    // MARK: Speed

    /// "KM/H" / "MPH"
    static var speedUnit: String { isImperial ? "MPH" : "KM/H" }

    static func speedValue(kmh: Double, decimals: Int = 0) -> String {
        String(format: "%.\(decimals)f", isImperial ? kmh / kmPerMile : kmh)
    }

    /// "48 KM/H" / "30 MPH"
    static func speed(kmh: Double, decimals: Int = 0) -> String { "\(speedValue(kmh: kmh, decimals: decimals)) \(speedUnit)" }

    // MARK: Temperature

    static var temperatureUnit: String { isImperial ? "°F" : "°C" }

    static func temperatureAmount(c: Double) -> Double { isImperial ? c * 9 / 5 + 32 : c }

    /// "12°" — in the user's scale, no letter (for tight tiles).
    static func degrees(c: Double) -> String { "\(Int(temperatureAmount(c: c).rounded()))°" }

    /// "+12°C" / "+54°F"
    static func temperature(c: Double, signed: Bool = false) -> String {
        String(format: signed ? "%+.0f%@" : "%.0f%@", temperatureAmount(c: c), temperatureUnit)
    }
}

/// The App Group both the app and its extensions read.
enum SharedDefaults {
    static let appGroupID = "group.io.nomadterminal.app"
}
