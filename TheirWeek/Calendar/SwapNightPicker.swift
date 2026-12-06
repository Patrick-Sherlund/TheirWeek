import SwiftUI

struct SwapNightPicker: View {
    enum Step { case edit, first, second }

    let schedule: SwapSchedule
    let side: SwapSide
    let step: Step
    let originatingNight: Date
    let close: () -> Void
    let finish: () -> Void
    let review: (LocalizedStringKey) -> SwapReview
    @Binding var nights: SwapNights
    @Environment(\.locale) private var locale
    @State private var monthStart: Date
    @State private var feedback: SwapNightFeedback?
    @State private var detail: Detail?
    @State private var selectionToEdit: SelectionToEdit?
    @State private var confirmedEditorDates: Set<String>?

    init(schedule: SwapSchedule, side: SwapSide, step: Step, nights: Binding<SwapNights>, originatingNight: Date,
         close: @escaping () -> Void, finish: @escaping () -> Void,
         review: @escaping (LocalizedStringKey) -> SwapReview) {
        self.schedule = schedule
        self.side = side
        self.step = step
        self.originatingNight = originatingNight
        self.close = close
        self.finish = finish
        self.review = review
        _nights = nights
        let existing = nights.wrappedValue[keyPath: side.dates].sorted().first.flatMap(schedule.day.date)
        let initialDate = existing ?? originatingNight
        _monthStart = State(initialValue: schedule.day.calendar.dateInterval(of: .month, for: initialDate)?.start ?? initialDate)
    }

    private enum Detail: Hashable {
        case pending(String)
        case otherSide, review
    }

    private struct SelectionToEdit: Identifiable {
        let id = UUID()
        let dates: Set<String>
    }

    private var selected: Set<String> { nights[keyPath: side.dates] }
    private var actionTitle: String {
        switch step {
        case .first: side == .cover ? "Choose return nights" : "Choose cover nights"
        case .second: "Review swap"
        case .edit: "Done"
        }
    }

    var body: some View {
        let conflict = schedule.firstConflict(in: nights, side: step == .second ? nil : side)
        let canAdvance = !schedule.children.isEmpty && !selected.isEmpty && conflict == nil && (step != .second || !nights[keyPath: side.opposite.dates].isEmpty)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    pickerHeading
                    SwapMonthGrid(day: schedule.day, parents: schedule.parents,
                                  choice: { schedule.choice(on: $0, for: side) }, identifierPrefix: "swap", month: monthStart,
                                  selected: selected, moveMonth: moveMonth, tapNight: selectOrInspect)
                    SwapSelectionSummary(day: schedule.day, monthStart: monthStart, side: side,
                                         selected: selected, coverCount: nights.giving.count, coParentName: schedule.otherName,
                                         edit: editSelection, remove: { nights[keyPath: side.dates].remove($0) })
                        .padding(.horizontal, 4)
                    if let conflict {
                        Text(conflict.reason).font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("swap-night-conflict")
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("swap-month-content")
            .overlay(alignment: .bottom) {
                if let feedback {
                    SwapUnavailableNightBanner(feedback: feedback, viewRequest: { requestID in
                        self.feedback = nil
                        detail = .pending(requestID)
                    }, dismiss: {
                        if self.feedback?.id == feedback.id { self.feedback = nil }
                    })
                    .id(feedback.id)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 2)
                }
            }
            Button(actionTitle, action: advance)
                .buttonStyle(PrimaryAction())
                .disabled(!canAdvance)
                .accessibilityIdentifier("swap-picker-done")
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .fixedSize(horizontal: false, vertical: true)
                .confirmationActionBar()
        }
        .onChange(of: schedule.children.map(\.id)) { feedback = nil }
        .onChange(of: side) { feedback = nil }
        .onChange(of: feedbackIsCurrent) { _, isCurrent in
            if !isCurrent { feedback = nil }
        }
        .onDisappear { feedback = nil }
        .swapNavigation(title: "", backTitle: step == .second ? side.opposite.navigationLabel : "Swap days",
                        showsControls: detail == nil, backAction: step == .second ? nil : finish, close: close)
        .requestFeedbackDestination(item: $detail) { item in
            switch item {
            case .pending(let requestID):
                PendingScheduleRequestDetail(proposalID: requestID, backTitle: side.navigationLabel,
                                             back: { detail = nil }, close: close)
            case .otherSide:
                SwapNightPicker(schedule: schedule, side: side.opposite, step: .second, nights: $nights,
                                originatingNight: originatingNight, close: close, finish: finish, review: review)
            case .review:
                review(side.navigationLabel)
            }
        }
        .fullScreenCover(item: $selectionToEdit, onDismiss: finishSelectionEdit) { entry in
            SwapNightEditorPresentation {
                SelectedSwapNights(schedule: schedule, side: side, dates: entry.dates) { confirmedEditorDates = $0 }
            }
        }
    }

    private var pickerHeading: some View {
        let parent = schedule.parent(for: side)
        let names = schedule.children.map { schedule.childNames[$0.id] ?? $0.eventChildName }
        return VStack(alignment: .leading, spacing: 14) {
            CaregiverAvatarRow(personID: parent?.id, name: parent?.name ?? (side == .cover ? "Co-parent" : "Parent"),
                               size: .primary) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(schedule.pickerTitle(for: side)).font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("swap-picker-title")
                    if !names.isEmpty {
                        Text("For \(names.formatted(.list(type: .and).locale(locale)))")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("swap-picker-children")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Text("Select from \(schedule.currentName(side))’s nights.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private var feedbackIsCurrent: Bool {
        guard let feedback else { return true }
        let choice = schedule.choice(on: feedback.date, for: side)
        return choice.feedbackReason == feedback.reason && visibleRequestID(choice) == feedback.requestID
    }

    private func visibleRequestID(_ choice: SwapSchedule.Choice) -> String? {
        guard let request = choice.reservation, schedule.canViewRequest(request) else { return nil }
        return request.id
    }

    private func moveMonth(_ delta: Int) {
        guard let next = schedule.day.calendar.date(byAdding: .month, value: delta, to: monthStart) else { return }
        feedback = nil
        monthStart = next
    }

    private func selectOrInspect(_ date: Date) {
        let choice = schedule.choice(on: date, for: side)
        guard choice.isAvailable else {
            guard let reason = choice.feedbackReason else { return }
            let dateText = schedule.day.format(date, style: .dateTime.month(.abbreviated).day().locale(locale))
            let message = SwapNightFeedback(date: date, title: String(localized: "\(dateText) unavailable", locale: locale),
                                            reason: reason, requestID: visibleRequestID(choice))
            feedback = message
            AccessibilityNotification.Announcement(message.title + ". " + message.reason).post()
            return
        }
        feedback = nil
        let key = schedule.day.key(date)
        if selected.contains(key) { nights[keyPath: side.dates].remove(key) }
        else { nights[keyPath: side.dates].insert(key) }
    }

    private func editSelection() {
        feedback = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { selectionToEdit = SelectionToEdit(dates: selected) }
    }

    private func advance() {
        feedback = nil
        switch step {
        case .first: detail = .otherSide
        case .second: detail = .review
        case .edit: finish()
        }
    }

    private func finishSelectionEdit() {
        if let confirmedEditorDates, confirmedEditorDates != selected {
            nights[keyPath: side.dates] = confirmedEditorDates
        }
        confirmedEditorDates = nil
    }
}

// Give the compact editor its own presentation context so the system never
// replaces the month picker's active detent while editing the draft.
private struct SwapNightEditorPresentation<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @State private var showingEditor = false

    var body: some View {
        CalendarSheetBackdrop()
            .ignoresSafeArea()
            .presentationBackground(.clear)
            .onAppear { showingEditor = true }
            .sheet(isPresented: $showingEditor, onDismiss: {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { dismiss() }
            }, content: content)
    }
}

private struct CalendarSheetBackdrop: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.backgroundColor = .clear
        return controller
    }
    func updateUIViewController(_ controller: Controller, context: Context) {}
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.restore() }

    final class Controller: UIViewController {
        private weak var pickerSheetContainer: UIView?
        private var originalAlpha: CGFloat = 1

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard pickerSheetContainer == nil else { return }
            var host: UIViewController = self
            while let parent = host.parent { host = parent }
            guard let container = host.presentingViewController?.sheetPresentationController?.containerView else { return }
            // Reveal the calendar behind the editor while retaining the picker's native frame.
            originalAlpha = container.alpha
            pickerSheetContainer = container
            container.alpha = 0
        }

        func restore() {
            pickerSheetContainer?.alpha = originalAlpha
            pickerSheetContainer = nil
        }
    }
}
