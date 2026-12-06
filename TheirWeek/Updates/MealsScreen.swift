import SwiftUI

struct MealsScreen: View {
    @Environment(AppStore.self) private var store
    @State private var deleting: FamilyRecord?
    @State private var editor: MealDraft?
    @State private var child: String?
    private var meals: [FamilyRecord] {
        store.records.filter {
            record in
            guard record.kind == "meal" else { return false }
            if let child { return MealDraft.childIDs(record).contains(child) }
            return true
        }.sorted { lhs, rhs in
            let left = lhs.payload["day"] ?? ""
            let right = rhs.payload["day"] ?? ""
            return left == right ? lhs.createdAt > rhs.createdAt : left > right
        }
    }
    var body: some View {
        List {
            PendingUpdateSection(kind: "meal")
            if store.role != "parent" {
                ContentUnavailableView("Parents only", systemImage: "lock")
            } else if store.updateChildren.isEmpty {
                NavigationLink("Add a child to start logging meals") {
                    Form { ChildProfiles() }.navigationTitle("Children")
                }
            } else {
                if store.updateChildren.count > 1 {
                    Picker("Child", selection: $child) {
                        Text("All children").tag(Optional<String>.none)
                        ForEach(store.updateChildren) { Text($0.pickerName(in: store.updateChildren)).tag(Optional($0.id)) }
                    }
                }
                if meals.isEmpty {
                    ContentUnavailableView {
                        Label("No meals yet", systemImage: "fork.knife")
                    } actions: {
                        Button("Add meal") { editor = MealDraft() }
                            .buttonStyle(PrimaryAction(.compact))
                    }
                }
                ForEach(meals) { meal in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(meal.payload["type"] ?? "Meal").font(.subheadline.weight(.semibold))
                        Text(meal.payload["foods"] ?? "").font(.headline)
                        if let note = meal.payload["note"], !note.isEmpty { Text(note) }
                        if meal.payload["assetID"] != nil {
                            FamilyPicture(record: meal, size: .preview).frame(maxHeight: 220)
                        }
                        let details = [MealDraft.childSummary(meal, roster: store.updateChildren), UpdateDay.parse(meal.payload["day"])?
                            .formatted(date: .abbreviated, time: .omitted)]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                        UpdateAuthorByline(record: meal, details: details)
                        Button("Use again", systemImage: "arrow.clockwise") { editor = MealDraft(reusing: meal) }
                            .buttonStyle(.borderless).font(.subheadline)
                    }
                    .padding(.vertical, 5)
                    .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { deleting = meal } }
                }
                if store.familyID != nil && store.hasMore("meal") {
                    Button("Load earlier meals") { Task { await store.loadMore("meal") } }
                }
            }
        }
        .confirmRemovingUpdate($deleting)
        .navigationTitle("Meals")
        .toolbar {
            if store.role == "parent", !store.updateChildren.isEmpty, !meals.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add meal", systemImage: "plus") { editor = MealDraft() }
                }
            }
        }
        .sheet(item: $editor) { MealEditor(draft: $0, selectedChild: child) }
    }
}

private struct MealDraft: Identifiable {
    let id = UUID()
    var record = FamilyRecord(kind: "meal", payload: [:])
    var type = "Lunch"
    var foods = ""
    var children: Set<String> = []
    init() {}
    init(reusing meal: FamilyRecord) {
        type = meal.payload["type"] ?? "Lunch"
        foods = meal.payload["foods"] ?? ""
        children = Self.childIDs(meal)
    }
    static func childIDs(_ record: FamilyRecord) -> Set<String> {
        let value = record.payload["childIDs"] ?? "[]"
        return Set((try? JSONDecoder().decode([String].self, from: Data(value.utf8))) ?? [])
    }

    static func childSummary(_ record: FamilyRecord, roster: [CustodySetupChild]) -> String? {
        let ids = childIDs(record)
        if !ids.isEmpty {
            let names = roster.filter { ids.contains($0.id) }.map(\.firstName)
            return (names + Array(repeating: String(localized: "Child"), count: ids.count - names.count))
                .formatted(.list(type: .and))
        }
        guard let legacy = record.payload["children"], !legacy.trimmed.isEmpty else { return nil }
        if legacy.contains(",") { return String(localized: "Children") }
        return PersonNameInput.givenName(firstName: nil, legacyName: legacy) ?? String(localized: "Child")
    }
}

private struct MealEditor: View {
    private enum Field { case foods, note }
    @FocusState private var field: Field?
    @Environment(AppStore.self) private var store
    @State private var draft: MealDraft
    var selectedChild: String?
    @State private var day = Date.now
    @State private var note = ""
    @State private var picture: PreparedPicture?
    @State private var loading = false
    init(draft: MealDraft, selectedChild: String?) { _draft = State(initialValue: draft); self.selectedChild = selectedChild }

    var body: some View {
        UpdateEditForm(title: "Add meal", valid: !draft.foods.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !loading && !draft.children.isEmpty,
                       submit: save, nextField: field == .foods ? { field = .note } : nil, finishTyping: field == nil ? nil : { field = nil }) {
            Section {
                WeekInput("Foods served", focus: $field, equals: .foods) {
                    TextField("", text: $draft.foods, axis: .vertical)
                        .lineLimit(1...5).focused($field, equals: .foods)
                        .accessibilityIdentifier("meal-foods")
                }
                .keepUpdateInputVisible("meal-foods", focused: field == .foods)
                Picker("Meal", selection: $draft.type) {
                    ForEach(["Breakfast", "Lunch", "Dinner", "Snack"], id: \.self) { Text($0) }
                }
                .accessibilityIdentifier("meal-type")
                DatePicker("Date", selection: $day, displayedComponents: .date).environment(\.timeZone, store.familyZone)
                    .accessibilityIdentifier("meal-day")
                if store.updateChildren.count == 1, let child = store.updateChildren.first {
                    LabeledContent("Child", value: child.firstName)
                }
            }
            if store.updateChildren.count > 1 {
                Section("Children") {
                    ForEach(store.updateChildren) { child in
                        Toggle(child.pickerName(in: store.updateChildren), isOn: Binding(get: { draft.children.contains(child.id) }, set: { selected in
                            if selected { draft.children.insert(child.id) } else { draft.children.remove(child.id) }
                        }))
                    }
                }
            }
            Section {
                WeekInput("Meal note (optional)", focus: $field, equals: .note) {
                    TextField("", text: $note, axis: .vertical)
                        .lineLimit(1...5).focused($field, equals: .note)
                        .accessibilityIdentifier("meal-note")
                }
                .keepUpdateInputVisible("meal-note", focused: field == .note)
            }
            PictureInput(picture: $picture, loading: $loading)
        }
        .onAppear {
            if draft.children.isEmpty, let id = selectedChild ?? store.updateChildren.first?.id { draft.children.insert(id) }
        }
        .onDisappear { picture?.discard() }
    }
    private func save() async throws {
        let account = store.accountID
        let family = store.familyID
        guard store.role == "parent" else { throw PhotoFailure.sessionChanged }
        let children = store.updateChildren.filter { draft.children.contains($0.id) }
        var record = draft.record
        record.payload = ["foods": draft.foods.trimmingCharacters(in: .whitespacesAndNewlines), "type": draft.type, "day": FamilyDay(zone: store.familyZone).key(day), "note": note,
                          "children": children.map(\.fullName).joined(separator: ", "),
                          "childIDs": String(decoding: try JSONEncoder().encode(children.map(\.id)), as: UTF8.self)]
        if let picture { record.payload["assetID"] = picture.id }
        guard store.accountID == account, store.familyID == family, store.role == "parent" else { throw PhotoFailure.sessionChanged }
        try await PendingUpdates.shared.submit(record, picture: picture, store: store)
    }
}
