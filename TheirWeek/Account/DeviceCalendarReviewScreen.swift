import SwiftUI

extension AppStore {
    // A change to the audience invalidates an open confirmation, even in the same family.
    var deviceReviewScope: String? {
        guard signedIn, online, familyResolution == .ready, role == "parent",
              let familyID, pendingCode.isEmpty, pendingRequests.isEmpty,
              members.contains(where: { $0.id == accountID && $0.familyID == familyID && $0.role == "parent" })
        else { return nil }
        let audience = members.map { [$0.id, $0.role, $0.displayName, $0.familyName].joined(separator: "/") }.sorted()
        return ([accountID, familyID, String(deviceCalendarSessionGeneration)] + audience).joined(separator: "|")
    }
}

private struct DeviceReviewPresentation: Identifiable {
    let id: String
    let review: DeviceCalendarReview
}

struct DeviceCalendarReviewLink: View {
    @Environment(AppStore.self) private var store
    @State private var presentation: DeviceReviewPresentation?
    @State private var failure: String?

    var body: some View {
        Button("Review records from this iPhone") {
            do {
                guard let scope = store.deviceReviewScope, let review = try store.deviceCalendarReview() else {
                    failure = "Reconnect to this family to review your records."
                    return
                }
                presentation = DeviceReviewPresentation(id: scope, review: review)
            } catch { failure = error.localizedDescription }
        }
        .accessibilityIdentifier("device-calendar-settings")
        .onChange(of: store.deviceReviewScope) {
            presentation = nil
            failure = nil
        }
        .alert("Records on this iPhone", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
        .sheet(item: $presentation) { offer in
            if store.deviceReviewScope == offer.id {
                DeviceCalendarReviewScreen(review: offer.review)
            }
        }
    }
}

private struct DeviceCalendarReviewScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var review: DeviceCalendarReview
    @State private var selected: Set<String> = []
    @State private var confirming = false
    @State private var working = false
    @State private var failure: String?
    @State private var result: String?
    init(review: DeviceCalendarReview) {
        _review = State(initialValue: review)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let result { receipt(result) }
                else { recordList }
            }
            .navigationTitle(result == nil ? "Records on this iPhone" : "Import complete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("device-calendar-close")
                }
            }
            .navigationDestination(isPresented: $confirming) { confirmation }
        }
        .interactiveDismissDisabled(working)
        .onChange(of: failure) { _, message in
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
    }

    private func receipt(_ message: String) -> some View {
        List {
            Section {
                Text(message)
                    .font(.headline)
                    .accessibilityIdentifier("device-calendar-result")
                if review.items.contains(where: { !$0.isImported }) {
                    Button("Review remaining records") {
                        result = nil
                    }
                    .accessibilityIdentifier("device-calendar-remaining")
                }
            } footer: {
                Text("The original records stay on this iPhone.")
            }
        }
    }

    private var recordList: some View {
        List {
            destination
            inventory
            if let failure { Section { Text(failure) } }
        }
    }

    @ViewBuilder private var inventory: some View {
        ForEach(DeviceCalendarKind.reviewOrder, id: \.self) { kind in
            let items = review.items.filter { $0.kind == kind }
            if !items.isEmpty {
                Section("\(kind.sectionTitle) (\(items.count))") {
                    ForEach(items, id: \.id) { item in itemRow(item) }
                }
            }
        }
        if review.items.contains(where: { !$0.isImported && $0.unsupportedReason == nil }) {
            Section {
                Button("Review selected records") {
                    failure = nil
                    confirming = true
                }
                .disabled(selected.isEmpty)
                .accessibilityIdentifier("device-calendar-review-selection")
            } footer: {
                Text("Selecting an event or rotation includes any child profiles it needs. Originals stay on this iPhone. Review them again in Settings under Family.")
            }
        } else {
            Section { Text("The original records stay on this iPhone.") }
        }
    }

    private var destination: some View {
        Section {
            LabeledContent("Signed in as", value: review.accountLabel)
            LabeledContent("Destination family", value: review.familyName)
            LabeledContent("Calendar visible to", value: review.parentNames.formatted(.list(type: .and)))
        } footer: {
            Text("Family parents, including those who join later, can see imported children and events. Viewers and story contributors cannot see them. Contacts and rotations stay private on this iPhone until you choose to invite or share.")
        }
    }

    @ViewBuilder private func itemRow(_ item: DeviceCalendarItem) -> some View {
        let description = VStack(alignment: .leading, spacing: 4) {
            Text(item.title)
            if !item.detail.isEmpty { Text(item.detail).font(.subheadline).foregroundStyle(.secondary) }
            if item.isImported {
                Text("Already imported").font(.footnote).foregroundStyle(.secondary)
            } else if let reason = item.unsupportedReason {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
            }
        }
        if item.isImported || item.unsupportedReason != nil {
            description.accessibilityElement(children: .combine)
        } else {
            let isSelected = selected.contains(item.id)
            Button {
                setSelection(item, enabled: !isSelected)
            } label: {
                HStack {
                    description
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isSelected ? "Selected" : "Not selected")
            .accessibilityIdentifier("device-calendar-item-" + item.id)
        }
    }

    private func setSelection(_ item: DeviceCalendarItem, enabled: Bool) {
        failure = nil
        if enabled {
            selected.insert(item.id)
            for child in review.items where item.requiredChildIDs.contains(child.id) && !child.isImported {
                selected.insert(child.id)
            }
        } else {
            selected.remove(item.id)
            for dependent in review.items where dependent.requiredChildIDs.contains(item.id) {
                selected.remove(dependent.id)
            }
        }
    }

    private var confirmation: some View {
        List {
            destination
            Section("Selected records") {
                ForEach(review.items.filter { selected.contains($0.id) }, id: \.id) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title)
                        if !item.detail.isEmpty { Text(item.detail).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                if working { ProgressView("Importing records…") }
                else {
                    Button("Import \(selected.count) \(selected.count == 1 ? "record" : "records")") {
                        guard !working else { return }
                        working = true
                        Task { await commit() }
                    }
                    .accessibilityIdentifier("device-calendar-confirm")
                }
            } footer: {
                Text("Confirming links this iPhone’s original calendar to this account and family, including the records you leave for later.")
            }
        }
        .navigationTitle("Confirm import")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(working)
    }

    private func commit() async {
        defer { working = false }
        guard let origin = store.deviceReviewScope else { dismiss(); return }
        do {
            try await store.importDeviceCalendar(review, selected: selected)
            guard store.deviceReviewScope == origin else { return }
            let confirmation = "\(selected.count) \(selected.count == 1 ? "record" : "records") imported into \(review.familyName)."
            result = confirmation
            AccessibilityNotification.Announcement(confirmation).post()
        } catch {
            guard store.deviceReviewScope == origin else { return }
            failure = error.localizedDescription
        }
        selectingAgain()
    }

    private func selectingAgain() {
        confirming = false
        selected.removeAll()
        do {
            guard let current = try store.deviceCalendarReview() else { dismiss(); return }
            review = current
        } catch {
            // Do not allow another write from a stale account, destination or inventory.
            store.message = error.localizedDescription
            dismiss()
        }
    }
}

private extension DeviceCalendarKind {
    static var reviewOrder: [Self] { [.child, .event, .contact, .rotation, .other] }
    var sectionTitle: String {
        switch self {
        case .child: "Child profiles"
        case .event: "Calendar events"
        case .contact: "Contacts"
        case .rotation: "Rotations"
        case .other: "Other records"
        }
    }
}
