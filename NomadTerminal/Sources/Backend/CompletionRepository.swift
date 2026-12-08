import Foundation
import SwiftUI
import Supabase

/// Routes finished on a trip: crediting one (the server checks it's plausible and
/// awards points), my own history for the profile, and the km leaderboard.
extension RouteRepository {
    struct CompletionResult: Hashable {
        let id: UUID
        let points: Int
        let distanceKm: Double
        /// It had already been credited on this trip (nothing new awarded).
        let already: Bool
    }

    struct MyCompletion: Identifiable, Hashable {
        let id: UUID
        let routeId: UUID
        let distanceKm: Double
        let place: String
        let points: Int
        let finishedAt: Date
    }

    struct CompletionLeader: Hashable {
        let userId: UUID
        let displayName: String
        let username: String
        let avatarUrl: String?
        let country: String
        let km: Double
        let routes: Int
    }

    func completeRoute(expeditionId: UUID, routeId: UUID, walkedKm: Double, coverage: Double) async throws -> CompletionResult {
        struct Params: Encodable {
            let p_expedition_id: UUID; let p_route_id: UUID; let p_walked_km: Double; let p_coverage: Double
        }
        struct Row: Decodable {
            let completion_id: UUID; let points: Int; let distance_km: Double; let already: Bool
        }
        let rows: [Row] = try await supabase.rpc("complete_route", params: Params(
            p_expedition_id: expeditionId, p_route_id: routeId,
            p_walked_km: (walkedKm * 1000).rounded() / 1000, p_coverage: (coverage * 1000).rounded() / 1000))
            .execute().value
        guard let r = rows.first else { throw URLError(.badServerResponse) }
        return CompletionResult(id: r.completion_id, points: r.points, distanceKm: r.distance_km, already: r.already)
    }

    func fetchMyCompletions() async throws -> [MyCompletion] {
        let userId = try await ensureSession(prompt: false)
        struct Row: Decodable {
            let id: UUID; let route_id: UUID; let distance_km: Double; let place: String; let points: Int; let finished_at: String
        }
        let rows: [Row] = try await supabase.from("route_completions")
            .select("id, route_id, distance_km, place, points, finished_at")
            .eq("user_id", value: userId.uuidString)
            .order("finished_at", ascending: false)
            .execute().value
        return rows.map {
            MyCompletion(id: $0.id, routeId: $0.route_id, distanceKm: $0.distance_km, place: $0.place, points: $0.points,
                         finishedAt: RouteDTO.parseISODate($0.finished_at) ?? CrewRepository.parse($0.finished_at) ?? Date())
        }
    }

    func fetchCompletionLeaderboard(since: Date) async throws -> [CompletionLeader] {
        struct Row: Decodable {
            let user_id: UUID; let display_name: String; let username: String; let avatar_url: String?
            let country: String?; let km: Double; let routes: Int
        }
        let rows: [Row] = try await supabase.rpc("completion_leaderboard",
                                                 params: ["p_since": ISO8601DateFormatter().string(from: since)])
            .execute().value
        return rows.map {
            CompletionLeader(userId: $0.user_id, displayName: $0.display_name, username: $0.username, avatarUrl: $0.avatar_url,
                             country: $0.country ?? "", km: $0.km, routes: $0.routes)
        }
    }
}

extension RouteRepository.CompletionLeader {
    /// The same `Author` shape the route-based leaderboard rows use.
    var author: Author {
        let initials = displayName.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
        return Author(id: userId.uuidString, name: displayName, handle: "@" + username, routeCount: routes,
                      initials: initials, gradient: [NTColor.sage, NTColor.pineRaised], avatarUrl: avatarUrl)
    }
}
