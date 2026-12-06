import SwiftUI

enum Hue: String, CaseIterable, Identifiable {
    case fern, lagoon, blue, iris, plum, berry, ember, ochre
    var id: Self { self }
    var label: String { rawValue.capitalized }

    func color(dark: Bool, pressed: Bool = false) -> Color {
        let rgb: (Int,Int,Int)
        switch (self, dark) {
        case (.fern,false): rgb = (47,98,62)
        case (.fern,true): rgb = (154,217,166)
        case (.lagoon,false): rgb = (12,100,92)
        case (.lagoon,true): rgb = (125,218,197)
        case (.blue,false): rgb = (30,91,156)
        case (.blue,true): rgb = (151,198,251)
        case (.iris,false): rgb = (79,77,157)
        case (.iris,true): rgb = (183,178,255)
        case (.plum,false): rgb = (111,65,135)
        case (.plum,true): rgb = (213,176,240)
        case (.berry,false): rgb = (147,54,90)
        case (.berry,true): rgb = (247,163,192)
        case (.ember,false): rgb = (153,70,44)
        case (.ember,true): rgb = (253,173,143)
        case (.ochre,false): rgb = (123,86,26)
        case (.ochre,true): rgb = (234,200,132)
        }
        func channel(_ byte: Int) -> Double {
            let value = Double(byte) / 255
            guard pressed else { return value }
            // Shift the surface away from its label for visible feedback with full contrast.
            return value + ((dark ? 1 : 0) - value) * 0.16
        }
        return Color(.sRGB, red: channel(rgb.0), green: channel(rgb.1), blue: channel(rgb.2))
    }

    /// Native menu items use an original-color image for each sample.
    fileprivate func menuSwatch(dark: Bool) -> UIImage {
        let size = CGSize(width: 18, height: 18)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            renderer.cgContext.setFillColor(UIColor(color(dark: dark)).cgColor)
            renderer.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
        }.withRenderingMode(.alwaysOriginal)
    }

}

struct PrimaryActionColors {
    let fill: Color
    let label: Color
}

@MainActor @Observable
final class Appearance {
    private var prefix = ""
    var mode: String { didSet { UserDefaults.standard.set(mode, forKey:prefix+"mode") } }
    var light: Hue { didSet { UserDefaults.standard.set(light.rawValue, forKey:prefix+"light") } }
    var dark: Hue { didSet { UserDefaults.standard.set(dark.rawValue, forKey:prefix+"dark") } }
    var scheme: ColorScheme? { mode == "Dark" ? .dark : (mode == "Light" ? .light : nil) }

    init(user: String) {
        let key = "appearance."+user+"."
        prefix = key
        mode = UserDefaults.standard.string(forKey:key+"mode") ?? "Light"
        light = Hue(rawValue:UserDefaults.standard.string(forKey:key+"light") ?? "") ?? .plum
        dark = Hue(rawValue:UserDefaults.standard.string(forKey:key+"dark") ?? "") ?? .plum
    }

    private func palette(for system: ColorScheme) -> (hue: Hue, night: Bool) {
        let night = (scheme ?? system) == .dark
        return (night ? dark : light, night)
    }

    func tint(for system: ColorScheme) -> Color {
        let (hue, night) = palette(for: system)
        return hue.color(dark: night)
    }

    func primaryActionColors(for system: ColorScheme, enabled: Bool, pressed: Bool,
                             role: ButtonRole? = nil, accent: Hue? = nil) -> PrimaryActionColors {
        let (hue, night) = palette(for: system)
        if !enabled {
            return PrimaryActionColors(fill: Color(white: night ? 0.20 : 0.90),
                                       label: Color(white: night ? 0.76 : 0.36))
        }
        if role == .destructive {
            let traits = UITraitCollection {
                $0.userInterfaceStyle = night ? .dark : .light
                $0.accessibilityContrast = .high
            }
            let red = UIColor.systemRed.resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            red.getRed(&r, green: &g, blue: &b, alpha: &a)
            func channel(_ value: CGFloat) -> Double {
                Double(pressed ? value + ((night ? 1 : 0) - value) * 0.16 : value)
            }
            return PrimaryActionColors(fill: Color(.sRGB, red: channel(r), green: channel(g), blue: channel(b)),
                                       label: night ? .black : .white)
        }
        return PrimaryActionColors(fill: (accent ?? hue).color(dark: night, pressed: pressed), label: night ? .black : .white)
    }

    func familySetupAccent(for system: ColorScheme) -> Color {
        let (hue, night) = palette(for: system)
        if !night, hue == .plum, UserDefaults.standard.object(forKey: prefix + "light") == nil {
            return Color(red: 0.36, green: 0.035, blue: 0.34)
        }
        return hue.color(dark: night)
    }
}

struct FamilySetupPalette {
    let scheme: ColorScheme
    let contrast: ColorSchemeContrast
    var isOnModalSheet = false
    private var dark: Bool { scheme == .dark }
    var ink: Color { dark ? Color(red: 0.98, green: 0.95, blue: 0.98) : Color(red: 0.10, green: 0.04, blue: 0.12) }
    var secondaryInk: Color { dark ? Color(white: 0.79) : Color(red: 0.36, green: 0.34, blue: 0.37) }
    var pageColor: Color {
        if isOnModalSheet { return ModalSheetColors.surface }
        return dark ? Color(red: 0.065, green: 0.053, blue: 0.073) : Color(red: 0.983, green: 0.978, blue: 0.970)
    }
    var cardColor: Color {
        if isOnModalSheet { return ModalSheetColors.card }
        return dark ? Color(red: 0.13, green: 0.11, blue: 0.14) : .white
    }
    var divider: Color { contrast == .increased ? secondaryInk : (dark ? Color(white: 0.34) : Color(red: 0.83, green: 0.81, blue: 0.83)) }
}

struct AppearanceControls: View {
    var portraitPreviewHeight: CGFloat? = nil
    @Environment(Appearance.self) private var appearance
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.colorSchemeContrast) private var contrast

    private var night: Bool { (appearance.scheme ?? systemScheme) == .dark }

    var body: some View {
        if verticalSize == .compact && !typeSize.isAccessibilitySize {
            HStack(alignment: .center, spacing: 20) {
                owlScene.frame(maxHeight: 245)
                choices
            }
        } else {
            VStack(alignment: .leading, spacing: 18) {
                owlScene
                choices
            }
        }
    }

    @ViewBuilder private var sceneBounds: some View {
        if let portraitPreviewHeight, verticalSize != .compact {
            Color.clear.frame(maxWidth: .infinity).frame(height: portraitPreviewHeight)
        } else {
            Color.clear.aspectRatio(600.0 / 565.0, contentMode: .fit)
        }
    }

    private var owlScene: some View {
        sceneBounds
            .overlay {
                WoodlandOwl(night: night, hue: night ? appearance.dark : appearance.light)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Woodland owl")
            .accessibilityValue(night ? "Awake under the moon" : "Dozing in the sunshine")
            .accessibilityAddTraits(.isImage)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 12) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 4))
                : AnyLayout(HStackLayout(spacing: 4))
            layout {
                modeButton("Light", icon: "sun.max")
                modeButton("Dark", icon: "moon")
                modeButton("System", icon: "circle.lefthalf.filled")
            }
            .padding(4)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
            .overlay { outline(17) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Appearance mode")

            accentMenu
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
                .overlay { outline(17) }
        }
    }

    private func outline(_ radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .strokeBorder(Color(uiColor: contrast == .increased ? .label : .separator), lineWidth: contrast == .increased ? 1.5 : 0.5)
            .allowsHitTesting(false)
    }

    private func modeButton(_ mode: String, icon: String) -> some View {
        let selected = appearance.mode == mode
        let label = mode == "System" ? "Auto" : mode
        return Button { appearance.mode = mode } label: {
            HStack(spacing: 6) {
                Image(systemName: selected ? "checkmark" : icon)
                    .accessibilityHidden(true)
                Text(label).fixedSize(horizontal: false, vertical: true)
                if typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            }
            .font(.subheadline.weight(selected ? .bold : .medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(selected ? (night ? Color.black : .white) : .primary)
            .background {
                if selected { RoundedRectangle(cornerRadius: 13).fill(appearance.tint(for: systemScheme)) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityHint(mode == "System" ? "Follows the iPhone’s appearance" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var accentMenu: some View {
        @Bindable var settings = appearance
        let title = "Accent color"
        let hue = night ? settings.dark : settings.light
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 10))

        return Menu {
            Picker(title, selection: night ? $settings.dark : $settings.light) {
                ForEach(Hue.allCases) { choice in
                    Label {
                        Text(choice.label)
                    } icon: {
                        Image(uiImage: choice.menuSwatch(dark: night))
                            .renderingMode(.original)
                            .accessibilityHidden(true)
                    }
                    .tag(choice)
                }
            }
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 9)
                    .fill(night ? Color(white: 0.13) : Color(white: 0.98))
                    .frame(width: 34, height: 34)
                    .overlay { Circle().fill(hue.color(dark: night)).frame(width: 18, height: 18) }
                    .overlay { outline(9) }
                    .accessibilityHidden(true)
                layout {
                    Text(title).font(.body.weight(.semibold))
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Text(hue.label).font(.subheadline)
                }
                if typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold)).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(.primary)
            .contentShape(.rect)
        }
        .accessibilityLabel(title)
        .accessibilityValue(hue.label)
    }
}
