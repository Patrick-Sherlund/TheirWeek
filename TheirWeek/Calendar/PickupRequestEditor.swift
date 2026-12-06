import SwiftUI

struct PickupRequestEditor: View {
    let childIDs: [String]
    let counter: FamilyRecord?
    let back: () -> Void
    let onSent: (FamilyRecord) -> Void
    @Environment(AppStore.self) private var store
    @State private var request: FamilyRecord
    @State private var date: Date
    @State private var time: Date
    @State private var caregiver = ""
    @State private var location = ""
    @State private var initialized = false
    @State private var saving = false
    @State private var error: String?
    @FocusState private var editingLocation: Bool

    init(childIDs: [String], date: Date, counter: FamilyRecord?, back: @escaping () -> Void,
         onSent: @escaping (FamilyRecord) -> Void) {
        self.childIDs = childIDs
        self.counter = counter
        self.back = back
        self.onSent = onSent
        _date = State(initialValue: date)
        _time = State(initialValue: .now)
        _request = State(initialValue: counter ?? FamilyRecord(kind: "proposal", payload: [:]))
    }

    private var day: FamilyDay { FamilyDay(zone: store.familyZone) }
    private var children: [FamilyRecord] { store.children.filter { childIDs.contains($0.id) } }
    private var conflict: String? {
        let key = day.key(date)
        if ScheduleRequestScope.pending(on: key, in: store.records, excluding: request.id, day: day, children: Set(childIDs)) != nil {
            return "A pending schedule request already reserves " + day.swapDateRange(from: date, through: date) + "."
        }
        return nil
    }

    var body: some View {
        Form {
            Section {
                Text("For \(children.map(\.eventChildName).formatted(.list(type: .and)))")
                    .foregroundStyle(.secondary)
                DatePicker("Date", selection: $date, displayedComponents: .date)
                DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                RequestCaregiverPicker(title: "Pickup by", selection: $caregiver, parentIDs: CalendarMonthParent.family(in: store).map(\.id), proposal: counter)
                WeekInput("Location (optional)", focus: $editingLocation) {
                    TextField("", text: $location).focused($editingLocation)
                }
                if let issue = conflict ?? error { Text(issue).accessibilityIdentifier("pickup-request-error") }
            }
            .listRowBackground(ModalSheetColors.card)
        }
        .scrollContentBackground(.hidden)
        .environment(\.timeZone, store.familyZone)
        .safeAreaInset(edge: .bottom) {
            Button(error == nil ? "Send request to " + store.custodyName(store.coParentID ?? "") : "Retry sending request") {
                Task { await submit() }
            }
            .buttonStyle(PrimaryAction())
            .disabled(!initialized || saving || children.isEmpty || store.coParentID == nil || !store.online || conflict != nil)
            .padding(.horizontal, 20).padding(.vertical, 8)
            .accessibilityIdentifier("pickup-request-send")
            .confirmationActionBar()
        }
        .modalSheetPage()
        .navigationTitle("Pickup change")
        .modalSheetBackdrop {
            if !saving { back() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                CalendarSheetBackButton(counter == nil ? "Adjust" : "Request", action: back)
            }
            .withoutSharedToolbarBackground()
        }
        .disabled(saving)
        .onAppear {
            guard !initialized else { return }
            let current = children.first.map { FamilyCalendarData.custody(on: date, child: $0.id, records: store.records, zone: store.familyZone) }
            caregiver = counter?.payload["replacement"] ?? current?.pickup?.parentID ?? current?.overnightOwner ?? store.accountID
            if let minute = counter?.payload["pickupMinute"].flatMap(Int.init) { time = day.time(on: date, minute: minute) }
            else if let pickup = current?.pickup { time = pickup.time }
            location = counter?.payload["location"] ?? current?.pickup?.location ?? ""
            initialized = true
        }
    }

    private func submit() async {
        guard !saving, conflict == nil, let child = children.first, store.coParentID != nil else { return }
        saving = true
        defer { saving = false }
        let minute = day.calendar.component(.hour, from: time) * 60 + day.calendar.component(.minute, from: time)
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let names = Dictionary(uniqueKeysWithValues: children.map { ($0.id, $0.eventChildName) })
            request.payload = [
                "type": "pickup", "title": "Pickup change", "status": "pending", "proposer": store.accountID,
                "baseRevision": counter?.payload["baseRevision"] ?? String(store.approvedRevision),
                "child": child.id, "childIDs": String(decoding: try encoder.encode(children.map(\.id)), as: UTF8.self),
                "childNames": String(decoding: try encoder.encode(names), as: UTF8.self),
                "start": day.key(date), "pickupMinute": String(minute), "replacement": caregiver
            ]
            if !location.trimmed.isEmpty { request.payload["location"] = location.trimmed }
            try ScheduleRequestScope.recordCaregiverNames(in: &request, store: store)
            try await store.save(request)
            onSent(request)
        } catch { self.error = error.localizedDescription }
    }
}
