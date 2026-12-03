import SwiftUI
import CoreLocation
import Supabase

/// A partner business near a route: rentals, lodges, gear, guides, cafés.
struct NearbyPartner: Identifiable, Hashable, Decodable {
    let id: UUID
    let name: String
    let category: String
    let description: String
    let latitude: Double
    let longitude: Double
    let logoUrl: String?
    let phone: String?
    let website: String?
    let bookingUrl: String?
    let featured: Bool
    let distanceKm: Double
    let offers: Int

    enum CodingKeys: String, CodingKey {
        case id, name, category, description, latitude, longitude, phone, website, featured, offers
        case logoUrl = "logo_url", bookingUrl = "booking_url", distanceKm = "distance_km"
    }

    var icon: String {
        switch category {
        case "quad_rental": return "car.side.fill"
        case "hotel": return "bed.double.fill"
        case "equipment": return "backpack.fill"
        case "cafe": return "cup.and.saucer.fill"
        case "guide": return "figure.hiking"
        case "transport": return "bus.fill"
        case "camping": return "tent.fill"
        default: return "storefront.fill"
        }
    }

    var categoryTitle: String {
        switch category {
        case "quad_rental": return String(localized: "Rental")
        case "hotel": return String(localized: "Stay")
        case "equipment": return String(localized: "Gear")
        case "cafe": return String(localized: "Food")
        case "guide": return String(localized: "Guide")
        case "transport": return String(localized: "Transfer")
        case "camping": return String(localized: "Camping")
        default: return String(localized: "Partner")
        }
    }
}

extension RouteRepository {
    func fetchNearbyPartners(near c: CLLocationCoordinate2D, radiusKm: Double = 25) async throws -> [NearbyPartner] {
        struct Params: Encodable { let p_lat: Double; let p_lng: Double; let p_radius_km: Double }
        return try await supabase.rpc("nearby_partners", params: Params(p_lat: c.latitude, p_lng: c.longitude, p_radius_km: radiusKm))
            .execute().value
    }

    /// What partners are invoiced on: impressions (once a day per person), taps, calls, bookings.
    func logPartnerEvent(_ partner: UUID, kind: String, routeId: UUID? = nil) {
        struct Params: Encodable { let p_partner_id: UUID; let p_kind: String; let p_route_id: UUID? }
        Task { _ = try? await supabase.rpc("log_partner_event", params: Params(p_partner_id: partner, p_kind: kind, p_route_id: routeId)).execute() }
    }
}

/// "Near the start": partners around a route's first point — featured first.
struct PartnersNearbySection: View {
    let center: CLLocationCoordinate2D
    var routeId: UUID? = nil
    var title: LocalizedStringKey = "Near the start"

    @State private var partners: [NearbyPartner] = []
    @State private var open: NearbyPartner?
    @State private var logged: Set<UUID> = []

    var body: some View {
        if Features.partners { content }
    }

    private var content: some View {
        Group {
            if !partners.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        MonoLabel(title)
                        Spacer()
                        Text("PARTNERS").font(NTFont.mono(9.5, .medium)).foregroundStyle(NTColor.milk(0.4))
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(partners) { p in
                                Button {
                                    RouteRepository.shared.logPartnerEvent(p.id, kind: "click", routeId: routeId)
                                    open = p
                                } label: { card(p) }
                                .buttonStyle(NTCardPressStyle())
                                .onAppear {
                                    guard logged.insert(p.id).inserted else { return }
                                    RouteRepository.shared.logPartnerEvent(p.id, kind: "impression", routeId: routeId)
                                }
                            }
                        }
                    }
                }
            }
        }
        .task(id: "\(center.latitude),\(center.longitude)") {
            partners = (try? await RouteRepository.shared.fetchNearbyPartners(near: center)) ?? []
        }
        .sheet(item: $open) { p in
            PartnerSheet(partner: p, routeId: routeId)
                .presentationDetents([.medium, .large]).presentationCornerRadius(32)
        }
    }

    private func card(_ p: NearbyPartner) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: p.icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(p.featured ? NTColor.accent : NTColor.sage)
                    .frame(width: 36, height: 36)
                    .background((p.featured ? NTColor.accent : NTColor.sage).opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                Spacer()
                if p.featured {
                    Text("FEATURED").font(NTFont.mono(8.5, .semibold)).foregroundStyle(Color(hex: 0x231007))
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Capsule().fill(NTColor.accent))
                }
            }
            Text(p.name).font(NTFont.body(14.5, .semibold)).lineLimit(1)
            Text("\(p.categoryTitle.uppercased()) · \(Geo.distanceLabel(p.distanceKm * 1000))")
                .font(NTFont.mono(9.5, .medium)).foregroundStyle(NTColor.milk(0.55)).lineLimit(1)
            if p.offers > 0 {
                Label(String(localized: "\(p.offers) offers for points"), systemImage: "star.fill")
                    .font(NTFont.mono(9.5, .semibold)).foregroundStyle(NTColor.gold).lineLimit(1)
            }
        }
        .padding(12)
        .frame(width: 180, alignment: .leading)
        .crewCard(radius: 16)
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(p.featured ? NTColor.accent.opacity(0.6) : .clear, lineWidth: 1))
    }
}

/// One partner: what they offer, and the way to reach them (each tap is counted for them).
struct PartnerSheet: View {
    let partner: NearbyPartner
    var routeId: UUID?
    @State private var showStore = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    Image(systemName: partner.icon).font(.system(size: 22, weight: .semibold)).foregroundStyle(NTColor.accent)
                        .frame(width: 56, height: 56).background(NTColor.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(partner.name).font(NTFont.heading(24, .extraBold)).tracking(-0.5)
                        Text("\(partner.categoryTitle.uppercased()) · \(Geo.distanceLabel(partner.distanceKm * 1000)) " + String(localized: "FROM THE START"))
                            .font(NTFont.mono(10, .medium)).foregroundStyle(NTColor.milk(0.55))
                    }
                }
                if !partner.description.isEmpty {
                    Text(partner.description).font(NTFont.body(14.5)).foregroundStyle(NTColor.milk(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 10) {
                    if let s = partner.bookingUrl, let url = URL(string: s) {
                        action("calendar.badge.plus", "Book", filled: true) { log("booking"); openURL(url) }
                    }
                    if let phone = partner.phone, let url = URL(string: "tel:" + phone.filter { $0.isNumber || $0 == "+" }) {
                        action("phone.fill", "Call") { log("call"); openURL(url) }
                    }
                    if let s = partner.website, let url = URL(string: s) {
                        action("safari.fill", "Website") { log("website"); openURL(url) }
                    }
                    action("map.fill", "Directions") {
                        log("click")
                        if let url = URL(string: "https://maps.apple.com/?daddr=\(partner.latitude),\(partner.longitude)&dirflg=d") { openURL(url) }
                    }
                    if partner.offers > 0 {
                        action("star.fill", "Offers for NomadPoints") { showStore = true }
                    }
                }
                Text("Verified Nomad partner.").font(NTFont.mono(9.5, .medium)).foregroundStyle(NTColor.milk(0.4))
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 12)
        }
        .background(NTColor.pineElevated.ignoresSafeArea())
        .foregroundStyle(NTColor.milk)
        .sheet(isPresented: $showStore) { NomadStoreView() }
    }

    private func log(_ kind: String) { RouteRepository.shared.logPartnerEvent(partner.id, kind: kind, routeId: routeId) }

    private func action(_ icon: String, _ title: LocalizedStringKey, filled: Bool = false, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon).font(NTFont.body(15, .semibold))
                .foregroundStyle(filled ? Color(hex: 0x231007) : NTColor.milk)
                .frame(maxWidth: .infinity).frame(height: 50)
                .background(Capsule().fill(filled ? NTColor.accent : NTColor.pineRaised))
                .overlay(Capsule().stroke(filled ? .clear : NTColor.pineLine, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}
