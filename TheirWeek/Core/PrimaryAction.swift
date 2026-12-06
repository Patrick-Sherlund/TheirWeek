import SwiftUI

struct PrimaryAction: ButtonStyle {
    enum Placement { case fullWidth, compact, toolbar, request }
    enum Outline { case neutral, accent }

    private let placement: Placement
    private let outline: Outline?
    private let accent: Hue?
    @Environment(Appearance.self) private var appearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled

    init(_ placement: Placement = .fullWidth, outline: Outline? = nil, accent: Hue? = nil) {
        self.placement = placement
        self.outline = outline
        self.accent = accent
    }

    func makeBody(configuration: Configuration) -> some View {
        let colors = appearance.primaryActionColors(for: scheme, enabled: isEnabled,
                                                    pressed: configuration.isPressed, role: configuration.role, accent: accent)
        let inToolbar = placement == .toolbar
        let metrics: (font: Font, cornerRadius: CGFloat, minimumHeight: CGFloat) = switch placement {
        case .fullWidth: (.headline, 14, 50)
        case .compact: (.headline, 14, 44)
        case .toolbar: (.body.weight(.semibold), 16, 32)
        // The floating sheet scales its content slightly even after presentation settles.
        case .request: (.subheadline.weight(.semibold), 10, 47)
        }
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius)
        let labelColor: Color = switch outline {
        case .neutral: isEnabled ? .primary : .secondary
        case .accent: isEnabled ? appearance.tint(for: scheme) : .secondary
        case nil: colors.label
        }
        configuration.label
            .font(metrics.font)
            .foregroundStyle(labelColor)
            .tint(labelColor)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, inToolbar ? 12 : 16)
            .padding(.vertical, inToolbar ? 5 : 10)
            .frame(maxWidth: placement == .fullWidth || placement == .request ? .infinity : nil,
                   minHeight: metrics.minimumHeight)
            .background {
                if let outline {
                    shape.fill(configuration.isPressed ? Color(uiColor: .tertiarySystemFill) : .clear)
                        .overlay {
                            shape.strokeBorder(outline == .accent ? labelColor : .secondary,
                                               lineWidth: outline == .accent && placement != .request ? 1.5 : 1)
                        }
                } else {
                    shape.fill(colors.fill)
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder func withoutSharedToolbarBackground() -> some ToolbarContent {
        if #available(iOS 26.0, *) { sharedBackgroundVisibility(.hidden) }
        else { self }
    }
}
