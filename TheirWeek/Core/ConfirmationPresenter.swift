import SwiftUI

struct AppConfirmation {
    let text: String
    let accessibilityID: String
}

/// One presenter per signed-in session, shared by tab content, onboarding and sheets.
@MainActor @Observable
final class ConfirmationPresenter {
    private weak var window: UIWindow?
    private var accent = UIColor.systemBlue
    private var queued: AppConfirmation?
    private var pill: ConfirmationPill?
    private weak var layoutHost: UIView?
    private var timeout: Task<Void, Never>?
    private let footers = NSHashTable<UIView>.weakObjects()
    private var bottomPosition: NSLayoutConstraint?
    private var displayLink: CADisplayLink?

    fileprivate func attach(to window: UIWindow?, accent: UIColor) {
        guard let window else { return }
        self.window = window
        self.accent = accent
        pill?.setAccent(accent)
        schedulePresentation()
    }

    func show(_ confirmation: AppConfirmation) {
        dismiss()
        queued = confirmation
        schedulePresentation()
    }

    func dismiss() {
        queued = nil
        timeout?.cancel()
        timeout = nil
        displayLink?.invalidate()
        displayLink = nil
        bottomPosition = nil
        pill?.removeFromSuperview()
        pill = nil
        layoutHost = nil
    }

    private func schedulePresentation() {
        guard queued != nil, window != nil else { return }
        // Sheet dismissal and UIViewRepresentable updates can both arrive inside SwiftUI's layout pass.
        DispatchQueue.main.async { [weak self] in self?.presentQueuedConfirmation() }
    }

    private func presentQueuedConfirmation() {
        guard let confirmation = queued, var owner = window?.rootViewController else { return }
        while let presented = owner.presentedViewController {
            if presented.isBeingDismissed, let transition = presented.transitionCoordinator {
                // A nested presentation may still be closing after its inner sheet's callback.
                if transition.animate(alongsideTransition: nil, completion: { [weak self] _ in
                    self?.schedulePresentation()
                }) { return }
            }
            if presented.isBeingDismissed { break }
            owner = presented
        }
        owner.loadViewIfNeeded()
        guard let host = owner.viewIfLoaded, let container = host.superview else { return }
        queued = nil
        let banner = ConfirmationPill(confirmation: confirmation, accent: accent)
        pill = banner
        layoutHost = host
        // SwiftUI owns the hosting view's children. A sibling survives updates to the returning page.
        container.insertSubview(banner, aboveSubview: host)
        let safe = host.safeAreaLayoutGuide
        // Prefer the bottom safe edge. The keyboard and visible controls can raise the pill.
        let bottom = banner.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12)
        bottom.priority = .defaultHigh
        bottomPosition = bottom
        NSLayoutConstraint.activate([
            bottom,
            banner.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -12),
            banner.bottomAnchor.constraint(lessThanOrEqualTo: host.keyboardLayoutGuide.topAnchor, constant: -12),
            banner.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            banner.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 16),
            banner.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -16)
        ])
        refreshObstacles()
        // Compact sheets can transform their content without laying out the footer again.
        // Follow those transforms only while the confirmation is on screen.
        let link = CADisplayLink(target: self, selector: #selector(refreshObstacles))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
        if !UIAccessibility.isReduceMotionEnabled {
            banner.alpha = 0
            UIView.animate(withDuration: 0.18) { banner.alpha = 1 }
        }
        var spoken = AttributedString(confirmation.text)
        spoken.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(spoken).post()
        timeout = Task { [weak self, weak banner] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, let banner, self.pill === banner else { return }
            if UIAccessibility.isReduceMotionEnabled {
                self.dismiss()
            } else {
                UIView.animate(withDuration: 0.22, animations: { banner.alpha = 0 }) { [weak self] _ in
                    if self?.pill === banner { self?.dismiss() }
                }
            }
        }
    }

    fileprivate func updateFooter(_ view: UIView) {
        if view.window == nil { footers.remove(view) } else { footers.add(view) }
        refreshObstacles()
    }

    @objc fileprivate func refreshObstacles() {
        guard let bottomPosition, let host = layoutHost, let window = host.window else { return }
        let safeBottom = host.safeAreaLayoutGuide.layoutFrame.maxY
        var edge = safeBottom
        for footer in footers.allObjects where footer.isVisible(inside: host) {
            edge = min(edge, footer.convert(footer.bounds, to: host).minY)
        }
        if let root = window.rootViewController, let bar = visibleTabBar(in: root, inside: host) {
            edge = min(edge, bar.convert(bar.bounds, to: host).minY)
        }
        let keyboard = host.keyboardLayoutGuide.layoutFrame
        if !keyboard.isEmpty { edge = min(edge, keyboard.minY) }
        let gap = window.convert(CGRect(x: 0, y: 0, width: 1, height: 12), to: host).height
        let offset = edge - safeBottom - gap
        if abs(bottomPosition.constant - offset) > 0.01 { bottomPosition.constant = offset }
    }

    private func visibleTabBar(in controller: UIViewController, inside host: UIView) -> UITabBar? {
        if let tabs = controller as? UITabBarController, tabs.tabBar.isVisible(inside: host) { return tabs.tabBar }
        for child in controller.children where child.viewIfLoaded?.window != nil {
            if let bar = visibleTabBar(in: child, inside: host) { return bar }
        }
        return nil
    }
}

private extension UIView {
    func isVisible(inside host: UIView) -> Bool {
        guard !bounds.isEmpty, window != nil, isDescendant(of: host),
              convert(bounds, to: host).intersects(host.bounds) else { return false }
        var ancestor: UIView? = self
        while let view = ancestor {
            if view.isHidden || view.alpha < 0.01 { return false }
            if view === host { break }
            ancestor = view.superview
        }
        return true
    }
}

private final class ConfirmationPill: UIVisualEffectView {
    private let icon = UIImageView()

    init(confirmation: AppConfirmation, accent: UIColor) {
        super.init(effect: UIBlurEffect(style: .systemMaterial))
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        accessibilityLabel = confirmation.text
        accessibilityIdentifier = confirmation.accessibilityID

        let label = UILabel()
        label.text = confirmation.text
        label.textColor = .label
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium))
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        icon.contentMode = .scaleAspectFit
        icon.isAccessibilityElement = false
        setAccent(accent)
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 7),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -7)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func setAccent(_ color: UIColor) {
        icon.image = UIImage(systemName: "checkmark.circle.fill",
                             withConfiguration: UIImage.SymbolConfiguration(paletteColors: [.systemBackground, color]))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.height / 2, 24)
    }
}

struct ConfirmationAttachment: UIViewRepresentable {
    let presenter: ConfirmationPresenter
    let accent: Color

    func makeUIView(context: Context) -> Attachment { Attachment() }
    func updateUIView(_ view: Attachment, context: Context) {
        view.presenter = presenter
        view.accent = UIColor(accent)
        view.updateWindow()
    }

    static func dismantleUIView(_ view: Attachment, coordinator: ()) {
        view.presenter = nil
    }

    final class Attachment: UIView {
        weak var presenter: ConfirmationPresenter?
        var accent = UIColor.systemBlue

        func updateWindow() { presenter?.attach(to: window, accent: accent) }
        override func didMoveToWindow() { super.didMoveToWindow(); updateWindow() }
        override func layoutSubviews() { super.layoutSubviews(); presenter?.refreshObstacles() }
    }
}

extension View {
    /// Mark the whole pinned footer so even a multiline action stays usable while feedback is visible.
    func confirmationActionBar() -> some View {
        background { ConfirmationFooterAnchor().allowsHitTesting(false).accessibilityHidden(true) }
    }
}

private struct ConfirmationFooterAnchor: UIViewRepresentable {
    @Environment(ConfirmationPresenter.self) private var presenter: ConfirmationPresenter?

    func makeUIView(context: Context) -> Anchor { Anchor() }
    func updateUIView(_ view: Anchor, context: Context) {
        view.presenter = presenter
        presenter?.updateFooter(view)
    }

    final class Anchor: UIView {
        weak var presenter: ConfirmationPresenter?
        override func didMoveToWindow() { super.didMoveToWindow(); presenter?.updateFooter(self) }
        override func layoutSubviews() { super.layoutSubviews(); presenter?.updateFooter(self) }
    }
}
