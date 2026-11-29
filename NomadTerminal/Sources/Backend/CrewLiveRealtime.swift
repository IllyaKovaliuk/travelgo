import Foundation
import Supabase

/// The push side of a live trip: one Realtime channel per trip carrying Postgres
/// changes on its live tables. RLS applies to every event, so a phone only hears
/// about rows it could read anyway.
///
/// Positions arrive as full rows (applied straight away). Everything else is a
/// nudge to re-fetch that part — alerts and rosters are small and the REST read
/// keeps one source of truth for their shape.
@MainActor
final class CrewLiveRealtime {
    enum Event {
        case fix(LiveFix)
        case shares
        case expedition(mapMode: MapMode?, status: String?)
        case roster
        case alerts
    }

    private(set) var isConnected = false
    private var channel: RealtimeChannelV2?
    private var tasks: [Task<Void, Never>] = []
    private var expeditionId: UUID?

    /// Subscribes to the trip's channel. Safe to call again: a second call for the same trip is a no-op.
    func connect(expeditionId: UUID, onEvent: @escaping @MainActor (Event) -> Void) async {
        if self.expeditionId == expeditionId, channel != nil { return }
        await disconnect()
        self.expeditionId = expeditionId
        let ch = supabase.channel("trip:\(expeditionId.uuidString.lowercased())")
        let id = expeditionId.uuidString.lowercased()
        let byTrip = RealtimePostgresFilter.eq("expedition_id", value: id)

        // Streams must be registered before subscribing.
        let fixInserts = ch.postgresChange(InsertAction.self, table: "live_fixes", filter: byTrip)
        let fixUpdates = ch.postgresChange(UpdateAction.self, table: "live_fixes", filter: byTrip)
        let shareInserts = ch.postgresChange(InsertAction.self, table: "live_shares", filter: byTrip)
        let shareUpdates = ch.postgresChange(UpdateAction.self, table: "live_shares", filter: byTrip)
        let tripUpdates = ch.postgresChange(UpdateAction.self, table: "expeditions", filter: .eq("id", value: id))
        let rosterInserts = ch.postgresChange(InsertAction.self, table: "expedition_members", filter: byTrip)
        let rosterUpdates = ch.postgresChange(UpdateAction.self, table: "expedition_members", filter: byTrip)
        let awareness = ch.postgresChange(InsertAction.self, table: "awareness_events", filter: byTrip)
        let convoy = ch.postgresChange(InsertAction.self, table: "convoy_events", filter: byTrip)

        func pump<S: AsyncSequence & Sendable>(_ s: S, _ map: @escaping @MainActor (S.Element) -> Event?) where S.Element: Sendable {
            tasks.append(Task { @MainActor in
                do { for try await e in s { if let ev = map(e) { onEvent(ev) } } } catch {}
            })
        }
        pump(fixInserts) { Self.fix(from: $0.record).map(Event.fix) }
        pump(fixUpdates) { Self.fix(from: $0.record).map(Event.fix) }
        pump(shareInserts) { _ in .shares }
        pump(shareUpdates) { _ in .shares }
        pump(tripUpdates) { a in
            .expedition(mapMode: a.record["map_mode"]?.stringValue.flatMap(MapMode.init(rawValue:)),
                        status: a.record["status"]?.stringValue)
        }
        pump(rosterInserts) { _ in .roster }
        pump(rosterUpdates) { _ in .roster }
        pump(awareness) { _ in .alerts }
        pump(convoy) { _ in .alerts }

        tasks.append(Task { @MainActor [weak self] in
            for await status in ch.statusChange { self?.isConnected = status == .subscribed }
        })
        channel = ch
        do {
            try await ch.subscribeWithError()
            isConnected = true
        } catch {
            // Polling keeps the trip alive; the next attach tries the channel again.
            isConnected = false
        }
    }

    func disconnect() async {
        tasks.forEach { $0.cancel() }
        tasks = []
        if let channel { await supabase.removeChannel(channel) }
        channel = nil
        expeditionId = nil
        isConnected = false
    }

    // MARK: Decoding

    private static func fix(from r: [String: AnyJSON]) -> LiveFix? {
        guard let uid = r["user_id"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let lat = r["lat"]?.number, let lng = r["lng"]?.number else { return nil }
        let recorded = r["recorded_at"]?.stringValue.flatMap(parseTimestamp) ?? Date()
        return LiveFix(userId: uid, lat: lat, lng: lng, altitude: r["altitude"]?.number,
                       accuracy: r["accuracy"]?.number, speed: r["speed"]?.number,
                       heading: r["heading"]?.number, battery: r["battery"]?.number.map { Int($0.rounded()) },
                       recordedAt: recorded)
    }

    /// Realtime sends Postgres' own text form ("2026-11-30 10:00:00.123456+00"), not always ISO 8601.
    nonisolated static func parseTimestamp(_ raw: String) -> Date? {
        var s = raw.replacingOccurrences(of: " ", with: "T")
        if let r = s.range(of: #"[+-]\d{2}$"#, options: .regularExpression) { s.replaceSubrange(r, with: s[r] + ":00") }
        // ISO8601DateFormatter takes at most milliseconds.
        if let r = s.range(of: #"\.\d{4,}"#, options: .regularExpression) { s.replaceSubrange(r, with: String(s[r].prefix(4))) }
        return CrewRepository.parse(s)
    }
}

private extension AnyJSON {
    /// Any JSON number (Postgres floats that happen to be whole arrive as integers).
    var number: Double? {
        switch self {
        case .double(let d): return d
        case .integer(let i): return Double(i)
        case .string(let s): return Double(s)
        default: return nil
        }
    }
}
