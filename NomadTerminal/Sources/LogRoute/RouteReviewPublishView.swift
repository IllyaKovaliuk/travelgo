import SwiftUI

/// 16 · Log a route — review & publish. "Publish" is real: it inserts a
/// row in `routes` under the current session and shows the result.
struct RouteReviewPublishView: View {
    let draft: NewRouteDraft
    var onDone: () -> Void

    /// Same real fix as `RouteUploadDetailsView` — this screen had no way
    /// back either. Only offered before publishing succeeds: once
    /// `published != nil` the route is already live, so "back" no longer
    /// means anything real (same reasoning the bottom button already
    /// switches from Publish to Done at that point).
    @Environment(\.dismiss) private var dismiss

    @State private var visibility: String = "public"
    @State private var isPublishing = false
    @State private var errorMessage: String?
    @State private var published: Route?

    /// Typed in the user's unit (km or mi); stored in km.
    private var distance: Double { Units.km(fromDisplayed: Double(draft.distanceKM.replacingOccurrences(of: ",", with: ".")) ?? 0) }

    /// The real "what transport is this route" — used for both the tag
    /// shown on this screen and the published row's `transport`/
    /// `transport_label`. `draft.transport` alone used to be "good
    /// enough," but it's just whatever DrawRouteView/RecordTrackView/
    /// ImportRouteView's own single top-level picker happened to default
    /// to (`.foot` for Draw) — a route built from several named SEGMENTS
    /// with their own real transports still showed as that single
    /// leftover default, which read as "it thinks the whole thing was
    /// walking" even when it clearly wasn't. When real segments exist,
    /// derive this from them instead: whichever transport covers the most
    /// real distance, or — if nobody filled in a distance at all — the
    /// one used by the most segments.
    private var effectiveTransport: Transport {
        guard !draft.segments.isEmpty else { return draft.transport }
        let withDistance = draft.segments.map { seg -> (Transport, Double) in
            (seg.transport, Units.km(fromDisplayed: Double(seg.distanceKM.replacingOccurrences(of: ",", with: ".")) ?? 0))
        }
        let totalKM = withDistance.reduce(0) { $0 + $1.1 }
        if totalKM > 0, let dominant = withDistance.max(by: { $0.1 < $1.1 }) {
            return dominant.0
        }
        let counts = Dictionary(grouping: draft.segments, by: \.transport).mapValues(\.count)
        return counts.max(by: { $0.value < $1.value })?.key ?? draft.transport
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    stepHeader

                    ZStack(alignment: .bottomLeading) {
                        RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous)
                            .fill(LinearGradient(colors: [NTColor.pineRaised, NTColor.pineShadow], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(height: 150)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(draft.title.isEmpty ? "Untitled route" : draft.title)
                                .font(NTFont.heading(22, .extraBold))
                            Text(draft.place.isEmpty ? "UNKNOWN REGION" : draft.place.uppercased())
                                .font(NTFont.mono(10.5, .medium)).tracking(0.6).foregroundStyle(NTColor.milk(0.6))
                        }
                        .padding(16)
                    }
                    .padding(.top, 20)

                    HStack(spacing: 8) {
                        tag(draft.difficulty.rawValue, filled: draft.difficulty.color)
                        tag(effectiveTransport.rawValue, filled: nil)
                        tag(Units.distance(km: distance), filled: nil)
                    }
                    .padding(.top, 16)

                    VStack(alignment: .leading, spacing: 12) {
                        Text("VISIBILITY").font(NTFont.mono(10, .medium)).tracking(1.2).foregroundStyle(NTColor.milk(0.5))
                        HStack(spacing: 4) {
                            visButton("Public", "public")
                            visButton("Followers", "followers")
                            visButton("Private", "private")
                        }
                        .padding(4)
                        .background(Capsule().fill(NTColor.milk(0.08)))
                    }
                    .padding(.top, 26)

                    if let errorMessage {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(hex: 0xE58272))
                            Text(errorMessage).font(NTFont.body(12.5, .medium)).foregroundStyle(NTColor.milk(0.85))
                        }
                        .padding(16)
                        .background(Color(hex: 0xB33A2B).opacity(0.18), in: RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous))
                        .padding(.top, 20)
                    }

                    if let published {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(NTColor.sage)
                            Text("Published — live at ID \(published.id.prefix(8))…").font(NTFont.body(12.5, .medium))
                        }
                        .padding(16)
                        .background(NTColor.sage.opacity(0.15), in: RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous))
                        .padding(.top, 20)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }

            VStack(spacing: 10) {
                if published != nil {
                    NTPrimaryButton(title: "Done", action: onDone)
                } else {
                    Button(action: publish) {
                        HStack(spacing: 9) {
                            if isPublishing {
                                ProgressView().tint(Color(hex: 0x231007))
                            } else {
                                Text("Publish route").font(NTFont.body(15, .semibold))
                                Image(systemName: "arrow.right")
                            }
                        }
                        .foregroundStyle(Color(hex: 0x231007))
                        .frame(maxWidth: .infinity)
                        .frame(height: 58)
                        .background(NTColor.accent, in: Capsule())
                        .shadow(color: NTColor.accent.opacity(0.5), radius: 14, y: 8)
                    }
                    .buttonStyle(.plain)
                    .disabled(isPublishing)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 14)
            .background(NTColor.pine)
        }
        .background(NTColor.pine.ignoresSafeArea())
        .foregroundStyle(NTColor.milk)
        .toolbar(.hidden, for: .navigationBar)
    }

    private var stepHeader: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if published == nil {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(NTColor.milk(0.08)))
                            .overlay(Circle().stroke(NTColor.milk(0.2), lineWidth: 1))
                    }
                    .accessibilityLabel(Text("Back"))
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                }

                Text("Review & publish").font(NTFont.body(15, .semibold))
                Spacer()
                Text("3 OF 3").font(NTFont.mono(10, .medium)).tracking(0.6).foregroundStyle(NTColor.milk(0.5))
            }
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { _ in Capsule().fill(NTColor.milk).frame(height: 3) }
            }
        }
    }

    // Same reasoning as `RouteDetailView.pill` — call sites mix fixed
    // vocabulary (difficulty/transport labels) with a plain formatted
    // distance string, so the wrap happens inside rather than typing the
    // parameter itself.
    private func tag(_ text: String, filled: Color?) -> some View {
        Text(LocalizedStringKey(text))
            .font(NTFont.mono(11, .semibold)).tracking(0.5)
            .foregroundStyle(filled != nil ? NTColor.milk : NTColor.milk(0.8))
            .padding(.horizontal, 13).padding(.vertical, 7)
            .background(Capsule().fill(filled ?? .clear))
            .overlay(Capsule().stroke(NTColor.milk(0.26), lineWidth: filled == nil ? 1 : 0))
    }

    private func visButton(_ label: LocalizedStringKey, _ value: String) -> some View {
        Button { visibility = value } label: {
            Text(label)
                .font(NTFont.body(12.5, .semibold))
                .foregroundStyle(visibility == value ? NTColor.pine : NTColor.milk(0.65))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(Capsule().fill(visibility == value ? NTColor.milk : .clear))
        }
        .buttonStyle(.plain)
    }

    private func publish() {
        // Defense in depth — the real gate is
        // RouteUploadDetailsView.canContinue (that's the screen where a
        // cover photo actually gets picked), but this is cheap insurance
        // against ever publishing a route with no image regardless of how
        // this screen got reached.
        guard draft.coverImageUrl != nil else {
            errorMessage = "Go back and add a cover photo before publishing."
            return
        }
        isPublishing = true
        errorMessage = nil
        Task {
            do {
                let route = try await RouteRepository.shared.publishRoute(.init(
                    title: draft.title.isEmpty ? "Untitled route" : draft.title,
                    place: draft.place.isEmpty ? "Unknown region" : draft.place,
                    difficulty: draft.difficulty.dbKey,
                    transport: effectiveTransport.dbKey,
                    transportLabel: effectiveTransport.rawValue,
                    distanceKM: distance,
                    ascentM: Int(draft.ascentM.rounded()),
                    highPointM: Int(draft.highPointM.rounded()),
                    season: draft.season,
                    duration: draft.duration,
                    quote: draft.quote,
                    trackPoints: draft.trackPoints,
                    segments: draft.segments
                        .filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
                        .map {
                            .init(icon: $0.transport.icon, name: $0.name,
                                  distanceKM: Units.km(fromDisplayed: Double($0.distanceKM.replacingOccurrences(of: ",", with: ".")) ?? 0),
                                  tint: $0.transport.dbHex)
                        },
                    requirements: draft.requirements
                        .filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
                        .map { .init(icon: $0.category.icon, title: $0.title, subtitle: $0.subtitle, tint: $0.category.dbHex) },
                    pois: draft.pois.map {
                        .init(lat: $0.lat, lng: $0.lng, category: $0.category.rawValue, title: $0.title, note: $0.note.isEmpty ? nil : $0.note)
                    },
                    photos: draft.photos.map { .init(imageUrl: $0.imageUrl, lat: $0.lat, lng: $0.lng) },
                    coverImageUrl: draft.coverImageUrl
                ))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                RouteRepository.shared.logEvent("route_published")
                withAnimation { published = route }
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                errorMessage = error.isObjectionableContent
                    ? error.userMessage
                    : String(localized: "Couldn't publish — check your connection and try again.")
            }
            isPublishing = false
        }
    }

}
