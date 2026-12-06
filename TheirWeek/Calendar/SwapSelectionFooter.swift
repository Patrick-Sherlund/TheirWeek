import SwiftUI

struct SwapSelectionSummary: View {
    let day: FamilyDay
    let monthStart: Date
    let side: SwapSide
    let selected: Set<String>
    let coverCount: Int
    let coParentName: String
    let edit: () -> Void
    let remove: (String) -> Void

    private var countLabel: String {
        let direction = side == .cover ? "cover" : "return"
        let noun = selected.count == 1 ? "night" : "nights"
        return "\(selected.count) \(direction) \(noun) selected"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(countLabel)
                .font(.headline)
                .foregroundStyle(selected.isEmpty ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("swap-selected-count")
            SwapSelectionDates(day: day, selected: selected, edit: edit, remove: remove)
            helper
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var helper: some View {
        switch side {
        case .cover:
            let month = day.key(monthStart).prefix(7)
            let thisMonth = selected.lazy.filter { $0.hasPrefix(month) }.count
            let otherMonths = selected.count - thisMonth
            if otherMonths > 0 {
                Text("\(thisMonth) this month · \(otherMonths) in other months")
                    .accessibilityIdentifier("swap-month-breakdown")
            }
        case .returnNights:
            if coverCount > 0 {
                let noun = coverCount == 1 ? "night" : "nights"
                Text("\(coParentName) would cover \(coverCount) \(noun).")
                    .accessibilityIdentifier("swap-cover-count")
            }
        }
    }
}

struct SwapSelectionDates: View {
    let day: FamilyDay
    let selected: Set<String>
    let edit: () -> Void
    let remove: (String) -> Void

    @State private var rowWidth: CGFloat = 0
    @Environment(Appearance.self) private var appearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale

    private let spacing: CGFloat = 6
    private let minimumTarget: CGFloat = 44
    private var tint: Color { appearance.tint(for: scheme) }

    @ViewBuilder var body: some View {
        if !selected.isEmpty {
            let keys = selected.sorted()
            // Only measure prefixes that could physically fit, even for a long selection.
            let capacity = min(keys.count, Int((rowWidth + spacing) / (minimumTarget + spacing)))
            let dates = keys.prefix(capacity).compactMap(day.date)
            let includeYear = keys.first?.prefix(4) != keys.last?.prefix(4)
            ViewThatFits(in: .horizontal) {
                ForEach((1..<(dates.count + 1)).reversed(), id: \.self) { visible in
                    HStack(spacing: spacing) {
                        ForEach(dates.prefix(visible), id: \.self) { date in
                            chip(date, includeYear: includeYear)
                        }
                        if visible < keys.count { overflow(keys.count - visible) }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                overflow(keys.count, showAll: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { rowWidth = $0 }
        }
    }

    private func chip(_ date: Date, includeYear: Bool) -> some View {
        let key = day.key(date)
        let label = day.swapDateRange(from: date, through: date, includingYear: includeYear, locale: locale)
        return Button { remove(key) } label: {
            HStack(spacing: 5) {
                Text(label).font(.subheadline.weight(.semibold))
                Image(systemName: "xmark").font(.caption.weight(.semibold))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(tint.opacity(scheme == .dark ? 0.16 : 0.09), in: Capsule())
            .overlay { Capsule().strokeBorder(tint.opacity(0.32)) }
            .frame(minWidth: minimumTarget, minHeight: minimumTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(day.fullDate(date))")
        .accessibilityIdentifier("swap-chip-" + key)
    }

    private func overflow(_ count: Int, showAll: Bool = false) -> some View {
        let label: LocalizedStringKey = showAll ? "See all \(count)" : "+\(count) more"
        return Button(action: edit) {
            HStack(spacing: 3) {
                Text(label)
                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(tint)
            .frame(minWidth: minimumTarget, minHeight: minimumTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .accessibilityHint("Review all selected nights")
        .accessibilityIdentifier("swap-selected-more")
    }
}

struct SelectedSwapNights: View {
    let day: FamilyDay
    let names: [String]
    let editorTitle: String
    let apply: (Set<String>) -> Void

    private let months: [String: [String]]
    @State private var checked: Set<String>
    @State private var toolbarHeight: CGFloat = 62
    @State private var contentHeight: CGFloat = 165
    @ScaledMetric(relativeTo: .body) private var minimumTileWidth: CGFloat = 96
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(Appearance.self) private var appearance

    init(schedule: SwapSchedule, side: SwapSide, dates: Set<String>, apply: @escaping (Set<String>) -> Void) {
        self.init(day: schedule.day, names: schedule.children.map { schedule.childNames[$0.id] ?? $0.eventChildName },
                  title: schedule.title(side), dates: dates, apply: apply)
    }

    init(day: FamilyDay, names: [String], title: String, dates: Set<String>, apply: @escaping (Set<String>) -> Void) {
        self.day = day
        self.names = names
        self.editorTitle = title
        self.apply = apply
        months = Dictionary(grouping: dates.sorted()) { String($0.prefix(7)) }
        _checked = State(initialValue: dates)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let availableWidth = proxy.size.width - 40
                let count = min(3, max(1, Int((availableWidth + 8) / (minimumTileWidth + 8))))
                let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if typeSize.isAccessibilitySize {
                            title.fixedSize(horizontal: false, vertical: true)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(names.formatted(.list(type: .and).locale(locale)))
                                .font(.body)
                                .accessibilityIdentifier("swap-selected-children")
                            Text(checked.count == 1 ? "1 night selected" : "\(checked.count) nights selected")
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("swap-selected-count-summary")
                        }
                        ForEach(months.keys.sorted(), id: \.self) { month in
                            if let first = day.date(month + "-01") {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(day.format(first, style: .dateTime.month(.wide).year().locale(locale)))
                                        .font(.headline)
                                        .foregroundStyle(.secondary)
                                        .accessibilityAddTraits(.isHeader)
                                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                                        ForEach(months[month] ?? [], id: \.self) { key in
                                            if let date = day.date(key) { tile(key, date: date) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                    .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("swap-selected-dates-scroll")
            }
            .onGeometryChange(for: CGFloat.self, of: { ceil($0.safeAreaInsets.top) }) { height in
                if height > 0 { toolbarHeight = height }
            }
            .modalSheetPage()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { cancel }
                    .withoutSharedToolbarBackground()
                if !typeSize.isAccessibilitySize {
                    ToolbarItem(placement: .principal) { title }
                }
                ToolbarItem(placement: .confirmationAction) { done }
                    .withoutSharedToolbarBackground()
            }
        }
        .tint(appearance.tint(for: scheme))
        .presentationDetents([.height(toolbarHeight + contentHeight)])
        .presentationDragIndicator(.visible)
        .modalSheetSurface()
        .modalSheetBackdrop { dismiss() }
        .presentationContentInteraction(.scrolls)
    }

    private var title: some View {
        Text(editorTitle)
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("swap-selected-title")
    }

    private var cancel: some View {
        Button { dismiss() } label: {
            Text("Cancel")
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .accessibilityIdentifier("swap-selected-cancel")
    }

    private var done: some View {
        Button {
            apply(checked)
            dismiss()
        } label: {
            Text("Done")
                .fontWeight(.semibold)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .accessibilityIdentifier("swap-selected-done")
    }

    private func tile(_ key: String, date: Date) -> some View {
        let isChecked = checked.contains(key)
        let label = day.format(date, style: .dateTime.weekday(.abbreviated).day().locale(locale))
        return Button {
            if isChecked { checked.remove(key) } else { checked.insert(key) }
        } label: {
            HStack(spacing: 4) {
                Text(label).font(.body.weight(.medium))
                Spacer(minLength: 0)
                SwapNightIndicator(checked: isChecked, eligible: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(ModalSheetColors.card, in: .rect(cornerRadius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.fullDate(date))
        .accessibilityValue(isChecked ? "" : "Not selected")
        .accessibilityAddTraits(isChecked ? .isSelected : [])
        .accessibilityIdentifier("swap-selected-night-" + key)
    }
}

private struct SwapNightIndicator: View {
    let checked: Bool
    var eligible = true

    @Environment(\.colorScheme) private var scheme
    @Environment(Appearance.self) private var appearance

    var body: some View {
        let colors = appearance.primaryActionColors(for: scheme, enabled: true, pressed: false)
        ZStack {
            if checked {
                Circle().fill(colors.fill)
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(colors.label)
            } else if eligible {
                Circle().strokeBorder(.secondary, lineWidth: 1.5)
            } else {
                Image(systemName: "minus").font(.body.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}
