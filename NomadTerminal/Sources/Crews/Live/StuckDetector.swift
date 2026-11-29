import Foundation
import CoreLocation

/// Tunables for "stuck": stopped for a while *and* away from the rest of the group.
/// Both conditions matter — a shared halt (everyone at the café) is not news.
enum StuckConfig {
    /// T — how long someone stays put before we ask.
    static let stillFor: TimeInterval = 10 * 60
    /// D — how far from the nearest other crew member (not in their car) counts as "left behind".
    static let apart: CLLocationDistance = 1_500
    /// R — how long they have to answer before the crew is told.
    static let answerWindow: TimeInterval = 5 * 60
    /// Moving further than this from where they stopped means they're moving again.
    /// (A radius, not GPS speed: speed reads ~0 in a traffic jam and jitters when parked.)
    static let moveReset: CLLocationDistance = 150
    /// Others' positions older than this don't count as "the group".
    static let othersFreshFor: TimeInterval = 10 * 60
}

/// The cascade for one phone, about its own person:
/// still + apart for T → ask them → "I need help" or no answer within R → tell the crew.
/// Moving again (or the group reaching them) clears it.
struct StuckDetector {
    enum Phase: Equatable {
        case idle
        case asking(since: Date)
        case escalated(help: Bool)
        /// Said they're fine (or the group reached them): no more questions until they move.
        case fine
    }

    enum Action: Equatable {
        /// Ask "Everything ok?"
        case ask
        /// Tell the crew: stopped `minutes` min, not responding (or asked for help).
        case escalate(help: Bool, minutes: Int)
        /// Take a crew alert back (moving again / fine / found).
        case clear
        /// Withdraw an unanswered question (moving again / the group caught up).
        case cancelAsk
    }

    private(set) var phase: Phase = .idle
    private(set) var anchor: CLLocationCoordinate2D?
    private(set) var stillSince: Date?

    /// - Parameters:
    ///   - position: my latest good position.
    ///   - nearestOther: distance to the nearest fresh position of someone outside my car; `nil` when nobody else is known.
    mutating func update(position: CLLocationCoordinate2D?, nearestOther: CLLocationDistance?, now: Date) -> Action? {
        guard let position else { return nil }
        if anchor == nil || Geo.distance(anchor!, position) > StuckConfig.moveReset {
            let previous = phase
            anchor = position
            stillSince = now
            phase = .idle
            switch previous {
            case .escalated: return .clear
            case .asking: return .cancelAsk
            default: return nil
            }
        }
        // Unknown = not apart: alone on the map, nobody to compare with, nothing to say.
        let apart = (nearestOther ?? 0) > StuckConfig.apart
        let still = now.timeIntervalSince(stillSince ?? now)
        switch phase {
        case .idle:
            guard still >= StuckConfig.stillFor, apart else { return nil }
            phase = .asking(since: now)
            return .ask
        case .asking(let since):
            if !apart {
                // The group caught up while we were asking — that answers it.
                phase = .fine
                return .cancelAsk
            }
            guard now.timeIntervalSince(since) >= StuckConfig.answerWindow else { return nil }
            phase = .escalated(help: false)
            return .escalate(help: false, minutes: minutes(now))
        case .escalated:
            guard !apart else { return nil }
            // Someone reached them.
            phase = .fine
            return .clear
        case .fine:
            return nil
        }
    }

    /// Their answer to "Everything ok?" (from the sheet or the notification).
    mutating func answer(fine: Bool, now: Date) -> Action? {
        if fine {
            let wasEscalated: Bool = { if case .escalated = phase { return true }; return false }()
            phase = .fine
            return wasEscalated ? .clear : nil
        }
        phase = .escalated(help: true)
        return .escalate(help: true, minutes: minutes(now))
    }

    private func minutes(_ now: Date) -> Int {
        max(1, Int(now.timeIntervalSince(stillSince ?? now) / 60))
    }
}
