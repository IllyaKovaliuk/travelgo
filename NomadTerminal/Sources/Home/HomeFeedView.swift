import SwiftUI
import os

/// 04 · Home feed — a dense, scannable list, not a one-at-a-time swipe.
/// Used to page full-screen through routes Reels-style, which physically
/// prevents comparing more than one route at once — exactly the opposite
/// of how someone planning a trip actually decides (Strava/AllTrails/komoot/
/// onX all use this same list-of-cards pattern for that reason). Following/
/// Nearby/Wild are filter chips now, not full-screen tabs.
struct HomeFeedView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    enum FeedTab: String, CaseIterable {
        case wild = "Wild", nearby = "Nearby", following = "Following"  // chip order: the default first

        /// Chip label — decoupled from `rawValue` on purpose. `.nearby`
        /// displays as "All" per an explicit ask, while the case's own
        /// identity/fetch behind it (real GPS-proximity filtering via
        /// `fetchNearbyRoutes`, not the actual full catalog — that's
        /// `.wild`) stays exactly what it was; only the chip's own text
        /// changed.
        var label: LocalizedStringKey { self == .nearby ? "All" : LocalizedStringKey(rawValue) }
    }

    /// `.wild` is what a new install lands on: most people follow no one yet
    /// (`.following` is empty) and, outside the few regions with published
    /// routes, "All" (nearby) is empty too. Wild is the whole catalog, best
    /// photos first — the screen that sells the app.
    @State private var feedTab: FeedTab = .wild
    @State private var openRoute: Route?
    @State private var openAuthor: String?
    @State private var routes: [Route] = []
    @State private var isLoading = true
    @State private var isOffline = false
    @State private var showLogRoute = false
    @State private var showActivity = false
    @State private var locationSearcher = PlaceSearcher()
    @State private var loadToken = 0

    var body: some View {
        ZStack(alignment: .top) {
            NTColor.pine.ignoresSafeArea()

            if routes.isEmpty && !isLoading {
                emptyTabState.padding(.top, 130)
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: AdaptiveColumns.grid(compact: 1, regular: 2, spacing: 14, sizeClass: sizeClass), spacing: 14) {
                        ForEach(routes) { route in
                            routeRow(route)
                                .scrollTransition { content, phase in
                                    // Cheap, system-driven depth-on-scroll —
                                    // no per-frame GeometryReader math: cards
                                    // ease in as they enter the viewport
                                    // instead of just appearing.
                                    content
                                        .opacity(phase.isIdentity ? 1 : 0.6)
                                        .scaleEffect(phase.isIdentity ? 1 : 0.96)
                                }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 128)
                    .padding(.bottom, 110)
                }
                .transition(.opacity)
            }

            topBar

            // With nothing cached the empty state already says "No signal".
            if isOffline && !routes.isEmpty {
                offlineBanner
            }

            if isLoading {
                ProgressView()
                    .tint(NTColor.milk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .allowsHitTesting(false)
            }
        }
        .ntFullScreenCover(item: $openRoute) { route in
            RouteDetailFlow(route: route)
        }
        .ntFullScreenCover(isPresented: Binding(get: { openAuthor != nil }, set: { if !$0 { openAuthor = nil } }), onDismiss: { Task { await loadRoutes() } }) {
            if let openAuthor {
                AuthorProfileView(userId: openAuthor, onClose: { self.openAuthor = nil })
            }
        }
        .ntFullScreenCover(isPresented: $showActivity) {
            NotificationsView(onClose: { showActivity = false })
        }
        .ntFullScreenCover(isPresented: $showLogRoute, edgeSwipeBack: false, onDismiss: { Task { await loadRoutes() } }) {
            LogRouteFlow()
        }
        .task { await loadRoutes() }
        .onChange(of: feedTab) { _, _ in Task { await loadRoutes() } }
    }

    private var emptyTabState: some View {
        VStack(spacing: 10) {
            Image(systemName: isOffline ? "wifi.slash" : feedTab == .following ? "person.2" : feedTab == .wild ? "map" : "location.slash")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(NTColor.milk(0.4))
            Text(emptyTitle)
                .font(NTFont.body(15, .semibold))
                .foregroundStyle(NTColor.milk(0.8))
            Text(emptyMessage)
                .font(NTFont.body(12.5, .light))
                .foregroundStyle(NTColor.milk(0.5))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity)
    }

    /// Routes with a real cover photo first, then the most liked / saved,
    /// newest breaking ties — a bare card never opens the feed.
    static func showcaseOrder(_ routes: [Route]) -> [Route] {
        routes.sorted { a, b in
            let ca = a.coverImageUrl?.isEmpty == false, cb = b.coverImageUrl?.isEmpty == false
            if ca != cb { return ca }
            let ea = a.likeCount + a.saveCount, eb = b.likeCount + b.saveCount
            if ea != eb { return ea > eb }
            return (a.createdAt ?? .distantPast) > (b.createdAt ?? .distantPast)
        }
    }

    private var emptyTitle: LocalizedStringKey {
        if isOffline { return "No signal" }
        switch feedTab {
        case .following: return "Not following anyone yet"
        case .wild: return "No routes yet"
        default: return "Nothing near you yet"
        }
    }

    private var emptyMessage: LocalizedStringKey {
        if isOffline { return "Routes load when you're back online. Routes you saved for offline stay in Saved." }
        switch feedTab {
        case .following: return "Follow someone from a route you like and their routes show up here."
        case .wild: return "Be the first: record or draw a route and publish it."
        default: return "\"All\" still means routes near you — it needs your location and a real recorded track nearby. Check Wild for everything published so far."
        }
    }

    private func loadRoutes() async {
        // Used to start `routes` pre-filled with the mock feed, then swap
        // it for live data once the fetch resolved — which meant every
        // launch briefly showed the mock "Zagar Pass" card and then visibly
        // replaced it with the real first route a moment later (the "one
        // route pops up and immediately gets covered by another" bug).
        // Starting empty and only setting `routes` once, after we actually
        // know which data we're showing, makes that swap impossible.
        loadToken += 1
        let myToken = loadToken
        withAnimation(NTMotion.spring) { isLoading = true }
        do {
            let live: [Route]
            switch feedTab {
            case .following:
                // Real subset — routes authored by people this session
                // actually follows. Used to just silently show the same
                // content as every other tab regardless of selection.
                live = try await RouteRepository.shared.fetchFollowingRoutes()
            case .nearby:
                live = try await fetchNearby()
            case .wild:
                live = try await RouteRepository.shared.fetchRoutes()
            }
            if myToken != loadToken { return } // a newer tab switch already superseded this fetch
            withAnimation(NTMotion.spring) {
                routes = feedTab == .wild ? Self.showcaseOrder(live) : live
            }
            isOffline = false
        } catch is AccountRequiredError {
            // Guest on "Following": nobody to follow yet — an empty tab, not "offline".
            if myToken != loadToken { return }
            withAnimation(NTMotion.spring) { routes = [] }
            isOffline = false
        } catch {
            // Offline or backend hiccup: keep whatever real routes are already on
            // screen and say so. Never fill in made-up routes — a shipped app
            // showing fake content is worse than an honest empty state.
            Logger(subsystem: "io.nomadterminal.app", category: "feed").error("Route fetch failed: \(error.localizedDescription, privacy: .public)")
            if myToken != loadToken { return }
            isOffline = true
        }
        if myToken == loadToken { withAnimation(NTMotion.spring) { isLoading = false } }
    }

    /// Waits briefly for a real GPS fix before falling back to "no location
    /// yet" — `CLLocationManager.requestLocation()` is async/delegate-based,
    /// so the first call after granting permission can't be read synchronously.
    private func fetchNearby() async throws -> [Route] {
        if locationSearcher.currentLocation == nil {
            locationSearcher.requestLocation()
            for _ in 0..<20 {
                if locationSearcher.currentLocation != nil || locationSearcher.authorizationDenied { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        guard let here = locationSearcher.currentLocation else { return [] }
        return try await RouteRepository.shared.fetchNearbyRoutes(from: here.coordinate)
    }

    private var offlineBanner: some View {
        VStack {
            HStack(spacing: 8) {
                Image(systemName: "wifi.slash").font(.system(size: 12, weight: .semibold))
                Text("No signal — showing offline data").font(NTFont.body(12, .semibold))
            }
            .foregroundStyle(NTColor.milk)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(NTColor.gold.opacity(0.22), in: Capsule())
            .overlay(Capsule().stroke(NTColor.gold.opacity(0.5), lineWidth: 1))
            .padding(.top, 118)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    // MARK: - Top bar + filter chips

    private var topBar: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Home").font(NTFont.heading(24, .extraBold)).foregroundStyle(NTColor.milk)
                Spacer()
                Button { showActivity = true } label: {
                    Image(systemName: "bell.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(NTColor.milk)
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(NTColor.milk(0.08)))
                        .overlay(Circle().stroke(NTColor.milk(0.18), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .ntPressable()
                .accessibilityLabel(Text("Activity"))
                Button { showLogRoute = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x231007))
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(NTColor.accent))
                        .shadow(color: NTColor.accent.opacity(0.5), radius: 10, y: 4)
                }
                .accessibilityLabel(Text("Log a route"))
                .buttonStyle(.plain)
                .ntPressable()
            }

            HStack(spacing: 8) {
                ForEach(FeedTab.allCases, id: \.self) { tab in
                    filterChip(tab)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        // Solid behind the status bar, title and chips (so cards never show
        // through above or around them while scrolling), then a short fade.
        .padding(.bottom, 10)
        .background(alignment: .top) {
            NTColor.pine.ignoresSafeArea(edges: .top)
        }
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [NTColor.pine, NTColor.pine.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 18)
                .offset(y: 18)
                .allowsHitTesting(false)
        }
    }

    private func filterChip(_ tab: FeedTab) -> some View {
        let selected = feedTab == tab
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(NTMotion.spring) { feedTab = tab }
        } label: {
            Text(tab.label)
                .font(NTFont.body(13, .semibold))
                .foregroundStyle(selected ? NTColor.pine : NTColor.milk(0.7))
                .padding(.horizontal, 16)
                .frame(height: 38)
                .background(Capsule().fill(selected ? NTColor.milk : NTColor.milk(0.08)))
                .overlay(Capsule().stroke(NTColor.milk(0.16), lineWidth: selected ? 0 : 1))
        }
        .buttonStyle(.plain)
        .ntPressable(haptic: nil)
    }

    // MARK: - Route row

    // Plain view + `.onTapGesture`, deliberately NOT a real `Button` (with
    // or without a custom `ButtonStyle`) — the previous fix swapped
    // `.ntPressable()`'s competing `DragGesture` for a `ButtonStyle`, which
    // should have been gesture-safe in principle but evidently still wasn't
    // enough in practice (reported still broken after that fix). This is
    // the one interaction pattern already proven, in this exact codebase,
    // to coexist with a `ScrollView`/`LazyVGrid` without eating its scroll
    // gesture — `SavedView`'s grid tiles use the identical pattern. Trading
    // the scale-on-press visual for a guaranteed-correct scroll.
    private func routeRow(_ route: Route) -> some View {
        VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    RouteCoverImage(url: route.coverImageUrl, tint: route.transport.color)
                        .frame(maxWidth: .infinity)
                        .frame(height: 190)
                        .clipped()

                    // A bottom-only scrim so the place pill stays legible —
                    // never a wash over the whole photo.
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.55)],
                        startPoint: .center, endPoint: .bottom
                    )
                    .frame(height: 190)
                    .allowsHitTesting(false)

                    HStack(spacing: 6) {
                        Image(systemName: "location.fill").font(.system(size: 10))
                        Text(route.place)
                            .font(NTFont.mono(10, .semibold))
                            .tracking(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().fill(.ultraThinMaterial).environment(\.colorScheme, .dark))
                    .background(Capsule().fill(.black.opacity(0.2)))
                    .padding(12)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text(route.title.replacingOccurrences(of: "\n", with: " "))
                        .font(NTFont.heading(18, .bold))
                        .foregroundStyle(NTColor.milk)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 8) {
                        Text(LocalizedStringKey(route.difficulty.rawValue))
                            .font(NTFont.mono(9.5, .semibold))
                            .tracking(0.6)
                            .foregroundStyle(NTColor.pine)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(route.difficulty.color))
                        HStack(spacing: 5) {
                            Image(systemName: route.transport.icon).font(.system(size: 10))
                            Text(LocalizedStringKey(route.transportLabel)).font(NTFont.mono(9.5, .semibold)).tracking(0.4)
                        }
                        .foregroundStyle(NTColor.milk(0.75))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .overlay(Capsule().stroke(NTColor.milk(0.2), lineWidth: 1))
                    }

                    HStack {
                        HStack(spacing: 8) {
                            AvatarView(author: route.author, size: 24)

                            Text(route.author.name)
                                .font(NTFont.body(12.5, .medium))
                                .foregroundStyle(NTColor.milk(0.7))
                                .lineLimit(1)
                        }
                        // A real, separate tap target from the card's own
                        // "open this route" tap — was previously just inert
                        // text with nowhere to go.
                        .contentShape(Rectangle())
                        .onTapGesture { openAuthor = route.author.id }

                        Spacer(minLength: 8)

                        Text(Units.distance(km: route.distanceKM))
                            .font(NTFont.mono(11, .semibold))
                            .tracking(0.4)
                            .foregroundStyle(NTColor.milk(0.55))
                    }
                }
                .padding(14)
            }
        .background(NTColor.pineRaised, in: RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous).stroke(NTColor.milk(0.08), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { openRoute = route }
    }
}

#Preview {
    HomeFeedView()
}
