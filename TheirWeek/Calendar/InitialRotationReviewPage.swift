import SwiftUI

private extension InitialRotationReview {
    func children(in roster: [CustodySetupChild]) -> [CustodySetupChild] {
        let ids = Set(childIDs)
        return roster.filter { ids.contains($0.id) }
    }

    func childNames(in roster: [CustodySetupChild], locale: Locale) -> String {
        CalendarMonth.childScope(children(in: roster), in: roster).map(\.name)
            .formatted(.list(type: .and).locale(locale))
    }
}

struct InitialRotationReviewRow: View {
    let review: InitialRotationReview
    let open: (String) -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale

    var body: some View {
        let children = review.childNames(in: store.children.map(CustodySetupChild.init), locale: locale)
        Button {
            if let first = review.recordIDs.first { open(first) }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(review.isApproved ? "Initial schedule approved" : "Review initial schedule")
                        .font(.headline)
                    Text(children).font(.subheadline)
                    if !review.isApproved && review.proposerID == store.accountID {
                        Text("Waiting for \(store.custodyName(review.recipientID))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("initial-review-row-" + review.id)
    }
}

struct InitialRotationReviewPage: View {
    // Freeze the records, child scope and revisions that this parent actually reviewed.
    @State private var review: InitialRotationReview
    let backTitle: LocalizedStringKey?
    let back: () -> Void
    let close: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.requestConfirmationOnReturn) private var confirmationOnReturn
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var accepting = false
    @State private var error: String?

    init(review: InitialRotationReview, backTitle: LocalizedStringKey?, back: @escaping () -> Void,
         close: @escaping () -> Void) {
        _review = State(initialValue: review)
        self.backTitle = backTitle
        self.back = back
        self.close = close
    }

    private var roster: [CustodySetupChild] { store.children.map(CustodySetupChild.init) }
    private var names: String { review.childNames(in: roster, locale: locale) }

    var body: some View {
        let cycle = review.cycle
        let day = cycle.days
        let children = review.children(in: roster)
        let approved = review.isApproved || review.recordIDs.first.flatMap { store.initialRotationReview(containingRecord: $0)?.isApproved } == true
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Initial custody schedule").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("initial-review-title")
                Text(names).font(.title3.weight(.semibold)).accessibilityIdentifier("initial-review-children")
                if let anchor = day.date(cycle.anchor), let owner = cycle.holder(on: anchor) {
                    VStack(alignment: .leading, spacing: 10) {
                        detail("Rotation", value: cycle.pattern.rawValue, id: "initial-review-pattern")
                        detail("Starts", value: day.fullDate(anchor), id: "initial-review-start")
                        detail("First overnight with", value: store.custodyName(owner), id: "initial-review-first-overnight")
                        if cycle.pattern == .custom {
                            let blocks = cycle.blocks.map { block in
                                let name = store.custodyName(block.firstParent ? cycle.parentA : cycle.parentB)
                                return block.days == 1 ? "\(name) · 1 night" : "\(name) · \(block.days) nights"
                            }
                            detail("Repeating sequence", value: blocks.joined(separator: "\n"), id: "initial-review-blocks")
                        }
                        Text(cycle.cycleLength == 1 ? "Repeats nightly." : "Repeats every \(cycle.cycleLength) nights.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let minute = cycle.handoffMinute {
                            detail("Handoff time", value: time(minute, on: anchor), id: "initial-review-handoff")
                        }
                        if let location = cycle.handoffLocation, !location.isEmpty {
                            detail("Handoff location", value: location, id: "initial-review-handoff-location")
                        }
                        if let handler = cycle.handlingParentID {
                            detail("Handoffs by", value: store.custodyName(handler), id: "initial-review-handler")
                        }
                        if let minute = cycle.initialPickupMinute {
                            detail("First-day pickup", value: time(minute, on: anchor), id: "initial-review-pickup")
                        }
                        if let location = cycle.initialPickupLocation, !location.isEmpty {
                            detail("First-day pickup location", value: location, id: "initial-review-pickup-location")
                        }
                    }
                    Divider()
                    let window = CalendarMonth(rotation: cycle, children: children, previewNights: 14)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("First two weeks").font(.headline).accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("initial-review-preview")
                        if let dates = window.rotationDateRangeLabel(day: day, locale: locale) {
                            Text(dates).font(.subheadline).foregroundStyle(.secondary)
                        }
                        CalendarMonthCard(month: window, day: day, today: anchor,
                                          parents: CalendarMonthParent.family(in: store), selectedDate: anchor,
                                          showsCustody: true, rotation: .preview)
                    }
                }
                if approved {
                    Label("Schedule approved", systemImage: "checkmark.circle")
                        .accessibilityIdentifier("initial-review-approved")
                } else if review.recipientID != store.accountID {
                    Text("Waiting for \(store.custodyName(review.recipientID)) to agree.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("initial-review-waiting")
                } else if !store.online {
                    Text("Connect to review and agree to this schedule.").foregroundStyle(.secondary)
                }
                if let error { Text(error).accessibilityIdentifier("initial-review-error") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !approved, review.recipientID == store.accountID {
                Button {
                    Task { await accept() }
                } label: {
                    if accepting {
                        ProgressView().accessibilityLabel("Saving agreement")
                    } else {
                        Text("Agree to schedule")
                    }
                }
                .buttonStyle(PrimaryAction()).disabled(!store.online || accepting || children.count != review.childIDs.count)
                .accessibilityIdentifier("initial-review-accept")
                .padding(.horizontal, 18).padding(.vertical, 10).confirmationActionBar()
            }
        }
        .modalSheetPage()
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            if let backTitle {
                ToolbarItem(placement: .topBarLeading) {
                    CalendarSheetBackButton(typeSize.isAccessibilitySize ? "Back" : backTitle, action: back)
                        .disabled(accepting)
                }.withoutSharedToolbarBackground()
            }
            ToolbarItem(placement: .topBarTrailing) {
                CalendarSheetCloseButton(action: close).disabled(accepting)
                    .accessibilityIdentifier("initial-review-close")
            }.withoutSharedToolbarBackground()
        }
        .interactiveDismissDisabled(accepting)
        .modalSheetBackdrop(isActive: !accepting, onDismiss: close)
        .onAppear { store.markHomeRequestOpened(review) }
    }

    private func detail(_ label: LocalizedStringKey, value: String, id: String) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.subheadline).foregroundStyle(.secondary)
                    Text(value).fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
            } else {
                LabeledContent(label) { Text(value).foregroundStyle(.primary) }
            }
        }.accessibilityIdentifier(id)
    }

    private func time(_ minute: Int, on anchor: Date) -> String {
        let day = review.cycle.days
        return day.format(day.time(on: anchor, minute: minute), style: .dateTime.hour().minute().timeZone(.genericName(.long)).locale(locale))
    }

    private func accept() async {
        guard !accepting, store.accountID == review.recipientID else { return }
        accepting = true
        error = nil
        defer { accepting = false }
        do {
            try await store.acceptInitialRotation(review)
            let confirmation = AppConfirmation(text: "Schedule approved for " + names, accessibilityID: "initial-review-confirmation")
            confirmationOnReturn?.wrappedValue = confirmation
            close()
        } catch {
            self.error = error.localizedDescription
            AccessibilityNotification.Announcement(error.localizedDescription).post()
        }
    }
}
