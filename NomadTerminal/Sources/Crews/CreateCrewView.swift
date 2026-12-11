import SwiftUI
import PhotosUI

/// New crew (or edit one): a name and an optional cover. `create_crew` makes
/// the crew and the owner's membership in one transaction; the cover is
/// uploaded after, so a failed create never leaves an orphan photo behind.
struct CreateCrewView: View {
    @Environment(\.dismiss) private var dismiss
    /// Set to edit an existing crew's name and cover (managers).
    var editing: Crew? = nil
    var onCreated: (UUID) -> Void

    @State private var name = ""
    @State private var previewId = UUID()
    @State private var pickerItem: PhotosPickerItem?
    @State private var preview: UIImage?
    @State private var coverData: Data?
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var showPaywall = false

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {

                    VStack(alignment: .leading, spacing: 8) {
                        MonoLabel("Crew name")
                        TextField("Weekend Nomads", text: $name)
                            .font(NTFont.body(16, .medium))
                            .padding(.horizontal, 16)
                            .frame(height: 54)
                            .crewCard(radius: 16)
                            .onChange(of: name) { _, new in if new.count > 32 { name = String(new.prefix(32)) } }
                    }

                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        ZStack {
                            CrewCover(id: editing?.id ?? previewId, url: preview == nil ? editing?.coverImageUrl : nil)
                            if let preview {
                                // Overlay on a clear base: the photo's own aspect ratio must never widen the form.
                                Color.clear
                                    .overlay { Image(uiImage: preview).resizable().scaledToFill() }
                                    .clipped()
                            }
                            if preview == nil && editing?.coverImageUrl == nil {
                                VStack(alignment: .leading, spacing: 4) {
                                    Spacer()
                                    Text("PREVIEW").font(NTFont.mono(10, .medium)).foregroundStyle(NTColor.milk(0.6))
                                    Text(trimmed.isEmpty ? String(localized: "Your crew") : trimmed)
                                        .font(NTFont.heading(26, .extraBold)).tracking(-0.6).lineLimit(2)
                                    HStack(spacing: 6) {
                                        Image(systemName: "photo").font(.system(size: 12))
                                        Text("Add a cover (optional)").font(NTFont.body(12.5, .medium))
                                    }.foregroundStyle(NTColor.milk(0.6))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                            } else {
                                Label(editing == nil ? "Change photo" : "Change cover", systemImage: "photo")
                                    .font(NTFont.body(12.5, .semibold)).foregroundStyle(NTColor.milk)
                                    .padding(.horizontal, 12).frame(height: 32)
                                    .background(Capsule().fill(Color.black.opacity(0.45)))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                    .padding(12)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 150)
                        .clipShape(RoundedRectangle(cornerRadius: NTRadius.card, style: .continuous))
                    }

                    if editing == nil {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "lock").foregroundStyle(NTColor.milk(0.7))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Private by default").font(NTFont.body(14, .semibold))
                            Text("Crews never show up in search. People join only with an invite code you share.")
                                .font(NTFont.body(12.5)).foregroundStyle(NTColor.milk(0.6))
                        }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading).crewCard(radius: 16)
                    }

                    if let errorMessage {
                        Text(errorMessage).font(NTFont.body(12.5, .medium)).foregroundStyle(NTColor.hardBright)
                    }

                    NTAccentButton(title: isSaving ? (editing == nil ? "Creating…" : "Saving…") : (editing == nil ? "Create crew" : "Save changes")) { create() }
                        .opacity(trimmed.isEmpty || isSaving ? 0.5 : 1)
                        .disabled(trimmed.isEmpty || isSaving)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(NTColor.pine.ignoresSafeArea())
            .foregroundStyle(NTColor.milk)
            .navigationTitle(editing == nil ? "New crew" : "Edit crew")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(ThemeManager.shared.colorScheme, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .fullScreenCover(isPresented: $showPaywall) {
                PaywallView(initialPlan: .crews, onClose: { showPaywall = false })
            }
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                Task { await loadCover(item) }
            }
        }
        .preferredColorScheme(ThemeManager.shared.colorScheme)
        .onAppear { if let editing, name.isEmpty { name = editing.name } }
    }

    private func loadCover(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            errorMessage = String(localized: "Couldn't load that photo.")
            return
        }
        let small = image.resized(maxDimension: 1600)
        preview = small
        coverData = small.jpegData(compressionQuality: 0.8)
        errorMessage = nil
    }

    private func create() {
        isSaving = true
        errorMessage = nil
        Task {
            do {
                let id: UUID
                if let editing {
                    id = editing.id
                } else {
                    id = try await CrewRepository.shared.createCrew(name: trimmed)
                }
                // Cover after the crew exists: a failed create never uploads a photo for nothing.
                var coverURL: String?
                if let coverData { coverURL = try? await RouteRepository.shared.uploadCoverImage(coverData) }
                if editing != nil || coverURL != nil {
                    try await CrewRepository.shared.updateCrew(id: id, name: trimmed, coverURL: coverURL)
                }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
                onCreated(id)
            } catch let error as CrewRepository.CrewError where error == .crewLimit && !SubscriptionManager.shared.isCrewsPro {
                // The free plan owns one crew: more is what Crews Pro is for.
                showPaywall = true
            } catch {
                errorMessage = error.userMessage
            }
            isSaving = false
        }
    }
}
