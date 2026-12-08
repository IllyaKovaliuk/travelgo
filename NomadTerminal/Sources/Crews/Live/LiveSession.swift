import Foundation
import CoreLocation
import UIKit
import UserNotifications
import Observation

/// An alert currently worth showing: who it's about, what, since when.
struct LiveAlert: Identifiable, Hashable {
    let id: String
    let kind: String          // AlertKind raw value, "convoy_stopped", "help" or "ping"
    let subject: UUID         // who it's about (for a ping: who sent it)
    let since: Date
    let value: Double?
    let lat: Double?
    let lng: Double?
    var status: ConvoyReason?
    var etaMin: Int?
    var askOthers: String?
}

/// One live trip on this device: shares my position (only when I opted in),
/// follows everyone else's latest fix, and evaluates the crew's alert rules.
///
/// Rules are evaluated on device; the server only stores the resulting events
/// (and dedupes them). Positions, the map mode and alerts are pushed over the
/// trip's Realtime channel; a slow poll backs it up (and covers deletes and a
/// dropped socket).
@MainActor
@Observable
final class LiveSession: NSObject {
    static let shared = LiveSession()

    enum ShareError: LocalizedError {
        case locationOff
        var errorDescription: String? {
            String(localized: "Location access is off for Nomad. Turn it on in Settings to share your position.")
        }
    }

    // What the UI reads
    private(set) var expedition: Expedition? {
        // Route mode changes when location is needed (see `shareActiveNow`).
        didSet { if oldValue?.mapMode != expedition?.mapMode { applyRecordingGate() } }
    }
    /// The system location permission, kept current for the pre-permission screen.
    private(set) var locationAuthorization: CLAuthorizationStatus = .notDetermined
    private(set) var members: [ExpeditionMember] = []
    private(set) var fixes: [UUID: LiveFix] = [:]
    private(set) var shares: [UUID: LiveShare] = [:]
    private(set) var rules: [String: AlertRule] = [:]
    private(set) var alerts: [LiveAlert] = []
    private(set) var regroup: AwarenessEvent?
    /// Today's planned route(s), loaded once per day. Not shown or used until the trip is in route mode.
    private(set) var plannedLine: [CLLocationCoordinate2D] = []
    /// The route as the live map and the rules see it: nothing while the convoy is still
    /// getting to the start (a line from home to the trailhead would be wrong), the planned
    /// route once the organizer has switched to route mode.
    var routeLine: [CLLocationCoordinate2D] { mapMode == .route ? plannedLine : [] }
    /// Where the route starts — what the convoy is driving to.
    var trailhead: CLLocationCoordinate2D? { plannedLine.first }
    var mapMode: MapMode { expedition?.mapMode ?? .convoy }

    // MARK: Trailhead + route progress

    /// "At the start": within this of the route's first point, the route can be started.
    static let trailheadRadius: CLLocationDistance = 1_000
    /// Length of the planned route(s), metres.
    private(set) var plannedLength: CLLocationDistance = 0
    /// Breadcrumbs of everyone else since the route started (built from the fixes this phone
    /// received — the server keeps only the latest position, never a history).
    private(set) var trails: [UUID: [CLLocationCoordinate2D]] = [:]
    /// I flipped convoy → route on this phone (so I don't notify myself).
    private var switchedHere = false
    /// Trips I was already told "you're at the start" for.
    private var arrivalNotified: Set<UUID> = []

    // MARK: Driving to the start (convoy)

    /// The road route from me to the trailhead, with its turns. Convoy only — it's how the
    /// convoy gets there, not the route; it's never a straight line.
    private(set) var driveRoute: RoadSnapper.Directions?
    private var driveStepAlong: [Double] = []
    private var driveOrigin: CLLocationCoordinate2D?
    private var driveFetchedAt = Date.distantPast
    private var driveFetching = false

    var driveLine: [CLLocationCoordinate2D] { mapMode == .convoy ? (driveRoute?.line ?? []) : [] }

    struct NextTurn: Hashable {
        let instruction: String
        let distance: CLLocationDistance
        let maneuver: String
        let modifier: String?
    }

    /// The next manoeuvre ahead of me on the road route, and how far it is.
    var nextTurn: NextTurn? {
        guard mapMode == .convoy, let r = driveRoute, let here = myCoordinate,
              let me = Geo.project(here, onto: r.line), me.off < 300 else { return nil }
        for (i, along) in driveStepAlong.enumerated() where along > me.along + 15 && i < r.steps.count {
            let s = r.steps[i]
            guard s.maneuver != "depart" else { continue }
            return NextTurn(instruction: s.instruction, distance: along - me.along, maneuver: s.maneuver, modifier: s.modifier)
        }
        return nil
    }

    /// Re-routes when there's no route yet, I've left it (> 300 m off) or moved far from where
    /// it was asked; at most once a minute.
    private func refreshDriveRoute() {
        guard mapMode == .convoy, !driveFetching, let start = trailhead, let here = myCoordinate,
              Geo.distance(here, start) > Self.trailheadRadius else { return }
        let off = driveRoute.flatMap { Geo.project(here, onto: $0.line)?.off } ?? .infinity
        let moved = driveOrigin.map { Geo.distance($0, here) } ?? .infinity
        guard driveRoute == nil || off > 300 || moved > 25_000 else { return }
        guard Date().timeIntervalSince(driveFetchedAt) > 60 else { return }
        driveFetching = true; driveFetchedAt = Date()
        Task {
            defer { driveFetching = false }
            guard let r = try? await RoadSnapper.shared.route(through: [here, start], profile: .driving) else { return }
            driveRoute = r
            driveOrigin = here
            driveStepAlong = r.steps.map { Geo.project($0.coordinate, onto: r.line)?.along ?? 0 }
        }
    }

    // MARK: Road-matched trails

    /// Others' breadcrumbs on the road are fixes ~10 s apart — straight joins would cut through
    /// blocks. Every dozen new points the fresh stretch is snapped to the roads (Map Matching).
    private var trailChunks: [UUID: [[CLLocationCoordinate2D]]] = [:]
    private var trailMatchedUpTo: [UUID: Int] = [:]
    private var trailMatching: Set<UUID> = []

    /// What to draw for someone's trail: matched stretches, then the raw tail.
    func displayTrail(_ id: UUID) -> [CLLocationCoordinate2D] {
        let raw = trails[id] ?? []
        let upTo = min(trailMatchedUpTo[id] ?? 0, raw.count)
        let matched = (trailChunks[id] ?? []).flatMap { $0 }
        return matched + (upTo > 0 ? Array(raw[(upTo - 1)...]) : raw)
    }

    private func matchTrailIfNeeded(_ id: UUID) {
        guard mode == .road, !trailMatching.contains(id), let raw = trails[id] else { return }
        let from = max((trailMatchedUpTo[id] ?? 0) - 1, 0)
        guard raw.count - from >= 12 else { return }
        let chunk = Array(raw[from..<min(raw.count, from + 100)])
        let end = from + chunk.count
        trailMatching.insert(id)
        Task {
            defer { trailMatching.remove(id) }
            let line = (try? await RoadSnapper.shared.match(chunk, profile: .driving)) ?? chunk
            guard trails[id]?.count ?? 0 >= end else { return }   // trimmed meanwhile
            trailChunks[id, default: []].append(trailChunks[id]?.isEmpty == false ? Array(line.dropFirst()) : line)
            trailMatchedUpTo[id] = end
        }
    }

    // MARK: Finishing a route

    /// One of today's routes, with points every ~50 m to measure how much of it I've covered.
    struct PlannedRoute {
        let routeId: UUID
        let title: String
        let distanceKm: Double
        let line: [CLLocationCoordinate2D]
        let samples: [CLLocationCoordinate2D]
        init(routeId: UUID, title: String, distanceKm: Double, line: [CLLocationCoordinate2D]) {
            self.routeId = routeId; self.title = title; self.distanceKm = distanceKm; self.line = line
            self.samples = Geo.resample(line, every: 50)
        }
    }

    /// Shown once, when a route is credited.
    struct Finished: Identifiable, Hashable {
        let routeId: UUID
        let title: String
        let points: Int
        let distanceKm: Double
        let duration: TimeInterval?
        var id: UUID { routeId }
    }

    /// A route counts as finished when this much of it was covered and I'm at its end.
    static let finishCoverage = 0.8
    static let finishRadius: CLLocationDistance = 250

    private(set) var plannedRoutes: [PlannedRoute] = []
    /// Fraction of each route covered by my track.
    private(set) var coverage: [UUID: Double] = [:]
    private var covered: [UUID: Set<Int>] = [:]
    /// Routes already credited on this trip (kept on the phone so it never asks twice).
    private(set) var finishedRoutes: Set<UUID> = []
    /// The latest credit, for the "Route complete" sheet.
    var justFinished: Finished?
    private var finishAttemptAt: [UUID: Date] = [:]

    /// How close my track has to pass to a route point to count it as walked.
    private var coverRadius: CLLocationDistance { mode == .road ? 150 : 80 }

    private var doneKey: String? { expedition.map { "io.nomadterminal.liveDone.\($0.id.uuidString)" } }

    private func rebuildCoverage() {
        covered = [:]; coverage = [:]
        if let key = doneKey, let ids = UserDefaults.standard.stringArray(forKey: key) {
            finishedRoutes = Set(ids.compactMap(UUID.init(uuidString:)))
        }
        for c in myTrack { cover(c) }
    }

    /// Marks the route points near this track point as walked.
    private func cover(_ c: CLLocationCoordinate2D) {
        let r = coverRadius
        for route in plannedRoutes where !finishedRoutes.contains(route.routeId) && !route.samples.isEmpty {
            var set = covered[route.routeId] ?? []
            for (i, p) in route.samples.enumerated() where !set.contains(i) && Geo.distance(p, c) <= r { set.insert(i) }
            covered[route.routeId] = set
            coverage[route.routeId] = Double(set.count) / Double(route.samples.count)
        }
    }

    /// Covered enough of it and standing at its end → credit it (the server re-checks).
    private func checkFinish(at c: CLLocationCoordinate2D) {
        guard mapMode == .route, let e = expedition, isParticipant else { return }
        for route in plannedRoutes where !finishedRoutes.contains(route.routeId) {
            guard (coverage[route.routeId] ?? 0) >= Self.finishCoverage, let end = route.line.last,
                  Geo.distance(c, end) <= Self.finishRadius else { continue }
            // A refused attempt (too fast, a gap in the track) is retried at most every 2 minutes.
            if let last = finishAttemptAt[route.routeId], Date().timeIntervalSince(last) < 120 { continue }
            finishAttemptAt[route.routeId] = Date()
            let walked = zip(myTrack, myTrack.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) } / 1000
            let cov = coverage[route.routeId] ?? 0
            Task {
                guard let r = try? await RouteRepository.shared.completeRoute(
                    expeditionId: e.id, routeId: route.routeId, walkedKm: walked, coverage: cov) else { return }
                finishedRoutes.insert(route.routeId)
                if let key = doneKey { UserDefaults.standard.set(finishedRoutes.map(\.uuidString), forKey: key) }
                let started = expedition?.mapModeChangedAt
                justFinished = Finished(routeId: route.routeId, title: route.title, points: r.already ? 0 : r.points,
                                        distanceKm: r.distanceKm, duration: started.map { Date().timeIntervalSince($0) })
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                RouteRepository.shared.logEvent("route_completed", metadata: ["route_id": route.routeId.uuidString, "expedition_id": e.id.uuidString])
                notifyFinished(route.title, points: r.points)
            }
        }
    }

    private func notifyFinished(_ title: String, points: Int) {
        guard UIApplication.shared.applicationState != .active || !isViewingMap else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Route complete")
        content.body = String(localized: "\(title) · +\(points) NomadPoints")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "finished-\(title)", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }

    /// My position as best known: this phone's GPS, else my last shared fix.
    var myCoordinate: CLLocationCoordinate2D? {
        myLocation?.coordinate ?? myId.flatMap { fixes[$0]?.coordinate }
    }

    var distanceToTrailhead: CLLocationDistance? {
        guard let start = trailhead, let here = myCoordinate else { return nil }
        return Geo.distance(here, start)
    }

    /// Convoy mode, and I'm within a kilometre of where the route begins.
    var isAtTrailhead: Bool {
        mapMode == .convoy && (distanceToTrailhead ?? .infinity) <= Self.trailheadRadius
    }

    /// People whose recent position is at the start (cars count everyone riding in them).
    var atTrailhead: [UUID] {
        guard let start = trailhead else { return [] }
        return members.map(\.person.id).filter { id in
            let c = id == myId ? myCoordinate : carFix(driver(of: id)).flatMap { $0.freshness() == .offline ? nil : $0.coordinate }
            return c.map { Geo.distance($0, start) <= Self.trailheadRadius } ?? false
        }
    }

    /// How far I am along the route (route mode): metres done and the total.
    var myRouteProgress: (done: Double, total: Double, off: Double)? {
        guard mapMode == .route, plannedLength > 0, let here = myCoordinate,
              let p = Geo.project(here, onto: routeLine) else { return nil }
        return (min(p.along, plannedLength), plannedLength, p.off)
    }

    /// The organizer (or a crew manager) starts the route for everyone once at the start.
    /// The server is the gate for who; this is the gate for where — `force` skips it
    /// (dead GPS at the trailhead), from a confirmation the UI shows.
    func startRoute(force: Bool = false) async throws {
        guard mapMode == .convoy, force || isAtTrailhead else { return }
        try await setMapMode(.route)
    }

    private func checkArrival() {
        guard let e = expedition, isAtTrailhead, isParticipant, !arrivalNotified.contains(e.id) else { return }
        arrivalNotified.insert(e.id)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        guard UIApplication.shared.applicationState != .active || !isViewingMap else { return }
        let content = UNMutableNotificationContent()
        content.title = e.name
        let organizer = person[e.organizerId]?.displayName.split(separator: " ").first.map(String.init) ?? String(localized: "The organizer")
        content.body = e.organizerId == myId
            ? String(localized: "You're at the start of the route. Open the map to start it for everyone.")
            : String(localized: "You're at the start of the route. \(organizer) starts it for everyone.")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "arrived-\(e.id)", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }

    private func routeStartedElsewhere() {
        guard let e = expedition else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        guard UIApplication.shared.applicationState != .active || !isViewingMap else { return }
        let content = UNMutableNotificationContent()
        content.title = e.name
        content.body = routeTitle.isEmpty ? String(localized: "The route has started.")
                                          : String(localized: "The route has started: \(routeTitle)")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "route-started-\(e.id)", content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }

    /// Others' breadcrumbs grow only in route mode (no lines while the convoy drives).
    private func extendTrail(with f: LiveFix) {
        guard mapMode == .route, f.userId != myId, f.freshness() == .live else { return }
        var t = trails[f.userId] ?? []
        if t.last.map({ Geo.distance($0, f.coordinate) > 15 }) ?? true { t.append(f.coordinate) }
        if t.count > 1_500 {
            t.removeFirst(300)
            trailChunks[f.userId] = nil; trailMatchedUpTo[f.userId] = nil
        }
        trails[f.userId] = t
        matchTrailIfNeeded(f.userId)
    }

    private var trackKey: String? { expedition.map { "io.nomadterminal.liveTrack.\($0.id.uuidString)" } }

    /// My own walked line survives a relaunch (it's only on this phone).
    private func saveTrack() {
        guard let key = trackKey else { return }
        UserDefaults.standard.set(myTrack.flatMap { [$0.latitude, $0.longitude] }, forKey: key)
    }

    private func restoreTrack() {
        guard let key = trackKey, mapMode == .route, myTrack.isEmpty,
              let flat = UserDefaults.standard.array(forKey: key) as? [Double], flat.count >= 4 else { return }
        myTrack = stride(from: 0, to: flat.count - 1, by: 2).map { CLLocationCoordinate2D(latitude: flat[$0], longitude: flat[$0 + 1]) }
        rebuildCoverage()
    }
    private(set) var myTrack: [CLLocationCoordinate2D] = []
    /// Elevation profile of today's first planned route (normalized 0…1) with its high point and ascent, for the Ascent view.
    private(set) var profile: [Double] = []
    private(set) var profileHighM: Double = 0
    private(set) var profileAscentM: Double = 0
    private(set) var routeTitle = ""
    /// Today's planned stops that have a place — shown on the map; stopping near one isn't "off-plan".
    private(set) var plannedStops: [ExpeditionStop] = []
    private(set) var myId: UUID?
    /// I have an active share (on the server and on this device).
    private(set) var isSharing = false
    private(set) var myLocation: CLLocation?
    var mode: AwarenessMode = .trail
    /// I've been still, away from the group, and haven't answered "Everything ok?" yet — when it was asked.
    private(set) var stuckQuestion: Date?
    /// The live map is on screen: GPS runs for the puck even when I'm not sharing (foreground only, nothing uploaded).
    private(set) var isViewingMap = false
    /// Trips the consent sheet was already offered for in this app session.
    var consentOffered: Set<UUID> = []
    /// Set by the track recorder; a "only while I record" share uploads only while this is true.
    var isRecordingTrack = false {
        didSet { if oldValue != isRecordingTrack { applyRecordingGate() } }
    }

    // Internals
    private let manager = CLLocationManager()
    private let realtime = CrewLiveRealtime()
    private var pollTask: Task<Void, Never>?
    private var alertsTask: Task<Void, Never>?
    private var lastUploadedCoord: CLLocationCoordinate2D?
    private var lastGoodFixAt = Date.distantPast
    private var stuck = StuckDetector()
    private static let stuckQuestionId = "io.nomadterminal.stuck-check"
    private var tick = 0
    private var lastUpload = Date.distantPast
    private var pendingUpload = false
    private var stoppedSince: Date?
    private var stopPosted = false
    /// Alert conditions currently true, keyed "kind|subject", with when they were last posted.
    private var activeConditions: [String: Date] = [:]
    private var notified: Set<String> = []
    private var share: LiveShare?
    private var routeDay: Int?
    private let defaultsKey = "io.nomadterminal.liveShare"
    /// A condition that stays true is posted again after this long (a reminder, not a stream).
    private let repostInterval: TimeInterval = 30 * 60

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        locationAuthorization = manager.authorizationStatus
    }

    /// Only ever called from the pre-permission screen's one button: shows the system prompt.
    func requestLocationPermission() {
        guard manager.authorizationStatus == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    /// My share exists but location isn't going out right now (recording-only share, or route mode off the map).
    var isSharingPaused: Bool { isSharing && !shareActiveNow }

    var person: [UUID: CrewPerson] { Dictionary(members.map { ($0.person.id, $0.person) }, uniquingKeysWith: { a, _ in a }) }
    var lead: UUID? { members.first { $0.awarenessRole == .lead }?.person.id }
    var sweep: UUID? { members.first { $0.awarenessRole == .sweep }?.person.id }
    var isParticipant: Bool { members.contains { $0.person.id == myId } }

    func rule(_ kind: AlertKind) -> AlertRule {
        rules["\(kind.rawValue)|\(mode.rawValue)"]
            ?? AlertRule(kind: kind, mode: mode, threshold: AlertDefaults.threshold(kind, mode), enabled: kind != .turnaround)
    }

    // MARK: Cars (one ordering for the whole app)

    /// The driver of the car this person is in (themselves when not set).
    func driver(of user: UUID) -> UUID {
        members.first { $0.person.id == user }?.carDriverId ?? user
    }

    /// Cars, ordered by progress along the route (lead car first), ties by id so the numbering is stable.
    var cars: [(driver: UUID, riders: [UUID])] {
        var groups: [UUID: [UUID]] = [:]
        for m in members { groups[m.carDriverId ?? m.person.id, default: []].append(m.person.id) }
        return groups.map { ($0.key, $0.value) }.sorted { a, b in
            let pa = carProgress(a.riders), pb = carProgress(b.riders)
            return pa != pb ? pa > pb : a.driver.uuidString < b.driver.uuidString
        }
    }

    func carNumber(for user: UUID) -> Int? {
        let d = driver(of: user)
        return cars.firstIndex { $0.driver == d }.map { $0 + 1 }
    }

    /// The freshest fix of anyone in the car — the driver may not be the one sharing.
    func carFix(_ driver: UUID) -> LiveFix? {
        let riders = cars.first { $0.driver == driver }?.riders ?? [driver]
        return riders.compactMap { fixes[$0] }.max { $0.recordedAt < $1.recordedAt }
    }

    private func carProgress(_ riders: [UUID]) -> Double {
        let best = riders.compactMap { fixes[$0] }.max { $0.recordedAt < $1.recordedAt }
        guard let f = best else { return -.greatestFiniteMagnitude }
        return progress(of: f.coordinate) ?? 0
    }

    /// How far along someone is, in metres (bigger = ahead): along the route in route mode,
    /// closeness to the trailhead while the convoy is still driving there.
    func progress(of c: CLLocationCoordinate2D) -> Double? {
        if mapMode == .route { return Geo.project(c, onto: routeLine)?.along }
        return trailhead.map { -Geo.distance(c, $0) }
    }

    private var amDriving: Bool {
        guard let me = myId else { return true }
        return driver(of: me) == me
    }

    // MARK: Lifecycle

    /// Attach to a trip: loads context and starts polling. Safe to call repeatedly.
    func attach(_ expedition: Expedition) async {
        if self.expedition?.id != expedition.id {
            resetState()
            self.expedition = expedition
            mode = expedition.mapMode == .convoy ? .road : .trail
        }
        myId = try? await RouteRepository.shared.ensureSession(prompt: false)
        await loadStatic()
        restoreTrack()
        startPolling()
        resumeShareIfNeeded()
        await realtime.connect(expeditionId: expedition.id) { [weak self] event in self?.apply(event) }
    }

    /// Pushed over the trip's channel (see `CrewLiveRealtime`).
    var isRealtimeLive: Bool { realtime.isConnected }

    /// Re-reads rules, roles and the roster now (after an organizer changed them on this device).
    func reloadContext() async { await loadStatic() }

    func detachIfIdle() {
        guard !isSharing else { return }
        pollTask?.cancel(); pollTask = nil
        Task { await realtime.disconnect() }
    }

    private func resetState() {
        pollTask?.cancel(); pollTask = nil
        alertsTask?.cancel(); alertsTask = nil
        Task { await realtime.disconnect() }
        lastUploadedCoord = nil
        fixes = [:]; shares = [:]; alerts = []; regroup = nil; plannedLine = []; myTrack = []; members = []
        activeConditions = [:]; notified = []; stoppedSince = nil; stopPosted = false; routeDay = nil
        stuck = StuckDetector(); withdrawStuckQuestion()
        profile = []; profileHighM = 0; profileAscentM = 0; routeTitle = ""; plannedStops = []
        trails = [:]; plannedLength = 0
        trailChunks = [:]; trailMatchedUpTo = [:]; driveRoute = nil; driveOrigin = nil; driveFetchedAt = .distantPast
        plannedRoutes = []; coverage = [:]; covered = [:]; finishedRoutes = []; justFinished = nil; finishAttemptAt = [:]
    }

    /// Roster, roles, rules and the trip itself. Called on attach and about once a minute while live,
    /// so an organizer's changes (rules, lead / sweep, finishing the trip) reach every phone.
    private func loadStatic() async {
        guard let e = expedition else { return }
        if let fresh = try? await CrewRepository.shared.fetchExpedition(id: e.id) {
            adopt(mapMode: fresh.mapMode)
            expedition = fresh
            if fresh.status != .active, share != nil { endShareLocally() }
        }
        members = (try? await CrewRepository.shared.fetchExpeditionMembers(expeditionId: e.id)) ?? members
        if let r = try? await CrewLiveRepository.shared.fetchRules(expeditionId: e.id) {
            rules = Dictionary(r.map { ("\($0.kind.rawValue)|\($0.mode.rawValue)", $0) }, uniquingKeysWith: { $1 })
        }
        if plannedLine.isEmpty || routeDay != currentDay { await loadRouteLine() }
    }

    /// Day of the trip today (1-based), from the planned start date, else from when it was started.
    private var currentDay: Int? {
        guard let e = expedition else { return nil }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        let today = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        guard let todayDay = utc.date(from: today) else { return nil }
        if let s = e.startDate {
            return (utc.dateComponents([.day], from: s, to: todayDay).day ?? 0) + 1
        }
        if let started = e.startedAt {
            return (Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: started),
                                                     to: Calendar.current.startOfDay(for: Date())).day ?? 0) + 1
        }
        return nil
    }

    /// Today's planned routes as one polyline (all routes when nothing is planned for today),
    /// for off-route, "behind the lead" and the ascent profile.
    private func loadRouteLine() async {
        guard let e = expedition,
              let itinerary = try? await CrewRepository.shared.fetchItinerary(expeditionId: e.id) else { return }
        let day = currentDay
        routeDay = day
        let sorted = itinerary.routes.sorted { (($0.dayIndex ?? 99), $0.position) < (($1.dayIndex ?? 99), $1.position) }
        let today = sorted.filter { $0.dayIndex != nil && $0.dayIndex == day }
        let placed = itinerary.stops.filter { $0.lat != nil && $0.lng != nil }
        let todayStops = placed.filter { $0.dayIndex != nil && $0.dayIndex == day }
        plannedStops = todayStops.isEmpty ? placed : todayStops
        var line: [CLLocationCoordinate2D] = []
        var routes: [PlannedRoute] = []
        for (n, item) in (today.isEmpty ? sorted : today).prefix(4).enumerated() {
            if let dto = try? await RouteRepository.shared.fetchRouteDTO(id: item.routeId.uuidString) {
                let route = dto.toRoute()
                let detail = route.detail
                // Drawn / thin routes follow the real roads and trails, never straight cuts.
                let own = await RoadSnapper.shared.geometry(for: detail.trackPoints.map(\.coordinate), transport: route.transport)
                line += own
                if own.count > 1 {
                    routes.append(PlannedRoute(routeId: item.routeId, title: item.title.replacingOccurrences(of: "\n", with: " "),
                                               distanceKm: item.distanceKm, line: own))
                }
                if n == 0 {
                    profile = detail.elevationProfile
                    profileHighM = Double(detail.highPointM)
                    profileAscentM = Double(detail.ascentM)
                    routeTitle = item.title.replacingOccurrences(of: "\n", with: " ")
                }
            }
        }
        plannedLine = line
        plannedRoutes = routes
        rebuildCoverage()
        plannedLength = zip(line, line.dropFirst()).reduce(0) { $0 + Geo.distance($1.0, $1.1) }
    }

    // MARK: Sharing

    /// Starts (or updates) my location sharing. The caller has already shown the consent screen.
    func startSharing(until: Date, mode shareMode: String, lowPower: Bool) async throws {
        guard let e = expedition else { return }
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { throw ShareError.locationOff }
        try await CrewLiveRepository.shared.startShare(expeditionId: e.id, mode: shareMode, until: until, lowPower: lowPower)
        let s = LiveShare(userId: myId ?? UUID(), mode: shareMode, until: until, lowPower: lowPower)
        share = s
        isSharing = true
        persist(s, expeditionId: e.id)
        applyRecordingGate()
        requestNotificationPermission()
        await refresh()
    }

    func stopSharing() async {
        guard let e = expedition else { return }
        endShareLocally()
        try? await CrewLiveRepository.shared.stopShare(expeditionId: e.id)
        await refresh()
    }

    /// The live map appeared / went away. Never asks for permission by itself.
    func setViewingMap(_ on: Bool) {
        isViewingMap = on
        if on, [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) {
            manager.startUpdatingLocation()
        }
        applyRecordingGate()
    }

    /// The share is over (stopped, expired, trip finished, left the trip): background GPS off, nothing saved.
    private func endShareLocally() {
        if !isViewingMap { manager.stopUpdatingLocation() }
        manager.allowsBackgroundLocationUpdates = false
        isSharing = false
        share = nil
        pendingUpload = false
        lastUploadedCoord = nil
        if case .escalated = stuck.phase, let e = expedition {
            Task { _ = try? await CrewLiveRepository.shared.postAwareness(expeditionId: e.id, kind: "stuck_clear") }
        }
        stuck = StuckDetector(); withdrawStuckQuestion()
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    /// Location goes out while sharing — except an "only while I record" share (only during a recording),
    /// and in route mode only while navigating: the live map is open (foreground or background) or a
    /// track is recording. The convoy leg shares throughout. The share itself stays until it ends.
    private var shareActiveNow: Bool {
        guard let share, share.until > Date() else { return false }
        if share.mode == "recording" && !isRecordingTrack { return false }
        if mapMode == .route && !(isRecordingTrack || isViewingMap) { return false }
        return true
    }

    private func applyRecordingGate() {
        guard share != nil else {
            if !isViewingMap { manager.stopUpdatingLocation() }
            return
        }
        if shareActiveNow {
            beginLocationUpdates()
        } else {
            manager.allowsBackgroundLocationUpdates = false
            if !isViewingMap { manager.stopUpdatingLocation() }
        }
    }

    private func beginLocationUpdates() {
        // Never prompts from here: the pre-permission screen does that, from the user's tap.
        guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { return }
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
    }

    private var uploadsAllowed: Bool { shareActiveNow }

    private func persist(_ s: LiveShare, expeditionId: UUID) {
        UserDefaults.standard.set(["e": expeditionId.uuidString, "until": s.until.timeIntervalSince1970,
                                   "low": s.lowPower, "mode": s.mode] as [String: Any], forKey: defaultsKey)
    }

    /// After a relaunch the share is still on the server; pick the location updates back up.
    private func resumeShareIfNeeded() {
        guard !isSharing, expedition?.status == .active, let d = UserDefaults.standard.dictionary(forKey: defaultsKey),
              let e = d["e"] as? String, e == expedition?.id.uuidString,
              let until = d["until"] as? Double, Date(timeIntervalSince1970: until) > Date() else { return }
        share = LiveShare(userId: myId ?? UUID(), mode: d["mode"] as? String ?? "trip_end",
                          until: Date(timeIntervalSince1970: until), lowPower: d["low"] as? Bool ?? false)
        isSharing = true
        applyRecordingGate()
    }

    /// Re-attaches to a share saved before the app was killed, without opening the map first.
    func resumeSavedShare() async {
        guard !isSharing, let d = UserDefaults.standard.dictionary(forKey: defaultsKey),
              let e = d["e"] as? String, let id = UUID(uuidString: e),
              let until = d["until"] as? Double, Date(timeIntervalSince1970: until) > Date() else {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            return
        }
        if let exp = try? await CrewRepository.shared.fetchExpedition(id: id), exp.status == .active {
            await attach(exp)
        } else {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
    }

    // MARK: Polling + rule evaluation

    private func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                // With the channel up, polling is only a safety net.
                let live = self?.realtime.isConnected ?? false
                try? await Task.sleep(for: .seconds(live ? 30 : 12))
            }
        }
    }

    /// A change pushed over the trip's channel.
    private func apply(_ event: CrewLiveRealtime.Event) {
        guard let e = expedition else { return }
        switch event {
        case .fix(let f):
            // Out-of-order delivery must never move someone back in time.
            if let old = fixes[f.userId], old.recordedAt > f.recordedAt { return }
            fixes[f.userId] = f
            extendTrail(with: f)
        case .shares:
            Task {
                if let sh = try? await CrewLiveRepository.shared.fetchShares(expeditionId: e.id) {
                    shares = Dictionary(sh.map { ($0.userId, $0) }, uniquingKeysWith: { $1 })
                }
            }
        case .expedition(let mode, let status):
            if let mode, mode != expedition?.mapMode {
                adopt(mapMode: mode); expedition?.mapMode = mode; expedition?.mapModeChangedAt = Date()
            }
            if let status, status != e.status.rawValue { Task { await loadStatic() } }
        case .roster:
            Task { await loadStatic() }
        case .alerts:
            scheduleAlertsRefresh()
        }
    }

    /// Alerts come in bursts (a stop posts a convoy event and an awareness event): fetch once for the burst.
    private func scheduleAlertsRefresh() {
        alertsTask?.cancel()
        alertsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.refreshAlerts()
        }
    }

    private func refreshAlerts() async {
        guard let e = expedition else { return }
        async let c = try? CrewLiveRepository.shared.fetchConvoyEvents(expeditionId: e.id, since: Date().addingTimeInterval(-3 * 3600))
        async let a = try? CrewLiveRepository.shared.fetchAwareness(expeditionId: e.id, since: Date().addingTimeInterval(-3 * 3600))
        let (cv, aw) = await (c, a)
        rebuildAlerts(convoy: cv ?? [], awareness: aw ?? [])
    }

    func refresh() async {
        guard let e = expedition else { return }
        tick += 1
        if tick % 5 == 0 { await loadStatic() }
        async let f = try? CrewLiveRepository.shared.fetchFixes(expeditionId: e.id)
        async let s = try? CrewLiveRepository.shared.fetchShares(expeditionId: e.id)
        async let c = try? CrewLiveRepository.shared.fetchConvoyEvents(expeditionId: e.id, since: Date().addingTimeInterval(-3 * 3600))
        async let a = try? CrewLiveRepository.shared.fetchAwareness(expeditionId: e.id, since: Date().addingTimeInterval(-3 * 3600))
        let (fx, sh, cv, aw) = await (f, s, c, a)
        if let fx {
            // Keep a fresher fix the channel delivered while this request was in flight.
            var next = Dictionary(fx.map { ($0.userId, $0) }, uniquingKeysWith: { $1 })
            for (id, f) in next { if let pushed = fixes[id], pushed.recordedAt > f.recordedAt { next[id] = pushed } }
            fixes = next
            next.values.forEach(extendTrail)
        }
        if let sh {
            shares = Dictionary(sh.map { ($0.userId, $0) }, uniquingKeysWith: { $1 })
            // The server no longer has my share (trip finished, I left, it expired): stop the GPS here too.
            if share != nil, let me = myId, shares[me] == nil {
                endShareLocally()
            }
        }
        rebuildAlerts(convoy: cv ?? [], awareness: aw ?? [])
        if let until = share?.until, until < Date() { await stopSharing() }
        await evaluateRules()
        checkStuck()
        refreshDriveRoute()
        await flushPendingFix()
    }

    private func rebuildAlerts(convoy: [ConvoyEvent], awareness: [AwarenessEvent]) {
        var out: [LiveAlert] = []
        // convoy: a car is "stopped" until it reports resumed after the stop
        let byCar = Dictionary(grouping: convoy, by: { driver(of: $0.driverId) })
        for (car, events) in byCar {
            let sorted = events.sorted { $0.createdAt > $1.createdAt }
            guard let stop = sorted.first(where: { $0.kind == "stopped" || $0.kind == "help" }),
                  !sorted.contains(where: { $0.kind == "resumed" && $0.createdAt > stop.createdAt }) else { continue }
            let status = sorted.first { $0.kind == "status" && $0.createdAt >= stop.createdAt }
            out.append(LiveAlert(id: "convoy-\(car)-\(Int(stop.createdAt.timeIntervalSince1970))",
                                 kind: stop.kind == "help" ? "help" : "convoy_stopped", subject: car,
                                 since: stop.createdAt, value: nil, lat: stop.lat, lng: stop.lng,
                                 status: status?.status, etaMin: status?.etaMin, askOthers: status?.askOthers))
        }
        // regroup point: the latest one from the last 2 hours
        regroup = awareness.filter { $0.kind == "regroup" && Date().timeIntervalSince($0.createdAt) < 7_200 }
            .max { $0.createdAt < $1.createdAt }
        // awareness alerts from the last 15 minutes, newest per kind+subject; pings to me from the last 5
        var seen = Set<String>()
        // Stuck: the newest stuck / help / clear per person decides; it lasts until cleared (3 h at most).
        var stuckSeen = Set<UUID>()
        for ev in awareness.sorted(by: { $0.createdAt > $1.createdAt }) where ev.kind.hasPrefix("stuck") {
            let subject = ev.targetUserId ?? ev.userId
            guard stuckSeen.insert(subject).inserted, ev.kind != "stuck_clear",
                  Date().timeIntervalSince(ev.createdAt) < 3 * 3600 else { continue }
            out.append(LiveAlert(id: ev.id.uuidString, kind: ev.kind, subject: subject, since: ev.createdAt,
                                 value: ev.value, lat: ev.lat, lng: ev.lng))
        }
        for ev in awareness where !ev.kind.hasPrefix("stuck") {
            let age = Date().timeIntervalSince(ev.createdAt)
            if ev.kind == "ping" {
                guard age < 300, ev.targetUserId == myId, ev.userId != myId,
                      seen.insert("ping|\(ev.userId)").inserted else { continue }
                out.append(LiveAlert(id: ev.id.uuidString, kind: "ping", subject: ev.userId, since: ev.createdAt,
                                     value: nil, lat: nil, lng: nil))
                continue
            }
            guard age < 900, AlertKind(rawValue: ev.kind) != nil else { continue }
            let subject = ev.targetUserId ?? ev.userId
            guard seen.insert("\(ev.kind)|\(subject)").inserted else { continue }
            out.append(LiveAlert(id: ev.id.uuidString, kind: ev.kind, subject: subject, since: ev.createdAt, value: ev.value,
                                 lat: ev.lat, lng: ev.lng))
        }
        alerts = out.sorted { $0.since > $1.since }
        for a in alerts where a.subject != myId || a.kind == "turnaround" || a.kind == "group_spread" {
            guard notified.insert(a.id).inserted else { continue }
            if a.kind.hasPrefix("stuck"), !shouldNotifyStuck(about: a.subject) { continue }
            notify(a)
        }
    }

    /// Each device checks the rules for *itself* (battery, stops, route, gap to the lead); the sweep also
    /// checks others' silence. A condition is posted when it starts and, if it lasts, every 30 minutes —
    /// not on every tick. The server dedupes on top of that (group-wide kinds across reporters).
    private func evaluateRules() async {
        guard let e = expedition, let me = myId, e.status == .active, isParticipant else { return }
        let myFix = fixes[me]
        // Only a sharer's position goes into alerts: the map's own GPS (puck while viewing) stays on the phone.
        let myCoord = isSharing ? (myLocation?.coordinate ?? myFix?.coordinate) : nil

        // battery (a little hysteresis so 19 % ↔ 20 % doesn't flap)
        let low = rule(.lowBattery)
        let battery = currentBattery() ?? myFix?.battery
        if let b = battery {
            let wasOn = activeConditions["\(AlertKind.lowBattery.rawValue)|me"] != nil
            let on = low.enabled && Double(b) < (wasOn ? low.threshold + 5 : low.threshold)
            await condition(.lowBattery, on: on, value: Double(b), at: myCoord)
        }

        guard let myCoord else { return }

        // off route
        let off = rule(.offRoute)
        let proj = Geo.project(myCoord, onto: routeLine)
        await condition(.offRoute, on: off.enabled && proj.map { $0.off > off.threshold && $0.off < 20_000 } ?? false,
                        value: proj?.off ?? 0, at: myCoord)

        // behind the lead
        let behind = rule(.fallingBehind)
        var gap = 0.0
        if behind.enabled, let leadId = lead, leadId != me, let leadFix = fixes[leadId], leadFix.freshness() == .live {
            if mode == .ascent { gap = max(0, (leadFix.altitude ?? 0) - (myLocation?.altitude ?? myFix?.altitude ?? 0)) }
            else if let a = Geo.project(leadFix.coordinate, onto: routeLine), let b = proj { gap = max(0, a.along - b.along) }
            else { gap = Geo.distance(leadFix.coordinate, myCoord) }
        }
        await condition(.fallingBehind, on: behind.enabled && gap > behind.threshold, value: gap, at: myCoord)

        // spread: group-wide, the server keeps one event whoever reports it
        let spread = rule(.groupSpread)
        let live = fixes.values.filter { $0.freshness() == .live }
        var widest = 0.0
        if spread.enabled, live.count > 1 {
            for a in live { for b in live where a.userId.uuidString < b.userId.uuidString {
                widest = max(widest, Geo.distance(a.coordinate, b.coordinate))
            } }
        }
        await condition(.groupSpread, on: spread.enabled && widest > spread.threshold, value: widest, at: myCoord, groupWide: true)

        // other people's silence: only the sweep (or, with no sweep, the lead) reports it
        let silence = rule(.noSignal)
        if me == (sweep ?? lead) {
            for (uid, fix) in fixes where uid != me {
                let quiet = Date().timeIntervalSince(fix.recordedAt)
                await condition(.noSignal, on: silence.enabled && quiet > silence.threshold * 60,
                                value: quiet / 60, at: fix.coordinate, subject: uid)
            }
        }

        // turnaround reminder (minutes since midnight), once per trip day
        let t = rule(.turnaround)
        if t.enabled, t.threshold > 0 {
            let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
            let now = Double((c.hour ?? 0) * 60 + (c.minute ?? 0))
            await condition(.turnaround, on: now >= t.threshold && now < t.threshold + 30, value: t.threshold,
                            at: myCoord, groupWide: true)
        }
    }

    /// Posts when a condition becomes true (and again every 30 min while it stays true); forgets it once it's false.
    private func condition(_ kind: AlertKind, on: Bool, value: Double, at: CLLocationCoordinate2D?,
                           subject: UUID? = nil, groupWide: Bool = false) async {
        let key = "\(kind.rawValue)|\(groupWide ? "group" : (subject?.uuidString ?? "me"))"
        guard on else { activeConditions[key] = nil; return }
        if let last = activeConditions[key], Date().timeIntervalSince(last) < repostInterval { return }
        activeConditions[key] = Date()
        guard let e = expedition else { return }
        _ = try? await CrewLiveRepository.shared.postAwareness(
            expeditionId: e.id, kind: kind.rawValue, value: value, lat: at?.latitude, lng: at?.longitude, target: subject)
    }

    // MARK: Location uploads

    private func currentBattery() -> Int? {
        let l = UIDevice.current.batteryLevel
        return l < 0 ? nil : Int((l * 100).rounded())
    }

    private func upload(_ loc: CLLocation) async {
        guard let e = expedition, uploadsAllowed else { return }
        do {
            try await CrewLiveRepository.shared.upsertFix(
                expeditionId: e.id, lat: loc.coordinate.latitude, lng: loc.coordinate.longitude,
                altitude: loc.verticalAccuracy >= 0 ? loc.altitude : nil, accuracy: loc.horizontalAccuracy >= 0 ? loc.horizontalAccuracy : nil,
                speed: loc.speed >= 0 ? loc.speed : nil, heading: loc.course >= 0 ? loc.course : nil,
                battery: currentBattery(), recordedAt: loc.timestamp)
            pendingUpload = false
            lastUploadedCoord = loc.coordinate
        } catch {
            if error.localizedDescription.contains("not sharing") {
                // The server ended the share (trip finished, I left): don't keep the GPS on for nothing.
                endShareLocally()
            } else {
                // offline: keep only the newest position and retry on the next tick
                pendingUpload = true
            }
        }
    }

    private func flushPendingFix() async {
        if pendingUpload, let loc = myLocation { await upload(loc) }
    }

    fileprivate func handle(_ loc: CLLocation) {
        guard LivePublishPolicy.accepts(loc, lastGoodFixAt: lastGoodFixAt) else { return }
        lastGoodFixAt = Date()
        myLocation = loc
        if mapMode == .route, myTrack.last.map({ Geo.distance($0, loc.coordinate) > 15 }) ?? true {
            myTrack.append(loc.coordinate)
            if myTrack.count > 4_000 { myTrack.removeFirst(1_000) }
            if myTrack.count % 10 == 0 { saveTrack() }
            cover(loc.coordinate)
        }
        if mapMode == .route { checkFinish(at: loc.coordinate) }
        checkArrival()
        refreshDriveRoute()
        detectStop(loc)
        checkStuck()
        guard LivePublishPolicy.shouldPublish(loc, lastAt: lastUpload, lastCoord: lastUploadedCoord,
                                              lowPower: share?.lowPower ?? false) else { return }
        lastUpload = Date()
        Task { await upload(loc) }
    }

    /// Road mode: below 5 km/h for the rule's minutes → one convoy "stopped" event for the car.
    /// Only the driver's phone reports, so a car with three phones is still one stop.
    private func detectStop(_ loc: CLLocation) {
        guard mapMode == .convoy, isSharing, let e = expedition, amDriving else { return }
        let slow = loc.speed >= 0 && loc.speed < 1.4
        if !slow {
            if stoppedSince != nil, stopPosted {
                Task { _ = try? await CrewLiveRepository.shared.postConvoyEvent(expeditionId: e.id, kind: "resumed") }
            }
            stoppedSince = nil
            stopPosted = false
            return
        }
        if stoppedSince == nil { stoppedSince = Date(); return }
        let r = rule(.stoppedOffPlan)
        guard r.enabled, !stopPosted, let since = stoppedSince, Date().timeIntervalSince(since) >= r.threshold * 60 else { return }
        // Stopping at a planned stop (the hut, the fuel station on the plan) isn't news.
        let atPlannedStop = plannedStops.contains { s in
            guard let lat = s.lat, let lng = s.lng else { return false }
            return Geo.distance(loc.coordinate, CLLocationCoordinate2D(latitude: lat, longitude: lng)) < 300
        }
        guard !atPlannedStop else { return }
        // The whole convoy pulled over together (fuel, lunch) isn't news either.
        if let nearest = nearestOtherDistance(from: loc.coordinate), nearest < StuckConfig.apart { return }
        stopPosted = true
        Task {
            _ = try? await CrewLiveRepository.shared.postConvoyEvent(
                expeditionId: e.id, kind: "stopped", lat: loc.coordinate.latitude, lng: loc.coordinate.longitude)
            _ = try? await CrewLiveRepository.shared.postAwareness(
                expeditionId: e.id, kind: AlertKind.stoppedOffPlan.rawValue, value: r.threshold,
                lat: loc.coordinate.latitude, lng: loc.coordinate.longitude)
        }
    }

    // MARK: Map mode

    /// The road / trail rules follow the map mode when it changes (driving to the start vs. on the route).
    private func adopt(mapMode new: MapMode) {
        guard let old = expedition?.mapMode, old != new else { return }
        if new == .route {
            // The walk starts here: fresh lines for everyone.
            myTrack = []; trails = [:]; saveTrack()
            covered = [:]; coverage = [:]
            trailChunks = [:]; trailMatchedUpTo = [:]; driveRoute = nil
            if !switchedHere { routeStartedElsewhere() }
        }
        switchedHere = false
        mode = new == .convoy ? .road : (expedition?.startMode == "convoy" && expedition?.tripType == .roadTrip ? .road : .trail)
        // A new leg: the old one's "off route" / "behind" conditions don't carry over.
        activeConditions = activeConditions.filter { !$0.key.hasPrefix(AlertKind.offRoute.rawValue) && !$0.key.hasPrefix(AlertKind.fallingBehind.rawValue) }
        stoppedSince = nil; stopPosted = false
    }

    /// Organizer only (the server checks): end the convoy and draw the route, or go back to convoy.
    func setMapMode(_ new: MapMode) async throws {
        guard let e = expedition, new != mapMode else { return }
        switchedHere = true
        do { try await CrewLiveRepository.shared.setMapMode(expeditionId: e.id, mode: new) }
        catch { switchedHere = false; throw error }
        adopt(mapMode: new)
        expedition?.mapMode = new
        expedition?.mapModeChangedAt = Date()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        RouteRepository.shared.logEvent("expedition_map_mode", metadata: ["expedition_id": e.id.uuidString, "mode": new.rawValue])
    }

    // MARK: Stuck

    /// Distance to the nearest fresh position of someone outside my car — `nil` when nobody else is known.
    private func nearestOtherDistance(from c: CLLocationCoordinate2D) -> CLLocationDistance? {
        guard let me = myId else { return nil }
        let myCar = driver(of: me)
        return fixes.values
            .filter { $0.userId != me && driver(of: $0.userId) != myCar
                && Date().timeIntervalSince($0.recordedAt) < StuckConfig.othersFreshFor }
            .map { Geo.distance($0.coordinate, c) }
            .min()
    }

    /// Runs on every good fix and every tick (the answer window needs a clock, not a new fix).
    private func checkStuck() {
        guard isSharing, expedition?.status == .active, isParticipant, let c = myLocation?.coordinate else { return }
        perform(stuck.update(position: c, nearestOther: nearestOtherDistance(from: c), now: Date()))
    }

    /// "Everything ok?" — from the sheet or the notification's buttons.
    func answerStuck(fine: Bool) {
        perform(stuck.answer(fine: fine, now: Date()))
        withdrawStuckQuestion()
        if !fine { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    }

    private func perform(_ action: StuckDetector.Action?) {
        guard let action, let e = expedition else { return }
        let c = myLocation?.coordinate
        switch action {
        case .ask:
            stuckQuestion = Date()
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            if !isViewingMap || UIApplication.shared.applicationState != .active { askStuckByNotification() }
        case .cancelAsk:
            withdrawStuckQuestion()
        case .escalate(let help, let minutes):
            withdrawStuckQuestion()
            Task {
                _ = try? await CrewLiveRepository.shared.postAwareness(
                    expeditionId: e.id, kind: help ? "stuck_help" : "stuck", value: Double(minutes),
                    lat: c?.latitude, lng: c?.longitude)
                await refreshAlerts()
            }
        case .clear:
            Task {
                _ = try? await CrewLiveRepository.shared.postAwareness(expeditionId: e.id, kind: "stuck_clear")
                await refreshAlerts()
            }
        }
    }

    private func withdrawStuckQuestion() {
        stuckQuestion = nil
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.stuckQuestionId])
        center.removeDeliveredNotifications(withIdentifiers: [Self.stuckQuestionId])
    }

    private func askStuckByNotification() {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Everything ok?")
        content.body = String(localized: "You've been stopped a while, away from the group. Your crew is told in 5 min unless you answer.")
        content.categoryIdentifier = LiveNotifications.stuckCategory
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: Self.stuckQuestionId, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }

    /// A stuck alert goes to the organizer, the lead / sweep and the two people nearest to them;
    /// everyone else sees it on the map without a buzz.
    private func shouldNotifyStuck(about subject: UUID) -> Bool {
        guard let me = myId, let e = expedition else { return false }
        if e.organizerId == me || me == lead || me == sweep { return true }
        guard let there = fixes[subject]?.coordinate else { return true }
        let nearest = fixes.values.filter { $0.userId != subject }
            .sorted { Geo.distance($0.coordinate, there) < Geo.distance($1.coordinate, there) }
            .prefix(2).map(\.userId)
        return nearest.contains(me)
    }

    // MARK: Actions the UI triggers

    func setRegroup(at coordinate: CLLocationCoordinate2D) async {
        guard let e = expedition else { return }
        _ = try? await CrewLiveRepository.shared.postAwareness(
            expeditionId: e.id, kind: "regroup", lat: coordinate.latitude, lng: coordinate.longitude)
        await refresh()
    }

    /// When I last pinged each person — the server takes one ping per minute per person, the UI shows the same.
    private(set) var pingedAt: [UUID: Date] = [:]

    func canPing(_ userId: UUID, now: Date = Date()) -> Bool {
        userId != myId && (pingedAt[userId].map { now.timeIntervalSince($0) >= 60 } ?? true)
    }

    func ping(_ userId: UUID) async {
        guard let e = expedition, canPing(userId) else { return }
        pingedAt[userId] = Date()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        _ = try? await CrewLiveRepository.shared.postAwareness(expeditionId: e.id, kind: "ping", target: userId)
    }

    func reportResumed() async {
        guard let e = expedition else { return }
        stoppedSince = nil; stopPosted = false
        _ = try? await CrewLiveRepository.shared.postConvoyEvent(expeditionId: e.id, kind: "resumed")
        await refresh()
    }

    // MARK: Local notifications (app in the background)

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(_ alert: LiveAlert) {
        // In the app: the map shows it. Elsewhere in the app, only someone in trouble is worth a banner.
        let urgent = alert.kind.hasPrefix("stuck") || alert.kind == "help"
        guard UIApplication.shared.applicationState != .active || (urgent && !isViewingMap) else { return }
        let name = person[alert.subject]?.displayName ?? String(localized: "Someone")
        let content = UNMutableNotificationContent()
        content.title = expedition?.name ?? "Nomad"
        switch alert.kind {
        case "ping": content.body = String(localized: "\(name) pinged you")
        case "help", "stuck_help": content.body = String(localized: "\(name) needs help")
        case "stuck": content.body = String(localized: "\(name) stopped \(Int(alert.value ?? 10)) min, not responding")
        case "convoy_stopped": content.body = "\(name) · " + String(localized: "stopped")
        case AlertKind.groupSpread.rawValue, AlertKind.turnaround.rawValue:
            content.body = AlertKind(rawValue: alert.kind)?.bannerTitle.capitalized ?? ""
        default: content.body = "\(name) · \(AlertKind(rawValue: alert.kind)?.bannerTitle ?? "")"
        }
        content.sound = .default
        if alert.kind.hasPrefix("stuck") || alert.kind == "help" { content.interruptionLevel = .timeSensitive }
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: alert.id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
    }
}

/// When a position is good enough to use, and when it's worth sending.
///
/// Moving: every ~10 s, or sooner (≥ 5 s) after a big jump. Standing still: once a
/// minute. Low-power shares: every 2 min. Fixes worse than 50 m are dropped — up to
/// 100 m is accepted only after a minute without a good one (a canyon, a forest),
/// so a weak signal shows a rough position rather than none.
enum LivePublishPolicy {
    static let movingInterval: TimeInterval = 10
    static let minInterval: TimeInterval = 5
    static let stillInterval: TimeInterval = 60
    static let lowPowerInterval: TimeInterval = 120
    static let bigMove: CLLocationDistance = 75
    static let stillSpeed: CLLocationSpeed = 0.6
    static let stillRadius: CLLocationDistance = 25
    static let goodAccuracy: CLLocationAccuracy = 50
    static let fallbackAccuracy: CLLocationAccuracy = 100

    static func accepts(_ loc: CLLocation, lastGoodFixAt: Date, now: Date = Date()) -> Bool {
        let acc = loc.horizontalAccuracy
        guard acc >= 0, now.timeIntervalSince(loc.timestamp) < 30 else { return false }
        if acc <= goodAccuracy { return true }
        return acc <= fallbackAccuracy && now.timeIntervalSince(lastGoodFixAt) > 60
    }

    static func shouldPublish(_ loc: CLLocation, lastAt: Date, lastCoord: CLLocationCoordinate2D?,
                              lowPower: Bool, now: Date = Date()) -> Bool {
        let since = now.timeIntervalSince(lastAt)
        guard let lastCoord else { return since >= minInterval }
        if lowPower { return since >= lowPowerInterval }
        let moved = Geo.distance(lastCoord, loc.coordinate)
        let still = (loc.speed < 0 || loc.speed < stillSpeed) && moved < stillRadius
        if still { return since >= stillInterval }
        return since >= movingInterval || (moved >= bigMove && since >= minInterval)
    }
}

extension LiveSession: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in LiveSession.shared.handle(loc) }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            let s = LiveSession.shared
            s.locationAuthorization = manager.authorizationStatus
            guard [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { return }
            if s.isViewingMap { manager.startUpdatingLocation() }
            if s.share != nil { s.applyRecordingGate() }
        }
    }
}
