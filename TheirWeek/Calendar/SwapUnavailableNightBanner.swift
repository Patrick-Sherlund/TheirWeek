import SwiftUI

struct SwapNightFeedback: Identifiable {
    let id = UUID()
    let date: Date
    let title: String
    let reason: String
    let requestID: String?
}

struct SwapUnavailableNightBanner: View {
    let feedback: SwapNightFeedback
    let viewRequest: (String) -> Void
    let dismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @GestureState private var touching = false
    @State private var remaining = lifetime
    @State private var deadline: ContinuousClock.Instant?

    private static let lifetime: Duration = .seconds(3)
    private static let amber = ModalSheetColors.warningAmber
    private var paused: Bool { touching || voiceOver || switchControl }

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 0) {
                message
                requestAction
            }
            .fixedSize(horizontal: false, vertical: true)
            // Lengthy messages can scroll independently of both banner actions.
            VStack(alignment: .leading, spacing: 0) {
                ScrollView { message }.scrollBounceBehavior(.basedOnSize)
                requestAction
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.amber.opacity(0.055))
        .background(Color(uiColor: .tertiarySystemBackground))
        .overlay(alignment: .topTrailing) { dismissButton }
        .overlay(alignment: .bottom) { progressLine }
        .clipShape(.rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Self.amber.opacity(0.28), lineWidth: 0.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .contentShape(.rect(cornerRadius: 14))
        .simultaneousGesture(DragGesture(minimumDistance: 0).updating($touching) { _, pressed, _ in
            pressed = true
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("swap-unavailable-banner")
        .onChange(of: paused, initial: true) { _, paused in
            let now = ContinuousClock.now
            if paused {
                if let deadline { remaining = max(.zero, now.duration(to: deadline)) }
                deadline = nil
            } else if deadline == nil {
                deadline = now.advanced(by: remaining)
            }
        }
        .task(id: deadline) {
            guard let target = deadline else { return }
            do { try await ContinuousClock().sleep(until: target) } catch { return }
            guard !Task.isCancelled, deadline == target, !paused else { return }
            dismiss()
        }
    }

    private var textInset: CGFloat { typeSize.isAccessibilitySize ? 14 : 42 }

    private var message: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "nosign")
                    .scaleEffect(x: -1, y: 1)
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 20)
                    .foregroundStyle(Self.amber)
                    .accessibilityHidden(true)
                Text(feedback.title)
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("swap-month-inspection-date")
            }
            .padding(.leading, 14)
            .padding(.trailing, 44)
            Text(feedback.reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("swap-month-inspection-reason")
                .padding(.leading, textInset)
                .padding(.trailing, 14)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 12)
        .padding(.bottom, feedback.requestID == nil ? 12 : 0)
    }

    @ViewBuilder private var requestAction: some View {
        if let requestID = feedback.requestID {
            Button { viewRequest(requestID) } label: {
                HStack(spacing: 4) {
                    Text("View request")
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("swap-inspected-request-" + requestID)
            .padding(.leading, textInset)
            .padding(.trailing, 14)
            .padding(.bottom, 3)
        }
    }

    private var dismissButton: some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
        .accessibilityIdentifier("swap-unavailable-dismiss")
    }

    private var progressLine: some View {
        GeometryReader { bounds in
            if let deadline {
                TimelineView(.periodic(from: .now, by: reduceMotion ? 1 : 1.0 / 30)) { _ in
                    let fraction = ContinuousClock.now.duration(to: deadline) / Self.lifetime
                    Self.amber.frame(width: bounds.size.width * min(1, max(0, fraction)))
                }
            } else {
                Self.amber.frame(width: bounds.size.width * (remaining / Self.lifetime))
            }
        }
        .frame(height: 2)
        .background(Self.amber.opacity(0.18))
        .padding(.horizontal, 12)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
