import SwiftUI

/// The earlier period is always the turning sheet. Reversing a turn retraces
/// the same fold from its current position, even before the first turn settles.
struct CalendarPageTurn<Content> {
    struct Page {
        let start: Date
        let content: Content
        let selection: Date?
    }

    let earlier: Page
    let later: Page
    let towardLater: Bool
    let startPhase: Double
    let id = UUID()
    private var began: CFTimeInterval?
    var landing: Page { towardLater ? later : earlier }
    var duration: Double { 0.4 * abs((towardLater ? 1 : 0) - startPhase) }

    init(from source: Page, to destination: Page) {
        towardLater = source.start < destination.start
        earlier = towardLater ? source : destination
        later = towardLater ? destination : source
        startPhase = towardLater ? 0 : 1
    }

    init(reversing turn: Self) {
        earlier = turn.earlier
        later = turn.later
        towardLater = !turn.towardLater
        startPhase = turn.phase(at: CACurrentMediaTime())
    }

    mutating func start() {
        began = CACurrentMediaTime()
    }

    private func phase(at time: CFTimeInterval) -> Double {
        guard let began else { return startPhase }
        let travel = max(0, time - began) / 0.4
        return min(1, max(0, startPhase + (towardLater ? travel : -travel)))
    }

    var peelProgress: Float {
        let p = phase(at: CACurrentMediaTime())
        return Float(p * p * (3 - 2 * p))
    }
}

struct CalendarTurningPages<Content, PageContent: View>: View {
    let turn: CalendarPageTurn<Content>
    let paper: Color
    var bottomCornerRadius: CGFloat = 0
    var isWeek = false
    @ViewBuilder var page: (CalendarPageTurn<Content>.Page) -> PageContent
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base = page(turn.later)
        let front = page(turn.earlier)
        let dark: Float = scheme == .dark ? 1 : 0
        let radius = bottomCornerRadius
        let weekMaterial: Float = isWeek ? 1 : 0
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius,
                                           style: .circular)
        TimelineView(.animation) { _ in
            let progress = turn.peelProgress
            CalendarPageCanvas(peelProgress: CGFloat(progress)) {
                base
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                    .background(paper, in: shape)
                    .clipShape(shape)
                front
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                    .background(paper)
                    .clipShape(shape)
                    // The ink and paper share one texture, so the curl casts a
                    // single translucent shadow over the destination.
                    .drawingGroup(opaque: radius == 0)
                    .visualEffect { content, geometry in
                        content.layerEffect(
                            ShaderLibrary.calendarPagePeel(.boundingRect, .float(progress),
                                                           .float(dark), .color(paper), .float(radius), .float(weekMaterial)),
                            maxSampleOffset: geometry.size
                        )
                    }
                    .clipShape(shape)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Print both faces on the same sheet, resizing it with the fold when the periods
/// have different numbers of event lanes. Their text stays at its natural size.
private struct CalendarPageCanvas: Layout {
    let peelProgress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let pageProposal = ProposedViewSize(width: proposal.width, height: nil)
        let base = subviews[0].sizeThatFits(pageProposal)
        let front = subviews[1].sizeThatFits(pageProposal)
        return CGSize(width: proposal.width ?? max(front.width, base.width),
                      height: front.height + (base.height - front.height) * peelProgress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for face in subviews {
            face.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// Allocate the space of six ordinary weeks. Short months spread their rows
/// over the same sheet. Closure lanes and larger text keep their intrinsic height.
struct CalendarPageWeekLayout: Layout {
    let minimumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rowProposal = ProposedViewSize(width: proposal.width, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(rowProposal) }
        return CGSize(width: proposal.width ?? sizes.map(\.width).max() ?? 0,
                      height: max(minimumHeight, sizes.reduce(0) { $0 + $1.height }))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rowProposal = ProposedViewSize(width: bounds.width, height: nil)
        let heights = subviews.map { $0.sizeThatFits(rowProposal).height }
        // Four-week February retains the compact calendar's ordinary row rhythm.
        let gap = heights.count > 4
            ? max(0, bounds.height - heights.reduce(0, +)) / CGFloat(heights.count - 1)
            : 0
        var y = bounds.minY
        for (row, height) in zip(subviews, heights) {
            row.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: rowProposal)
            y += height + gap
        }
    }
}
