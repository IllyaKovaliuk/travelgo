import Foundation
import CoreLocation

/// Lines that follow real roads and trails, never a straight cut through a town.
///
/// * A drawn route (a few tapped points, hundreds of metres to kilometres apart)
///   goes through the Mapbox Directions API, waypoint to waypoint.
/// * A recorded track that's merely thin (a point every 100–500 m) goes through
///   Map Matching, which snaps it onto the network it was recorded on.
/// * A dense recorded track is drawn exactly as recorded.
/// * A straight line survives only where there's genuinely no road or path: a leg
///   the router can only connect with a big detour (a ridge, open ground) keeps
///   its recorded shape. Water and air routes are never routed.
///
/// Results are cached on disk, keyed by the input, so a route is routed once.
actor RoadSnapper {
    static let shared = RoadSnapper()

    enum Profile: String {
        case driving, walking, cycling

        /// The router to use for a way of travel; `nil` = never route (water, air).
        init?(transport: Transport) {
            switch transport {
            case .overland: self = .driving
            case .foot, .climb: self = .walking
            case .bike: self = .cycling
            case .water, .paraglide: return nil
            }
        }
    }

    /// A turn-by-turn instruction.
    struct Step: Codable, Hashable {
        let instruction: String
        let distance: Double
        let maneuver: String
        let modifier: String?
        let lat: Double
        let lng: Double
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lng) }
    }

    struct Directions: Codable {
        let coordinates: [[Double]]   // [lng, lat], as GeoJSON
        let distance: Double          // metres
        let duration: Double          // seconds
        let steps: [Step]
        var line: [CLLocationCoordinate2D] { coordinates.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) } }
    }

    enum SnapError: Error { case noToken, noRoute, badResponse }

    private let token: String? = Bundle.main.object(forInfoDictionaryKey: "MBXAccessToken") as? String
    private var memory: [String: Directions] = [:]
    private var inFlight: [String: Task<Directions, Error>] = [:]

    // MARK: Route geometry

    /// How a route should be drawn and measured: road- / trail-snapped when its line is
    /// sparse, the recorded line otherwise. Never throws — on any failure, the raw line.
    func geometry(for raw: [CLLocationCoordinate2D], transport: Transport) async -> [CLLocationCoordinate2D] {
        guard raw.count > 1, let profile = Profile(transport: transport) else { return raw }
        let gaps = zip(raw, raw.dropFirst()).map { Geo.distance($0.0, $0.1) }
        let maxGap = gaps.max() ?? 0
        let avgGap = gaps.reduce(0, +) / Double(max(gaps.count, 1))
        if maxGap < 120 { return raw }                         // dense recording: draw it as is
        do {
            if avgGap < 400 && maxGap < 1_500, raw.count <= 500 {
                // A thin recording: snap it to the network it was recorded on.
                if let matched = try? await match(raw, profile: profile), matched.count >= raw.count { return matched }
            }
            return try await route(through: raw, profile: profile, keepOffTrail: true).line
        } catch {
            return raw
        }
    }

    // MARK: Directions

    /// A real route through these points (Mapbox Directions), with turn-by-turn steps.
    /// `keepOffTrail`: a leg the router can only connect with a big detour keeps its raw
    /// shape (there's no road there), instead of sending people the long way round.
    func route(through points: [CLLocationCoordinate2D], profile: Profile, keepOffTrail: Bool = false) async throws -> Directions {
        let key = cacheKey("dir", profile.rawValue, keepOffTrail ? "k" : "", points)
        if let hit = memory[key] ?? load(key) { memory[key] = hit; return hit }
        if let task = inFlight[key] { return try await task.value }
        let task = Task { try await self.fetchRoute(points, profile: profile, keepOffTrail: keepOffTrail) }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let result = try await task.value
        memory[key] = result
        save(result, key)
        return result
    }

    private func fetchRoute(_ points: [CLLocationCoordinate2D], profile: Profile, keepOffTrail: Bool) async throws -> Directions {
        guard let token else { throw SnapError.noToken }
        // The API takes 25 waypoints per request; chunks share their end points.
        var coords: [[Double]] = []
        var steps: [Step] = []
        var distance = 0.0, duration = 0.0
        var start = 0
        while start < points.count - 1 {
            let end = min(start + 24, points.count - 1)
            let chunk = Array(points[start...end])
            let path = chunk.map { "\($0.longitude),\($0.latitude)" }.joined(separator: ";")
            var c = URLComponents(string: "https://api.mapbox.com/directions/v5/mapbox/\(profile.rawValue)/\(path)")!
            c.queryItems = [.init(name: "geometries", value: "geojson"), .init(name: "overview", value: "full"),
                            .init(name: "steps", value: "true"), .init(name: "continue_straight", value: "true"),
                            .init(name: "language", value: Self.language), .init(name: "access_token", value: token)]
            let (data, _) = try await URLSession.shared.data(from: c.url!)
            let r = try JSONDecoder().decode(DirectionsResponse.self, from: data)
            guard r.code == "Ok", let best = r.routes?.first else { throw SnapError.noRoute }

            // Rebuild leg by leg so an off-trail leg can keep its straight-as-recorded shape.
            for (i, leg) in best.legs.enumerated() {
                let a = chunk[i], b = chunk[i + 1]
                let straight = Geo.distance(a, b)
                let legCoords = leg.steps.flatMap { $0.geometry.coordinates }
                let detour = keepOffTrail && leg.distance > straight * 2.2 + 400
                let part: [[Double]] = detour || legCoords.count < 2
                    ? [[a.longitude, a.latitude], [b.longitude, b.latitude]]
                    : legCoords
                if let last = coords.last, let first = part.first, last == first { coords += part.dropFirst() } else { coords += part }
                distance += detour ? straight : leg.distance
                duration += detour ? 0 : leg.duration
                if !detour {
                    steps += leg.steps.map {
                        Step(instruction: $0.maneuver.instruction ?? "", distance: $0.distance, maneuver: $0.maneuver.type,
                             modifier: $0.maneuver.modifier, lat: $0.maneuver.location[1], lng: $0.maneuver.location[0])
                    }
                }
            }
            start = end
        }
        return Directions(coordinates: coords, distance: distance, duration: duration, steps: steps)
    }

    // MARK: Map Matching

    /// Snaps a recorded track to roads / paths (Mapbox Map Matching, ≤ 100 points per call).
    func match(_ points: [CLLocationCoordinate2D], profile: Profile) async throws -> [CLLocationCoordinate2D] {
        let key = cacheKey("match", profile.rawValue, "", points)
        if let hit = memory[key] ?? load(key) { memory[key] = hit; return hit.line }
        guard let token else { throw SnapError.noToken }
        var out: [[Double]] = []
        var start = 0
        while start < points.count - 1 {
            let end = min(start + 99, points.count - 1)
            let chunk = Array(points[start...end])
            let path = chunk.map { "\($0.longitude),\($0.latitude)" }.joined(separator: ";")
            var c = URLComponents(string: "https://api.mapbox.com/matching/v5/mapbox/\(profile.rawValue)/\(path)")!
            c.queryItems = [.init(name: "geometries", value: "geojson"), .init(name: "overview", value: "full"),
                            .init(name: "tidy", value: "true"),
                            .init(name: "radiuses", value: Array(repeating: "50", count: chunk.count).joined(separator: ";")),
                            .init(name: "access_token", value: token)]
            let (data, _) = try await URLSession.shared.data(from: c.url!)
            let r = try JSONDecoder().decode(MatchingResponse.self, from: data)
            // A low-confidence match is a guess; better the recorded line than a wrong road.
            guard r.code == "Ok", let m = r.matchings, !m.isEmpty, m.allSatisfy({ $0.confidence >= 0.3 }) else { throw SnapError.noRoute }
            for part in m.map(\.geometry.coordinates) {
                if let last = out.last, let first = part.first, last == first { out += part.dropFirst() } else { out += part }
            }
            start = end
        }
        let result = Directions(coordinates: out, distance: 0, duration: 0, steps: [])
        memory[key] = result
        save(result, key)
        return result.line
    }

    // MARK: Cache

    private static var language: String {
        let code = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
        return ["uk", "es", "en"].contains(code) ? code : "en"
    }

    private func cacheKey(_ kind: String, _ profile: String, _ extra: String, _ points: [CLLocationCoordinate2D]) -> String {
        // FNV-1a over the rounded coordinates — stable across launches (Swift's Hasher isn't).
        var h: UInt64 = 0xcbf29ce484222325
        for p in points {
            for v in [Int64(p.latitude * 1e5), Int64(p.longitude * 1e5)] {
                withUnsafeBytes(of: v.littleEndian) { for b in $0 { h = (h ^ UInt64(b)) &* 0x100000001b3 } }
            }
        }
        return "\(kind)-\(profile)\(extra)-\(Self.language)-\(points.count)-\(String(h, radix: 16))"
    }

    private static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("road-snap", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    private func load(_ key: String) -> Directions? {
        (try? Data(contentsOf: Self.dir.appendingPathComponent(key + ".json"))).flatMap { try? JSONDecoder().decode(Directions.self, from: $0) }
    }

    private func save(_ d: Directions, _ key: String) {
        if let data = try? JSONEncoder().encode(d) { try? data.write(to: Self.dir.appendingPathComponent(key + ".json"), options: .atomic) }
    }

    // MARK: Wire

    private struct DirectionsResponse: Decodable {
        let code: String
        let routes: [R]?
        struct R: Decodable { let legs: [Leg] }
        struct Leg: Decodable { let distance: Double; let duration: Double; let steps: [S] }
        struct S: Decodable { let distance: Double; let geometry: G; let maneuver: M }
        struct G: Decodable { let coordinates: [[Double]] }
        struct M: Decodable { let type: String; let modifier: String?; let instruction: String?; let location: [Double] }
    }

    private struct MatchingResponse: Decodable {
        let code: String
        let matchings: [Mt]?
        struct Mt: Decodable { let confidence: Double; let geometry: DirectionsResponse.G }
    }
}

/// A route's line as maps should draw it (see `RoadSnapper.geometry`).
enum RouteGeometry {
    /// The road / trail-following version of a route's track, or `nil` when the
    /// recorded track is already the right thing to draw.
    static func snapped(_ track: [TrackPoint], transport: Transport) async -> [TrackPoint]? {
        let raw = track.map(\.coordinate)
        let line = await RoadSnapper.shared.geometry(for: raw, transport: transport)
        guard line.count != raw.count || zip(line, raw).contains(where: { Geo.distance($0.0, $0.1) > 1 }) else { return nil }
        return line.map { TrackPoint(lat: $0.latitude, lng: $0.longitude) }
    }
}
