import Foundation
import CoreLocation

/// The emergency number where the person *is* (not where their phone was set up):
/// the country of the last known position when it can be looked up, else the phone's
/// region. 112 is the fallback — it reaches emergency services across the EU and on
/// most mobile networks worldwide (iPhones also route it to the local number).
enum EmergencyNumber {
    static let fallback = "112"

    /// ISO country code → the general emergency number.
    static func number(forCountry iso: String?) -> String {
        switch iso?.uppercased() {
        case "US", "CA", "MX", "PR", "GU", "VI", "AS", "MP", "AR", "PA", "CR", "SV", "PY", "UY", "PH": return "911"
        case "GB", "IM", "JE", "GG", "HK", "MO", "MY", "SG", "QA", "BH", "KE", "MU": return "999"
        case "AU": return "000"
        case "NZ": return "111"
        case "JP", "KR", "TW": return "119"
        case "IL": return "101"
        case "CN": return "120"
        case "BR": return "192"
        case "IN": return "112"
        default: return fallback
        }
    }

    /// The number for where the phone is now — reverse-geocodes `coordinate` when there's
    /// signal, falls back to the phone's region otherwise (works offline).
    static func resolve(near coordinate: CLLocationCoordinate2D?) async -> (number: String, country: String?) {
        if let c = coordinate,
           let place = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first,
           let iso = place.isoCountryCode {
            return (number(forCountry: iso), iso)
        }
        let region = Locale.current.region?.identifier
        return (number(forCountry: region), region)
    }
}
