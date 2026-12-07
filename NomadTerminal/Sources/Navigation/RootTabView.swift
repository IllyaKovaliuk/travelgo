import SwiftUI

/// Post-onboarding shell — swaps the visible screen by tab and floats the
/// glass pill nav bar over all of them (matching every "primary" screen
/// in the doc, which shares this exact bottom bar).
struct RootTabView: View {
    @State private var tab: RootTab = .home
    /// Real fix for a real bug: `FloatingTabBar` had a hardcoded "SK"
    /// fallback for the profile tab's initials bubble that nothing ever
    /// overrode — nobody passed it the real signed-in user's name, so
    /// literally every account saw "SK" there regardless of who they
    /// were. Same initials logic `ProfileView`'s own avatar uses, fetched
    /// once here since the tab bar floats over every screen, not just
    /// Profile.
    @State private var profileInitials: String?
    /// A third, independent trigger for `LogRouteFlow` — Home's and
    /// Journal's own "+" buttons each own their own `showLogRoute` bool
    /// and don't need to change. This one fires itself the moment a GPX
    /// shared in from outside the app (`PendingImportCoordinator`) is
    /// waiting — including one shared in before sign-in ever finished,
    /// since this view only exists once that's done, and reads the
    /// coordinator fresh the moment it does.
    @State private var pendingImportCoordinator = PendingImportCoordinator.shared

    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var authGate = AuthGate.shared

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .home: HomeFeedView()
        case .search: SearchView()
        case .crews:
            if authGate.isGuest {
                GuestGateView(icon: "person.3", title: "Travel with your crew",
                              message: "Create a crew, plan trips together and share live location on the road. Sign in to start.")
            } else { CrewsView() }
        case .expeditions:
            if authGate.isGuest {
                GuestGateView(icon: "map", title: "Your expeditions",
                              message: "Plan multi-day trips with stops, routes and readiness checks. Sign in to start.")
            } else { ExpeditionsView() }
        case .profile:
            if authGate.isGuest {
                GuestGateView(icon: "person.crop.circle", title: "Your journal",
                              message: "Save routes, publish your own, earn points and keep your history across devices. Sign in to start.")
            } else { ProfileView() }
        }
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                // iPad / Duo inner display: sidebar + a readable column.
                HStack(spacing: 0) {
                    SidebarTabBar(selection: $tab, profileInitials: profileInitials ?? "?")
                    tabContent
                        .readableColumn(maxWidth: 880)
                }
                .background(NTColor.pine.ignoresSafeArea())
            } else {
                ZStack(alignment: .bottom) {
                    tabContent

                    FloatingTabBar(selection: $tab, profileInitials: profileInitials ?? "?")
                        .padding(.bottom, 12)
                }
            }
        }
        .preferredColorScheme(ThemeManager.shared.colorScheme)
        // A location share survives the app being killed; pick it back up.
        .task { await LiveSession.shared.resumeSavedShare() }
        .task(id: authGate.isGuest) {
            if authGate.isGuest { profileInitials = nil; return }
            if let profile = try? await RouteRepository.shared.fetchMyProfile() {
                let name = profile.displayName ?? profile.username
                profileInitials = name.split(separator: " ").prefix(2).compactMap { $0.first }.map(String.init).joined().uppercased()
            }
        }
        // `URL` isn't `Identifiable`, so `isPresented:` + reading the
        // coordinator inside the closure, not `item:`.
        .ntFullScreenCover(isPresented: Binding(
            get: { pendingImportCoordinator.pendingFileURL != nil },
            set: { if !$0 { pendingImportCoordinator.pendingFileURL = nil } }
        )) {
            if let url = pendingImportCoordinator.pendingFileURL {
                LogRouteFlow(initialImportURL: url)
            }
        }
        // A crew invite (link, or one saved from before sign-up): preview, then join.
        .ntFullScreenCover(isPresented: Binding(
            get: { pendingImportCoordinator.pendingInviteCode != nil },
            set: { if !$0 { pendingImportCoordinator.pendingInviteCode = nil } }
        )) {
            if let code = pendingImportCoordinator.pendingInviteCode {
                JoinCrewView(code: code, source: pendingImportCoordinator.pendingInviteSource, onClose: { joinedCrew in
                    pendingImportCoordinator.pendingInviteCode = nil
                    if let joinedCrew {
                        pendingImportCoordinator.pendingOpenCrewId = joinedCrew
                        withAnimation(NTMotion.spring) { tab = .crews }
                    }
                })
            }
        }
        .ntFullScreenCover(isPresented: Binding(
            get: { pendingImportCoordinator.pendingRouteID != nil },
            set: { if !$0 { pendingImportCoordinator.pendingRouteID = nil } }
        )) {
            if let id = pendingImportCoordinator.pendingRouteID {
                SharedRouteLoader(routeID: id, onClose: { pendingImportCoordinator.pendingRouteID = nil })
            }
        }
    }
}
