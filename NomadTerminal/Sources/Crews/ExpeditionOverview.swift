import SwiftUI
import CoreLocation
import MapboxMaps

/// The trip's Overview tab: a briefing, not a spreadsheet. Where it stands (countdown /
/// live / finished), the plan on a map, what still needs deciding (vote right here),
/// the days, the forecast, who's going and what's left to do before leaving.
struct ExpeditionOverview: View {
    let expedition: Expedition
    let itinerary: ExpeditionItinerary
    let members: [ExpeditionMember]
    /// People in the crew (going or not); nil for an ad-hoc trip.
    let crewSize: Int?
    let polls: [Poll]
    let myId: UUID?
    let canManage: Bool
    let isGoing: Bool
    var onVote: (Poll, PollOption) -> Void
    var onOpenPoll: (Poll) -> Void
    var onNewPoll: () -> Void
    var onShowItinerary: () -> Void
    var onShowMembers: () -> Void
    var onEdit: () -> Void
    var onAddRoute: () -> Void

    @State private var lines: [UUID: [CLLocationCoordinate2D]] = [:]
    @State private var forecast: [TripForecast.Day] = []
    @State private var viewport: Viewport = .styleDefault

    private var people: [UUID: CrewPerson] {
        Dictionary(members.map { ($0.person.id, $0.person) }, uniquingKeysWith: { a, _ in a })
    }
    private var totalKm: Double { itinerary.routes.reduce(0) { $0 + $1.distanceKm } }
    private var totalAscent: Int { itinerary.routes.reduce(0) { $0 + $1.ascentM } }
    private var openPolls: [Poll] { polls.filter { !$0.isClosed } }
    private var placedStops: [ExpeditionStop] { itinerary.stops.filter { $0.lat != nil && $0.lng != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            statusCard
            if !lines.isEmpty || !placedStops.isEmpty { mapCard }
            decisions
            if !forecast.isEmpty { forecastStrip }
            if !expedition.isPast, let start = forecastPoint {
                PartnersNearbySection(center: start, routeId: itinerary.routes.first?.routeId)
            }
            daysCard
            crewCard
            if expedition.status == .planning { checklist }
        }
        .task(id: itinerary.routes.map(\.routeId)) { await loadLines() }
        .task(id: forecastKey) { await loadForecast() }
    }

    // MARK: Status

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusHeadline
            HStack(spacing: 0) {
                stat(Units.distanceValue(km: totalKm), Units.distanceUnit)
                divider
                stat(Units.elevationValue(m: Double(totalAscent)), "\(Units.elevationUnit) ↑")
                divider
                stat("\(itinerary.routes.count)", String(localized: "ROUTES"))
                divider
                stat("\(itinerary.stops.count)", String(localized: "STOPS"))
            }
            .padding(.vertical, 12)
            .background(NTColor.pine.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(statusBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(NTColor.pineLine, lineWidth: 1))
    }

    private var statusBackground: LinearGradient {
        let tint: Color = expedition.status == .active ? NTColor.accent : (expedition.isPast ? NTColor.milk : NTColor.sage)
        return LinearGradient(colors: [tint.opacity(0.18), NTColor.pineRaised], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    @ViewBuilder private var statusHeadline: some View {
        if expedition.status == .active {
            HStack(alignment: .center, spacing: 12) {
                LivePulse()
                VStack(alignment: .leading, spacing: 2) {
                    Text("LIVE NOW").font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.accent)
                    Text(liveDayLine).font(NTFont.heading(26, .extraBold)).tracking(-0.6)
                }
            }
        } else if expedition.isPast {
            VStack(alignment: .leading, spacing: 2) {
                Text("FINISHED").font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.milk(0.6))
                Text(expedition.shortRange).font(NTFont.heading(26, .extraBold)).tracking(-0.6)
            }
        } else if let days = daysUntilStart {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if days > 0 {
                    Text("\(days)").font(NTFont.heading(52, .extraBold)).tracking(-1.5).monospacedDigit()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(days == 1 ? String(localized: "DAY TO GO") : String(localized: "DAYS TO GO"))
                            .font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.sage)
                        Text(expedition.shortRange).font(NTFont.mono(11, .medium)).foregroundStyle(NTColor.milk(0.6))
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("STARTS TODAY").font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.sage)
                        Text(expedition.shortRange).font(NTFont.heading(26, .extraBold)).tracking(-0.6)
                    }
                }
            }
        } else {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("NO DATES YET").font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.gold)
                    Text("When are we going?").font(NTFont.heading(22, .extraBold)).tracking(-0.5)
                }
                Spacer()
                if canManage {
                    smallButton("Set dates", icon: "calendar", action: onEdit)
                } else if expedition.crewId != nil {
                    smallButton("Ask the crew", icon: "chart.bar", action: onNewPoll)
                }
            }
        }
    }

    private var daysUntilStart: Int? {
        guard let s = expedition.startDate else { return nil }
        return max(0, Expedition.dayCalendar.dateComponents([.day], from: Expedition.today, to: s).day ?? 0)
    }

    private var liveDayLine: String {
        guard let s = expedition.startDate else { return String(localized: "On the way") }
        let day = (Expedition.dayCalendar.dateComponents([.day], from: s, to: Expedition.today).day ?? 0) + 1
        if let n = expedition.dayCount { return String(localized: "Day \(min(max(day, 1), n)) of \(n)") }
        return String(localized: "Day \(max(day, 1))")
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 3) {
            Text(value).font(NTFont.heading(19, .extraBold)).tracking(-0.3).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(NTFont.mono(9.5, .medium)).foregroundStyle(NTColor.milk(0.55)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var divider: some View { Rectangle().fill(NTColor.pineLine).frame(width: 1, height: 28) }

    private func smallButton(_ title: LocalizedStringKey, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(NTFont.body(14, .semibold)).foregroundStyle(NTColor.pine)
                .padding(.horizontal, 14).frame(height: 38).background(Capsule().fill(NTColor.milk))
        }
        .buttonStyle(.plain)
    }

    // MARK: Map

    private static let dayColors: [Color] = [NTColor.accent, NTColor.sage, NTColor.water, NTColor.gold, NTColor.extreme]
    private static func color(forDay d: Int?) -> Color { d.map { dayColors[($0 - 1) % dayColors.count] } ?? NTColor.milk }

    private var mapCard: some View {
        Button(action: onShowItinerary) {
            ZStack(alignment: .bottomLeading) {
                Map(viewport: $viewport) {
                    ForEvery(itinerary.routes.filter { (lines[$0.routeId]?.count ?? 0) > 1 }) { item in
                        GeoJSONSource(id: "ov-\(item.id)").data(.geometry(.lineString(LineString(lines[item.routeId] ?? []))))
                        LineLayer(id: "ov-line-\(item.id)", source: "ov-\(item.id)")
                            .lineColor(UIColor(Self.color(forDay: item.dayIndex))).lineWidth(4)
                            .lineCap(.round).lineJoin(.round).lineEmissiveStrength(1)
                    }
                    ForEvery(placedStops) { stop in
                        MapViewAnnotation(coordinate: CLLocationCoordinate2D(latitude: stop.lat ?? 0, longitude: stop.lng ?? 0)) {
                            MapPin(icon: stop.kind.icon, tint: NTColor.milk, size: 24)
                        }
                        .allowOverlap(true)
                    }
                }
                .mapStyle(NomadMap.style(satellite: false))
                .ornamentOptions(OrnamentOptions(scaleBar: ScaleBarViewOptions(visibility: .hidden),
                                                 compass: CompassViewOptions(visibility: .hidden)))
                .allowsHitTesting(false)

                HStack(spacing: 6) {
                    ForEach(Array(Set(itinerary.routes.compactMap(\.dayIndex))).sorted().prefix(5), id: \.self) { d in
                        HStack(spacing: 5) {
                            Circle().fill(Self.color(forDay: d)).frame(width: 7, height: 7)
                            Text(String(localized: "DAY \(d)")).font(NTFont.mono(9.5, .semibold))
                        }
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(Capsule().fill(NTColor.pine.opacity(0.85)))
                    }
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 12, weight: .bold))
                        .frame(width: 28, height: 28).background(Circle().fill(NTColor.pine.opacity(0.85)))
                }
                .foregroundStyle(NTColor.milk)
                .padding(10)
            }
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(NTColor.pineLine, lineWidth: 1))
        }
        .buttonStyle(NTCardPressStyle())
        .accessibilityLabel("Open the itinerary")
    }

    private func frameMap() {
        let coords = lines.values.flatMap { $0 } + placedStops.map { CLLocationCoordinate2D(latitude: $0.lat!, longitude: $0.lng!) }
        guard let first = coords.first else { return }
        viewport = coords.count == 1
            ? .camera(center: first, zoom: 12)
            : .overview(geometry: MultiPoint(coords), geometryPadding: EdgeInsets(top: 28, leading: 28, bottom: 44, trailing: 28))
    }

    /// Each route's track, thinned to a few hundred points (it's a thumbnail).
    private func loadLines() async {
        var out: [UUID: [CLLocationCoordinate2D]] = [:]
        for item in itinerary.routes.prefix(8) {
            if let existing = lines[item.routeId] { out[item.routeId] = existing; continue }
            guard let dto = try? await RouteRepository.shared.fetchRouteDTO(id: item.routeId.uuidString) else { continue }
            let route = dto.toRoute()
            // Drawn / thin routes follow the real roads and trails on the thumbnail too.
            let pts = await RoadSnapper.shared.geometry(for: route.detail.trackPoints.map(\.coordinate), transport: route.transport)
            let step = max(1, pts.count / 300)
            out[item.routeId] = stride(from: 0, to: pts.count, by: step).map { pts[$0] } + (pts.last.map { [$0] } ?? [])
        }
        lines = out
        frameMap()
    }

    // MARK: Decisions

    @ViewBuilder private var decisions: some View {
        let unvoted = openPolls.filter { $0.myVote(myId) == nil }
        let rest = polls.filter { p in !unvoted.prefix(1).contains { $0.id == p.id } }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                MonoLabel("Decisions")
                if !openPolls.isEmpty {
                    Text("\(openPolls.count) OPEN").font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.gold)
                }
                Spacer()
                if expedition.crewId != nil, !expedition.isPast {
                    Button(action: onNewPoll) {
                        Label("Poll", systemImage: "plus").font(NTFont.body(13.5, .semibold)).foregroundStyle(NTColor.milk(0.85))
                    }
                    .buttonStyle(.plain)
                }
            }
            if polls.isEmpty {
                emptyDecisions
            } else {
                // The one waiting for me is votable right here; the others are a tap away.
                if let first = unvoted.first {
                    Text("NEEDS YOUR VOTE").font(NTFont.mono(10, .semibold)).foregroundStyle(NTColor.accent)
                    EmbeddedPollCard(poll: first, myId: myId, people: people,
                                     onVote: { onVote(first, $0) }, onOpen: { onOpenPoll(first) })
                }
                ForEach(rest.prefix(3)) { poll in
                    Button { onOpenPoll(poll) } label: {
                        PollSummaryCard(poll: poll, electorate: max(members.count, 1), context: dayContext(poll))
                    }
                    .buttonStyle(NTCardPressStyle())
                }
                if rest.count > 3 {
                    Button(action: onShowItinerary) {
                        Text(String(localized: "All \(polls.count) polls in the itinerary"))
                            .font(NTFont.body(13.5, .semibold)).foregroundStyle(NTColor.milk(0.75))
                            .frame(maxWidth: .infinity).frame(height: 40)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func dayContext(_ poll: Poll) -> String? {
        poll.dayIndex.map { String(localized: "Day \($0)") }
    }

    @ViewBuilder private var emptyDecisions: some View {
        if expedition.crewId != nil, !expedition.isPast {
            Button(action: onNewPoll) {
                HStack(spacing: 12) {
                    Image(systemName: "chart.bar.fill").foregroundStyle(NTColor.gold)
                        .frame(width: 40, height: 40).background(NTColor.gold.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Can't agree?").font(NTFont.body(15, .semibold))
                        Text("Put the where, the when or the route to a vote.").font(NTFont.body(12.5)).foregroundStyle(NTColor.milk(0.6))
                    }
                    Spacer()
                    Image(systemName: "plus").font(.system(size: 14, weight: .bold)).foregroundStyle(NTColor.milk(0.6))
                }
                .padding(12).crewCard(radius: 16)
            }
            .buttonStyle(NTCardPressStyle())
        } else {
            Text("No polls on this trip.").font(NTFont.body(13)).foregroundStyle(NTColor.milk(0.55))
        }
    }

    // MARK: Forecast

    private var forecastPoint: CLLocationCoordinate2D? {
        let first = itinerary.routes.sorted { (($0.dayIndex ?? 99), $0.position) < (($1.dayIndex ?? 99), $1.position) }
            .lazy.compactMap { lines[$0.routeId]?.first }.first
        return first ?? placedStops.first.map { CLLocationCoordinate2D(latitude: $0.lat!, longitude: $0.lng!) }
    }

    private var forecastKey: String {
        let p = forecastPoint.map { String(format: "%.2f,%.2f", $0.latitude, $0.longitude) } ?? "-"
        return "\(p)|\(expedition.startDate?.timeIntervalSince1970 ?? 0)|\(expedition.endDate?.timeIntervalSince1970 ?? 0)"
    }

    private func loadForecast() async {
        guard !expedition.isPast, let p = forecastPoint, let s = expedition.startDate else { forecast = []; return }
        forecast = await TripForecast.fetch(at: p, from: s, to: expedition.endDate ?? s)
    }

    private var forecastStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                MonoLabel("Forecast")
                Spacer()
                Text("AT THE START").font(NTFont.mono(10, .medium)).foregroundStyle(NTColor.milk(0.5))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(forecast) { day in forecastTile(day) }
                }
            }
        }
    }

    private func forecastTile(_ d: TripForecast.Day) -> some View {
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: "UTC"); f.setLocalizedDateFormatFromTemplate("EEE d")
        return VStack(spacing: 6) {
            Text(String(localized: "DAY \(d.day)")).font(NTFont.mono(9.5, .semibold)).foregroundStyle(NTColor.accent)
            Text(f.string(from: d.date).uppercased()).font(NTFont.mono(9.5, .medium)).foregroundStyle(NTColor.milk(0.55))
            Image(systemName: d.symbol).symbolRenderingMode(.multicolor).font(.system(size: 24)).frame(height: 28)
            Text("\(Units.degrees(c: d.high)) / \(Units.degrees(c: d.low))").font(NTFont.body(14, .semibold)).monospacedDigit()
            if let p = d.precipChance {
                Label("\(p)%", systemImage: "drop.fill").font(NTFont.mono(10, .medium))
                    .foregroundStyle(p >= 50 ? NTColor.water : NTColor.milk(0.5))
            }
        }
        .frame(width: 84).padding(.vertical, 12)
        .crewCard(radius: 16)
    }

    // MARK: Days

    private var daysCard: some View {
        let days: [Int] = Array(1...max(1, expedition.dayCount ?? max(1, (itinerary.routes.compactMap(\.dayIndex) + itinerary.stops.compactMap(\.dayIndex)).max() ?? 1)))
        return VStack(alignment: .leading, spacing: 10) {
            MonoLabel("The plan")
            Button(action: onShowItinerary) {
                VStack(spacing: 0) {
                    ForEach(Array(days.prefix(5).enumerated()), id: \.element) { i, d in
                        if i > 0 { Rectangle().fill(NTColor.pineLine).frame(height: 1) }
                        dayRow(d)
                    }
                    if days.count > 5 {
                        Rectangle().fill(NTColor.pineLine).frame(height: 1)
                        Text(String(localized: "+\(days.count - 5) more days")).font(NTFont.mono(10.5, .medium))
                            .foregroundStyle(NTColor.milk(0.55)).frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                }
                .crewCard()
            }
            .buttonStyle(NTCardPressStyle())
            if itinerary.routes.isEmpty, canManage, expedition.status == .planning {
                Button(action: onAddRoute) {
                    Label("Add the first route", systemImage: "plus").font(NTFont.body(14.5, .semibold))
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .overlay(Capsule().stroke(NTColor.pineLine, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func dayRow(_ d: Int) -> some View {
        let routes = itinerary.routes.filter { $0.dayIndex == d }.sorted { $0.position < $1.position }
        let stops = itinerary.stops.filter { $0.dayIndex == d }
        let km = routes.reduce(0) { $0 + $1.distanceKm }
        let date = expedition.date(ofDay: d).map { day -> String in
            let f = DateFormatter(); f.timeZone = TimeZone(identifier: "UTC"); f.setLocalizedDateFormatFromTemplate("EEE d MMM")
            return f.string(from: day).uppercased()
        }
        let isToday = expedition.status == .active && expedition.date(ofDay: d) == Expedition.today
        return HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 2) {
                Text("\(d)").font(NTFont.heading(18, .extraBold))
                Text("DAY").font(NTFont.mono(8.5, .semibold)).foregroundStyle(NTColor.milk(0.5))
            }
            .frame(width: 40, height: 44)
            .background((isToday ? NTColor.accent.opacity(0.2) : NTColor.pine), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(isToday ? NTColor.accent : NTColor.pineLine, lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                if routes.isEmpty && stops.isEmpty {
                    Text("Nothing planned yet").font(NTFont.body(14.5, .medium)).foregroundStyle(NTColor.milk(0.5))
                } else {
                    Text(routes.isEmpty ? stops.map(\.title).joined(separator: " · ")
                                        : routes.map { $0.title.replacingOccurrences(of: "\n", with: " ") }.joined(separator: " → "))
                        .font(NTFont.body(15, .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                }
                Text([date, km > 0 ? Units.distance(km: km) : nil,
                      stops.isEmpty || routes.isEmpty ? nil : String(localized: "\(stops.count) STOPS")]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(NTFont.mono(10, .medium)).foregroundStyle(NTColor.milk(0.55))
            }
            Spacer(minLength: 0)
            Circle().fill(Self.color(forDay: routes.isEmpty ? nil : d)).frame(width: 8, height: 8).padding(.top, 8)
                .opacity(routes.isEmpty ? 0 : 1)
        }
        .padding(12)
        .contentShape(Rectangle())
    }

    // MARK: Crew

    private var crewCard: some View {
        Button(action: onShowMembers) {
            HStack(spacing: 14) {
                AvatarStack(people: members.map(\.person), size: 36, maxShown: 5, ring: NTColor.pineRaised)
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "\(members.count) going")).font(NTFont.body(15.5, .semibold))
                    Text(crewLine).font(NTFont.mono(10, .medium)).foregroundStyle(NTColor.milk(0.55)).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(NTColor.milk(0.4))
            }
            .padding(14).crewCard()
        }
        .buttonStyle(NTCardPressStyle())
    }

    private var crewLine: String {
        var parts: [String] = []
        if let o = members.first(where: { $0.person.id == expedition.organizerId }) {
            parts.append(String(localized: "LED BY \(o.person.displayName.split(separator: " ").first.map(String.init)?.uppercased() ?? "")"))
        }
        if let crewSize, crewSize > members.count {
            parts.append(String(localized: "\(crewSize - members.count) IN THE CREW NOT YET"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Checklist

    private var checklist: some View {
        let ids = itinerary.routes.map { $0.routeId.uuidString }
        let offline = ids.filter { OfflineMapStore.shared.isDownloaded(routeId: $0) && OfflineRouteStore.shared.isDownloaded(routeId: $0) }.count
        let items: [(Bool, String)] = [
            (expedition.startDate != nil, String(localized: "Dates set")),
            (!itinerary.routes.isEmpty, String(localized: "A route on the plan")),
            (openPolls.isEmpty, openPolls.isEmpty ? String(localized: "Nothing left to decide") : String(localized: "\(openPolls.count) open polls")),
            (isGoing, isGoing ? String(localized: "You're going") : String(localized: "You haven't said you're going")),
            (!ids.isEmpty && offline == ids.count, ids.isEmpty ? String(localized: "Offline maps") : String(localized: "Offline on this phone · \(offline) of \(ids.count) routes")),
        ]
        let done = items.filter(\.0).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                MonoLabel("Before you go")
                Spacer()
                Text("\(done)/\(items.count)").font(NTFont.mono(10.5, .semibold)).foregroundStyle(done == items.count ? NTColor.sage : NTColor.milk(0.55))
            }
            VStack(alignment: .leading, spacing: 0) {
                GeometryReader { g in
                    Capsule().fill(NTColor.pineLine)
                        .overlay(alignment: .leading) {
                            Capsule().fill(NTColor.sage).frame(width: g.size.width * CGFloat(done) / CGFloat(items.count))
                        }
                }
                .frame(height: 4).padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 6)
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 12) {
                        Image(systemName: item.0 ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 18)).foregroundStyle(item.0 ? NTColor.sage : NTColor.milk(0.35))
                        Text(item.1).font(NTFont.body(14.5, item.0 ? .regular : .semibold))
                            .foregroundStyle(item.0 ? NTColor.milk(0.6) : NTColor.milk)
                        Spacer()
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            .padding(.bottom, 4)
            .crewCard()
        }
    }
}

/// A soft pulsing dot for "live now".
private struct LivePulse: View {
    @State private var on = false
    var body: some View {
        ZStack {
            Circle().fill(NTColor.accent.opacity(on ? 0 : 0.5)).frame(width: 34, height: 34).scaleEffect(on ? 1.6 : 0.8)
            Circle().fill(NTColor.accent).frame(width: 14, height: 14)
        }
        .frame(width: 40, height: 40)
        .onAppear { withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { on = true } }
    }
}

/// Daily forecast for the trip's days at its start point (Open-Meteo, up to 16 days ahead).
enum TripForecast {
    struct Day: Identifiable {
        let day: Int
        let date: Date
        let code: Int
        let high: Double
        let low: Double
        let precipChance: Int?
        var id: Int { day }
        var symbol: String {
            WeatherPoint(temperature: high, wind: 0, gust: 0, probability: 0, precip: 0, code: code, elevationM: 0).symbol
        }
    }

    static let horizonDays = 15

    static func fetch(at c: CLLocationCoordinate2D, from start: Date, to end: Date) async -> [Day] {
        let cal = Expedition.dayCalendar
        let today = Expedition.today
        guard let last = cal.date(byAdding: .day, value: horizonDays, to: today) else { return [] }
        let from = max(start, today), to = min(end, last)
        guard from <= to else { return [] }
        let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(c.latitude)&longitude=\(c.longitude)"
                      + "&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max"
                      + "&timezone=UTC&start_date=\(f.string(from: from))&end_date=\(f.string(from: to))")
        guard let url, let (data, _) = try? await URLSession.shared.data(from: url) else { return [] }
        struct Response: Decodable {
            struct Daily: Decodable {
                let time: [String]
                let weather_code: [Int?]
                let temperature_2m_max: [Double?]
                let temperature_2m_min: [Double?]
                let precipitation_probability_max: [Int?]?
            }
            let daily: Daily
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        let d = r.daily
        return d.time.indices.compactMap { i in
            guard let date = f.date(from: d.time[i]), let hi = d.temperature_2m_max[i], let lo = d.temperature_2m_min[i] else { return nil }
            let n = (cal.dateComponents([.day], from: start, to: date).day ?? 0) + 1
            return Day(day: n, date: date, code: d.weather_code[i] ?? 3, high: hi, low: lo,
                       precipChance: d.precipitation_probability_max?[i] ?? nil)
        }
    }
}
