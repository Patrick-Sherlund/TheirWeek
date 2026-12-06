import SwiftUI

enum SwapSide: Hashable, CaseIterable {
    case cover, returnNights

    var opposite: Self { self == .cover ? .returnNights : .cover }
    var navigationLabel: LocalizedStringKey { self == .cover ? "Cover nights" : "Return nights" }

    // Proposal dates are stored from the sender’s perspective.
    var dates: WritableKeyPath<SwapNights, Set<String>> {
        self == .cover ? \.giving : \.taking
    }
}

struct SwapSchedule {
    let day: FamilyDay
    let familyDay: FamilyDay
    let children: [FamilyRecord]
    let childNames: [String: String]
    let parents: [CalendarMonthParent]
    let timeline: CustodyTimeline
    let cycles: [String: CustodyCycle]
    var pendingRequests: [FamilyRecord] = []
    var includesRemovedChild = false

    var childSelectionProblem: String? {
        if includesRemovedChild { return String(localized: "A selected child is no longer in the family. Choose children again.") }
        if children.isEmpty { return String(localized: "Choose at least one child.") }
        return nil
    }

    var otherName: String { name(for: .cover) }
    func pickerTitle(for side: SwapSide) -> String {
        String(localized: "Nights for \(name(for: side))")
    }

    func title(_ side: SwapSide) -> String {
        switch side {
        case .cover: "Nights \(name(for: side)) would cover"
        case .returnNights: "\(name(for: side))’s return nights"
        }
    }
    func currentName(_ side: SwapSide) -> String { name(for: side.opposite) }
    func parent(for side: SwapSide) -> CalendarMonthParent? { parents.first { $0.isSelf == (side == .returnNights) } }
    private func name(for side: SwapSide) -> String {
        parent(for: side)?.name ?? (side == .cover ? "Co-parent" : "Parent")
    }
    func dateLabel(_ date: Date, includingYear: Bool = false) -> String {
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
        return day.format(date, style: includingYear ? style.year() : style)
    }

    struct CaregiverGroup: Identifiable {
        let parent: CalendarMonthParent?
        var children: [String]
        var childIDs: Set<String>
        var id: String { parent?.id ?? "unscheduled" }
        var heading: String { parent.map { "With " + $0.name } ?? "Unscheduled" }
    }

    struct Night {
        let groups: [CaregiverGroup]
        let conflict: String?
        let feedbackReason: String?

        init(groups: [CaregiverGroup], conflict: String?, feedbackReason: String? = nil) {
            self.groups = groups
            self.conflict = conflict
            self.feedbackReason = feedbackReason ?? conflict
        }

        var isSplit: Bool { groups.count > 1 }
        var singleParent: CalendarMonthParent? { groups.count == 1 ? groups[0].parent : nil }
        var caregivers: String {
            if isSplit {
                return groups.map { $0.children.joined(separator: ", ") + " · " + $0.heading }.joined(separator: "\n")
            }
            return singleParent?.name ?? "Unscheduled"
        }
        var current: String { isSplit ? caregivers : groups.first?.heading ?? "Unscheduled" }
    }

    struct Choice {
        let night: Night
        let reservation: FamilyRecord?

        var isAvailable: Bool { reservation == nil && night.conflict == nil }
        private var pendingReason: String? { reservation.map(ScheduleRequestScope.reservationExplanation) }
        var reason: String? {
            pendingReason ?? night.conflict
        }
        var feedbackReason: String? { pendingReason ?? night.feedbackReason }
    }

    func choice(on date: Date, for side: SwapSide) -> Choice {
        Choice(night: night(on: date, for: side),
               reservation: ScheduleRequestScope.pending(on: day.key(date), in: pendingRequests, day: day, children: Set(children.map(\.id))))
    }

    func canViewRequest(_ request: FamilyRecord) -> Bool {
        // The server syncs proposal records only to active parents in this family.
        parents.contains(where: \.isSelf) && pendingRequests.contains { $0.id == request.id }
    }

    private enum OvernightConflict: Equatable {
        case otherCaregiver(id: String, name: String)
        case unscheduled
        case needsApproval
    }

    func night(on date: Date, for side: SwapSide) -> Night {
        let key = day.key(date)
        let expected = parent(for: side.opposite)?.id
        var groups: [CaregiverGroup] = []
        var blockers: [(child: String, issue: OvernightConflict)] = []
        for child in children {
            let custody = timeline.monthCustody(on: key, child: child.id, device: cycles[child.id])
            let owner = parents.first { $0.id == custody.overnightOwner }
            let childName = childNames[child.id] ?? child.eventChildName
            if let index = groups.firstIndex(where: { $0.parent?.id == owner?.id }) {
                groups[index].children.append(childName)
                groups[index].childIDs.insert(child.id)
            } else {
                groups.append(CaregiverGroup(parent: owner, children: [childName], childIDs: [child.id]))
            }
            if let owner, custody.schedule != nil {
                if owner.id != expected {
                    blockers.append((childName, .otherCaregiver(id: owner.id, name: owner.name)))
                }
            } else {
                blockers.append((childName, custody.overnightOwner == nil ? .unscheduled : .needsApproval))
            }
        }
        if groups.count > 1 {
            // Keep split assignments in the same order as the family calendar legend.
            let parentOrder = parents.map(\.id)
            groups.sort { (parentOrder.firstIndex(of: $0.id) ?? parentOrder.count) <
                          (parentOrder.firstIndex(of: $1.id) ?? parentOrder.count) }
        }
        if let problem = childSelectionProblem {
            return Night(groups: groups, conflict: problem)
        }
        guard let first = blockers.first else { return Night(groups: groups, conflict: nil) }

        // Review identifies the first invalid child and date. A tapped date can explain
        // the same issue for all selected children who share it.
        let affected = blockers.filter { $0.issue == first.issue }.map(\.child)
        let conflict: String
        let feedback: String
        switch first.issue {
        case let .otherCaregiver(_, name):
            conflict = "\(first.child) is with \(name) on \(dateLabel(date)). Choose another night or change the children."
            if affected.count == 1 {
                feedback = String(localized: "\(first.child) is with \(name).")
            } else if affected.count == children.count {
                feedback = String(localized: "All \(affected.count) children are with \(name).")
            } else {
                feedback = String(localized: "\(affected.formatted(.list(type: .and))) are with \(name).")
            }
        case .unscheduled, .needsApproval:
            conflict = "\(first.child) needs an approved overnight on \(dateLabel(date))."
            feedback = first.issue == .unscheduled
                ? String(localized: "No overnight is scheduled for \(affected.formatted(.list(type: .and))).")
                : conflict
        }
        return Night(groups: groups, conflict: conflict, feedbackReason: feedback)
    }

    func firstConflict(in nights: SwapNights, side: SwapSide? = nil) -> (date: Date, reason: String)? {
        let dates = side.map { nights[keyPath: $0.dates] } ?? nights.taking.union(nights.giving)
        if let reserved = ScheduleRequestScope.firstReservedDate(in: dates, records: pendingRequests, day: day, children: Set(children.map(\.id))),
           let date = day.date(reserved.date) {
            return (date, "A pending request already includes \(dateLabel(date)). Remove that night or view the request.")
        }
        for direction in side.map({ [$0] }) ?? SwapSide.allCases {
            for key in nights[keyPath: direction.dates].sorted() {
                if let date = day.date(key), let reason = night(on: date, for: direction).conflict {
                    return (date, reason)
                }
            }
        }
        return nil
    }
}

struct SwapChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

struct SwapPickerValue: View {
    let value: String
    var body: some View {
        HStack(spacing: 8) {
            Text(value).font(.body).foregroundStyle(.primary)
            SwapChevron()
        }
    }
}

struct SwapSideRow: View {
    let title: String
    let summary: String
    let proposedParent: CalendarMonthParent?

    var body: some View {
        HStack(spacing: 8) {
            CaregiverAvatarRow(personID: proposedParent?.id, name: proposedParent?.name ?? "Parent", size: .primary) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(summary).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            SwapChevron()
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 52)
        .contentShape(.rect)
    }
}

extension View {
    func swapNavigation(title: String, backTitle: LocalizedStringKey, root: Bool = false, sending: Bool = false,
                        showsControls: Bool = true, backAction: (() -> Void)? = nil,
                        close: @escaping () -> Void) -> some View {
        modifier(SwapNavigation(title: title, backTitle: backTitle, root: root, sending: sending, showsControls: showsControls, backAction: backAction, close: close))
    }
}

private struct SwapNavigation: ViewModifier {
    let title: String
    let backTitle: LocalizedStringKey
    let root: Bool
    let sending: Bool
    let showsControls: Bool
    let backAction: (() -> Void)?
    let close: () -> Void
    @Environment(\.dismiss) private var back
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .modalSheetBackdrop(isActive: showsControls) {
                if !sending { close() }
            }
            .toolbar {
                if showsControls {
                    ToolbarItem(placement: .topBarLeading) {
                        CalendarSheetBackButton(!root && !title.isEmpty && typeSize.isAccessibilitySize ? "Back" : backTitle, action: backAction ?? { back() })
                            .accessibilityLabel(Text("Back to \(Text(backTitle))"))
                            .disabled(sending)
                            .accessibilityIdentifier(root ? "swap-back" : "swap-selection-back")
                    }
                    .withoutSharedToolbarBackground()
                    ToolbarItem(placement: .topBarTrailing) {
                        CalendarSheetCloseButton(action: close)
                            .disabled(sending)
                            .accessibilityIdentifier(root ? "swap-close" : "swap-selection-close")
                    }
                    .withoutSharedToolbarBackground()
                }
            }
            .modalSheetPage()
            .toolbarBackground(ModalSheetColors.surface, for: .navigationBar)
            .toolbarBackground(typeSize.isAccessibilitySize ? .visible : .hidden, for: .navigationBar)
    }
}

struct SwapRequestTypePicker: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let canChooseOvernight: Bool
    var selectedIndex = 0
    var swap: () -> Void = {}
    let overnight: () -> Void
    let pickup: () -> Void
    fileprivate static let labels = ["Swap days", "Change nights", "Pickup/drop-off"]

    private var segments: some View {
        NativeRequestSegments(canChooseOvernight: canChooseOvernight, selectedIndex: selectedIndex,
                              swap: swap, overnight: overnight, pickup: pickup)
            .frame(maxWidth: .infinity, minHeight: 44)
    }

    var body: some View {
        if typeSize <= .large {
            segments
        } else {
            adaptivePicker
        }
    }

    private var adaptivePicker: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                ForEach(Self.labels, id: \.self) { label in
                    Text(label).font(.subheadline.weight(.semibold)).fixedSize().padding(.horizontal, 6)
                }
            }
            .fixedSize().hidden().frame(maxWidth: .infinity, minHeight: 44)
            .overlay { segments }
            Menu {
                Button("Swap days", action: swap)
                Button("Change nights", action: overnight).disabled(!canChooseOvernight)
                Button("Pickup/drop-off", action: pickup).disabled(!canChooseOvernight)
            } label: {
                HStack(spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text("Request type").font(.headline).fixedSize()
                            Spacer(minLength: 8)
                            Text(Self.labels[selectedIndex]).foregroundStyle(.tint).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Request type").font(.headline)
                            Text(Self.labels[selectedIndex]).foregroundStyle(.tint)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .background(ModalSheetColors.card, in: .rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Request type").accessibilityValue(Self.labels[selectedIndex])
            .accessibilityIdentifier("swap-request-type")
        }
    }
}

private struct NativeRequestSegments: UIViewRepresentable {
    let canChooseOvernight: Bool
    let selectedIndex: Int
    let swap: () -> Void
    let overnight: () -> Void
    let pickup: () -> Void

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl(items: SwapRequestTypePicker.labels)
        control.apportionsSegmentWidthsByContent = true
        control.accessibilityIdentifier = "swap-request-type"
        control.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        return control
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        context.coordinator.swap = swap
        context.coordinator.pickup = pickup
        context.coordinator.overnight = overnight
        for index in [1, 2] where control.isEnabledForSegment(at: index) != canChooseOvernight {
            control.setEnabled(canChooseOvernight, forSegmentAt: index)
        }
        if control.selectedSegmentIndex != selectedIndex { control.selectedSegmentIndex = selectedIndex }
        let font = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: control.traitCollection)
        let selectedFont = UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        // Reapplying identical title attributes invalidates the composer's UIKit layout underneath the picker.
        if control.titleTextAttributes(for: .normal)?[.font] as? UIFont != font {
            control.setTitleTextAttributes([.font: font], for: .normal)
        }
        if control.titleTextAttributes(for: .selected)?[.font] as? UIFont != selectedFont {
            control.setTitleTextAttributes([.font: selectedFont], for: .selected)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(swap: swap, overnight: overnight, pickup: pickup) }
    final class Coordinator: NSObject {
        var swap: () -> Void
        var overnight: () -> Void
        var pickup: () -> Void
        init(swap: @escaping () -> Void, overnight: @escaping () -> Void, pickup: @escaping () -> Void) {
            self.swap = swap
            self.overnight = overnight
            self.pickup = pickup
        }
        @objc func changed(_ control: UISegmentedControl) {
            if control.selectedSegmentIndex == 0 { swap() }
            else if control.selectedSegmentIndex == 1 { overnight() }
            else if control.selectedSegmentIndex == 2 { pickup() }
        }
    }
}

extension FamilyDay {
    func swapDateSummary(for sortedKeys: [String], relativeTo origin: Date? = nil, locale: Locale) -> String {
        guard let first = sortedKeys.first.flatMap(date), let last = sortedKeys.last.flatMap(date) else { return "" }
        let includingYear = origin.map {
            !calendar.isDate(first, equalTo: $0, toGranularity: .year) ||
                !calendar.isDate(last, equalTo: $0, toGranularity: .year)
        } ?? false
        if calendar.dateComponents([.day], from: first, to: last).day == sortedKeys.count - 1 {
            return swapDateRange(from: first, through: last, includingYear: includingYear, locale: locale)
        }
        let label = swapDateRange(from: first, through: first, includingYear: includingYear, locale: locale)
        return String(localized: "\(label) + \(sortedKeys.count - 1) more")
    }

    func swapDateRange(from start: Date, through end: Date, includingYear: Bool = false, locale: Locale = .autoupdatingCurrent) -> String {
        let crossesYear = !calendar.isDate(start, equalTo: end, toGranularity: .year)
        if calendar.isDate(start, inSameDayAs: end) {
            let style = Date.FormatStyle.dateTime.month(.abbreviated).day().locale(locale)
            return format(start, style: includingYear ? style.year() : style)
        }
        var style = Date.IntervalFormatStyle().month(.abbreviated).day().locale(locale)
        if includingYear || crossesYear { style = style.year() }
        style.timeZone = calendar.timeZone
        return style.format(start..<end).components(separatedBy: "–")
            .map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "–")
    }
}
