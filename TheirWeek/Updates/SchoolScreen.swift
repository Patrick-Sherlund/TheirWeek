import SwiftUI

struct SchoolScreen: View {
    @Environment(AppStore.self) private var store
    @State private var deleting: FamilyRecord?
    @State private var childID = ""
    @State private var composing = false
    @State private var editingFocus = false
    private var child: CustodySetupChild? { store.updateChildren.first { $0.id == childID } ?? store.updateChildren.first }
    private var focus: FamilyRecord? {
        store.records.filter { $0.kind == "focus" && $0.payload["childID"] == child?.id }.max { $0.createdAt < $1.createdAt }
    }
    private var updates: [FamilyRecord] {
        store.records.filter { $0.kind == "school" && $0.payload["childID"] == child?.id }.sorted {
            let a = $0.payload["week"] ?? "", b = $1.payload["week"] ?? ""
            return a == b ? $0.createdAt > $1.createdAt : a > b
        }
    }
    var body: some View {
        List {
            PendingUpdateSection(kind: "school")
            if store.role != "parent" {
                ContentUnavailableView("Parents only", systemImage: "lock")
            } else if let child {
                if store.updateChildren.count > 1 {
                    Picker("Child", selection: $childID) { ForEach(store.updateChildren) { Text($0.pickerName(in: store.updateChildren)).tag($0.id) } }
                        .onAppear { if childID.isEmpty { childID = child.id } }
                }
                Section("Current focus · " + child.firstName) {
                    if let value = focus?.payload["focus"], !value.isEmpty {
                        Text(value).font(.title3.weight(.semibold))
                    }
                    Button(focus == nil ? "Set learning focus" : "Edit focus") { editingFocus = true }
                }
                Section("Weekly updates") {
                    if updates.isEmpty {
                        Button("Add update", systemImage: "plus") { composing = true }
                            .buttonStyle(PrimaryAction(.compact))
                    }
                    ForEach(updates) { update in
                        VStack(alignment: .leading, spacing: 6) {
                            if let week = UpdateDay.parse(update.payload["week"]) {
                                Text("Week of " + week.formatted(date: .abbreviated, time: .omitted)).font(.headline)
                            }
                            if let value = update.payload["focus"], !value.isEmpty {
                                Text(value).font(.subheadline.weight(.semibold))
                            }
                            Text(update.payload["observation"] ?? "")
                            if let next = update.payload["next"], !next.isEmpty {
                                Text("Next step: " + next).font(.callout)
                            }
                            UpdateAuthorByline(record: update)
                            if update.payload["assetID"] != nil {
                                FamilyPicture(record: update, size: .preview).frame(maxHeight: 230)
                            }
                        }.padding(.vertical, 4)
                        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { deleting = update } }
                    }
                    if store.familyID != nil && store.hasMore("school") {
                        Button("Load earlier updates") { Task { await store.loadMore("school") } }
                    }
                }
            } else {
                NavigationLink("Add a child to start weekly updates") {
                    Form { ChildProfiles() }.navigationTitle("Children")
                }
            }
        }
        .confirmRemovingUpdate($deleting)
        .navigationTitle("School")
        .toolbar {
            if store.role == "parent", child != nil, !updates.isEmpty {
                ToolbarItem(placement: .primaryAction) { Button("Add update", systemImage: "plus") { composing = true } }
            }
        }
        .sheet(isPresented: $editingFocus) { if let child { FocusEditor(child: child, existing: focus) } }
        .sheet(isPresented: $composing) { if let child { SchoolEditor(child: child, focus: focus?.payload["focus"] ?? "") } }
    }
}

private struct FocusEditor: View {
    @Environment(AppStore.self) private var store
    @FocusState private var typing: Bool
    var child: CustodySetupChild
    @State private var focus: String
    @State private var record: FamilyRecord
    init(child: CustodySetupChild, existing: FamilyRecord?) {
        self.child = child
        _focus = State(initialValue: existing?.payload["focus"] ?? "")
        _record = State(initialValue: existing ?? FamilyRecord(kind: "focus", payload: [:]))
    }
    var body: some View {
        UpdateEditForm(title: "Learning focus", valid: !focus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, submit: {
            guard store.role == "parent" else { throw PhotoFailure.sessionChanged }
            var updated = record
            updated.payload = ["childID": child.id, "child": child.fullName, "focus": focus]
            try await store.save(updated)
        }, finishTyping: typing ? { typing = false } : nil) {
            Section(child.firstName) {
                WeekInput("What are they working on?", focus: $typing) {
                    TextField("", text: $focus, axis: .vertical)
                        .lineLimit(1...5).focused($typing)
                        .accessibilityIdentifier("school-focus")
                }
                .keepUpdateInputVisible("school-focus", focused: typing)
            }
        }
    }
}

private struct SchoolEditor: View {
    private enum Field { case observation, next }
    @FocusState private var field: Field?
    @Environment(AppStore.self) private var store
    let child: CustodySetupChild
    let focus: String
    @State private var record = FamilyRecord(kind: "school", payload: [:])
    @State private var date = Date.now
    @State private var observation = ""
    @State private var next = ""
    @State private var picture: PreparedPicture?
    @State private var loading = false
    var body: some View {
        UpdateEditForm(title: "Weekly update", valid: !observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !loading,
                       submit: save, nextField: field == .observation ? { field = .next } : nil, finishTyping: field == nil ? nil : { field = nil }) {
            Section(child.firstName) {
                DatePicker("Date in week", selection: $date, displayedComponents: .date).environment(\.timeZone, store.familyZone)
                    .accessibilityIdentifier("school-week-date")
                if !focus.isEmpty { LabeledContent("Focus", value: focus) }
            }
            Section {
                WeekInput("Observation", focus: $field, equals: .observation) {
                    TextField("", text: $observation, axis: .vertical)
                        .lineLimit(2...7).focused($field, equals: .observation)
                        .accessibilityIdentifier("school-observation")
                }
                .keepUpdateInputVisible("school-observation", focused: field == .observation)
                WeekInput("Next step (optional)", focus: $field, equals: .next) {
                    TextField("", text: $next, axis: .vertical)
                        .lineLimit(1...4).focused($field, equals: .next)
                        .accessibilityIdentifier("school-next-step")
                }
                .keepUpdateInputVisible("school-next-step", focused: field == .next)
            }
            PictureInput(picture: $picture, loading: $loading)
        }.onDisappear { picture?.discard() }
    }
    private func save() async throws {
        let account = store.accountID, family = store.familyID
        guard store.role == "parent" else { throw PhotoFailure.sessionChanged }
        var updated = record
        updated.payload = ["childID": child.id, "child": child.fullName, "focus": focus, "week": FamilyDay(zone: store.familyZone).key(UpdateDay.weekOf(date, zone: store.familyZone)), "observation": observation, "next": next]
        if let picture { updated.payload["assetID"] = picture.id }
        guard store.accountID == account, store.familyID == family, store.role == "parent" else { throw PhotoFailure.sessionChanged }
        try await PendingUpdates.shared.submit(updated, picture: picture, store: store)
    }
}
