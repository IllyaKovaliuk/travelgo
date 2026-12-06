import SwiftUI
import MapKit

/// One trip: Overview / Itinerary / Members. Itinerary is grouped by day;
/// routes come from Nomad's own routes, stops are free-form. All changes are
/// RPCs; Report and Block are on the trip and on each member (Guideline 1.2).
struct ExpeditionDetailView: View {
    let expeditionId: UUID
    var onClose: () -> Void

    enum Tab: String, CaseIterable { case overview = "Overview", itinerary = "Itinerary", members = "Members" }

    @State private var expedition: Expedition?
    @State private var itinerary = ExpeditionItinerary(routes: [], stops: [])
    @State private var members: [ExpeditionMember] = []
    @State private var myId: UUID?
    @State private var crewRole: CrewRole?
    @State private var crewSize: Int?
    @State private var tab: Tab = .overview
    @State private var isLoading = true

    @State private var showEdit = false
    @State private var addRouteDay: DayTarget?
    @State private var addStopDay: DayTarget?
    @State private var polls: [Poll] = []
    @State private var openPoll: Poll?
    @State private var newPollDay: DayTarget?
    @State private var showLobby = false
    @State private var showLive = false
    @State private var showAlerts = false
    @State private var showFinishConfirm = false
    @State private var showDeleteConfirm = false
    @State private var showLeaveConfirm = false
    @State private var showReport = false
    @State private var reported = false
    @State private var reportUser: CrewPerson?
    @State private var blockUser: CrewPerson?
    @State private var openRoute: Route?
    @State private var openProfile: ProfileTarget?
    @State private var handOverTo: CrewPerson?
    /// Ad-hoc trip organizer leaving: hand over first, then leave.
    @State private var leaveAfterHandOver = false
    @State private var errorMessage: String?

    struct DayTarget: Identifiable { let day: Int?; var id: Int { day ?? 0 } }

    private var isOrganizer: Bool { expedition?.organizerId == myId }
    private var isGoing: Bool { members.contains { $0.person.id == myId } }
    private var canManage: Bool {
        (isOrganizer && isGoing) || members.contains { $0.person.id == myId && $0.role == .organizer }
            || (crewRole?.isManager ?? false)
    }
    @State private var isJoining = false

    /// Days offered for scheduling: the trip's own length, or what's already used.
    private var dayOptions: [Int] {
        var count = 0
        if let n = expedition?.dayCount { count = n }
        let used = (itinerary.routes.compactMap(\.dayIndex) + itinerary.stops.compactMap(\.dayIndex)).max() ?? 0
        return Array(1...max(1, max(count, used + 1)))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            NTColor.pine.ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    if let expedition {
                        hero(expedition)
                        CrewSegments(items: [
                            (Tab.overview, String(localized: "Overview")),
                            (Tab.itinerary, String(localized: "Itinerary")),
                            (Tab.members, String(localized: "Members") + (tab == .members ? " · \(members.count)" : "")),
                        ], selection: $tab)
                        switch tab {
                        case .overview:
                            ExpeditionOverview(
                                expedition: expedition, itinerary: itinerary, members: members, crewSize: crewSize,
                                polls: polls, myId: myId, canManage: canManage, isGoing: isGoing,
                                onVote: { poll, option in
                                    Task {
                                        do {
                                            try await CrewLiveRepository.shared.vote(pollId: poll.id, optionId: option.id)
                                            UISelectionFeedbackGenerator().selectionChanged()
                                        } catch { errorMessage = error.localizedDescription }
                                        await load()
                                    }
                                },
                                onOpenPoll: { openPoll = $0 },
                                onNewPoll: { newPollDay = DayTarget(day: nil) },
                                onShowItinerary: { withAnimation(NTMotion.spring) { tab = .itinerary } },
                                onShowMembers: { withAnimation(NTMotion.spring) { tab = .members } },
                                onEdit: { showEdit = true },
                                onAddRoute: { addRouteDay = DayTarget(day: 1) })
                        case .itinerary: itineraryTab(expedition)
                        case .members: membersTab
                        }
                    } else if isLoading {
                        ProgressView().tint(NTColor.milk).frame(maxWidth: .infinity).padding(.top, 120)
                    } else {
                        Text("This trip isn't available.")
                            .font(NTFont.body(14, .medium)).foregroundStyle(NTColor.milk(0.6))
                            .frame(maxWidth: .infinity).padding(.top, 120)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 64).padding(.bottom, 130)
            }
            .refreshable { await load() }

            StatusBarScrim()

            if let expedition { bottomBar(expedition) }
            VStack { topBar; Spacer() }
        }
        .foregroundStyle(NTColor.milk)
        .task { await load() }
        .sheet(isPresented: $showEdit) {
            if let expedition { CreateExpeditionView(crewId: expedition.crewId, editing: expedition) { _ in Task { await load() } } }
        }
        .sheet(item: $newPollDay) { target in
            CreatePollView(crewId: expedition?.crewId ?? UUID(), crewName: expedition?.name ?? "",
                           expeditionId: expeditionId, day: target.day) { Task { await load() } }
        }
        .ntFullScreenCover(item: $openPoll, onDismiss: { Task { await load() } }) { poll in
            PollDetailView(pollId: poll.id, crewId: poll.crewId, expeditionId: expeditionId, crewName: expedition?.name ?? "",
                           people: Dictionary(members.map { ($0.person.id, $0.person) }, uniquingKeysWith: { a, _ in a }),
                           myId: myId, canManage: canManage || poll.createdBy == myId, onPlanWinner: nil,
                           onChanged: { Task { await load() } }, onClose: { openPoll = nil })
        }
        .ntFullScreenCover(isPresented: $showLobby, onDismiss: { Task { await load() } }) {
            if let expedition {
                StartLobbyView(expedition: expedition, canStart: canManage, onStarted: { started in
                    self.expedition = started
                    showLobby = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showLive = true }
                }, onClose: { showLobby = false })
            }
        }
        .ntFullScreenCover(isPresented: $showLive, readable: false, edgeSwipeBack: false, onDismiss: { Task { await load() } }) {
            if let expedition { LiveTripView(expedition: expedition, canManage: canManage, onClose: { showLive = false }) }
        }
        .sheet(isPresented: $showAlerts) {
            if let expedition {
                CrewAlertsView(expedition: expedition) { showAlerts = false }
                    .presentationDetents([.large]).presentationCornerRadius(32)
            }
        }
        .alert("Finish this expedition?", isPresented: $showFinishConfirm) {
            Button("Finish", role: .destructive) {
                run({
                    await LiveSession.shared.stopSharing()
                    try await CrewLiveRepository.shared.finishExpedition(id: expeditionId)
                })
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Everyone's shared position is deleted and the trip moves to Past.") }
        .sheet(item: $addRouteDay) { target in
            AddRouteToTripSheet(expeditionId: expeditionId, day: target.day,
                                alreadyAdded: Set(itinerary.routes.map(\.routeId))) { Task { await load() } }
        }
        .sheet(item: $addStopDay) { target in
            AddStopSheet(expeditionId: expeditionId, dayOptions: dayOptions, initialDay: target.day) { Task { await load() } }
        }
        .ntFullScreenCover(item: $openRoute) { route in RouteDetailFlow(route: route) }
        .ntFullScreenCover(item: $openProfile, onDismiss: { Task { await load() } }) { target in
            AuthorProfileView(userId: target.id.uuidString.lowercased(), onClose: { openProfile = nil })
        }
        .alert("Delete this trip?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) { run({ try await CrewRepository.shared.deleteExpedition(id: expeditionId) }, then: onClose) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The itinerary and members' access are removed for everyone.") }
        .alert("Hand over this trip?", isPresented: Binding(get: { handOverTo != nil }, set: { if !$0 { handOverTo = nil; leaveAfterHandOver = false } })) {
            Button(leaveAfterHandOver ? "Hand over & leave" : "Hand over") {
                guard let p = handOverTo else { return }
                let leave = leaveAfterHandOver
                handOverTo = nil; leaveAfterHandOver = false
                run({
                    try await CrewRepository.shared.transferExpedition(id: expeditionId, to: p.id)
                    if leave {
                        if LiveSession.shared.expedition?.id == expeditionId { await LiveSession.shared.stopSharing() }
                        try await CrewRepository.shared.leaveExpedition(id: expeditionId)
                    }
                }, then: leave ? onClose : nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(String(localized: "\(handOverTo?.displayName ?? "") becomes the trip's organizer.")
                 + (leaveAfterHandOver ? " " + String(localized: "Then you leave the trip.") : ""))
        }
        .alert("Leave this trip?", isPresented: $showLeaveConfirm) {
            Button("Leave", role: .destructive) {
                run({
                    if LiveSession.shared.expedition?.id == expeditionId { await LiveSession.shared.stopSharing() }
                    try await CrewRepository.shared.leaveExpedition(id: expeditionId)
                }, then: expedition?.crewId == nil ? onClose : nil)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isOrganizer ? "The trip is handed to another organizer. Your shared position is deleted."
                             : "Your shared position is deleted. You can join again while the trip isn't over.")
        }
        .confirmationDialog("Why are you reporting this trip?", isPresented: $showReport, titleVisibility: .visible) {
            ForEach(["Spam", "Harassment", "Inappropriate content", "Other"], id: \.self) { reason in
                Button(reason) {
                    reported = true
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    Task { try? await RouteRepository.shared.report(.expedition, id: expeditionId.uuidString, reason: reason) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Why are you reporting this user?",
                            isPresented: Binding(get: { reportUser != nil }, set: { if !$0 { reportUser = nil } }),
                            titleVisibility: .visible) {
            ForEach(["Spam", "Harassment", "Inappropriate content", "Other"], id: \.self) { reason in
                Button(reason) {
                    if let p = reportUser {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        Task { try? await RouteRepository.shared.report(.user, id: p.id.uuidString, reason: reason) }
                    }
                    reportUser = nil
                }
            }
            Button("Cancel", role: .cancel) { reportUser = nil }
        }
        .alert("Block this user?", isPresented: Binding(get: { blockUser != nil }, set: { if !$0 { blockUser = nil } })) {
            Button("Block", role: .destructive) {
                if let p = blockUser { run { try await RouteRepository.shared.blockUser(p.id.uuidString) } }
                blockUser = nil
            }
            Button("Cancel", role: .cancel) { blockUser = nil }
        } message: {
            Text("Their routes, comments and photos will be hidden from you everywhere in Nomad. You can unblock them any time in Settings.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorMessage ?? "") }
    }

    // MARK: Header

    private var topBar: some View {
        HStack {
            CircleIconButton(icon: "chevron.left", label: "Back", action: onClose)
            Spacer()
            if expedition != nil {
                Menu {
                    if canManage {
                        Button { showEdit = true } label: { Label("Edit trip", systemImage: "pencil") }
                    }
                    if expedition?.crewId != nil {
                        Button { newPollDay = DayTarget(day: nil) } label: { Label("New poll", systemImage: "chart.bar") }
                    }
                    if expedition?.status == .active {
                        Button { showAlerts = true } label: { Label("Crew alerts", systemImage: "bell.badge") }
                        if canManage {
                            Button(role: .destructive) { showFinishConfirm = true } label: { Label("Finish expedition", systemImage: "flag.checkered") }
                        }
                    }
                    Button(role: .destructive) { showReport = true } label: {
                        Label(reported ? "Reported" : "Report trip", systemImage: "flag")
                    }
                    .disabled(reported)
                    if isGoing {
                        if isOrganizer && expedition?.crewId == nil && members.count > 1 {
                            // ad hoc: nobody to hand it to automatically — pick who takes over
                            Menu {
                                ForEach(members.filter { $0.person.id != myId }) { m in
                                    Button(m.person.displayName) { leaveAfterHandOver = true; handOverTo = m.person }
                                }
                            } label: { Label("Hand over & leave", systemImage: "rectangle.portrait.and.arrow.right") }
                        } else {
                            Button(role: .destructive) { showLeaveConfirm = true } label: { Label("Leave trip", systemImage: "rectangle.portrait.and.arrow.right") }
                        }
                    }
                    if canManage {
                        Button(role: .destructive) { showDeleteConfirm = true } label: { Label("Delete trip", systemImage: "trash") }
                    }
                } label: {
                    CircleIconButton(icon: "ellipsis", label: "More") {}.glyph
                }
                .accessibilityLabel("More")
            }
        }
        .padding(.horizontal, 16).padding(.top, 8)
        .background(NTColor.pine.opacity(0.0))
    }

    private var totalKm: Double { itinerary.routes.reduce(0) { $0 + $1.distanceKm } }
    private var totalAscent: Int { itinerary.routes.reduce(0) { $0 + $1.ascentM } }

    private func hero(_ e: Expedition) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(e.name).font(NTFont.heading(34, .extraBold)).tracking(-0.9)
            HStack(spacing: 10) {
                Text(e.shortRange).foregroundStyle(NTColor.milk)
                if totalKm > 0 { Text(Units.distance(km: totalKm)).foregroundStyle(NTColor.milk(0.55)) }
                if totalAscent > 0 { Text("↑ \(Units.elevation(m: Double(totalAscent)))").foregroundStyle(NTColor.milk(0.55)) }
                if totalKm == 0 { Text(e.tripType.title.uppercased()).foregroundStyle(NTColor.milk(0.55)) }
                if totalKm == 0 { Text(statusTitle(e.status).uppercased()).foregroundStyle(NTColor.milk(0.55)) }
            }
            .font(NTFont.mono(11, .medium))
            .lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    // MARK: Tabs

    /// Days shown: the trip's own length (pre-created from the dates), anything
    /// already used, and an "unscheduled" bucket only when something is in it.
    private func itineraryTab(_ e: Expedition) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            let tripPolls = polls.filter { $0.dayIndex == nil }
            if !tripPolls.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(String(localized: "TRIP POLLS")).font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.accent)
                        .padding(.horizontal, 4)
                    ForEach(tripPolls) { poll in pollCard(poll) }
                }
            }
            ForEach(dayOptions, id: \.self) { d in dayBlock(d, in: e) }
            if hasUnscheduled { dayBlock(nil, in: e) }
        }
    }

    private var hasUnscheduled: Bool {
        itinerary.routes.contains { $0.dayIndex == nil } || itinerary.stops.contains { $0.dayIndex == nil }
    }

    private func dayBlock(_ d: Int?, in e: Expedition) -> some View {
        let routes = itinerary.routes.filter { $0.dayIndex == d }.sorted { $0.position < $1.position }
        let stops = itinerary.stops.filter { $0.dayIndex == d }.sorted { $0.position < $1.position }
        let km = routes.reduce(0) { $0 + $1.distanceKm }
        let up = routes.reduce(0) { $0 + $1.ascentM }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(dayTitle(d, in: e)).font(NTFont.mono(11, .semibold)).foregroundStyle(NTColor.accent)
                Spacer()
                if km > 0 {
                    Text("\(Units.distance(km: km)) · ↑ \(Units.elevation(m: Double(up)))").font(NTFont.mono(11, .medium)).foregroundStyle(NTColor.milk(0.55))
                }
            }
            .padding(.horizontal, 4)

            ForEach(polls.filter { d != nil && $0.dayIndex == d && !($0.isClosed && $0.winner != nil && $0.kind == .route) }) { poll in
                pollCard(poll)
            }

            if routes.isEmpty && stops.isEmpty {
                Button { addRouteDay = DayTarget(day: d) } label: {
                    Text("NOTHING PLANNED · TAP TO ADD")
                        .font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.55))
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(NTColor.pineLine, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                }
                .buttonStyle(.plain)
            } else {
                VStack(spacing: 0) {
                    let rows: [AnyView] = routes.map { AnyView(routeRow($0)) } + stops.map { AnyView(stopRow($0)) }
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        if i > 0 { Rectangle().fill(NTColor.pineLine).frame(height: 1) }
                        row
                    }
                }
                .crewCard()
                HStack(spacing: 10) {
                    Button { addRouteDay = DayTarget(day: d) } label: { addChip("Route") }.buttonStyle(.plain)
                    Button { addStopDay = DayTarget(day: d) } label: { addChip("Stop") }.buttonStyle(.plain)
                    if e.crewId != nil, d != nil {
                        Button { newPollDay = DayTarget(day: d) } label: { addChip("Poll") }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func pollCard(_ poll: Poll) -> some View {
        EmbeddedPollCard(poll: poll, myId: myId, people: Dictionary(members.map { ($0.person.id, $0.person) }, uniquingKeysWith: { a, _ in a }),
                         onVote: { option in
                             Task {
                                 do { try await CrewLiveRepository.shared.vote(pollId: poll.id, optionId: option.id) }
                                 catch { errorMessage = error.localizedDescription }
                                 await load()
                             }
                         }, onOpen: { openPoll = poll })
    }

    private func dayTitle(_ d: Int?, in e: Expedition) -> String {
        guard let d else { return String(localized: "UNSCHEDULED") }
        var title = String(localized: "DAY \(d)")
        if let date = e.date(ofDay: d) {
            let f = DateFormatter(); f.timeZone = TimeZone(identifier: "UTC"); f.setLocalizedDateFormatFromTemplate("EEE d MMM")
            title += " · " + f.string(from: date).uppercased()
        }
        return title
    }

    private func addChip(_ title: LocalizedStringKey) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "plus").font(.system(size: 13, weight: .semibold))
            Text(title).font(NTFont.body(14, .semibold))
        }
        .frame(maxWidth: .infinity).frame(height: 48)
        .background(Capsule().fill(NTColor.pine))
        .overlay(Capsule().stroke(NTColor.pineLine, lineWidth: 1))
    }

    private func routeRow(_ item: ExpeditionRouteItem) -> some View {
        HStack(spacing: 12) {
            Button { open(item) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(NTColor.sage)
                        .frame(width: 40, height: 40)
                        .background(NTColor.sage.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title.replacingOccurrences(of: "\n", with: " ")).font(NTFont.body(15, .semibold)).lineLimit(1)
                        Text(routeMeta(item)).font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.55)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let d = item.difficulty { StatusChip(text: d.rawValue, color: d.color) }
                }
            }
            .buttonStyle(.plain)
            itemMenu(
                up: { itinerary.moveRoute(item.id, by: -1); persist() },
                down: { itinerary.moveRoute(item.id, by: 1); persist() },
                day: { itinerary.setDay(routeID: item.id, day: $0); persist() },
                remove: { run { try await CrewRepository.shared.removeRoute(itemId: item.id) } })
        }
        .padding(.leading, 12).padding(.trailing, 2).padding(.vertical, 10)
    }

    private func routeMeta(_ item: ExpeditionRouteItem) -> String {
        var parts = [Units.distance(km: item.distanceKm)]
        if item.ascentM > 0 { parts.append("↑ \(Units.elevation(m: Double(item.ascentM)))") }
        return parts.joined(separator: " · ")
    }

    private func stopRow(_ stop: ExpeditionStop) -> some View {
        let coordinate = stop.lat.flatMap { lat in stop.lng.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
        return HStack(spacing: 12) {
            Button { if let coordinate { openInMaps(coordinate, name: stop.title) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: stop.kind.icon).font(.system(size: 15)).foregroundStyle(NTColor.milk(0.85))
                        .frame(width: 40, height: 40)
                        .background(NTColor.pine, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(NTColor.pineLine, lineWidth: 1))
                        .overlay(alignment: .bottomTrailing) {
                            if coordinate != nil {
                                Image(systemName: "mappin.circle.fill").font(.system(size: 13)).foregroundStyle(NTColor.accent)
                                    .background(Circle().fill(NTColor.pineElevated)).offset(x: 4, y: 4)
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(stop.title).font(NTFont.body(15, .semibold)).lineLimit(1)
                        Text((stop.kind.title + (stop.notes?.isEmpty == false ? " · \(stop.notes!)" : "")).uppercased())
                            .font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.55)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(coordinate == nil)
            .accessibilityHint(coordinate == nil ? Text("") : Text("Opens it in Maps"))
            itemMenu(
                up: { itinerary.moveStop(stop.id, by: -1); persist() },
                down: { itinerary.moveStop(stop.id, by: 1); persist() },
                day: { itinerary.setDay(stopID: stop.id, day: $0); persist() },
                maps: coordinate.map { c in { openInMaps(c, name: stop.title) } },
                remove: { run { try await CrewRepository.shared.removeStop(itemId: stop.id) } })
        }
        .padding(.leading, 12).padding(.trailing, 2).padding(.vertical, 10)
    }

    private func openInMaps(_ c: CLLocationCoordinate2D, name: String) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: c))
        item.name = name
        item.openInMaps()
    }

    private func itemMenu(up: @escaping () -> Void, down: @escaping () -> Void,
                          day: @escaping (Int?) -> Void, maps: (() -> Void)? = nil, remove: @escaping () -> Void) -> some View {
        Menu {
            if let maps { Button(action: maps) { Label("Open in Maps", systemImage: "map") } }
            Button(action: up) { Label("Move up", systemImage: "arrow.up") }
            Button(action: down) { Label("Move down", systemImage: "arrow.down") }
            Menu("Move to day") {
                Button("Unscheduled") { day(nil) }
                ForEach(dayOptions, id: \.self) { d in Button("Day \(d)") { day(d) } }
            }
            Button(role: .destructive, action: remove) { Label("Remove", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(NTColor.milk(0.6)).frame(width: 44, height: 44)
        }
        .accessibilityLabel("More")
    }

    private var membersTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                MonoLabel("Going · \(members.count)")
                Spacer()
                MonoLabel("Role")
            }
            .padding(.horizontal, 4)
            VStack(spacing: 0) {
                ForEach(Array(members.enumerated()), id: \.element.id) { i, m in
                    if i > 0 { Rectangle().fill(NTColor.pineLine).frame(height: 1) }
                    HStack(spacing: 12) {
                        Button { openProfile = ProfileTarget(id: m.person.id) } label: {
                            HStack(spacing: 12) {
                                PersonAvatar(person: m.person, size: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.person.displayName).font(NTFont.body(15, .semibold)).lineLimit(1)
                                    Text(m.person.id == myId ? String(localized: "You") : "@\(m.person.username)")
                                        .font(NTFont.body(12.5)).foregroundStyle(NTColor.milk(0.55)).lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(Text("Opens their profile"))
                        let lead = m.person.id == expedition?.organizerId
                        HStack(spacing: 4) {
                            if lead { Image(systemName: "crown.fill").font(.system(size: 8, weight: .bold)) }
                            Text((m.role == .organizer ? String(localized: "Organizer") : String(localized: "Member")).uppercased())
                        }
                            .font(NTFont.mono(9.5, .semibold)).tracking(0.4)
                            .foregroundStyle(m.role == .organizer ? NTColor.accent : NTColor.milk(0.6))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .overlay(Capsule().stroke(m.role == .organizer ? NTColor.accent : NTColor.pineLine, lineWidth: 1))
                        if m.person.id != myId {
                            Menu {
                                if canManage {
                                    if m.role == .member {
                                        Button { run { try await CrewRepository.shared.setExpeditionMemberRole(expeditionId: expeditionId, userId: m.person.id, role: .organizer) } } label: {
                                            Label("Make organizer", systemImage: "star")
                                        }
                                    } else if !lead {
                                        Button { run { try await CrewRepository.shared.setExpeditionMemberRole(expeditionId: expeditionId, userId: m.person.id, role: .member) } } label: {
                                            Label("Make member", systemImage: "person")
                                        }
                                    }
                                    if !lead {
                                        Button { handOverTo = m.person } label: { Label("Hand over the trip", systemImage: "crown") }
                                    }
                                    Divider()
                                }
                                Button(role: .destructive) { reportUser = m.person } label: { Label("Report user", systemImage: "flag") }
                                Button(role: .destructive) { blockUser = m.person } label: { Label("Block user", systemImage: "hand.raised") }
                            } label: {
                                Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(NTColor.milk(0.6)).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("More")
                        }
                    }
                    .padding(.leading, 12).padding(.trailing, 2).padding(.vertical, 8)
                }
            }
            .crewCard()
            Text("Organizers run the trip and can hand it over. Tap someone to see their profile; report or block from their row.")
                .font(NTFont.body(12.5)).foregroundStyle(NTColor.milk(0.55)).padding(.horizontal, 4)
        }
    }

    // MARK: Trip day

    @ViewBuilder
    private func bottomBar(_ e: Expedition) -> some View {
        let empty = itinerary.routes.isEmpty && itinerary.stops.isEmpty
        VStack(spacing: 10) {
            switch e.status {
            case .planning where !isGoing, .active where !isGoing:
                // In the crew but not going: the live map and sharing are only for people going.
                NTAccentButton(title: isJoining ? "Joining…" : "I'm going", icon: "person.badge.plus") { join() }
                    .disabled(isJoining)
            case .active:
                NTAccentButton(title: "Open live map", icon: "location.fill") { showLive = true }
            case .planning where !canManage && tab != .members && e.isTripDay:
                NTAccentButton(title: "Ready check", icon: "checkmark.circle") { showLobby = true }
            case .planning where canManage && tab != .members:
                if empty && tab == .itinerary {
                    NTAccentButton(title: "Add first route", icon: "plus") { addRouteDay = DayTarget(day: 1) }
                } else {
                    NTAccentButton(title: "Start expedition", icon: "play.fill") { showLobby = true }
                }
            default:
                if empty && tab == .itinerary && e.status == .planning {
                    NTAccentButton(title: "Add first route", icon: "plus") { addRouteDay = DayTarget(day: 1) }
                }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    // MARK: Helpers

    private func join() {
        isJoining = true
        Task {
            do {
                try await CrewLiveRepository.shared.joinExpedition(id: expeditionId)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch { errorMessage = error.localizedDescription }
            await load()
            isJoining = false
        }
    }

    private func statusTitle(_ s: ExpeditionStatus) -> String {
        switch s {
        case .planning: return String(localized: "Planning")
        case .active: return String(localized: "Active")
        case .completed: return String(localized: "Completed")
        case .cancelled: return String(localized: "Cancelled")
        }
    }

    private func load() async {
        myId = try? await RouteRepository.shared.ensureSession()
        async let e = try? CrewRepository.shared.fetchExpedition(id: expeditionId)
        async let i = try? CrewRepository.shared.fetchItinerary(expeditionId: expeditionId)
        async let m = try? CrewRepository.shared.fetchExpeditionMembers(expeditionId: expeditionId)
        let (exp, itin, mem) = await (e, i, m)
        expedition = exp
        itinerary = itin ?? itinerary
        members = mem ?? members
        if let crewId = exp?.crewId, let me = myId,
           let roster = try? await CrewRepository.shared.fetchCrewMembers(crewId: crewId) {
            crewRole = roster.first { $0.person.id == me }?.role
            crewSize = roster.count
        }
        if let crewId = exp?.crewId {
            polls = ((try? await CrewLiveRepository.shared.fetchPolls(crewId: crewId, expeditionId: expeditionId)) ?? polls)
        }
        isLoading = false
    }

    private func run(_ work: @escaping () async throws -> Void, then: (() -> Void)? = nil) {
        Task {
            do {
                try await work()
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if let then { then() } else { await load() }
            } catch {
                errorMessage = error.localizedDescription
                await load()
            }
        }
    }

    /// Saves the local reorder; reloads from the server on failure.
    private func persist() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let snapshot = itinerary
        run({ try await CrewRepository.shared.reorder(expeditionId: expeditionId, itinerary: snapshot) }, then: {})
    }

    private func open(_ item: ExpeditionRouteItem) {
        Task {
            if let dto = try? await RouteRepository.shared.fetchRouteDTO(id: item.routeId.uuidString) {
                openRoute = dto.toRoute()
            } else {
                errorMessage = String(localized: "That route isn't available anymore.")
            }
        }
    }
}
