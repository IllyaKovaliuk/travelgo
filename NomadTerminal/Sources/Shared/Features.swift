import Foundation

/// Features that are built but not switched on for this release.
enum Features {
    /// Partner businesses (map pins, "Near the start", partner sheet) and the Nomad Store
    /// where points become partner vouchers. Off until real partners are signed —
    /// demo businesses in a shipped app read as fake listings to App Review and users.
    static let partners = false
}
