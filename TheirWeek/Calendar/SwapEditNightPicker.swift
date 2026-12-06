import SwiftUI

/// Month fills show the schedule in force. Opening a picker copies only its recipient's leg.
struct SwapEditNightPicker: View {
    let schedule: SwapSchedule
    let side: SwapSide
    let opening: SwapNights
    let cancel: () -> Void
    let apply: (Set<String>) -> Void

    @State private var selection: Set<String>
    @State private var month: Date
    @State private var feedback: SwapNightFeedback?
    @State private var openedRequestID: String?
    @State private var allDates = false
    @Environment(\.locale) private var locale

    init(schedule: SwapSchedule, side: SwapSide, opening: SwapNights, originatingNight: Date,
         cancel: @escaping () -> Void, apply: @escaping (Set<String>) -> Void) {
        self.schedule = schedule
        self.side = side
        self.opening = opening
        self.cancel = cancel
        self.apply = apply
        let dates = opening[keyPath: side.dates]
        _selection = State(initialValue: dates)
        let first = dates.sorted().first.flatMap(schedule.day.date) ?? originatingNight
        _month = State(initialValue: schedule.day.calendar.dateInterval(of: .month, for: first)?.start ?? first)
    }

    private var conflict: String? {
        var candidate = opening
        candidate[keyPath: side.dates] = selection
        return schedule.firstConflict(in: candidate, side: side)?.reason
    }

    var body: some View {
        let requester = side == .returnNights
        let parent = schedule.parent(for: side)
        let name = parent?.name ?? String(localized: "Co-parent")
        let names = homeGivenNames(schedule.children.map(\.eventChildName), locale: locale)
        return SwapEditPage(title: requester ? "Requested nights" : "Return nights", back: false,
                            active: openedRequestID == nil && !allDates, footerSpace: 54,
                            cancel: cancel, primaryTitle: "Done", primaryID: "swap-picker-done",
                            enabled: !selection.isEmpty && conflict == nil, primary: { apply(selection) }) {
            VStack(alignment: .leading, spacing: 10) {
                CaregiverAvatarRow(personID: parent?.id, name: name, size: .compact, alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(requester ? name + " gets" : name + " gets in return")
                            .font(.title3.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("swap-picker-title")
                        Text("For \(names)").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 8)
                Text("Select nights currently with \(schedule.currentName(side)).")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).padding(.top, 4)
                SwapMonthGrid(day: schedule.day, parents: schedule.parents,
                              choice: { schedule.choice(on: $0, for: side) }, identifierPrefix: "swap",
                              month: month, selected: selection, moveMonth: move, tapNight: toggle)
                if let feedback {
                    SwapUnavailableNightBanner(feedback: feedback, viewRequest: { id in
                        self.feedback = nil
                        openedRequestID = id
                    }, dismiss: { self.feedback = nil })
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(selection.count == 1 ? "1 night selected" : "\(selection.count) nights selected")
                        .font(.headline)
                        .accessibilityIdentifier("swap-selected-count")
                    SwapSelectionDates(day: schedule.day, selected: selection, edit: { allDates = true },
                                       remove: { selection.remove($0) })
                    if let conflict {
                        Text(conflict).font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("swap-night-conflict")
                    }
                }
                .padding(.horizontal, 8)
            }
            .padding(.horizontal, 12)
        }
        .requestFeedbackDestination(item: $openedRequestID) { id in
            PendingScheduleRequestDetail(proposalID: id, backTitle: "Nights",
                                         back: { openedRequestID = nil }, close: { openedRequestID = nil })
        }
        .sheet(isPresented: $allDates) {
            SelectedSwapNights(schedule: schedule, side: side, dates: selection) { selection = $0 }
        }
    }

    private func move(_ offset: Int) {
        if let next = schedule.day.calendar.date(byAdding: .month, value: offset, to: month) {
            feedback = nil
            month = next
        }
    }

    private func toggle(_ date: Date) {
        let key = schedule.day.key(date)
        feedback = nil
        // A newly reserved or invalidated selected night must remain removable.
        if selection.remove(key) != nil { return }
        let choice = schedule.choice(on: date, for: side)
        if choice.isAvailable {
            selection.insert(key)
        } else if let reason = choice.feedbackReason {
            let title = String(localized: "\(schedule.dateLabel(date)) unavailable")
            let visible = choice.reservation.flatMap { schedule.canViewRequest($0) ? $0.id : nil }
            feedback = SwapNightFeedback(date: date, title: title, reason: reason, requestID: visible)
            AccessibilityNotification.Announcement(title + ". " + reason).post()
        }
    }
}
