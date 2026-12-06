import SwiftUI

struct StoriesScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scene
    @State private var composer: StoryForm?
    @State private var detail: FamilyRecord?
    @State private var deleting: FamilyRecord?
    @State private var rows = 20
    private var stories: [FamilyRecord] {
        guard store.role == "parent" || (scene == .active && store.online) else { return [] }
        return store.records.filter { record in
            guard record.kind == "story" else { return false }
            let pending = record.payload["status"] == "pending"
            if store.role == "parent" { return true }
            if pending { return store.role == "contributor" && record.author == store.accountID }
            // Guest responses omit recipient identities. The server returns only visible published rows.
            return record.payload["status"] == "published"
        }.sorted { $0.createdAt > $1.createdAt }
    }
    var body: some View {
        List {
            PendingUpdateSection(kind: "story")
            if !store.online && store.role != "parent" {
                ContentUnavailableView("Connect to see stories", systemImage: "wifi.slash")
            } else if stories.isEmpty {
                ContentUnavailableView {
                    Label(store.role == "viewer" ? "No shared photos yet" : "No stories yet", systemImage: "photo.on.rectangle.angled")
                } actions: {
                    if store.role != "viewer" {
                        Button("Add story") { composer = StoryForm() }
                            .buttonStyle(PrimaryAction(.compact))
                    }
                }
            }
            ForEach(stories.prefix(rows)) { story in
                VStack(alignment: .leading, spacing: 9) {
                    if story.payload["assetID"] != nil {
                        Button {
                            detail = story
                        } label: {
                            FamilyPicture(record: story, size: .preview)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .accessibilityLabel("Open photo")
                        .buttonStyle(.plain)
                    }
                    if let caption = story.payload["caption"], !caption.isEmpty {
                        Text(caption).font(.body)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    UpdateAuthorByline(record: story, date: story.publishedAt ?? story.createdAt)
                    if story.payload["status"] == "pending" {
                        if store.role == "parent" {
                            Button("Review submission") { composer = StoryForm(record: story) }
                                .buttonStyle(.bordered)
                        } else {
                            Text("Awaiting parent review").font(.footnote)
                        }
                    } else if store.role == "parent" {
                        Button {
                            composer = StoryForm(record: story)
                        } label: {
                            Label(story.recipients.isEmpty ? "Parents only" : "Shared with family guests", systemImage: "person.2")
                        }.font(.footnote).buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 6)
                .swipeActions {
                    if store.role == "parent" || (story.payload["status"] == "pending" && story.author == store.accountID) {
                        Button("Remove", systemImage: "trash", role: .destructive) { deleting = story }
                    }
                }
            }
            if stories.count > rows {
                Button("Load earlier stories") { rows += 20 }
            } else if store.familyID != nil && store.hasMore("story") {
                Button("Load earlier stories") {
                    Task { await store.loadMore("story"); rows += 20 }
                }
            }
        }
        .confirmRemovingUpdate($deleting)
        .navigationTitle("Stories")
        .toolbar {
            if store.role != "viewer", !stories.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add story", systemImage: "plus") { composer = StoryForm() }
                }
            }
        }
        .sheet(item: $composer) { StoryEditor(form: $0) }
        .sheet(item: $detail) { entry in
            NavigationStack {
                if let current = stories.first(where: { $0.id == entry.id }) {
                    StoryDetail(record: current)
                } else { ContentUnavailableView("Story unavailable", systemImage: "photo") }
            }
            .modalSheetSurface()
            .modalSheetBackdrop { detail = nil }
        }
        .onChange(of: scene) { _, phase in
            if phase != .active && store.role != "parent" { detail = nil }
        }
        .onChange(of: store.familyID) { _, _ in detail = nil; composer = nil; rows = 20 }
        .onChange(of: store.accountID) { _, _ in detail = nil; composer = nil; rows = 20 }
    }
}

private struct StoryDetail: View {
    @Environment(AppStore.self) private var store
    @State private var report = false
    @State private var blocking = false
    @State private var notice: String?
    @Environment(\.dismiss) private var dismiss
    let record: FamilyRecord
    @State private var scale = 1.0
    @State private var baseScale = 1.0
    var body: some View {
        GeometryReader { viewport in
            ScrollView([.horizontal, .vertical]) {
                FamilyPicture(record: record, size: .full)
                    .frame(width: viewport.size.width * scale, height: viewport.size.height * scale)
            }
            .scrollBounceBehavior(.basedOnSize)
            .simultaneousGesture(MagnifyGesture()
                .onChanged { scale = min(3, max(1, baseScale * $0.magnification)) }
                .onEnded { _ in baseScale = scale })
        }
        .navigationTitle("Photo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if store.signedIn, record.author != store.accountID {
                ToolbarItem(placement: .topBarLeading) {
                    Menu("Story options", systemImage: "ellipsis.circle") {
                        Button("Report story", systemImage: "flag") { report = true }
                        Button("Block author", systemImage: "person.slash", role: .destructive) { blocking = true }
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .sheet(isPresented: $report) {
            StoryReport(record: record) { notice = "Report submitted." }
        }
        .confirmationDialog("Block this family member?", isPresented: $blocking, titleVisibility: .visible) {
            Button("Block author", role: .destructive) {
                Task {
                    do {
                        guard store.familyID == record.familyID else { throw PhotoFailure.sessionChanged }
                        _ = try await store.rpc("block_member", ["p_family_id": record.familyID, "p_user_id": record.author, "p_blocked": true])
                        await store.refresh()
                        dismiss()
                    } catch { notice = error.localizedDescription }
                }
            }
        } message: { Text("Their stories and alerts will be hidden. The agreed calendar stays available.") }
        .alert("Story", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK") { notice = nil }
        } message: { Text(notice ?? "") }
    }
}

private struct StoryReport: View {
    @Environment(AppStore.self) private var store
    let record: FamilyRecord
    var submitted: () -> Void
    @State private var reason = ""
    @FocusState private var typing: Bool
    var body: some View {
        UpdateEditForm(title: "Report story", actionName: "Send", valid: !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && reason.count <= 1000, submit: {
            guard store.familyID == record.familyID else { throw PhotoFailure.sessionChanged }
            _ = try await store.rpc("report_content", ["p_family_id": record.familyID, "p_record_id": record.id, "p_reason": reason])
            submitted()
        }, finishTyping: typing ? { typing = false } : nil) {
            Section {
                WeekInput("Reason for reporting", focus: $typing) {
                    TextField("", text: $reason, axis: .vertical)
                        .lineLimit(3...8).focused($typing)
                        .accessibilityIdentifier("story-report-reason")
                }
                .keepUpdateInputVisible("story-report-reason", focused: typing)
                if reason.count > 1000 { UpdateIssue(message: "Use 1,000 characters or fewer.") }
            }
        }
    }
}

private struct StoryForm: Identifiable {
    let id = UUID()
    let record: FamilyRecord?
    init(record: FamilyRecord? = nil) { self.record = record }
}

private struct StoryEditor: View {
    @Environment(AppStore.self) private var store
    @State private var record: FamilyRecord
    @State private var caption: String
    @State private var audience: Set<String>
    @State private var picture: PreparedPicture?
    @State private var loading = false
    @State private var showGuests = false
    @State private var exclusions: [GuestExclusion] = []
    @State private var exclusionError: String?
    @FocusState private var typing: Bool
    let existing: Bool

    init(form: StoryForm) {
        _record = State(initialValue: form.record ?? FamilyRecord(kind: "story", payload: [:]))
        _caption = State(initialValue: form.record?.payload["caption"] ?? "")
        _audience = State(initialValue: Set(form.record?.recipients ?? []))
        existing = form.record != nil
    }
    private var reviewing: Bool { existing && record.payload["status"] == "pending" }
    private var canExpand: Bool { !existing || reviewing || (record.payload["publisherID"] ?? record.author) == store.accountID }
    private var title: String { reviewing ? "Review story" : existing ? "Story audience" : "Add story" }
    private var submitTitle: String {
        if reviewing { return "Publish" }
        if existing { return "Save" }
        return store.role == "contributor" ? "Submit" : "Post"
    }
    private var noteField: some View {
        WeekInput("Story note (optional)", focus: $typing) {
            TextField("", text: $caption, axis: .vertical)
                .lineLimit(1...5).focused($typing)
                .accessibilityIdentifier("story-note")
        }
        .keepUpdateInputVisible("story-note", focused: typing)
    }
    var body: some View {
        UpdateEditForm(title: title, actionName: submitTitle, valid: !loading && (existing || picture != nil) && (!existing || store.familyID == nil || store.online),
                       submit: save, finishTyping: typing ? { typing = false } : nil) {
            if existing {
                Section {
                    FamilyPicture(record: record, size: .preview).frame(maxHeight: 240)
                    if !reviewing && canExpand {
                        noteField
                    } else if !caption.isEmpty { Text(caption) }
                }
            } else {
                PictureInput(picture: $picture, loading: $loading, required: true)
                Section { noteField }
            }
            if store.role == "parent" {
                Section("Audience") {
                    let guests = store.members.filter { $0.role == "viewer" || $0.role == "contributor" }
                    let eligible = guests.filter { guest in !exclusions.contains { $0.user_id == guest.id } }
                    if guests.isEmpty {
                        Text("Parents only")
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        DisclosureGroup(isExpanded: $showGuests) {
                            if canExpand {
                                Button(audience.isSuperset(of: eligible.map(\.id)) ? "Clear guest selection" : "Select all current guests") {
                                    audience = audience.isSuperset(of: eligible.map(\.id)) ? [] : Set(eligible.map(\.id))
                                }
                            }
                            ForEach(guests) { member in
                                if let veto = exclusions.first(where: { $0.user_id == member.id }) {
                                    if veto.mine {
                                        Button("Clear exclusion for " + member.pickerName(in: guests)) {
                                            Task { await clearExclusion(for: member.id) }
                                        }
                                    } else {
                                        LabeledContent(member.pickerName(in: guests), value: "Excluded by co-parent")
                                    }
                                } else {
                                    Toggle(member.pickerName(in: guests), isOn: Binding(get: { audience.contains(member.id) }, set: { on in
                                        if on { audience.insert(member.id) } else { audience.remove(member.id) }
                                    }))
                                    .disabled(!canExpand && !record.recipients.contains(member.id))
                                }
                            }
                        } label: {
                            Text(audience.isEmpty ? "Parents only" : "Parents and selected guests")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let exclusionError { UpdateIssue(message: exclusionError) }
                    }
                }
            } else {
                Section { Text("The parents will review this picture and choose who can see it.") }
            }
        }
        .task { await loadExclusions() }
        .onDisappear { picture?.discard() }
    }
    private struct GuestExclusion: Decodable { let user_id: String; let mine: Bool }
    private func loadExclusions() async {
        guard existing, !reviewing, store.signedIn, store.role == "parent", store.familyID == record.familyID else { return }
        do {
            let bytes = try await store.rpc("story_exclusions", ["p_family_id": record.familyID, "p_record_id": record.id])
            exclusions = try JSONDecoder().decode([GuestExclusion].self, from: bytes)
            exclusionError = nil
        } catch { exclusionError = error.localizedDescription }
    }
    private func clearExclusion(for user: String) async {
        do {
            guard store.familyID == record.familyID else { throw PhotoFailure.sessionChanged }
            _ = try await store.rpc("clear_story_exclusion", ["p_family_id": record.familyID, "p_record_id": record.id, "p_guest_id": user])
            await loadExclusions()
        } catch { exclusionError = error.localizedDescription }
    }
    private func save() async throws {
        let family = store.familyID, actor = store.accountID, role = store.role
        guard role == "parent" || (!existing && role == "contributor") else { throw PhotoFailure.sessionChanged }
        if existing, !store.records.contains(where: { $0.id == record.id && $0.revision == record.revision }) { throw PhotoFailure.sessionChanged }
        var result = record
        if !existing {
            guard let picture else { throw PhotoFailure.invalid }
            result.payload["assetID"] = picture.id
            result.payload["caption"] = caption
        }
        if role == "parent" {
            if existing && !reviewing && canExpand { result.payload["caption"] = caption }
            result.payload["status"] = "published"
            if !existing || reviewing { result.payload["publisherID"] = actor }
            result.recipients = audience.intersection(store.members.filter { $0.role != "parent" }.map(\.id)).sorted()
        } else {
            result.payload["status"] = "pending"
            result.recipients = []
        }
        guard store.accountID == actor, family == store.familyID, store.role == role else { throw PhotoFailure.sessionChanged }
        if existing { try await store.save(result) }
        else { try await PendingUpdates.shared.submit(result, picture: picture, store: store) }
    }
}
