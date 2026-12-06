import SwiftUI

extension View {
    /// Keep UIKit's modal dimming and send a tap outside the sheet to its Close or Cancel action.
    func modalSheetBackdrop(isActive: Bool = true, handleDismissAttempt: Bool = false,
                            onDismiss: @escaping () -> Void) -> some View {
        // Both branches have the same view type, so pushing a new dismissal owner preserves navigation state.
        let content = isActive ? accessibilityAction(.escape, onDismiss) : accessibilityAddTraits([])
        return content.presentationBackgroundInteraction(.disabled)
            .background {
                if isActive {
                    SheetBackdropTap(handleDismissAttempt: handleDismissAttempt, onDismiss: onDismiss)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

extension UIViewController {
    var enclosingSheetPresentation: UISheetPresentationController? {
        var ancestor: UIViewController? = self
        while let controller = ancestor {
            if controller.presentingViewController?.presentedViewController === controller,
               let sheet = controller.sheetPresentationController {
                return sheet
            }
            ancestor = controller.parent
        }
        return nil
    }
}

private struct SheetBackdropTap: UIViewControllerRepresentable {
    let handleDismissAttempt: Bool
    let onDismiss: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.handleDismissAttempt = handleDismissAttempt
        controller.onDismiss = onDismiss
    }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.detach() }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var onDismiss: (() -> Void)?
        var handleDismissAttempt = false
        private weak var sheet: UISheetPresentationController?
        private let dismissAttempt = DismissAttempt()
        private lazy var outsideTap: UITapGestureRecognizer = {
            let gesture = UITapGestureRecognizer(target: self, action: #selector(tappedBackdrop))
            gesture.delegate = self
            return gesture
        }()

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let sheet = enclosingSheetPresentation, let container = sheet.containerView else { return }
            self.sheet = sheet
            container.addGestureRecognizer(outsideTap)
            if handleDismissAttempt, sheet.delegate !== dismissAttempt {
                // During a push UIKit can deliver the new appearance before the
                // previous page has detached. Keep the underlying system delegate.
                dismissAttempt.original = (sheet.delegate as? DismissAttempt)?.original ?? sheet.delegate
                dismissAttempt.attempt = { [weak self] in self?.onDismiss?() }
                sheet.delegate = dismissAttempt
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            detach()
        }

        func detach() {
            outsideTap.view?.removeGestureRecognizer(outsideTap)
            if let sheet, sheet.delegate === dismissAttempt { sheet.delegate = dismissAttempt.original }
            dismissAttempt.attempt = nil
            sheet = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let sheet, sheet.presentedViewController.presentedViewController == nil,
                  let surface = sheet.presentedView else { return false }
            let point = touch.location(in: surface)
            guard surface.bounds.contains(point) else { return true }
            if #available(iOS 26, *) {
                // UIKit hit-tests the rectangular hosting view even in the exposed
                // corners of a floating sheet. Use the radii of the actual presentation.
                let outline = UnevenRoundedRectangle(topLeadingRadius: surface.effectiveRadius(corner: .topLeft),
                                                     bottomLeadingRadius: surface.effectiveRadius(corner: .bottomLeft),
                                                     bottomTrailingRadius: surface.effectiveRadius(corner: .bottomRight),
                                                     topTrailingRadius: surface.effectiveRadius(corner: .topRight))
                return !outline.path(in: surface.bounds).contains(point)
            }
            if let path = surface.layer.shadowPath, path.boundingBoxOfPath == surface.bounds {
                return !path.contains(point)
            }
            // Earlier sheet presentations clip the hosted content with CALayer.
            var clip = sheet.presentedViewController.viewIfLoaded
            while let view = clip, view.isDescendant(of: surface) {
                let layer = view.layer
                if layer.masksToBounds, layer.cornerRadius > 0, view.convert(view.bounds, to: surface) == surface.bounds {
                    let radius = layer.cornerRadius
                    let corners = layer.maskedCorners
                    let outline = UnevenRoundedRectangle(
                        topLeadingRadius: corners.contains(.layerMinXMinYCorner) ? radius : 0,
                        bottomLeadingRadius: corners.contains(.layerMinXMaxYCorner) ? radius : 0,
                        bottomTrailingRadius: corners.contains(.layerMaxXMaxYCorner) ? radius : 0,
                        topTrailingRadius: corners.contains(.layerMaxXMinYCorner) ? radius : 0,
                        style: layer.cornerCurve == .continuous ? .continuous : .circular)
                    return !outline.path(in: view.bounds).contains(touch.location(in: view))
                }
                clip = view.superview
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // The system also recognizes a tap on its dimming surface. Run the form's
            // dismissal policy first, including when the form needs to remain open.
            otherGestureRecognizer is UITapGestureRecognizer
        }

        @objc private func tappedBackdrop() { onDismiss?() }
    }

    /// A form can route a native dismissal attempt through its draft policy. UIKit
    /// and SwiftUI retain ownership of the other presentation and detent callbacks.
    private final class DismissAttempt: NSObject, UISheetPresentationControllerDelegate {
        weak var original: UISheetPresentationControllerDelegate?
        var attempt: (() -> Void)?

        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool { false }
        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) { attempt?() }

        override func responds(to aSelector: Selector!) -> Bool {
            super.responds(to: aSelector) || original?.responds(to: aSelector) == true
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            original?.responds(to: aSelector) == true ? original : super.forwardingTarget(for: aSelector)
        }
    }
}
