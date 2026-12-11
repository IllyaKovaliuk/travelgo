import SwiftUI
import StoreKit

/// 20 · Nomad Pro — paywall. Real StoreKit 2 purchase flow, backed
/// by `SubscriptionManager` and the two products in `Configuration.storekit`
/// (must be mirrored exactly in App Store Connect before shipping).
struct PaywallView: View {
    /// Which plan to show first (Crews Pro when opened from a crew limit).
    var initialPlan: SubscriptionManager.Plan = .pro
    var onClose: () -> Void

    @State private var manager = SubscriptionManager.shared
    @State private var plan: SubscriptionManager.Plan = .pro
    @State private var selectedProductID = SubscriptionManager.annualID
    @State private var isPurchasing = false

    private var planProducts: [Product] { manager.products(for: plan) }
    private var annualID: String { plan == .crews ? SubscriptionManager.crewsAnnualID : SubscriptionManager.annualID }
    private var monthlyID: String { plan == .crews ? SubscriptionManager.crewsMonthlyID : SubscriptionManager.monthlyID }
    /// Already on this plan (or above it) — nothing to sell here.
    private var hasPlan: Bool { plan == .crews ? manager.isCrewsPro : manager.isPro }

    private var selectedProduct: Product? {
        manager.products.first { $0.id == selectedProductID }
    }

    var body: some View {
        ZStack {
            NTColor.pine.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(NTColor.milk(0.1)))
                            .overlay(Circle().stroke(NTColor.milk(0.2), lineWidth: 1))
                    }
                    .accessibilityLabel(Text("Close"))
                    .buttonStyle(.plain)
                }

                // Everything under the close button scrolls: on iPad (iPhone
                // app in a short compatibility window) and with large Dynamic
                // Type this content is taller than the screen, which pushed
                // Restore / Terms / Privacy off-screen with no way to reach
                // them (App Review 4, iPad Air).
                ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                CrewSegments(items: [(SubscriptionManager.Plan.pro, String(localized: "Pro")),
                                     (SubscriptionManager.Plan.crews, String(localized: "Crews Pro"))], selection: $plan)
                    .padding(.top, 8)
                if hasPlan {
                    proActiveState
                } else {
                    ZStack {
                        Circle().fill((plan == .crews ? NTColor.accent : NTColor.gold).opacity(0.2))
                        Image(systemName: plan == .crews ? "person.3.fill" : "crown.fill").font(.system(size: 22))
                            .foregroundStyle(plan == .crews ? NTColor.accent : NTColor.gold)
                    }
                    .frame(width: 56, height: 56)
                    .padding(.top, 20)

                    Text(plan == .crews ? "One pays,\nthe whole crew rides." : "Go further\noff grid.")
                        .font(NTFont.heading(32, .extraBold))
                        .foregroundStyle(NTColor.milk)
                        .padding(.top, 18)

                    Text(plan == .crews ? "Crews Pro — everything in Pro for you, and no limits for your crew."
                                        : "Nomad Pro — route weather, offline maps and full itineraries.")
                        .font(NTFont.body(14.5, .light))
                        .foregroundStyle(NTColor.milk(0.62))
                        .padding(.top, 8)

                    // Two real things behind this paywall now —
                    // `RouteItineraryPanel.isPro` and `OfflineMapStore`
                    // (real Mapbox tile regions, not just the route's own
                    // JSON) — so only real claims belong here. SOS and
                    // publishing stay free for everyone regardless of Pro
                    // status; claiming otherwise (a past version of this
                    // screen did, including a fictional "satellite SOS
                    // beacon") is exactly the kind of thing that gets an
                    // app rejected or worse, trusted wrongly in an
                    // emergency.
                    VStack(alignment: .leading, spacing: 13) {
                        if plan == .crews {
                            feature("Everything in Pro for you — weather, offline maps, full itineraries")
                            feature("Run several crews of your own (1 on the free plan)")
                            feature("Crews of up to 50 people (5 on the free plan)")
                            feature("Unlimited trips at once (1 on the free plan)")
                            feature("Your own alert rules for the crew — how far behind, how long stopped")
                            feature("+50% NomadPoints for everyone who finishes a route on your trips")
                            feature("Covers the whole crew — they don't need to pay")
                        } else {
                            feature("Meteo-Terminal — weather timeline, storm risk on the route and the best time to leave")
                            feature("Real offline maps — the whole route downloaded, not just the data")
                            feature("Full leg-by-leg itinerary with estimated timing on every route")
                            feature("Supports Nomad's development")
                        }
                    }
                    .padding(.top, 22)
                    if plan == .crews {
                        Text("Live location, stuck alerts, SOS and the road guide to the start are free for every crew, always.")
                            .font(NTFont.body(12.5)).foregroundStyle(NTColor.milk(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 12)
                    }

                    Spacer(minLength: 20)

                    if let error = manager.purchaseError {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(hex: 0xE58272))
                            Text(error).font(NTFont.body(12.5, .medium)).foregroundStyle(NTColor.milk(0.85))
                        }
                        .padding(14)
                        .background(Color(hex: 0xB33A2B).opacity(0.18), in: RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous))
                        .padding(.bottom, 14)
                    }

                    if manager.isLoadingProducts {
                        ProgressView().tint(NTColor.milk).frame(maxWidth: .infinity).padding(.vertical, 20)
                    } else if planProducts.isEmpty {
                        Text("Subscription options unavailable right now.")
                            .font(NTFont.body(13, .medium))
                            .foregroundStyle(NTColor.milk(0.55))
                            .padding(.vertical, 20)
                    } else {
                        HStack(spacing: 10) {
                            ForEach(planProducts) { product in
                                planCard(product)
                            }
                        }

                        Button {
                            purchase()
                        } label: {
                            HStack(spacing: 9) {
                                if isPurchasing {
                                    ProgressView().tint(NTColor.pine)
                                } else {
                                    Text(trialCopy)
                                        .font(NTFont.body(16, .semibold))
                                }
                            }
                            .foregroundStyle(NTColor.pine)
                            .frame(maxWidth: .infinity)
                            .frame(height: 60)
                            .background(NTColor.milk, in: Capsule())
                            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                        }
                        .buttonStyle(.plain)
                        .ntPressable()
                        .disabled(isPurchasing || selectedProduct == nil)
                        .padding(.top, 18)

                        if let selectedProduct {
                            Text(renewalDisclosure(for: selectedProduct))
                                .font(NTFont.mono(10.5, .medium)).tracking(0.3)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(NTColor.milk(0.62))
                                .frame(maxWidth: .infinity)
                                .padding(.top, 12)
                        }

                    }

                    // Always here, products loaded or not: App Review must be able to
                    // reach Restore, Terms and Privacy even when the store is unreachable.
                    Button {
                        Task { await manager.restore() }
                    } label: {
                        Text("Restore purchases")
                            .font(NTFont.mono(10.5, .medium)).tracking(0.3)
                            .foregroundStyle(NTColor.milk(0.55))
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)

                    // Real, required directly on the paywall for any
                    // app offering a subscription (App Store Review
                    // Guideline 3.1.2) — neither existed anywhere in
                    // the app before this.
                    HStack(spacing: 14) {
                        Link(destination: LegalLinks.termsOfService) {
                            Text("Terms of Use (EULA)")
                        }
                        Text("·").foregroundStyle(NTColor.milk(0.3))
                        Link(destination: LegalLinks.privacyPolicy) {
                            Text("Privacy Policy")
                        }
                    }
                    .font(NTFont.mono(10, .medium)).tracking(0.2)
                    .foregroundStyle(NTColor.milk(0.4))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
                }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)
            .padding(.bottom, 20)
        }
        .foregroundStyle(NTColor.milk)
        .readableColumn(maxWidth: 560)
        .task {
            plan = initialPlan
            selectedProductID = annualID
            await manager.loadProducts()
        }
        .onChange(of: plan) { _, _ in selectedProductID = annualID }
    }

    private var trialCopy: LocalizedStringKey {
        if let p = selectedProduct, let offer = manager.trialOffer(for: p) { return "Start \(Self.trialDays(offer))-day free trial" }
        if plan == .crews && manager.isPro { return "Upgrade to Crews Pro" }
        return "Subscribe"
    }

    /// Real saving of annual vs 12 × monthly, from the live StoreKit prices
    /// (rounded down so the badge never overpromises). Nil if either product
    /// is missing or annual isn't actually cheaper.
    private var annualSavingsPercent: Int? {
        guard let monthly = manager.products.first(where: { $0.id == monthlyID }),
              let annual = manager.products.first(where: { $0.id == annualID }),
              monthly.price > 0 else { return nil }
        let ratio = (annual.price / (monthly.price * 12) as NSDecimalNumber).doubleValue
        let percent = Int(((1 - ratio) * 100).rounded(.down))
        return percent > 0 ? percent : nil
    }

    /// Guideline 3.1.2: length of the subscription, price, trial terms and
    /// auto-renewal/cancellation, all from the live StoreKit product so it
    /// can't drift from what Apple actually charges.
    private func renewalDisclosure(for product: Product) -> String {
        let price = "\(product.displayPrice)\(renewalSuffix)"
        let length: String
        switch product.subscription?.subscriptionPeriod.unit {
        case .month: length = String(localized: "1 month")
        case .year: length = String(localized: "1 year")
        default: length = ""
        }
        var parts: [String] = []
        if let offer = manager.trialOffer(for: product) {
            let days = Self.trialDays(offer)
            parts.append(String(localized: "\(days)-day free trial, then \(price)."))
        } else {
            parts.append(String(localized: "\(price)."))
        }
        if !length.isEmpty { parts.append(String(localized: "Subscription length: \(length).")) }
        parts.append(String(localized: "Auto-renews until cancelled. Cancel any time in your Apple ID settings, at least 24 hours before the period ends. Payment is charged to your Apple ID at confirmation of purchase."))
        return parts.joined(separator: " ")
    }

    private var renewalSuffix: String {
        guard let period = selectedProduct?.subscription?.subscriptionPeriod else { return "" }
        switch period.unit {
        case .month: return String(localized: "/mo")
        case .year: return String(localized: "/yr")
        default: return ""
        }
    }

    /// The trial's real length, from the offer set in App Store Connect.
    static func trialDays(_ offer: Product.SubscriptionOffer) -> Int {
        switch offer.period.unit {
        case .day: return offer.period.value
        case .week: return offer.period.value * 7
        case .month: return offer.period.value * 30
        case .year: return offer.period.value * 365
        @unknown default: return offer.period.value
        }
    }

    private var proActiveState: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle().fill(NTColor.sage.opacity(0.2))
                Image(systemName: "checkmark.seal.fill").font(.system(size: 28)).foregroundStyle(NTColor.sage)
            }
            .frame(width: 64, height: 64)
            .padding(.top, 30)

            Text(manager.isCrewsPro ? "You're on Crews Pro." : "You're Pro.").font(NTFont.heading(28, .extraBold))
            Text(manager.isCrewsPro ? "Pro features are unlocked, and your crews have no limits."
                                    : "Route weather, offline maps and full itineraries are unlocked.")
                .font(NTFont.body(14, .light))
                .foregroundStyle(NTColor.milk(0.62))
                .multilineTextAlignment(.center)

            Button(action: onClose) {
                Text("Done")
                    .font(NTFont.body(16, .semibold))
                    .foregroundStyle(NTColor.pine)
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .background(NTColor.milk, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 20)
        }
        .frame(maxWidth: .infinity)
    }

    private func feature(_ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(NTColor.sage.opacity(0.2))
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(hex: 0x8FCBA3))
            }
            .frame(width: 26, height: 26)
            Text(text)
                .font(NTFont.body(14.5, .medium))
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func planCard(_ product: Product) -> some View {
        let isAnnual = product.id == annualID
        return Button { selectedProductID = product.id } label: {
            VStack(alignment: .leading, spacing: 8) {
                if let offer = manager.trialOffer(for: product) {
                    Text("\(Self.trialDays(offer)) DAYS FREE").font(NTFont.mono(9, .semibold)).tracking(0.4).foregroundStyle(NTColor.sage)
                }
                if isAnnual, let percent = annualSavingsPercent {
                    Text("SAVE \(percent)%")
                        .font(NTFont.mono(9, .semibold)).tracking(0.4)
                        .foregroundStyle(Color(hex: 0x231007))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(NTColor.accent))
                }
                Text(isAnnual ? "Annual" : "Monthly").font(NTFont.body(13, .semibold))
                Text(product.displayPrice).font(NTFont.mono(20, .semibold))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous).fill(selectedProductID == product.id ? NTColor.accent.opacity(0.14) : NTColor.milk(0.06)))
            .overlay(RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous).stroke(selectedProductID == product.id ? NTColor.accent : NTColor.milk(0.16), lineWidth: selectedProductID == product.id ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .ntPressable(haptic: nil)
    }

    private func purchase() {
        guard let product = selectedProduct else { return }
        isPurchasing = true
        Task {
            await manager.purchase(product)
            isPurchasing = false
            if hasPlan {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }
}
