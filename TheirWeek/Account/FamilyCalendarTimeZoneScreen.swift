import SwiftUI

struct FamilyCalendarTimeZoneScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String
    @State private var original: String
    @State private var search = ""
    @State private var searching = false
    @State private var saving = false
    @State private var saveError: String?
    private let family: String
    private let account: String
    private let zones: [String]

    init(zone: String, family: String, account: String) {
        self.family = family
        self.account = account
        _selected = State(initialValue: zone)
        _original = State(initialValue: zone)
        zones = Set(TimeZone.knownTimeZoneIdentifiers + [zone, "UTC"]).sorted()
    }

    private var filteredZones: [String] {
        guard !search.trimmed.isEmpty else { return zones }
        let query = search.trimmed.replacingOccurrences(of: " ", with: "_")
        return zones.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Current zone", value: original)
                if selected != original { LabeledContent("New zone", value: selected) }
                if let saveError { Text(saveError) }
            } footer: {
                Text("New schedules use this zone. Agreed rotations keep their saved time zone.")
            }
            Section {
                ForEach(filteredZones, id: \.self) { identifier in
                    Button {
                        selected = identifier
                        saveError = nil
                        searching = false
                    } label: {
                        HStack {
                            Text(identifier.replacingOccurrences(of: "_", with: " "))
                            Spacer()
                            if selected == identifier {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(selected == identifier ? .isSelected : [])
                }
            }
        }
        .searchable(text: $search, isPresented: $searching, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search city or region")
        .navigationTitle("Calendar time zone")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(saving)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(saving || selected == original)
            }
        }
    }

    private func save() {
        guard selected != original, !saving else { return }
        saving = true
        saveError = nil
        Task {
            defer { saving = false }
            do {
                try await store.updateFamilyTimeZone(selected, expecting: original, family: family, account: account)
                if store.accountID == account, store.familyID == family { dismiss() }
            } catch {
                guard store.accountID == account, store.familyID == family else { return }
                await store.refresh()
                guard store.accountID == account, store.familyID == family else { return }
                if let updated = store.memberships.first(where: { $0.familyID == family })?.zone { original = updated }
                saveError = error.localizedDescription
                AccessibilityNotification.Announcement(error.localizedDescription).post()
            }
        }
    }
}
