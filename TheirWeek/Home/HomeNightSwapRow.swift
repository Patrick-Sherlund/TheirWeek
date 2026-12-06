import SwiftUI

struct HomeNightSwapRow: View {
    let swap: HomeNightSwap
    let unread: Bool
    let action: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var dateSize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .footnote) private var parentSize: CGFloat = 13.5
    @ScaledMetric(relativeTo: .caption) private var captionSize: CGFloat = 12.5

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Night swap").font(.headline)
                    Spacer(minLength: 0)
                    HomeChevron().foregroundStyle(.secondary)
                }
                Text("For \(swap.childrenLabel)")
                    .font(.system(size: parentSize))
                    .foregroundStyle(.secondary)
                    .padding(.top, 3)
                exchange.padding(.top, 10)
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .foregroundStyle(.primary)
            .padding(.vertical, 12)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color(uiColor: .separator).opacity(0.45), lineWidth: 0.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibleSummary)
        .accessibilityValue(unread ? Text("Unread") : Text(""))
        .accessibilityIdentifier("home-request-" + swap.id)
    }

    @ViewBuilder private var exchange: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    parentLabel(swap.requester, requester: true)
                    nights(swap.requester)
                }
                VStack(alignment: .leading, spacing: 3) {
                    parentLabel(swap.reviewer, requester: false)
                    nights(swap.reviewer)
                }
            }
        } else {
            // Give wrapped names a common header row so the two first dates always line up.
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .top, spacing: 22) {
                    parentLabel(swap.requester, requester: true)
                    parentLabel(swap.reviewer, requester: false)
                }
                HStack(alignment: .top, spacing: 22) {
                    nights(swap.requester)
                    nights(swap.reviewer)
                }
                .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                    GeometryReader { geometry in
                        if let center = exchangeCenter(in: geometry, layouts: layouts) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .position(center)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private func role(_ side: HomeNightSwap.Side, requester: Bool) -> String {
        requester ? String(localized: "\(side.parent.name) asks for", locale: locale)
                  : String(localized: "\(side.parent.name) gets in return", locale: locale)
    }

    private func parentLabel(_ side: HomeNightSwap.Side, requester: Bool) -> some View {
        let parent = side.parent
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            ParentAvatar(name: parent.name, color: CalendarMonthParent.color(scheme: scheme, sage: parent.isSage, swatch: true),
                         photo: store.parentPhoto(for: parent.id), size: .small)
                .alignmentGuide(.firstTextBaseline) { size in size.height / 2 + parentSize * 0.34 }
            Text(role(side, requester: requester))
                .font(.system(size: parentSize))
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func nightCount(_ side: HomeNightSwap.Side) -> String {
        side.nightCount == 1 ? String(localized: "1 night", locale: locale)
                             : String(localized: "\(side.nightCount) nights", locale: locale)
    }

    private func nights(_ side: HomeNightSwap.Side) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            NightSwapDateRanges(spacing: dateSize * 0.24) {
                ForEach(side.ranges.indices, id: \.self) { index in
                    // Keep each date endpoint together if a long range needs two lines.
                    let range = side.ranges[index]
                        .replacingOccurrences(of: " ", with: "\u{00A0}")
                        .replacingOccurrences(of: "–", with: "–\u{200B}")
                    dateText(range + (index == side.ranges.count - 1 ? "" : ","),
                             isRequester: side.parent.id == swap.requester.parent.id)
                        .font(.system(size: dateSize, weight: .semibold))
                }
            }
            Text(nightCount(side))
                .font(.system(size: captionSize))
                .foregroundStyle(.secondary)
        }
        .padding(.leading, ParentAvatar.Size.small.diameter + 6)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private struct SwapDateText: TextAttribute {
        let isRequester: Bool
    }

    private func dateText(_ range: String, isRequester: Bool) -> Text {
        // An endpoint can wrap after a space on a narrow phone. Measure only the printed parts.
        let mark = SwapDateText(isRequester: isRequester)
        let words = range.components(separatedBy: "\u{00A0}")
        return words.dropFirst().reduce(Text(verbatim: words[0]).customAttribute(mark)) { label, word in
            Text("\(label)\(Text(verbatim: "\u{00A0}"))\(Text(verbatim: word).customAttribute(mark))")
        }
    }

    private func exchangeCenter(in geometry: GeometryProxy, layouts: Text.LayoutKey.Value) -> CGPoint? {
        // A side can contain several range labels on the first line, or one range that wraps.
        // Read the laid-out line inside each Text, before the column's leading inset and frame.
        let dates = layouts.flatMap { anchored -> [(requester: Bool, bounds: CGRect)] in
            guard let line = anchored.layout.first else { return [] }
            let origin = geometry[anchored.origin]
            return line.compactMap { run in
                guard let side = run[SwapDateText.self] else { return nil }
                return (side.isRequester, run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
        func firstLine(of requester: Bool) -> CGRect? {
            let bounds = dates.filter { $0.requester == requester }.map(\.bounds)
            guard let top = bounds.min(by: { $0.minY < $1.minY }) else { return nil }
            return bounds.filter { $0.minY <= top.midY && $0.maxY >= top.midY }
                .reduce(top) { $0.union($1) }
        }
        guard let requester = firstLine(of: true), let reviewer = firstLine(of: false) else { return nil }
        let (left, right) = requester.midX < reviewer.midX ? (requester, reviewer) : (reviewer, requester)
        return CGPoint(x: (left.maxX + right.minX) / 2, y: (left.midY + right.midY) / 2)
    }

    private var accessibleSummary: String {
        [String(localized: "Night swap", locale: locale), String(localized: "For \(swap.childrenLabel)", locale: locale),
         String(localized: "Waiting for \(swap.reviewer.parent.name)", locale: locale), swap.yearSubtitle,
         role(swap.requester, requester: true), swap.requester.datesLabel, nightCount(swap.requester),
         role(swap.reviewer, requester: false), swap.reviewer.datesLabel, nightCount(swap.reviewer)]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// Place whole date ranges together. A range longer than its entire column can wrap within itself.
private struct NightSwapDateRanges: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(in: proposal.width, subviews: subviews)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(in: bounds.width, subviews: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(in width: CGFloat?, subviews: Subviews) -> [CGRect] {
        let limit = width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, bottom: CGFloat = 0
        return subviews.map { view in
            let natural = view.sizeThatFits(.unspecified)
            let size = natural.width <= limit ? natural : view.sizeThatFits(.init(width: limit, height: nil))
            if x > 0 && x + size.width > limit {
                x = 0
                y = bottom
            }
            let frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
            x = frame.maxX + spacing
            bottom = max(bottom, frame.maxY)
            return frame
        }
    }
}
