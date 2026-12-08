import SwiftUI
import UIKit

/// Browse-without-an-account (App Review 5.1.1(v)): the feed, search, route
/// pages and maps work for anyone; only things that are *yours* (likes,
/// saves, comments, publishing, crews, profile, purchases) ask for an
/// account — at the moment they're needed, not up front.
@MainActor
@Observable
final class AuthGate {
    static let shared = AuthGate()

    /// Chose "Not now" — next launch goes straight to the feed.
    private static let browsingKey = "guestBrowsing"

    /// No real (non-anonymous) session.
    private(set) var isGuest = true

    var choseGuestBrowsing: Bool {
        get { UserDefaults.standard.bool(forKey: Self.browsingKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.browsingKey) }
    }

    private weak var presented: UIViewController?

    private init() {
        // Sign-in, sign-out and account deletion all flow through here, so
        // every guest gate updates without each screen re-checking.
        Task { [weak self] in
            for await (_, session) in supabase.auth.authStateChanges {
                self?.isGuest = session == nil || session?.user.isAnonymous == true
            }
        }
    }

    func refresh() async {
        let session = try? await supabase.auth.session
        isGuest = session == nil || session?.user.isAnonymous == true
    }

    /// Shows the sign-in screen over whatever is on screen (a record flow,
    /// a route page, a sheet) so nothing the person was doing is lost.
    func promptSignIn() {
        guard isGuest, presented == nil, let top = Self.topViewController() else { return }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(
            AuthView(onDone: { [weak self, weak host] in
                Task { await self?.refresh() }
                host?.dismiss(animated: true)
            }, onSkip: { [weak host] in
                host?.dismiss(animated: true)
            })
            .environment(\.locale, LanguageManager.shared.locale)
            .preferredColorScheme(ThemeManager.shared.colorScheme)
        )
        host.modalPresentationStyle = .fullScreen
        presented = host
        top.present(host, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.first as? UIWindowScene
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

/// Thrown instead of silently creating an anonymous account.
struct AccountRequiredError: LocalizedError {
    var errorDescription: String? { String(localized: "Sign in to do that.") }
}

/// Shown in place of tabs that only make sense with an account.
struct GuestGateView: View {
    let icon: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(NTColor.milk(0.6))
                .accessibilityHidden(true)
            Text(title).font(NTFont.heading(24, .bold)).multilineTextAlignment(.center)
            Text(message).font(NTFont.body(15, .light)).foregroundStyle(NTColor.milk(0.65))
                .multilineTextAlignment(.center).padding(.horizontal, 32)
            NTPrimaryButton(title: "Sign in or create account") { AuthGate.shared.promptSignIn() }
                .padding(.horizontal, 40).padding(.top, 8)
            Spacer()
            Spacer()
        }
        .foregroundStyle(NTColor.milk)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NTColor.pine.ignoresSafeArea())
    }
}
