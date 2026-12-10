import Foundation
import CoreLocation

/// A real bend in a route's line where the way on changes direction — what a navigator
/// would call a turn. Found from the geometry alone (no routing engine): a trail or a
/// drawn route has no turn instructions of its own.
struct TrailTurn: Equatable {
    /// Metres from the start of the line.
    let along: Double
    /// Signed change of direction in degrees: positive = right, negative = left.
    let angle: Double

    enum Kind: Equatable { case slightLeft, left, sharpLeft, slightRight, right, sharpRight, uTurn }

    var kind: Kind {
        let a = abs(angle)
        if a >= 155 { return .uTurn }
        let right = angle > 0
        if a < 60 { return right ? .slightRight : .slightLeft }
        if a < 120 { return right ? .right : .left }
        return right ? .sharpRight : .sharpLeft
    }

    var symbol: String {
        switch kind {
        case .slightLeft: return "arrow.up.left"
        case .slightRight: return "arrow.up.right"
        case .left, .sharpLeft: return "arrow.turn.up.left"
        case .right, .sharpRight: return "arrow.turn.up.right"
        case .uTurn: return "arrow.uturn.down"
        }
    }

    var instruction: String {
        switch kind {
        case .slightLeft: return String(localized: "Bear left")
        case .left: return String(localized: "Turn left")
        case .sharpLeft: return String(localized: "Sharp left")
        case .slightRight: return String(localized: "Bear right")
        case .right: return String(localized: "Turn right")
        case .sharpRight: return String(localized: "Sharp right")
        case .uTurn: return String(localized: "Turn back sharply")
        }
    }
}

enum TrailTurns {
    /// Turns along `line`. The line is resampled every `step` m and the direction coming
    /// in (over `reach` m) is compared with the direction going out; a run of points that
    /// all bend the same way is one turn, placed at its sharpest point. A long smooth
    /// curve never bends `minAngle` within `reach`, so it isn't announced as a turn.
    static func detect(_ line: [CLLocationCoordinate2D], step: Double = 10, reach: Double = 30,
                       minAngle: Double = 40) -> [TrailTurn] {
        let pts = Geo.resample(line, every: step)
        let w = max(1, Int((reach / step).rounded()))
        guard pts.count > 2 * w else { return [] }
        var along = [0.0]
        for (a, b) in zip(pts, pts.dropFirst()) { along.append(along.last! + Geo.distance(a, b)) }

        var out: [TrailTurn] = []
        var group: [(i: Int, a: Double)] = []
        func flush() {
            if let best = group.max(by: { abs($0.a) < abs($1.a) }) { out.append(TrailTurn(along: along[best.i], angle: best.a)) }
            group.removeAll()
        }
        for i in w..<(pts.count - w) {
            guard Geo.distance(pts[i - w], pts[i]) > step, Geo.distance(pts[i], pts[i + w]) > step else { continue }
            let d = signedDelta(from: Geo.bearing(from: pts[i - w], to: pts[i]), to: Geo.bearing(from: pts[i], to: pts[i + w]))
            guard abs(d) >= minAngle else { continue }
            if let last = group.last, i - last.i > w || (last.a > 0) != (d > 0) { flush() }
            group.append((i, d))
        }
        flush()
        return out
    }

    /// The first turn still ahead of `progress` metres along the line.
    static func next(_ turns: [TrailTurn], after progress: Double) -> TrailTurn? {
        turns.first { $0.along > progress + 8 }
    }

    /// -180…180, positive = clockwise (a right turn).
    static func signedDelta(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }
}
