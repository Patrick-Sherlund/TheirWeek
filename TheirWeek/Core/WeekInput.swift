import SwiftUI

struct WeekInput<Content: View>: View {
    enum Presentation { case standard, familySetup }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private let label: String
    private let isFocused: Bool
    private let isInvalid: Bool
    private let takeFocus: () -> Void
    private let content: Content
    private let presentation: Presentation

    init(_ label: String, focus: FocusState<Bool>.Binding, presentation: Presentation = .standard,
         isInvalid: Bool = false, @ViewBuilder content: () -> Content) {
        self.label = label
        self.isFocused = focus.wrappedValue
        self.takeFocus = { focus.wrappedValue = true }
        self.content = content()
        self.presentation = presentation
        self.isInvalid = isInvalid
    }

    init<Value>(_ label: String, focus: FocusState<Value?>.Binding, equals value: Value, presentation: Presentation = .standard,
                isInvalid: Bool = false,
                @ViewBuilder content: () -> Content) where Value: Hashable {
        self.label = label
        self.isFocused = focus.wrappedValue == value
        self.takeFocus = { focus.wrappedValue = value }
        self.content = content()
        self.presentation = presentation
        self.isInvalid = isInvalid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ink)
                .accessibilityHidden(true)
            content
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(ink)
                .accessibilityLabel(label)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: presentation == .familySetup ? 44 : 48, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(fieldColor)
                        .onTapGesture(perform: takeFocus)
                        .accessibilityHidden(true)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(border, lineWidth: isFocused || isInvalid || contrast == .increased ? 2 : 1)
                        .allowsHitTesting(false)
                }
        }
    }

    private var border: AnyShapeStyle {
        if isInvalid { return AnyShapeStyle(Color.red) }
        return isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(outline)
    }

    private var outline: Color {
        if contrast == .increased { return .primary }
        if presentation == .familySetup {
            return scheme == .dark ? Color(red: 0.56, green: 0.50, blue: 0.57) : Color(red: 0.58, green: 0.55, blue: 0.59)
        }
        return Color(white: scheme == .dark ? 0.60 : 0.44)
    }
    private var fieldColor: Color {
        if presentation == .familySetup { return scheme == .dark ? Color(red: 0.11, green: 0.09, blue: 0.12) : .white }
        return Color(white: scheme == .dark ? 0.12 : 0.985)
    }
    private var ink: Color {
        if presentation == .familySetup, scheme == .light { return Color(red: 0.10, green: 0.04, blue: 0.12) }
        return .primary
    }
}
