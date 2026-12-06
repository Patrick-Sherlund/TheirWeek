import SwiftUI

enum ModalSheetColors {
    static let surface = Color(uiColor: .secondarySystemBackground)
    static let card = Color(uiColor: .tertiarySystemFill)
    static let warningAmber = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 1, green: 0.8, blue: 0.44, alpha: 1)
        }
        return UIColor(red: 0.56, green: 0.32, blue: 0.03, alpha: 1)
    })
}

private struct ModalSheetContext: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isOnModalSheet: Bool {
        get { self[ModalSheetContext.self] }
        set { self[ModalSheetContext.self] = newValue }
    }
}

extension View {
    /// The presentation owns the foreground material throughout its navigation stack.
    @ViewBuilder func modalSheetSurface() -> some View {
        let content = scrollContentBackground(.hidden).environment(\.isOnModalSheet, true)
        if #available(iOS 18, *) {
            content.presentationBackground(.regularMaterial)
        } else {
            content.presentationBackground(ModalSheetColors.surface)
        }
    }

    /// Pushed pages otherwise cover the presentation material with an opaque system background.
    @ViewBuilder func modalSheetPage() -> some View {
        if #available(iOS 18, *) {
            containerBackground(.clear, for: .navigation)
        } else {
            // The navigation container background API is unavailable on iOS 17.
            frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ModalSheetColors.surface, ignoresSafeAreaEdges: .all)
        }
    }
}
