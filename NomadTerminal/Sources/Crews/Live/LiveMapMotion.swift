import Foundation
import CoreLocation
import QuartzCore
import Combine
import Observation
import MapboxMaps

/// Pins that glide instead of teleporting. Each crew member's pin moves from where it
/// is drawn right now to their newest fix over about the time between their updates
/// (the publishing interval, ~10 s), so the convoy flows across the map.
@MainActor
@Observable
final class PinMotion {
    private struct Leg {
        var from: CLLocationCoordinate2D
        var to: CLLocationCoordinate2D
        var start: CFTimeInterval
        var duration: CFTimeInterval
        var fixAt: Date
    }

    /// Bumped on every display frame while something moves; reading it makes a view redraw with the motion.
    private(set) var frame = 0
    @ObservationIgnored private var legs: [UUID: Leg] = [:]
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private lazy var target = DisplayLinkTarget { [weak self] in self?.step() }

    /// A jump this big (back from offline, a bad fix) snaps instead of sliding across the country.
    static let snapDistance: CLLocationDistance = 3_000
    static let minDuration: CFTimeInterval = 1.5
    static let maxDuration: CFTimeInterval = 15

    func update(_ fixes: [UUID: LiveFix]) {
        let now = CACurrentMediaTime()
        for (id, fix) in fixes {
            let to = fix.coordinate
            guard let leg = legs[id] else {
                legs[id] = Leg(from: to, to: to, start: now, duration: 0, fixAt: fix.recordedAt)
                continue
            }
            guard fix.recordedAt > leg.fixAt, !Self.same(leg.to, to) else { continue }
            let here = Self.position(of: leg, at: now)
            if Geo.distance(here, to) > Self.snapDistance {
                legs[id] = Leg(from: to, to: to, start: now, duration: 0, fixAt: fix.recordedAt)
                continue
            }
            // Spread the move over the gap between this fix and the last one — the next one is
            // about that far away, so the pin arrives roughly as the next update lands.
            let gap = fix.recordedAt.timeIntervalSince(leg.fixAt)
            legs[id] = Leg(from: here, to: to, start: now,
                           duration: min(max(gap, Self.minDuration), Self.maxDuration), fixAt: fix.recordedAt)
        }
        for id in legs.keys where fixes[id] == nil { legs[id] = nil }
        runIfMoving()
    }

    /// Where to draw this member's pin now.
    func coordinate(of id: UUID) -> CLLocationCoordinate2D? {
        _ = frame
        return legs[id].map { Self.position(of: $0, at: CACurrentMediaTime()) }
    }

    private func step() {
        frame &+= 1
        runIfMoving()
    }

    private func runIfMoving() {
        let now = CACurrentMediaTime()
        let moving = legs.values.contains { $0.duration > 0 && now < $0.start + $0.duration }
        if moving, link == nil {
            let l = CADisplayLink(target: target, selector: #selector(DisplayLinkTarget.tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            l.add(to: .main, forMode: .common)
            link = l
        } else if !moving, let l = link {
            l.invalidate()
            link = nil
            frame &+= 1   // land exactly on the target
        }
    }

    private static func position(of leg: Leg, at t: CFTimeInterval) -> CLLocationCoordinate2D {
        guard leg.duration > 0 else { return leg.to }
        let p = min(max((t - leg.start) / leg.duration, 0), 1)
        // Mostly linear (a car keeps its speed between fixes), softened at the very end.
        let e = p < 0.85 ? p : 0.85 + (1 - pow(1 - (p - 0.85) / 0.15, 2)) * 0.15
        return CLLocationCoordinate2D(latitude: leg.from.latitude + (leg.to.latitude - leg.from.latitude) * e,
                                      longitude: leg.from.longitude + (leg.to.longitude - leg.from.longitude) * e)
    }

    private static func same(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
        abs(a.latitude - b.latitude) < 1e-7 && abs(a.longitude - b.longitude) < 1e-7
    }
}

/// CADisplayLink needs an Objective-C target; this one just forwards the tick.
private final class DisplayLinkTarget: NSObject {
    let onTick: @MainActor () -> Void
    init(_ onTick: @escaping @MainActor () -> Void) { self.onTick = onTick }
    @MainActor @objc func tick() { onTick() }
}

/// Feeds my own position to the map's puck and follow camera — from the trip's GPS
/// (so the map never asks for location by itself), with a low-pass filtered course so
/// the arrow and a course-up camera don't twitch on every fix.
@MainActor
final class PuckFeed {
    private let subject = CurrentValueSubject<[Location], Never>([])
    private(set) lazy var model = LocationDataModel(location: subject.eraseToAnyPublisher())
    private var filter = CourseFilter()

    /// The smoothed course, when moving fast enough to have one.
    var course: CLLocationDirection? { filter.value }

    func send(_ loc: CLLocation) {
        let course = filter.update(course: loc.course, speed: loc.speed)
        let smoothed = CLLocation(coordinate: loc.coordinate, altitude: loc.altitude,
                                  horizontalAccuracy: loc.horizontalAccuracy, verticalAccuracy: loc.verticalAccuracy,
                                  course: course ?? -1, courseAccuracy: course == nil ? -1 : 10,
                                  speed: loc.speed, speedAccuracy: loc.speedAccuracy, timestamp: loc.timestamp)
        subject.send([Location(clLocation: smoothed)])
    }
}

/// Exponential smoothing on the unit circle (so 359° → 1° doesn't spin the long way round).
/// Below walking-ish speed GPS course is noise: hold the last good value.
struct CourseFilter {
    static let minSpeed: CLLocationSpeed = 1.2
    static let alpha = 0.25
    private(set) var value: CLLocationDirection?

    mutating func update(course: CLLocationDirection, speed: CLLocationSpeed) -> CLLocationDirection? {
        guard course >= 0, speed >= Self.minSpeed else { return value }
        guard let v = value else { value = course; return course }
        let r = Double.pi / 180
        let x = (1 - Self.alpha) * cos(v * r) + Self.alpha * cos(course * r)
        let y = (1 - Self.alpha) * sin(v * r) + Self.alpha * sin(course * r)
        var out = atan2(y, x) / r
        if out < 0 { out += 360 }
        value = out
        return out
    }
}
