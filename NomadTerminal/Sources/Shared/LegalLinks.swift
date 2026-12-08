import Foundation

/// Real, published, publicly-reachable documents — Apple requires both
/// linked directly from any paywall offering a subscription (App Store
/// Review Guideline 3.1.2), and Settings is the obvious second place
/// someone looks for them. Source content lives in
/// `backend/PRIVACY_POLICY.md`/`TERMS_OF_SERVICE.md` (+ .uk.md; kept in sync by
/// hand); these are the hosted pages built from that content.
enum LegalLinks {
    static let privacyPolicy = URL(string: "https://nomad-legal.vercel.app/privacy/")!
    static let termsOfService = URL(string: "https://nomad-legal.vercel.app/terms/")!
    static let support = URL(string: "https://nomad-legal.vercel.app/support/")!
    static let supportEmail = "illyakovaliuk@gmail.com"
    /// Pre-filled email to support with the app version, so a bug report
    /// arrives with what we need to reproduce it.
    static var contactSupport: URL {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = supportEmail
        c.queryItems = [URLQueryItem(name: "subject", value: "Nomad \(version)")]
        return c.url ?? support
    }
}
