import Foundation
import StoreKit
import Observation
import Supabase

/// Real StoreKit 2 subscription handling for Nomad Pro and Crews Pro. Product
/// IDs match `Configuration.storekit` (local testing) and must be created
/// to match exactly in App Store Connect before shipping — one subscription
/// group, Crews Pro one level above Pro, a 7-day free trial on all four.
///
/// Every active transaction is also sent (Apple-signed JWS) to the
/// `verify-subscription` Edge Function, so the server knows — that's what
/// lets one person's Crews Pro lift the limits for their whole crew.
@MainActor
@Observable
final class SubscriptionManager {
    static let shared = SubscriptionManager()

    static let monthlyID = "io.nomadterminal.pro.monthly"
    static let annualID = "io.nomadterminal.pro.annual"
    static let crewsMonthlyID = "io.nomadterminal.crews.monthly"
    static let crewsAnnualID = "io.nomadterminal.crews.annual"
    static let proIDs: Set<String> = [monthlyID, annualID]
    static let crewsIDs: Set<String> = [crewsMonthlyID, crewsAnnualID]
    static let productIDs = [monthlyID, annualID, crewsMonthlyID, crewsAnnualID]

    enum Tier: Int, Comparable {
        case free, pro, crews
        static func < (a: Tier, b: Tier) -> Bool { a.rawValue < b.rawValue }
    }

    /// Which paywall plan is being looked at.
    enum Plan: Hashable { case pro, crews }

    private(set) var products: [Product] = []
    /// Best plan this account has right now (Crews Pro includes everything in Pro).
    private(set) var tier: Tier = .free
    var isPro: Bool { tier >= .pro }
    var isCrewsPro: Bool { tier == .crews }
    /// Whether this Apple ID can still get the free trial (one per subscription group).
    private(set) var isTrialEligible = false
    private(set) var isLoadingProducts = false
    /// Set when points were redeemed for temporary Pro (see NomadPoints'
    /// `redeem_reward` → `profiles.bonus_pro_until`). `isPro` is true while
    /// this is in the future, independent of any real StoreKit purchase.
    private(set) var bonusProUntil: Date?
    var purchaseError: String?

    private var storeTier: Tier = .free
    /// A real App Store subscription (not points-bonus Pro). Deleting the
    /// account doesn't cancel it — Apple bills until the user cancels.
    var hasStoreSubscription: Bool { storeTier != .free }
    /// Transactions already sent to the server this launch.
    private var synced: Set<UInt64> = []

    private init() {
        // Fire-and-forget: `shared` is a singleton that lives for the app's
        // whole lifetime, so this task never needs cancelling.
        Task { [weak self] in await self?.observeTransactionUpdates() }
        Task { [weak self] in
            await self?.loadProducts()
            await self?.refreshEntitlements()
            await self?.refreshBonusPro()
        }
        // Pro belongs to the signed-in *app account*, not to whatever Apple
        // ID happens to be on the phone: re-evaluate on every sign-in /
        // sign-out so a new account never inherits the previous one's Pro.
        Task { [weak self] in
            for await change in supabase.auth.authStateChanges {
                guard let self else { return }
                switch change.event {
                case .signedOut:
                    self.storeTier = .free
                    self.bonusProUntil = nil
                    self.recomputeIsPro()
                    // A subscription bought as a guest on this device stays.
                    await self.refreshEntitlements()
                case .signedIn, .userUpdated:
                    // INITIAL_SESSION is handled by the launch task above.
                    self.bonusProUntil = nil
                    self.recomputeIsPro()
                    await self.refreshEntitlements()
                    await self.refreshBonusPro()
                default:
                    break
                }
            }
        }
    }

    /// Supabase user id of the signed-in account, used as the StoreKit
    /// `appAccountToken` so a subscription is tied to this account.
    /// The signed-in account's id, stamped on purchases as `appAccountToken`. Nil for a
    /// guest (an anonymous session's id would tie the purchase to a throwaway user).
    private func currentAccountToken() async -> UUID? {
        guard !AuthGate.shared.isGuest else { return nil }
        return (try? await supabase.auth.session)?.user.id
    }

    /// Re-reads `profiles.bonus_pro_until` — call after redeeming a points
    /// reward so Pro unlocks immediately without waiting for next launch.
    func refreshBonusPro() async {
        if let summary = try? await RouteRepository.shared.fetchPointsSummary() {
            bonusProUntil = summary.bonusProUntil
        }
        recomputeIsPro()
    }

    private func recomputeIsPro() {
        let bonusActive = (bonusProUntil ?? .distantPast) > .now
        tier = max(storeTier, bonusActive ? .pro : .free)
    }

    /// Fetches the subscription `Product`s from StoreKit, sorted cheapest first.
    func loadProducts() async {
        guard products.isEmpty else { await refreshTrialEligibility(); return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let fetched = try await Product.products(for: Self.productIDs)
            products = fetched.sorted { $0.price < $1.price }
            await refreshTrialEligibility()
        } catch {
            purchaseError = "Couldn't load subscription options — check your connection."
        }
    }

    func products(for plan: Plan) -> [Product] {
        let ids = plan == .crews ? Self.crewsIDs : Self.proIDs
        return products.filter { ids.contains($0.id) }
    }

    /// The free trial is shown only to someone who can still get it (Guideline 3.1.2).
    private func refreshTrialEligibility() async {
        guard let sub = products.first?.subscription else { isTrialEligible = false; return }
        isTrialEligible = await sub.isEligibleForIntroOffer
    }

    /// The free-trial offer of a product, when this Apple ID is eligible for it.
    func trialOffer(for product: Product) -> Product.SubscriptionOffer? {
        guard isTrialEligible, let offer = product.subscription?.introductoryOffer, offer.paymentMode == .freeTrial else { return nil }
        return offer
    }

    /// Runs the native purchase sheet for a product and updates `isPro` on success.
    func purchase(_ product: Product) async {
        purchaseError = nil
        // Nomad Pro unlocks on this device and needs no account (guideline 5.1.1(v)):
        // a guest buys it as-is, and it's claimed by the first account that later
        // signs in here. Crews Pro is what lifts a crew's limits on the server, so
        // it belongs to an account — and crews themselves need one anyway.
        if AuthGate.shared.isGuest && Self.crewsIDs.contains(product.id) { AuthGate.shared.promptSignIn(); return }
        do {
            var options: Set<Product.PurchaseOption> = []
            if let token = await currentAccountToken() { options.insert(.appAccountToken(token)) }
            let result = try await product.purchase(options: options)
            switch result {
            case .success(let verification):
                if case .verified(let transaction) = verification {
                    await sync(jws: verification.jwsRepresentation, id: transaction.id)
                    await transaction.finish()
                    await refreshEntitlements()
                    RouteRepository.shared.logEvent("subscription_purchased", metadata: ["product_id": product.id])
                } else {
                    purchaseError = "Purchase couldn't be verified — try again."
                }
            case .userCancelled, .pending:
                break
            @unknown default:
                break
            }
        } catch {
            purchaseError = "Purchase failed — try again."
        }
    }

    /// Re-syncs with the App Store — used by the "Restore purchases" link,
    /// required by App Store review guidelines for any subscription app.
    func restore() async {
        purchaseError = nil
        do {
            try await AppStore.sync()
            await refreshEntitlements()
        } catch {
            purchaseError = "Couldn't restore purchases — try again."
        }
    }

    /// Walks current entitlements and flips `isPro` if either subscription is
    /// active *and was bought by the signed-in account* (`appAccountToken`
    /// matches). Without that check, a subscription on the phone's Apple ID
    /// unlocked Pro for every account that signed in on the device.
    func refreshEntitlements() async {
        let token = await currentAccountToken()
        var best: Tier = .free
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            // Bought by this account, or bought with no account (as a guest) on this
            // device. The server lets one account claim a token-less subscription.
            guard transaction.revocationDate == nil,
                  transaction.appAccountToken == nil || transaction.appAccountToken == token else { continue }
            if Self.crewsIDs.contains(transaction.productID) { best = .crews }
            else if Self.proIDs.contains(transaction.productID) { best = max(best, .pro) }
            else { continue }
            await sync(jws: result.jwsRepresentation, id: transaction.id)
        }
        storeTier = best
        recomputeIsPro()
    }

    private func observeTransactionUpdates() async {
        for await update in Transaction.updates {
            guard case .verified(let transaction) = update else { continue }
            await sync(jws: update.jwsRepresentation, id: transaction.id)
            await transaction.finish()
            await refreshEntitlements()
        }
    }

    /// Hands Apple's signed transaction to the server (renewals, upgrades, refunds included).
    /// Best effort: the app's own StoreKit check already unlocked this phone; this is what
    /// the server — and so the rest of the crew — goes by.
    private func sync(jws: String, id: UInt64) async {
        // Never as a guest: an anonymous user would claim the subscription first.
        guard !synced.contains(id), !AuthGate.shared.isGuest, (try? await supabase.auth.session) != nil else { return }
        struct Body: Encodable { let jws: String }
        do {
            try await supabase.functions.invoke("verify-subscription", options: FunctionInvokeOptions(body: Body(jws: jws)))
            synced.insert(id)
        } catch {
            // Retried on the next entitlement refresh (launch, sign-in, any transaction update).
        }
    }
}
