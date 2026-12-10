import SwiftUI
import MapboxMaps
import CoreLocation
import MapKit

/// The live screen of a started trip: crew on the map (Trail / Road convoy), the
/// ascent profile, or a plain list, plus alert banners and the one-tap convoy status.
struct LiveTripView: View {
    let expedition: Expedition
    /// Organizer (or crew manager): may end the convoy and start the route.
    var canManage: Bool = false
    var onClose: () -> Void

    enum Pane: Hashable { case map, profile, list }

    private let session = LiveSession.shared
    @State private var pane: Pane = .map
    @State private var viewport: Viewport = .styleDefault
    @State private var satellite = false
    @State private var selected: UUID?
    @State private var showSOS = false
    @State private var showGuide = false
    /// An error from the consent sheet, shown once the sheet is gone (an alert raised mid-dismiss can be dropped).
    @State private var pendingShareError: String?
    @State private var showConsent = false
    @State private var showPrimer = false
    /// The system prompt was answered "allow" from the primer: offer the sharing choice once it's gone.
    @State private var consentAfterPrimer = false
    @State private var showLocationOff = false
    @State private var showAlerts = false
    @State private var statusAlert: LiveAlert?
    @State private var dismissedStops: Set<String> = []
    @State private var dismissedBanners: Set<String> = []
    @State private var shareError: String?
    /// Overview (the convoy / the route), following me, or the user is looking around.
    enum CameraMode { case overview, follow, browsing }
    @State private var camera: CameraMode = .overview
    @State private var resumeMode: CameraMode = .overview
    @State private var framed = false
    @State private var is3D = NomadMap.prefers3D
    @State private var lastAutoFit = Date.distantPast
    @State private var mapHeight: CGFloat = 800
    @State private var motion = PinMotion()
    @State private var puck = PuckFeed()
    @State private var routeVisible = false
    @State private var confirmMode: MapMode?
    @State private var modeError: String?
    @State private var switchingMode = false
    /// "Route started" toast after convoy → route.
    @State private var showRouteStarted = false
    @State private var showTurns = false
    /// Navigator camera zoom bucket (by speed) while following.
    @State private var followStep = 0
    /// Height of the panels over the bottom of the map, so the navigator puts me above them.
    @State private var bottomChrome: CGFloat = 280
    /// The navigator view switches itself on once per phase: when I start moving in the
    /// convoy, and when the route starts with me at it. After that it's the user's call.
    @State private var autoNavConvoy = false
    @State private var autoNavRoute = false
    /// Bends of the planned route, for turn cards in route mode (a trail has no
    /// instructions of its own).
    @State private var routeTurns: [TrailTurn] = []

    private var me: UUID? { session.myId }
    private var isRoad: Bool { session.mode == .road }

    @Environment(\.horizontalSizeClass) private var sizeClass
    /// On an iPad / the Duo's inner display the panels float as a column over the map
    /// (leading edge, like Maps) instead of stretching across the whole screen.
    private var panelWidth: CGFloat { sizeClass == .regular ? 460 : .infinity }
    private var panelAlignment: Alignment { sizeClass == .regular && pane == .map ? .leading : .center }

    var body: some View {
        ZStack {
            NTColor.pine.ignoresSafeArea()
            if pane == .map { mapLayer } else { Color.clear }

            VStack(spacing: 10) {
                hud
                if pane == .map, camera == .follow { navCard }
                if session.isSharing { sharingPill }
                if showRouteStarted, pane == .map { routeStartedToast.transition(.move(edge: .top).combined(with: .opacity)) }
                if pane == .map, let banner = currentBanner { bannerView(banner) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: sizeClass == .regular ? (pane == .map ? panelWidth : 720) : .infinity)
            .frame(maxWidth: .infinity, alignment: panelAlignment)
            .padding(.horizontal, sizeClass == .regular ? 20 : 12).padding(.top, 6)

            if pane == .map {
                HStack { Spacer(); mapControls }.padding(.trailing, 12).padding(.top, 70)
                    .frame(maxHeight: .infinity, alignment: .top)
            }

            VStack(spacing: 10) {
                Spacer()
                VStack(spacing: 10) {
                    bottomPanel
                    paneSwitch
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { h in
                    guard abs(h - bottomChrome) > 24 else { return }
                    bottomChrome = h
                    if camera == .follow { viewport = followViewport }
                }
            }
            .frame(maxWidth: sizeClass == .regular ? (pane == .map ? panelWidth : 720) : .infinity)
            .frame(maxWidth: .infinity, alignment: panelAlignment)
            .padding(.horizontal, sizeClass == .regular ? 20 : 12).padding(.bottom, 8)
        }
        .foregroundStyle(NTColor.milk)
        .task {
            await session.attach(expedition)
            // Offer the consent sheet once per trip per app session, and only to people going.
            if !session.isSharing, session.isParticipant, !session.consentOffered.contains(expedition.id),
               session.locationAuthorization != .denied, session.locationAuthorization != .restricted {
                session.consentOffered.insert(expedition.id)
                offerSharing()
            }
        }
        .onDisappear { session.detachIfIdle() }
        .ntFullScreenCover(isPresented: $showSOS, readable: false) {
            SOSView(onClose: { showSOS = false }, lastKnownCoordinate: session.myLocation?.coordinate)
        }
        .sheet(isPresented: $showGuide) { GuideView().preferredColorScheme(ThemeManager.shared.colorScheme) }
        .sheet(isPresented: $showPrimer, onDismiss: {
            if consentAfterPrimer { consentAfterPrimer = false; showConsent = true }
        }) {
            LocationPrimerSheet { session.requestLocationPermission() }
                .presentationDetents([.large]).presentationCornerRadius(32)
                .interactiveDismissDisabled()
        }
        .onChange(of: session.locationAuthorization) { _, status in
            guard showPrimer, status != .notDetermined else { return }
            consentAfterPrimer = status == .authorizedWhenInUse || status == .authorizedAlways
            showPrimer = false
        }
        .alert("Location is off for Nomad", isPresented: $showLocationOff) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("To share your position with the people on this trip, allow location for Nomad in Settings.")
        }
        .sheet(isPresented: $showConsent, onDismiss: {
            if let e = pendingShareError { pendingShareError = nil; shareError = e }
        }) {
            LiveConsentSheet(expedition: expedition, people: session.members.map(\.person)) { until, mode, low in
                do {
                    try await session.startSharing(until: until, mode: mode, lowPower: low)
                    RouteRepository.shared.logEvent("live_share_started", metadata: ["expedition_id": expedition.id.uuidString])
                    showConsent = false
                } catch {
                    pendingShareError = error.userMessage
                    showConsent = false
                }
            } onNotNow: { showConsent = false }
            .presentationDetents([.large]).presentationCornerRadius(32)
        }
        .sheet(isPresented: $showAlerts) {
            CrewAlertsView(expedition: expedition) { showAlerts = false }
                .presentationDetents([.large]).presentationCornerRadius(32)
        }
        .sheet(item: $statusAlert) { alert in
            ConvoyStatusSheet(expedition: expedition, alert: alert, session: session) { statusAlert = nil }
                .presentationDetents([.large]).presentationCornerRadius(32)
        }
        .sheet(isPresented: $showTurns) {
            DriveTurnsSheet(session: session, onNavigate: { showTurns = false; navigateToStart() })
                .presentationDetents([.medium, .large]).presentationCornerRadius(32)
        }
        .sheet(item: Binding(get: { session.justFinished }, set: { session.justFinished = $0 })) { finished in
            RouteCompleteSheet(finished: finished) { session.justFinished = nil }
                .presentationDetents([.large]).presentationCornerRadius(32)
        }
        .sheet(isPresented: Binding(get: { session.stuckQuestion != nil }, set: { _ in })) {
            StuckCheckSheet(askedAt: session.stuckQuestion ?? Date()) { fine in session.answerStuck(fine: fine) }
                .presentationDetents([.height(380)]).presentationCornerRadius(32)
                // An answer is the point: no swipe-away (no answer still tells the crew, after the window).
                .interactiveDismissDisabled()
        }
        .onChange(of: session.alerts) { _, alerts in
            // my own car stopped: ask the driver what happened, once per stop
            guard let me else { return }
            if session.driver(of: me) == me,
               let mine = alerts.first(where: { $0.kind == "convoy_stopped" && $0.subject == me }),
               !dismissedStops.contains(mine.id) {
                dismissedStops.insert(mine.id)
                statusAlert = mine
            }
        }
        .onChange(of: session.mapMode) { _, mode in
            frame(for: mode)
            guard mode == .route else { return }
            withAnimation(.spring(duration: 0.45)) { showRouteStarted = true }
            Task {
                try? await Task.sleep(for: .seconds(4))
                withAnimation(.easeOut(duration: 0.3)) { showRouteStarted = false }
            }
        }
        .confirmationDialog(confirmMode == .route ? "Start the route for everyone?" : "Back to convoy?",
                            isPresented: Binding(get: { confirmMode != nil }, set: { if !$0 { confirmMode = nil } }),
                            titleVisibility: .visible, presenting: confirmMode) { mode in
            Button(mode == .route ? "Start route" : "Back to convoy") { Task { await switchMode(to: mode) } }
            Button("Cancel", role: .cancel) {}
        } message: { mode in
            if mode == .route {
                if let d = session.distanceToTrailhead, d > LiveSession.trailheadRadius {
                    Text("You're \(Geo.distanceLabel(d).lowercased()) from the start of the route. Everyone's map switches to the route now.")
                } else {
                    Text("Everyone's map switches to the route from its start.")
                }
            } else {
                Text("The route line is hidden again and the map follows the convoy.")
            }
        }
        .alert("Couldn't switch the map", isPresented: Binding(get: { modeError != nil }, set: { if !$0 { modeError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(modeError ?? "") }
        .alert("Couldn't start sharing", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(shareError ?? "") }
    }

    // MARK: Map

    private var mapLayer: some View {
        LiveCrewMap(session: session, motion: motion, puck: puck, viewport: $viewport, satellite: satellite,
                    routeVisible: routeVisible, showsCarNumbers: isRoad, navigating: camera == .follow,
                    height: $mapHeight) { id in
            selected = id
            focus(on: id)
        }
        .onChange(of: session.fixes) { _, fixes in
            motion.update(fixes)
            if !framed, !fixes.isEmpty || session.myLocation != nil { framed = true; setCamera(.overview, animation: .fly(duration: 1.2)) }
            refitIfNeeded()
        }
        .onChange(of: session.myLocation) { _, loc in
            if let loc { puck.send(loc); updateNavigator(loc) }
            if !framed, loc != nil { framed = true; setCamera(.overview, animation: .fly(duration: 1.2)) }
        }
        // A pan / pinch / rotate hands the map to the user; Recenter brings the camera back.
        .onChange(of: viewport.isIdle) { _, idle in
            guard idle, camera != .browsing else { return }
            resumeMode = camera
            withAnimation(.snappy) { camera = .browsing }
        }
        .onAppear {
            motion.update(session.fixes)
            session.setViewingMap(true)
            routeVisible = session.mapMode == .route
            routeTurns = TrailTurns.detect(session.routeLine)
        }
        .onChange(of: session.routeLine.count) { _, _ in routeTurns = TrailTurns.detect(session.routeLine) }
        .onChange(of: camera) { _, mode in UIApplication.shared.isIdleTimerDisabled = mode == .follow }
        .onDisappear {
            session.setViewingMap(false)
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: Camera

    private func setCamera(_ mode: CameraMode, animation: ViewportAnimation? = nil) {
        withAnimation(.snappy) { camera = mode }
        switch mode {
        case .follow:
            // `.default` is the only transition that keeps up with a moving puck.
            withViewportAnimation(animation ?? .default(maxDuration: 1.2)) { viewport = followViewport }
        case .overview:
            guard let v = overviewViewport else { return }
            lastAutoFit = Date()
            withViewportAnimation(animation ?? .easeInOut(duration: 1.1)) { viewport = v }
        case .browsing:
            break
        }
    }

    /// The navigator view: me in the lower part, course-up once there's a course (north-up
    /// before the first one), tilted in 3D, zoomed out with speed.
    private var followViewport: Viewport {
        NavigatorCamera.viewport(zoomStep: followStep, bearing: puck.course != nil ? .course : .constant(0),
                                 tilted: is3D, height: mapHeight, bottomInset: sizeClass == .regular ? 0 : bottomChrome + 8)
    }

    /// Re-aims the follow camera when the pace changes, and switches the navigator on by
    /// itself the first time I'm clearly on the move in the convoy.
    private func updateNavigator(_ loc: CLLocation) {
        let step = NavigatorCamera.zoomStep(speed: loc.speed)
        if camera == .follow, step != followStep {
            followStep = step
            withViewportAnimation(.default(maxDuration: 1)) { viewport = followViewport }
        }
        if session.mapMode == .convoy, !autoNavConvoy, camera == .overview, session.isSharing, loc.speed >= 3 {
            autoNavConvoy = true
            startNavigator()
        }
    }

    private func startNavigator() {
        followStep = NavigatorCamera.zoomStep(speed: session.myLocation?.speed ?? 0)
        is3D = true
        setCamera(.follow, animation: .default(maxDuration: 1.6))
    }

    /// Convoy: the next turn on the road to the start. Route: the next bend of the route,
    /// once I'm on it.
    @ViewBuilder
    private var navCard: some View {
        if session.mapMode == .convoy, let turn = session.nextTurn {
            NavInstructionBanner(symbol: TurnIcon.symbol(turn.maneuver, turn.modifier),
                                 distance: Geo.distanceLabel(turn.distance), title: turn.instruction, tint: NTColor.water)
        } else if session.mapMode == .route, let here = session.myLocation?.coordinate,
                  let p = Geo.project(here, onto: session.routeLine), p.off < 60 {
            let total = session.plannedLength > 0 ? session.plannedLength : p.along
            if let turn = TrailTurns.next(routeTurns, after: p.along), turn.along < total - 15 {
                NavInstructionBanner(symbol: turn.symbol, distance: Geo.distanceLabel(turn.along - p.along), title: turn.instruction,
                                     subtitle: String(localized: "\(Geo.distanceLabel(max(0, total - p.along))) to the finish"))
            } else {
                NavInstructionBanner(symbol: "flag.checkered", distance: Geo.distanceLabel(max(0, total - p.along)),
                                     title: String(localized: "Finish"), tint: NTColor.sage)
            }
        }
    }

    /// The convoy (everyone with a recent position) — or, in route mode, the route.
    private var overviewViewport: Viewport? {
        let pitch: CGFloat = is3D ? 45 : 0
        if session.mapMode == .route, session.routeLine.count > 1 {
            return .overview(geometry: LineString(session.routeLine), pitch: pitch, geometryPadding: fitPadding, maxZoom: 16)
        }
        var coords = session.fixes.values.filter { $0.freshness() != .offline && $0.userId != me }.map(\.coordinate)
        if let l = session.myLocation?.coordinate ?? me.flatMap({ session.fixes[$0]?.coordinate }) { coords.append(l) }
        guard let first = coords.first else { return nil }
        if coords.count == 1 { return .camera(center: first, zoom: isRoad ? 13 : 15, bearing: 0, pitch: pitch) }
        return .overview(geometry: MultiPoint(coords), pitch: pitch, geometryPadding: fitPadding, maxZoom: 16)
    }

    /// The convoy overview follows the cars as they move — gently, and not on every fix.
    private func refitIfNeeded() {
        guard camera == .overview, session.mapMode == .convoy, Date().timeIntervalSince(lastAutoFit) > 10,
              let v = overviewViewport else { return }
        lastAutoFit = Date()
        withViewportAnimation(.easeInOut(duration: 2)) { viewport = v }
    }

    /// Tapping a pin flies to them; the camera is then the user's until Recenter.
    private func focus(on id: UUID) {
        guard let c = motion.coordinate(of: id) ?? session.fixes[id]?.coordinate else { return }
        if camera != .browsing { resumeMode = camera }
        withAnimation(.snappy) { camera = .browsing }
        withViewportAnimation(.fly(duration: 0.9)) {
            viewport = .camera(center: c, zoom: max(isRoad ? 14 : 15.5, 14), pitch: is3D ? 45 : 0)
        }
    }

    private func toggle3D() {
        is3D.toggle()
        NomadMap.prefers3D = is3D
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        setCamera(camera == .browsing ? resumeMode : camera, animation: .easeInOut(duration: 0.7))
    }

    /// Convoy ↔ route: one fly-to the new overview, then the route line fades in (once).
    private func frame(for mode: MapMode) {
        routeVisible = false
        setCamera(.overview, animation: .fly(duration: 1.6))
        guard mode == .route else { return }
        Task {
            try? await Task.sleep(for: .milliseconds(700)); routeVisible = true
            // Show the whole route for a moment, then — if I'm at it — go first-person.
            try? await Task.sleep(for: .milliseconds(2500))
            guard !autoNavRoute, camera == .overview, let here = session.myLocation?.coordinate,
                  let p = Geo.project(here, onto: session.routeLine), p.off < LiveSession.trailheadRadius else { return }
            autoNavRoute = true
            startNavigator()
        }
    }

    private var fitPadding: SwiftUI.EdgeInsets {
        sizeClass == .regular
            // the panels sit down the leading edge on a wide screen
            ? EdgeInsets(top: 100, leading: panelWidth + 60, bottom: 100, trailing: 80)
            : EdgeInsets(top: 160, leading: 60, bottom: 380, trailing: 60)
    }

    private func switchMode(to mode: MapMode) async {
        switchingMode = true
        defer { switchingMode = false }
        do {
            if mode == .route { try await session.startRoute(force: true) } else { try await session.setMapMode(mode) }
        } catch { modeError = error.userMessage }
    }

    private var mapControls: some View {
        VStack(alignment: .trailing, spacing: 10) {
            control("square.3.layers.3d", label: "Map style") { satellite.toggle() }
            Button(action: toggle3D) {
                Text(is3D ? "3D" : "2D").font(NTFont.mono(12, .semibold)).foregroundStyle(NTColor.milk).frame(width: 44, height: 44)
                    .background(Circle().fill(NTColor.pine.opacity(0.85))).overlay(Circle().stroke(NTColor.pineLine, lineWidth: 1))
            }
            .buttonStyle(.plain).accessibilityLabel(is3D ? "Flat map" : "3D map")
            control(session.mapMode == .route ? "point.topleft.down.to.point.bottomright.curvepath" : "person.2.fill",
                    label: session.mapMode == .route ? "Show the route" : "Fit the crew", on: camera == .overview) { setCamera(.overview) }
            control(camera == .follow ? "location.north.line.fill" : "location.fill", label: "Follow me", on: camera == .follow) {
                guard session.myLocation != nil else { return }
                followStep = NavigatorCamera.zoomStep(speed: session.myLocation?.speed ?? 0)
                setCamera(.follow)
            }
            .opacity(session.myLocation == nil ? 0.45 : 1)
            if camera == .browsing {
                Button { setCamera(resumeMode) } label: {
                    Label("Recenter", systemImage: "scope").font(NTFont.body(14, .semibold)).foregroundStyle(NTColor.pine)
                        .padding(.horizontal, 14).frame(height: 40).background(Capsule().fill(NTColor.milk))
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private func control(_ icon: String, label: LocalizedStringKey, on: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(on ? NTColor.pine : NTColor.milk).frame(width: 44, height: 44)
                .background(Circle().fill(on ? NTColor.milk : NTColor.pine.opacity(0.85)))
                .overlay(Circle().stroke(NTColor.pineLine, lineWidth: 1))
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }

    // MARK: HUD + banner

    private var hud: some View {
        HStack(spacing: 10) {
            CircleIconButton(icon: "chevron.left", label: "Back", action: onClose)
            Menu {
                ForEach(AwarenessMode.allCases) { m in
                    Button { session.mode = m } label: { Label(m.title, systemImage: session.mode == m ? "checkmark" : "") }
                }
                if canManage {
                    if session.mapMode == .convoy {
                        Button { confirmMode = .route } label: { Label("End convoy · Start route", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                    } else {
                        Button { confirmMode = .convoy } label: { Label("Back to convoy", systemImage: "car.2") }
                    }
                }
                Button { showAlerts = true } label: { Label("Crew alerts", systemImage: "bell.badge") }
                // What to do when something goes wrong — right where it goes wrong.
                Button { showGuide = true } label: { Label("Field guide", systemImage: "book.closed") }
                if session.isSharing {
                    Button(role: .destructive) { Task { await session.stopSharing() } } label: { Label("Stop sharing", systemImage: "location.slash") }
                } else if session.isParticipant {
                    Button { offerSharing() } label: { Label("Share my position", systemImage: "location") }
                }
            } label: {
                HStack(spacing: 8) {
                    Circle().fill(session.isSharing ? NTColor.accent : NTColor.milk(0.4)).frame(width: 8, height: 8)
                    Text(session.mode.title.uppercased()).font(NTFont.mono(11, .semibold))
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(elapsed(ctx.date)).font(NTFont.mono(11, .medium)).foregroundStyle(NTColor.milk(0.75))
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(NTColor.milk(0.5))
                }
                .padding(.horizontal, 14).frame(height: 44).frame(maxWidth: .infinity)
                .background(Capsule().fill(NTColor.pine.opacity(0.88))).overlay(Capsule().stroke(NTColor.pineLine, lineWidth: 1))
            }
            Button { showSOS = true } label: {
                Text("SOS").font(NTFont.mono(12, .semibold)).foregroundStyle(NTColor.hardBright)
                    .frame(width: 56, height: 44)
                    .background(Capsule().fill(NTColor.pine.opacity(0.88))).overlay(Capsule().stroke(NTColor.hard, lineWidth: 1.5))
            }
            .buttonStyle(.plain).accessibilityLabel("SOS")
        }
    }

    /// Location sharing → the system prompt (through the one-button primer) first, if it was never asked.
    private func offerSharing() {
        switch session.locationAuthorization {
        case .notDetermined: showPrimer = true
        case .denied, .restricted: showLocationOff = true
        default: showConsent = true
        }
    }

    /// Always visible while my position is shared: what's going out, and the way to stop it.
    private var sharingPill: some View {
        let paused = session.isSharingPaused
        return Menu {
            Button(role: .destructive) { Task { await session.stopSharing() } } label: { Label("Stop sharing", systemImage: "location.slash") }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: paused ? "location.slash.fill" : "location.fill").font(.system(size: 11, weight: .bold))
                Text(paused ? String(localized: "SHARING PAUSED") : String(localized: "SHARING YOUR LOCATION"))
                    .font(NTFont.mono(10.5, .semibold))
                Text("· " + String(localized: "\(max(session.members.count - 1, 0)) ON THIS TRIP SEE IT"))
                    .font(NTFont.mono(10.5, .medium)).opacity(0.75)
            }
            .foregroundStyle(paused ? NTColor.milk : Color(hex: 0x231007))
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule().fill(paused ? NTColor.pineRaised : NTColor.accent))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(paused ? "Location sharing paused" : "You're sharing your location")
    }

    private func elapsed(_ now: Date) -> String {
        guard let s = expedition.startedAt ?? session.expedition?.startedAt else { return "" }
        let t = max(0, Int(now.timeIntervalSince(s)))
        return String(format: "%02d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
    }

    private var currentBanner: LiveAlert? {
        let visible = session.alerts.filter { ($0.subject != me || $0.kind == "help") && !dismissedBanners.contains($0.id) }
        // Someone in trouble comes before everything else.
        return visible.first { $0.kind.hasPrefix("stuck") || $0.kind == "help" } ?? visible.first
    }

    private func bannerView(_ alert: LiveAlert) -> some View {
        let name = session.person[alert.subject]?.displayName ?? String(localized: "Someone")
        let minutes = max(1, Int(Date().timeIntervalSince(alert.since) / 60))
        let kind = AlertKind(rawValue: alert.kind)
        let title: String = {
            switch alert.kind {
            case "convoy_stopped": return String(localized: "\(carLabel(for: alert.subject)) stopped · \(minutes) min")
            case "help", "stuck_help": return String(localized: "\(name) needs help")
            case "stuck": return String(localized: "\(name) stopped \(Int(alert.value ?? Double(minutes))) min · not responding")
            case "ping": return String(localized: "\(name) pinged you")
            default: return "\(name) · \(kind?.bannerTitle ?? "")"
            }
        }()
        let coord = alert.lat.flatMap { lat in alert.lng.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
            ?? session.fixes[alert.subject]?.coordinate
        let distance = coord.flatMap { c in session.myLocation.map { Geo.distance($0.coordinate, c) } }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: bannerIcon(alert.kind)).foregroundStyle(NTColor.hardBright)
                    .frame(width: 40, height: 40).background(Circle().fill(NTColor.hard.opacity(0.2)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(NTFont.heading(18, .bold)).lineLimit(2)
                    Text([name, distance.map { Geo.distanceLabel($0).lowercased() + " " + String(localized: "away") },
                          alert.status?.title].compactMap { $0 }.joined(separator: " · "))
                        .font(NTFont.body(13)).foregroundStyle(NTColor.milk(0.75)).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button { dismissedBanners.insert(alert.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(NTColor.milk(0.6))
                        .frame(width: 32, height: 32)
                }.buttonStyle(.plain).accessibilityLabel("Dismiss")
            }
            HStack(spacing: 10) {
                if let coord {
                    Button { openDirections(to: coord, name: name) } label: {
                        Text(alert.etaMin.map { String(localized: "Turn back · \($0) min") } ?? String(localized: "Navigate to them"))
                            .font(NTFont.body(15, .semibold)).foregroundStyle(Color(hex: 0x231007))
                            .frame(maxWidth: .infinity).frame(height: 46).background(Capsule().fill(NTColor.accent))
                    }.buttonStyle(.plain)
                }
                Button { Task { await session.ping(alert.subject) }; dismissedBanners.insert(alert.id) } label: {
                    Text(session.canPing(alert.subject) ? (alert.kind == "ping" ? "Ping back" : "Ping") : "Pinged")
                        .font(NTFont.body(15, .semibold)).foregroundStyle(NTColor.pine)
                        .padding(.horizontal, 26).frame(height: 46).background(Capsule().fill(NTColor.milk))
                }.buttonStyle(.plain).disabled(!session.canPing(alert.subject))
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(hex: 0x2A1210)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(NTColor.hard.opacity(0.6), lineWidth: 1))
    }

    private func bannerIcon(_ kind: String) -> String {
        switch kind {
        case "help", "stuck_help": return "exclamationmark.triangle.fill"
        case "stuck": return "figure.stand"
        case "convoy_stopped": return "car.fill"
        case "ping": return "hand.wave.fill"
        case AlertKind.lowBattery.rawValue: return "battery.25"
        case AlertKind.noSignal.rawValue: return "antenna.radiowaves.left.and.right.slash"
        case AlertKind.turnaround.rawValue: return "clock.arrow.circlepath"
        default: return "person.fill.questionmark"
        }
    }

    private func openDirections(to c: CLLocationCoordinate2D, name: String) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: c))
        item.name = name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: isRoad ? MKLaunchOptionsDirectionsModeDriving : MKLaunchOptionsDirectionsModeWalking])
    }

    // MARK: Bottom panel

    private var paneSwitch: some View {
        CrewSegments(items: [(Pane.map, String(localized: "Map")), (Pane.profile, String(localized: "Profile")), (Pane.list, String(localized: "List"))],
                     selection: $pane)
    }

    @ViewBuilder private var bottomPanel: some View {
        switch pane {
        case .map:
            if session.mapMode == .convoy, session.trailhead != nil { trailheadCard }
            if session.mapMode == .route, let p = session.myRouteProgress { routeProgressCard(p) }
            if isRoad { convoySheet } else { crewSheet }
        case .profile:
            AscentProfileView(session: session, onFocus: { selected = $0 })
        case .list:
            ScrollView(showsIndicators: false) { VStack(spacing: 8) { ForEach(sortedPeople, id: \.id) { personRow($0, detailed: true) } } }
                .frame(maxHeight: 460)
        }
        if let id = selected, let fix = session.fixes[id], let p = session.person[id] {
            Color.clear.frame(height: 0)
                .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
                    LiveMemberSheet(person: p, fix: fix, session: session) { selected = nil }
                        .presentationDetents([.height(420)]).presentationCornerRadius(32)
                }
        }
    }

    private var sortedPeople: [CrewPerson] {
        session.members.map(\.person).sorted { (session.fixes[$0.id]?.recordedAt ?? .distantPast) > (session.fixes[$1.id]?.recordedAt ?? .distantPast) }
    }

    private var crewSheet: some View {
        let live = session.fixes.values.filter { $0.freshness() == .live }.count
        let lost = session.fixes.count - live
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Crew on map").font(NTFont.heading(20, .bold))
                Spacer()
                Text(String(localized: "\(live) LIVE") + (lost > 0 ? " · " + String(localized: "\(lost) LOST SIGNAL") : "")).font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.55))
            }
            if session.fixes.isEmpty {
                Text("Nobody is sharing a position yet.").font(NTFont.body(13.5)).foregroundStyle(NTColor.milk(0.6))
            }
            VStack(spacing: 0) {
                ForEach(Array(sortedPeople.filter { session.fixes[$0.id] != nil }.enumerated()), id: \.element.id) { i, p in
                    if i > 0 { Rectangle().fill(NTColor.pineLine).frame(height: 1) }
                    personRow(p, detailed: false)
                }
            }
            HStack(spacing: 12) {
                Button { Task { await setRegroup() } } label: {
                    Label("Set regroup point", systemImage: "mappin.and.ellipse").font(NTFont.body(15, .semibold)).foregroundStyle(NTColor.pine)
                        .frame(maxWidth: .infinity).frame(height: 52).background(Capsule().fill(NTColor.milk))
                }.buttonStyle(.plain)
                Button { if session.isSharing { Task { await session.stopSharing() } } else if session.isParticipant { offerSharing() } } label: {
                    Image(systemName: session.isSharing ? "location.slash" : "location").font(.system(size: 17, weight: .semibold))
                        .frame(width: 52, height: 52).background(Circle().fill(NTColor.pineRaised)).overlay(Circle().stroke(NTColor.pineLine, lineWidth: 1))
                }.buttonStyle(.plain).accessibilityLabel(session.isSharing ? "Stop sharing" : "Share my position")
            }
        }
        .padding(16).frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(NTColor.pineElevated))
    }

    private func setRegroup() async {
        if let l = session.myLocation?.coordinate ?? session.fixes[me ?? UUID()]?.coordinate { await session.setRegroup(at: l) }
    }

    private func personRow(_ p: CrewPerson, detailed: Bool) -> some View {
        let fix = session.fixes[p.id]
        return Button { if fix != nil { selected = p.id } } label: {
            HStack(spacing: 10) {
                Circle().fill(color(fix)).frame(width: 8, height: 8)
                Text(p.id == me ? String(localized: "You") : (p.displayName.split(separator: " ").first.map(String.init) ?? p.displayName))
                    .font(NTFont.body(16, .semibold))
                Spacer()
                if let fix {
                    Text(relative(fix)).font(NTFont.mono(11, .medium))
                    Text(fix.freshness() == .live ? String(localized: "LIVE") : fix.ageLabel()).font(NTFont.mono(10.5, .medium))
                        .foregroundStyle(fix.freshness() == .live ? NTColor.milk(0.55) : NTColor.gold)
                } else {
                    Text("NOT SHARING").font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.45))
                }
            }
            .padding(.vertical, detailed ? 12 : 11).padding(.horizontal, detailed ? 14 : 0)
            .background(detailed ? AnyShapeStyle(NTColor.pineRaised) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func color(_ fix: LiveFix?) -> Color {
        guard let fix else { return NTColor.milk(0.3) }
        switch fix.freshness() { case .live: return NTColor.sage; case .stale: return NTColor.gold; case .offline: return NTColor.milk(0.4) }
    }

    /// "420 M ↗ AHEAD": distance and which way, along the route when there is one.
    private func relative(_ fix: LiveFix) -> String {
        guard let mine = session.myLocation?.coordinate ?? me.flatMap({ session.fixes[$0]?.coordinate }), fix.userId != me else { return "—" }
        let d = Geo.distance(mine, fix.coordinate)
        if let a = session.progress(of: fix.coordinate), let b = session.progress(of: mine), abs(a - b) > 30 {
            return "\(Geo.distanceLabel(d)) \(a > b ? "↗ " + String(localized: "AHEAD") : "↙ " + String(localized: "BEHIND"))"
        }
        return "\(Geo.distanceLabel(d)) \(Geo.compass(Geo.bearing(from: mine, to: fix.coordinate)))"
    }

    // MARK: Convoy

    private var cars: [(driver: UUID, riders: [UUID])] { session.cars }

    private func carLabel(for user: UUID) -> String { String(localized: "Car \(session.carNumber(for: user) ?? 1)") }

    private var convoySheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Convoy").font(NTFont.heading(20, .bold))
                Spacer()
                Text(convoyHeadline).font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.55))
            }
            VStack(spacing: 0) {
                ForEach(Array(cars.enumerated()), id: \.element.driver) { i, car in
                    if i > 0 { Rectangle().fill(NTColor.pineLine).frame(height: 1) }
                    let stopped = session.alerts.first { $0.subject == car.driver && $0.kind == "convoy_stopped" }
                    HStack(spacing: 12) {
                        Text("\(i + 1)").font(NTFont.mono(12, .semibold)).foregroundStyle(stopped == nil ? NTColor.pine : .white)
                            .frame(width: 26, height: 26).background(RoundedRectangle(cornerRadius: 8).fill(stopped == nil ? NTColor.milk : NTColor.hard))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(car.riders.compactMap(riderName).joined(separator: " & "))
                                .font(NTFont.body(15, .semibold)).lineLimit(1)
                            Text(convoyMeta(car.driver, index: i)).font(NTFont.mono(10, .medium)).foregroundStyle(NTColor.milk(0.55))
                        }
                        Spacer()
                        Text(stopped != nil ? String(localized: "STOPPED \(max(1, Int(Date().timeIntervalSince(stopped!.since) / 60))) MIN")
                             : (session.carFix(car.driver) == nil ? "—" : String(localized: "MOVING")))
                            .font(NTFont.mono(10.5, .semibold)).foregroundStyle(stopped != nil ? NTColor.hardBright : NTColor.sage)
                    }
                    .padding(.vertical, 11)
                }
            }
        }
        .padding(16).frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(NTColor.pineElevated))
    }

    /// "3 CARS · 12 KM TO START"
    private var convoyHeadline: String {
        var parts = [String(localized: "\(cars.count) CARS")]
        if session.mapMode == .convoy, let start = session.trailhead,
           let here = session.myLocation?.coordinate ?? me.flatMap({ session.fixes[$0]?.coordinate }) {
            parts.append(String(localized: "\(Geo.distanceLabel(Geo.distance(here, start))) TO START"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Trailhead / progress

    private var organizerFirstName: String {
        session.person[expedition.organizerId]?.displayName.split(separator: " ").first.map(String.init) ?? String(localized: "the organizer")
    }

    /// Convoy: how far the start is, who's already there, and — once I'm within a kilometre —
    /// the button that starts the route for everyone (organizer) or who we're waiting for.
    private var trailheadCard: some View {
        let d = session.distanceToTrailhead
        let here = session.isAtTrailhead
        let there = session.atTrailhead.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    if here { TrailheadPulse() }
                    Image(systemName: here ? "flag.checkered" : "flag.fill").font(.system(size: 16, weight: .bold))
                        .foregroundStyle(here ? Color(hex: 0x231007) : NTColor.accent)
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(here ? NTColor.accent : NTColor.accent.opacity(0.16)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(here ? String(localized: "YOU'RE AT THE START") : String(localized: "START OF THE ROUTE"))
                        .font(NTFont.mono(10.5, .semibold)).foregroundStyle(here ? NTColor.accent : NTColor.milk(0.55))
                    Text(session.routeTitle.isEmpty ? String(localized: "The route") : session.routeTitle)
                        .font(NTFont.body(16, .semibold)).lineLimit(1)
                    if there > 0 {
                        Text(String(localized: "\(there) of \(session.members.count) at the start"))
                            .font(NTFont.mono(10, .medium)).foregroundStyle(NTColor.sage)
                    }
                }
                Spacer(minLength: 4)
                if let d, !here {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(Geo.distanceLabel(d)).font(NTFont.heading(20, .extraBold)).monospacedDigit()
                        Text("TO GO").font(NTFont.mono(9.5, .medium)).foregroundStyle(NTColor.milk(0.5))
                    }
                }
            }
            if !here, let turn = session.nextTurn {
                HStack(spacing: 12) {
                    Image(systemName: TurnIcon.symbol(turn.maneuver, turn.modifier)).font(.system(size: 18, weight: .bold))
                        .foregroundStyle(NTColor.water).frame(width: 38, height: 38)
                        .background(NTColor.water.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(Geo.distanceLabel(turn.distance)).font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.water)
                        Text(turn.instruction).font(NTFont.body(14, .semibold)).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
            if !here, session.trailhead != nil {
                HStack(spacing: 10) {
                    if session.driveRoute != nil {
                        Button { showTurns = true } label: {
                            Label("Turns", systemImage: "list.bullet").font(NTFont.body(14, .semibold))
                                .frame(maxWidth: .infinity).frame(height: 42)
                                .overlay(Capsule().stroke(NTColor.pineLine, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    Button { navigateToStart() } label: {
                        Label("Navigate", systemImage: "arrow.triangle.turn.up.right.diamond.fill").font(NTFont.body(14, .semibold))
                            .foregroundStyle(NTColor.pine).frame(maxWidth: .infinity).frame(height: 42)
                            .background(Capsule().fill(NTColor.milk))
                    }
                    .buttonStyle(.plain)
                }
            }
            if here && canManage {
                Button { Task { await startRouteNow() } } label: {
                    Label(switchingMode ? "Starting…" : "Start route", systemImage: "play.fill")
                        .font(NTFont.body(16, .semibold)).foregroundStyle(Color(hex: 0x231007))
                        .frame(maxWidth: .infinity).frame(height: 52).background(Capsule().fill(NTColor.accent))
                }
                .buttonStyle(.plain).disabled(switchingMode)
                Text(session.members.count > 1 ? "Starts on everyone's phone." : "Starts tracking your walk on the route.")
                    .font(NTFont.body(12)).foregroundStyle(NTColor.milk(0.55)).frame(maxWidth: .infinity)
            } else if here {
                Text("Waiting for \(organizerFirstName) to start the route.")
                    .font(NTFont.body(13)).foregroundStyle(NTColor.milk(0.7))
            } else if d == nil {
                Text("Turn on location to see when you reach the start.")
                    .font(NTFont.body(12.5)).foregroundStyle(NTColor.milk(0.55))
            } else if canManage {
                Text("The Start button appears within 1 km of the start.")
                    .font(NTFont.body(12.5)).foregroundStyle(NTColor.milk(0.55))
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(NTColor.pineElevated))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(here ? NTColor.accent.opacity(0.7) : .clear, lineWidth: 1.5))
        .animation(.spring(duration: 0.4), value: here)
    }

    /// Voice turn-by-turn in Apple Maps, by road, to the start of the route.
    private func navigateToStart() {
        guard let start = session.trailhead else { return }
        let item = MKMapItem(placemark: MKPlacemark(coordinate: start))
        item.name = session.routeTitle.isEmpty ? String(localized: "Start of the route") : session.routeTitle
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }

    private func startRouteNow() async {
        switchingMode = true
        defer { switchingMode = false }
        do { try await session.startRoute() } catch { modeError = error.userMessage }
    }

    /// Route mode: where I am on it.
    private func routeProgressCard(_ p: (done: Double, total: Double, off: Double)) -> some View {
        let f = p.total > 0 ? p.done / p.total : 0
        let finished = p.total - p.done < 150
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(session.routeTitle.isEmpty ? String(localized: "ROUTE") : session.routeTitle.uppercased())
                    .font(NTFont.mono(10.5, .semibold)).foregroundStyle(NTColor.milk(0.6)).lineLimit(1)
                Spacer()
                Text("\(Int((f * 100).rounded()))%").font(NTFont.heading(18, .extraBold)).monospacedDigit()
            }
            GeometryReader { g in
                Capsule().fill(NTColor.pineLine)
                    .overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [NTColor.accent, NTColor.gold], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(8, g.size.width * f))
                    }
            }
            .frame(height: 8)
            .animation(.easeInOut(duration: 0.8), value: f)
            HStack(spacing: 6) {
                Text(String(localized: "\(Geo.distanceLabel(p.done)) DONE"))
                Text("·")
                Text(finished ? String(localized: "AT THE FINISH") : String(localized: "\(Geo.distanceLabel(p.total - p.done)) TO FINISH"))
                    .foregroundStyle(finished ? NTColor.sage : NTColor.milk(0.55))
                if p.off > 100 {
                    Text("·")
                    Text(String(localized: "\(Geo.distanceLabel(p.off)) OFF ROUTE")).foregroundStyle(NTColor.gold)
                }
            }
            .font(NTFont.mono(10, .medium)).foregroundStyle(NTColor.milk(0.55))
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(NTColor.pineElevated))
    }

    private var routeStartedToast: some View {
        HStack(spacing: 10) {
            Image(systemName: "flag.checkered").font(.system(size: 14, weight: .bold))
            VStack(alignment: .leading, spacing: 1) {
                Text("Route started").font(NTFont.body(15, .semibold))
                if !session.routeTitle.isEmpty {
                    Text(session.routeTitle).font(NTFont.body(12.5)).opacity(0.8).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color(hex: 0x231007))
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(Capsule().fill(NTColor.accent))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }

    private func riderName(_ id: UUID) -> String? {
        if id == me { return String(localized: "You") }
        return session.person[id]?.displayName.split(separator: " ").first.map(String.init)
    }

    private func convoyMeta(_ driver: UUID, index: Int) -> String {
        guard let f = session.carFix(driver) else { return String(localized: "NO POSITION") }
        var parts: [String] = []
        if index == 0 { parts.append(String(localized: "LEAD")) }
        if let s = f.speed, s >= 0 { parts.append(Units.speed(kmh: s * 3.6)) }
        if index > 0, let lead = cars.first?.driver, let a = session.progress(of: session.carFix(lead)?.coordinate ?? f.coordinate),
           let b = session.progress(of: f.coordinate) { parts.append(Geo.distanceLabel(max(0, a - b)) + " " + String(localized: "BEHIND")) }
        return parts.joined(separator: " · ")
    }
}

/// The map itself, split out so the pins' per-frame motion redraws only the map, not the panels.
private struct LiveCrewMap: View {
    let session: LiveSession
    let motion: PinMotion
    let puck: PuckFeed
    @Binding var viewport: Viewport
    let satellite: Bool
    let routeVisible: Bool
    let showsCarNumbers: Bool
    /// Following me: the puck is the navigator arrow instead of the dot.
    let navigating: Bool
    @Binding var height: CGFloat
    var onSelect: (UUID) -> Void

    private var me: UUID? { session.myId }

    var body: some View {
        GeometryReader { geo in
            Map(viewport: $viewport) {
                NomadTerrain()
                if navigating && puck.course != nil {
                    Puck2D(bearing: .course).topImage(NavigatorCamera.arrow).bearingImage(nil).shadowImage(nil)
                } else {
                    Puck2D(bearing: .course).showsAccuracyRing(true)
                }
                // Convoy: no line at all, just where we're heading.
                if session.mapMode == .convoy, let start = session.trailhead {
                    MapViewAnnotation(coordinate: start) {
                        MapPin(icon: "flag.fill", tint: NTColor.accent, size: 30)
                    }
                    .allowOverlap(true)
                }
                // Route mode only; drawn once, fades in.
                if session.routeLine.count > 1 {
                    GeoJSONSource(id: "live-planned").data(.geometry(.lineString(LineString(session.routeLine))))
                    LineLayer(id: "live-planned-line", source: "live-planned")
                        .lineColor(UIColor(NTColor.milk)).lineOpacity(routeVisible ? 0.6 : 0)
                        .lineOpacityTransition(StyleTransition(duration: 0.9, delay: 0))
                        .lineEmissiveStrength(1).lineWidth(4).lineCap(.round).lineJoin(.round)
                }
                // Convoy: the road way to the start, turn by turn — never a straight line.
                if session.driveLine.count > 1 {
                    GeoJSONSource(id: "drive-to-start").data(.geometry(.lineString(LineString(session.driveLine))))
                    LineLayer(id: "drive-to-start-casing", source: "drive-to-start")
                        .lineColor(UIColor(NTColor.pine)).lineWidth(9).lineOpacity(0.55)
                        .lineCap(.round).lineJoin(.round).lineEmissiveStrength(1)
                    LineLayer(id: "drive-to-start-line", source: "drive-to-start")
                        .lineColor(UIColor(NTColor.water)).lineWidth(5)
                        .lineCap(.round).lineJoin(.round).lineEmissiveStrength(1)
                }
                // Route mode: where everyone has walked since the start (road trails are road-matched).
                ForEvery(session.trails.keys.map { TrailLine(id: $0, coords: session.displayTrail($0)) }.filter { $0.coords.count > 1 }) { t in
                    GeoJSONSource(id: "trail-\(t.id)").data(.geometry(.lineString(LineString(t.coords))))
                    LineLayer(id: "trail-line-\(t.id)", source: "trail-\(t.id)")
                        .lineColor(UIColor(session.person[t.id]?.tint ?? NTColor.sage)).lineOpacity(0.75)
                        .lineWidth(3.5).lineCap(.round).lineJoin(.round).lineEmissiveStrength(1)
                }
                if session.myTrack.count > 1 {
                    GeoJSONSource(id: "live-mine").data(.geometry(.lineString(LineString(session.myTrack))))
                    LineLayer(id: "live-mine-line", source: "live-mine")
                        .lineColor(UIColor(NTColor.accent)).lineEmissiveStrength(1).lineWidth(6).lineCap(.round).lineJoin(.round)
                }
                ForEvery(session.plannedStops) { stop in
                    MapViewAnnotation(coordinate: CLLocationCoordinate2D(latitude: stop.lat ?? 0, longitude: stop.lng ?? 0)) {
                        MapPin(icon: stop.kind.icon, tint: NTColor.milk, size: 26)
                    }
                    .allowOverlap(true)
                }
                if let r = session.regroup, let lat = r.lat, let lng = r.lng {
                    MapViewAnnotation(coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lng)) {
                        MapPin(icon: "scope", tint: NTColor.gold)
                    }
                }
                // My own pin is the puck while this phone has GPS; everyone else glides.
                ForEvery(Array(session.fixes.values).filter { $0.userId != me || session.myLocation == nil }) { fix in
                    MapViewAnnotation(coordinate: motion.coordinate(of: fix.userId) ?? fix.coordinate) {
                        Button { onSelect(fix.userId) } label: { pin(for: fix) }.buttonStyle(.plain)
                    }
                    .allowOverlap(true)
                }
            }
            .locationDataModel(puck.model)
            .mapStyle(NomadMap.style(satellite: satellite))
            .ignoresSafeArea()
            .onAppear { height = geo.size.height }
            .onChange(of: geo.size.height) { _, h in height = h }
        }
        .ignoresSafeArea()
    }

    private func pin(for fix: LiveFix) -> some View {
        let person = session.person[fix.userId]
        let fresh = fix.freshness()
        let color: Color = fresh == .live ? NTColor.sage : (fresh == .stale ? NTColor.gold : NTColor.milk(0.4))
        // a stop is reported for the car (its driver): everyone riding in it shows stopped
        let car = session.driver(of: fix.userId)
        let stopped = session.alerts.contains { ($0.subject == car || $0.subject == fix.userId) && ($0.kind == "convoy_stopped" || $0.kind == "help") }
        let inTrouble = session.alerts.contains { $0.subject == fix.userId && $0.kind.hasPrefix("stuck") }
        return VStack(spacing: 3) {
            ZStack {
                if inTrouble { AlarmPulse() }
                if let person { PersonAvatar(person: person, size: 38) } else { Circle().fill(NTColor.pineRaised).frame(width: 38, height: 38) }
                Circle().stroke(stopped || inTrouble ? NTColor.hardBright : color, style: StrokeStyle(lineWidth: 3, dash: fresh == .live && !stopped ? [] : [4, 3]))
                    .frame(width: 46, height: 46)
                if showsCarNumbers, let n = session.carNumber(for: fix.userId) {
                    Text("\(n)").font(NTFont.mono(10, .semibold)).foregroundStyle(Color(hex: 0x231007))
                        .frame(width: 18, height: 18).background(Circle().fill(NTColor.accent)).offset(x: 18, y: -18)
                }
            }
            if fresh != .live { Text(fix.ageLabel()).font(NTFont.mono(9, .semibold)).foregroundStyle(color) }
            else if let p = person, fix.userId == me { Text("YOU").font(NTFont.mono(9, .semibold)).foregroundStyle(NTColor.milk) }
            else if let p = person { Text(p.displayName.split(separator: " ").first.map { String($0).uppercased() } ?? "").font(NTFont.mono(9, .semibold)) }
        }
    }
}

/// A slow red pulse behind the pin of someone who's stuck.
private struct AlarmPulse: View {
    @State private var on = false
    var body: some View {
        Circle().fill(NTColor.hard.opacity(on ? 0 : 0.45))
            .frame(width: 46, height: 46).scaleEffect(on ? 1.9 : 1)
            .onAppear { withAnimation(.easeOut(duration: 1.6).repeatForever(autoreverses: false)) { on = true } }
            .allowsHitTesting(false)
    }
}

/// "Everything ok?" — asked on this phone when its person has been still, away from the group.
private struct StuckCheckSheet: View {
    let askedAt: Date
    var onAnswer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "figure.stand").font(.system(size: 22, weight: .semibold)).foregroundStyle(NTColor.gold)
                .frame(width: 48, height: 48).background(Circle().fill(NTColor.gold.opacity(0.16)))
            Text("Everything ok?").font(NTFont.heading(28, .extraBold)).tracking(-0.7)
            Text("You've been stopped for \(Int(StuckConfig.stillFor / 60)) min, away from the group.")
                .font(NTFont.body(15)).foregroundStyle(NTColor.milk(0.75))
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let left = max(0, Int(StuckConfig.answerWindow - ctx.date.timeIntervalSince(askedAt)))
                Text(String(localized: "NO ANSWER: YOUR CREW IS TOLD IN \(String(format: "%d:%02d", left / 60, left % 60))"))
                    .font(NTFont.mono(10.5, .semibold)).foregroundStyle(NTColor.milk(0.55)).monospacedDigit()
            }
            HStack(spacing: 10) {
                Button { onAnswer(true) } label: {
                    Text("I'm fine").font(NTFont.body(16, .semibold)).foregroundStyle(NTColor.pine)
                        .frame(maxWidth: .infinity).frame(height: 54).background(Capsule().fill(NTColor.milk))
                }
                .buttonStyle(.plain)
                Button { onAnswer(false) } label: {
                    Text("I need help").font(NTFont.body(16, .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 54).background(Capsule().fill(NTColor.hard))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NTColor.pineElevated.ignoresSafeArea())
        .foregroundStyle(NTColor.milk)
    }
}

private struct TrailLine: Identifiable {
    let id: UUID
    let coords: [CLLocationCoordinate2D]
}

/// Rings rippling out of the flag when you're at the start.
private struct TrailheadPulse: View {
    @State private var on = false
    var body: some View {
        Circle().stroke(NTColor.accent, lineWidth: 2)
            .frame(width: 42, height: 42).scaleEffect(on ? 1.7 : 1).opacity(on ? 0 : 0.8)
            .onAppear { withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) { on = true } }
            .allowsHitTesting(false)
    }
}

/// "Route complete": what it earned, and — while it's fresh — a note for whoever made
/// the route and the photos from the way.
private struct RouteCompleteSheet: View {
    let finished: LiveSession.Finished
    var onClose: () -> Void

    @State private var route: Route?
    @State private var myId: String?
    @State private var showComments = false
    @State private var showPhotos = false
    @State private var appeared = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                ZStack {
                    Circle().fill(NTColor.accent.opacity(0.18)).frame(width: 88, height: 88).scaleEffect(appeared ? 1 : 0.6)
                    Image(systemName: "flag.checkered").font(.system(size: 34, weight: .bold)).foregroundStyle(NTColor.accent)
                        .rotationEffect(.degrees(appeared ? 0 : -20))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)

                VStack(alignment: .leading, spacing: 4) {
                    Text("ROUTE COMPLETE").font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.accent)
                    Text(finished.title).font(NTFont.heading(30, .extraBold)).tracking(-0.8).fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 0) {
                    stat(Units.distanceValue(km: finished.distanceKm), Units.distanceUnit)
                    Rectangle().fill(NTColor.pineLine).frame(width: 1, height: 34)
                    stat(durationText, String(localized: "TIME"))
                    Rectangle().fill(NTColor.pineLine).frame(width: 1, height: 34)
                    stat(finished.points > 0 ? "+\(finished.points)" : "—", String(localized: "POINTS"))
                }
                .padding(.vertical, 14)
                .background(NTColor.pineRaised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                Text(finished.points > 0 ? "Added to your profile and the leaderboard." : "This route was already credited on this trip.")
                    .font(NTFont.body(13.5)).foregroundStyle(NTColor.milk(0.65))

                VStack(spacing: 10) {
                    action("bubble.left.and.bubble.right.fill", "Leave a note for the author",
                           "How it went, what's changed on the way.") { showComments = true }
                    action("camera.fill", "Add your photos", "They show up on the route for the next people.") { showPhotos = true }
                }
                .disabled(route == nil)
                .opacity(route == nil ? 0.5 : 1)

                NTAccentButton(title: "Done", action: onClose).padding(.top, 6)
            }
            .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 12)
        }
        .background(NTColor.pineElevated.ignoresSafeArea())
        .foregroundStyle(NTColor.milk)
        .task {
            withAnimation(.spring(duration: 0.6, bounce: 0.45)) { appeared = true }
            myId = try? await RouteRepository.shared.ensureSession().uuidString
            route = try? await RouteRepository.shared.fetchRouteDTO(id: finished.routeId.uuidString).toRoute()
        }
        .sheet(isPresented: $showComments) {
            if let route { CommentsView(route: route).preferredColorScheme(ThemeManager.shared.colorScheme) }
        }
        .sheet(isPresented: $showPhotos) {
            if let route {
                ScrollView {
                    RoutePhotosSection(routeId: route.id, currentUserId: myId, isOwner: true)
                        .padding(20)
                }
                .background(NTColor.pine.ignoresSafeArea())
                .presentationDetents([.medium, .large])
            }
        }
    }

    private var durationText: String {
        guard let d = finished.duration, d > 0 else { return "—" }
        let m = Int(d / 60)
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(NTFont.heading(22, .extraBold)).monospacedDigit()
            Text(label).font(NTFont.mono(9.5, .medium)).foregroundStyle(NTColor.milk(0.55))
        }
        .frame(maxWidth: .infinity)
    }

    private func action(_ icon: String, _ title: LocalizedStringKey, _ sub: LocalizedStringKey, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(NTColor.accent)
                    .frame(width: 42, height: 42).background(NTColor.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(NTFont.body(15.5, .semibold))
                    Text(sub).font(NTFont.body(12.5)).foregroundStyle(NTColor.milk(0.6))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(NTColor.milk(0.4))
            }
            .padding(12)
            .background(NTColor.pineRaised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// SF Symbol for a Mapbox manoeuvre.
enum TurnIcon {
    static func symbol(_ maneuver: String, _ modifier: String?) -> String {
        switch maneuver {
        case "arrive": return "flag.checkered"
        case "roundabout", "rotary", "roundabout turn", "exit roundabout", "exit rotary": return "arrow.triangle.turn.up.right.circle"
        case "merge": return "arrow.merge"
        case "fork", "off ramp", "on ramp":
            return modifier?.contains("left") == true ? "arrow.up.left" : "arrow.up.right"
        default: break
        }
        switch modifier {
        case "left", "sharp left": return "arrow.turn.up.left"
        case "right", "sharp right": return "arrow.turn.up.right"
        case "slight left": return "arrow.up.left"
        case "slight right": return "arrow.up.right"
        case "uturn": return "arrow.uturn.down"
        default: return "arrow.up"
        }
    }
}

/// Every turn on the road to the start of the route.
private struct DriveTurnsSheet: View {
    let session: LiveSession
    var onNavigate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("To the start").font(NTFont.heading(24, .extraBold)).tracking(-0.5)
                Spacer()
                if let r = session.driveRoute {
                    Text("\(Geo.distanceLabel(r.distance)) · \(Self.duration(r.duration))")
                        .font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.water)
                }
            }
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array((session.driveRoute?.steps ?? []).enumerated()), id: \.offset) { i, step in
                        if i > 0 { Rectangle().fill(NTColor.pineLine).frame(height: 1).padding(.leading, 52) }
                        HStack(spacing: 14) {
                            Image(systemName: TurnIcon.symbol(step.maneuver, step.modifier)).font(.system(size: 16, weight: .bold))
                                .foregroundStyle(NTColor.water).frame(width: 38)
                            Text(step.instruction).font(NTFont.body(14.5, .medium)).frame(maxWidth: .infinity, alignment: .leading)
                            if step.distance > 0 {
                                Text(Geo.distanceLabel(step.distance)).font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.55))
                            }
                        }
                        .padding(.vertical, 11)
                    }
                }
            }
            NTAccentButton(title: "Navigate in Maps", icon: "arrow.triangle.turn.up.right.diamond.fill", action: onNavigate)
        }
        .padding(.horizontal, 20).padding(.top, 22).padding(.bottom, 8)
        .background(NTColor.pineElevated.ignoresSafeArea())
        .foregroundStyle(NTColor.milk)
    }

    private static func duration(_ s: Double) -> String {
        let m = Int(s / 60)
        return m >= 60 ? "\(m / 60) H \(m % 60) MIN" : "\(m) MIN"
    }
}
