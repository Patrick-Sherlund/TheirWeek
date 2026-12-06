import SwiftUI

/// Selecting individual overnights stages the dates until Done returns them to the composer.
struct OvernightNightPicker: View {
    let schedule: SwapSchedule
    let proposedCaregiverID: String?
    let childSummary: String
    let choice: (Date, Set<String>) -> SwapSchedule.Choice
    let apply: (Set<String>) -> Void

    @Binding private var month: Date
    @State private var selected: Set<String>
    @State private var feedback: SwapNightFeedback?
    @State private var requestID: String?
    @State private var editingDates = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    init(schedule: SwapSchedule, proposedCaregiverID: String?, childSummary: String, dates: Set<String>,
         month: Binding<Date>, choice: @escaping (Date, Set<String>) -> SwapSchedule.Choice, apply: @escaping (Set<String>) -> Void) {
        self.schedule = schedule
        self.proposedCaregiverID = proposedCaregiverID
        self.childSummary = childSummary
        self.choice = choice
        self.apply = apply
        _month = month
        _selected = State(initialValue: dates)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heading
                    SwapMonthGrid(day: schedule.day, parents: schedule.parents, choice: { choice($0, selected) },
                                  identifierPrefix: "overnight", month: month, selected: selected,
                                  moveMonth: moveMonth, tapNight: selectOrInspect)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(selected.count == 1 ? "1 night selected" : "\(selected.count) nights selected")
                            .font(.headline)
                            .accessibilityIdentifier("overnight-selected-count")
                        SwapSelectionDates(day: schedule.day, selected: selected, edit: {
                            feedback = nil
                            editingDates = true
                        }, remove: { key in
                            feedback = nil
                            selected.remove(key)
                        })
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("overnight-month-content")
            .modalSheetPage()
            .overlay(alignment: .bottom) {
                if let feedback {
                    SwapUnavailableNightBanner(feedback: feedback, viewRequest: { id in
                        self.feedback = nil
                        requestID = id
                    }, dismiss: {
                        if self.feedback?.id == feedback.id { self.feedback = nil }
                    })
                    .id(feedback.id)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                }
            }
            .navigationTitle("Nights")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if requestID == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .accessibilityIdentifier("overnight-nights-cancel")
                    }
                    .withoutSharedToolbarBackground()
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            apply(selected)
                            dismiss()
                        }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("overnight-nights-done")
                    }
                    .withoutSharedToolbarBackground()
                }
            }
            .requestFeedbackDestination(item: $requestID) { id in
                PendingScheduleRequestDetail(proposalID: id, backTitle: "Nights",
                                             back: { requestID = nil }, close: { dismiss() })
            }
            .sheet(isPresented: $editingDates) {
                SelectedSwapNights(day: schedule.day,
                                  names: schedule.children.map { schedule.childNames[$0.id] ?? $0.eventChildName },
                                  title: String(localized: "Edit selected nights"), dates: selected) { selected = $0 }
            }
        }
        .fittingPendingSwapSheet()
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
        .modalSheetBackdrop { dismiss() }
        .onChange(of: feedbackIsCurrent) { _, current in
            if !current { feedback = nil }
        }
        .onChange(of: schedule.children.map(\.id)) { feedback = nil }
        .onChange(of: proposedCaregiverID) { feedback = nil }
        .onDisappear { feedback = nil }
    }

    private var heading: some View {
        let parent = schedule.parents.first { $0.id == proposedCaregiverID }
        return CaregiverAvatarRow(personID: parent?.id, name: parent?.name ?? "Parent", size: .primary) {
            VStack(alignment: .leading, spacing: 4) {
                Text(parent.map { String(localized: "Nights for \($0.name)") } ?? String(localized: "Choose nights"))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("overnight-picker-title")
                Text(childSummary)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("overnight-picker-children")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var feedbackIsCurrent: Bool {
        guard let feedback else { return true }
        let current = choice(feedback.date, selected)
        return current.feedbackReason == feedback.reason && visibleRequestID(current) == feedback.requestID
    }

    private func visibleRequestID(_ night: SwapSchedule.Choice) -> String? {
        guard let request = night.reservation, schedule.canViewRequest(request) else { return nil }
        return request.id
    }

    private func moveMonth(_ offset: Int) {
        guard let start = schedule.day.calendar.dateInterval(of: .month, for: month)?.start,
              let next = schedule.day.calendar.date(byAdding: .month, value: offset, to: start) else { return }
        feedback = nil
        month = next
    }

    private func selectOrInspect(_ date: Date) {
        let night = choice(date, selected)
        if let reason = night.feedbackReason {
            let title = schedule.day.format(date, style: .dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale))
            let message = SwapNightFeedback(date: date, title: title, reason: reason, requestID: visibleRequestID(night))
            feedback = message
            AccessibilityNotification.Announcement(title + ". " + reason).post()
            return
        }
        feedback = nil
        let key = schedule.day.key(date)
        if !selected.insert(key).inserted { selected.remove(key) }
    }
}
