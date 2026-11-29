import SwiftUI
import MapKit

/// A non-route stop for the itinerary: stay, food, activity or place.
struct AddStopSheet: View {
    @Environment(\.dismiss) private var dismiss
    let expeditionId: UUID
    let dayOptions: [Int]
    var initialDay: Int? = nil
    var onAdded: () -> Void

    @State private var kind: StopKind = .accommodation
    @State private var title = ""
    @State private var notes = ""
    @State private var day: Int?
    @State private var didSetDay = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    // Where the stop is: optional, from Apple Maps search or my current position.
    @State private var searcher = PlaceSearcher()
    @State private var placeQuery = ""
    @State private var place: PickedPlace?
    @State private var waitingForMyLocation = false

    struct PickedPlace: Equatable {
        let name: String
        let detail: String
        let coordinate: CLLocationCoordinate2D
        static func == (a: Self, b: Self) -> Bool {
            a.name == b.name && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate.longitude
        }
    }

    private let noteLimit = 280

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    MonoLabel("Type")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                        ForEach(StopKind.allCases) { k in
                            Button { kind = k } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: k.icon).font(.system(size: 17))
                                    Text(k.title).font(NTFont.body(14.5, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 16)
                                .frame(maxWidth: .infinity).frame(height: 62)
                                .foregroundStyle(kind == k ? NTColor.pine : NTColor.milk(0.85))
                                .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(kind == k ? NTColor.milk : NTColor.pineRaised))
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(kind == k ? Color.clear : NTColor.pineLine, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    TextField("Name", text: $title)
                        .font(NTFont.body(16, .medium))
                        .padding(.horizontal, 16).frame(height: 54)
                        .crewCard(radius: 16)
                        .onChange(of: title) { _, new in if new.count > 120 { title = String(new.prefix(120)) } }

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            MonoLabel("Note · optional")
                            Spacer()
                            Text("\(notes.count)/\(noteLimit)").font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.55))
                        }
                        TextField("Refill at the lake outlet…", text: $notes, axis: .vertical)
                            .font(NTFont.body(15, .regular))
                            .lineLimit(3...6)
                            .padding(16)
                            .crewCard(radius: 16)
                            .onChange(of: notes) { _, new in if new.count > noteLimit { notes = String(new.prefix(noteLimit)) } }
                    }

                    locationSection

                    Picker("Day", selection: $day) {
                        Text("Unscheduled").tag(Int?.none)
                        ForEach(dayOptions, id: \.self) { Text("Day \($0)").tag(Int?.some($0)) }
                    }
                    .pickerStyle(.menu).tint(NTColor.accent)

                    if let errorMessage {
                        Text(errorMessage).font(NTFont.body(12.5, .medium)).foregroundStyle(NTColor.hardBright)
                    }

                    NTAccentButton(title: isSaving ? "Adding…" : (day.map { "Add to Day \($0)" } ?? "Add stop")) { add() }
                        .opacity(trimmed.isEmpty || isSaving ? 0.5 : 1)
                        .disabled(trimmed.isEmpty || isSaving)
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(NTColor.pine.ignoresSafeArea())
            .foregroundStyle(NTColor.milk)
            .navigationTitle("Add stop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(ThemeManager.shared.colorScheme, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .preferredColorScheme(ThemeManager.shared.colorScheme)
        .onAppear { if !didSetDay { day = initialDay; didSetDay = true } }
        .task(id: placeQuery) {
            guard place == nil, !placeQuery.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await searcher.search(query: placeQuery)
        }
        .onChange(of: searcher.locationUpdateCount) { _, _ in
            guard waitingForMyLocation, let loc = searcher.currentLocation else { return }
            waitingForMyLocation = false
            withAnimation(NTMotion.spring) {
                place = PickedPlace(name: String(localized: "My location"),
                                    detail: String(format: "%.4f°, %.4f°", loc.coordinate.latitude, loc.coordinate.longitude),
                                    coordinate: loc.coordinate)
            }
        }
    }

    // MARK: Location

    @ViewBuilder private var locationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonoLabel("Location · optional")
            if let place {
                HStack(spacing: 12) {
                    Image(systemName: "mappin.circle.fill").font(.system(size: 22)).foregroundStyle(NTColor.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.name).font(NTFont.body(15, .semibold)).lineLimit(1)
                        Text(place.detail).font(NTFont.mono(10.5, .medium)).foregroundStyle(NTColor.milk(0.55)).lineLimit(1)
                    }
                    Spacer()
                    Button { withAnimation(NTMotion.spring) { self.place = nil; placeQuery = "" } } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NTColor.milk(0.6)).frame(width: 36, height: 36)
                    }.buttonStyle(.plain).accessibilityLabel("Remove location")
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .crewCard(radius: 16)
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(NTColor.milk(0.55))
                    TextField("Search a place", text: $placeQuery)
                        .font(NTFont.body(15.5)).autocorrectionDisabled()
                    if searcher.isSearching { ProgressView().tint(NTColor.milk).scaleEffect(0.8) }
                }
                .padding(.horizontal, 16).frame(height: 50)
                .crewCard(radius: 16)

                if !placeQuery.isEmpty && !searcher.results.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(searcher.results.prefix(5).enumerated()), id: \.offset) { i, item in
                            if i > 0 { Rectangle().fill(NTColor.pineLine).frame(height: 1) }
                            Button { pick(item) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "mappin").foregroundStyle(NTColor.milk(0.6)).frame(width: 20)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name ?? "—").font(NTFont.body(14.5, .semibold)).lineLimit(1)
                                        Text(address(item)).font(NTFont.body(12)).foregroundStyle(NTColor.milk(0.55)).lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .crewCard(radius: 16)
                }

                Button {
                    waitingForMyLocation = true
                    searcher.requestLocation()
                } label: {
                    Label(waitingForMyLocation ? "Finding you…" : "Use my location", systemImage: "location.fill")
                        .font(NTFont.body(14, .semibold)).foregroundStyle(NTColor.milk(0.85))
                }
                .buttonStyle(.plain).padding(.leading, 4)
                if searcher.authorizationDenied && waitingForMyLocation {
                    Text("Location access is off for Nomad.").font(NTFont.body(12)).foregroundStyle(NTColor.hardBright)
                }
            }
        }
    }

    private func pick(_ item: MKMapItem) {
        let name = item.name ?? placeQuery
        withAnimation(NTMotion.spring) {
            place = PickedPlace(name: name, detail: address(item), coordinate: item.placemark.coordinate)
        }
        if trimmed.isEmpty { title = String(name.prefix(120)) }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func address(_ item: MKMapItem) -> String {
        let p = item.placemark
        return [p.thoroughfare, p.locality, p.country].compactMap { $0 }.joined(separator: ", ")
    }

    private func add() {
        isSaving = true
        errorMessage = nil
        Task {
            do {
                let n = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                try await CrewRepository.shared.addStop(expeditionId: expeditionId, kind: kind, title: trimmed,
                                                        notes: n.isEmpty ? nil : n,
                                                        lat: place?.coordinate.latitude, lng: place?.coordinate.longitude, day: day)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
                onAdded()
            } catch {
                errorMessage = error.localizedDescription
            }
            isSaving = false
        }
    }
}
