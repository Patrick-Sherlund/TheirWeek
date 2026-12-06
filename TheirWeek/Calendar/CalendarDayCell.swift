import SwiftUI

/// The date foreground shared by Month and Week. The owning calendar paints its custody bands underneath.
struct CalendarDayCell: View {
    enum Selection {
        case none
        case unbanded
        case band(leading: Bool, trailing: Bool)
        case startDate(Color)
    }

    let number: Int
    let font: Font
    let numberHeight: CGFloat
    let topInset: CGFloat
    let todaySize: CGFloat
    let todayLabel: String?
    let isPast: Bool
    var emphasized = false
    var selection = Selection.none

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize

    static func captionHeight(size: CGFloat) -> CGFloat { ceil(size * 1.25) + 2 }

    /// Month fades the elapsed dates of the current month in the displayed calendar's time zone.
    static func usesPastInk(on date: Date, today: Date, in calendar: Calendar) -> Bool {
        calendar.isDate(date, equalTo: today, toGranularity: .month)
            && calendar.compare(date, to: today, toGranularity: .day) == .orderedAscending
    }

    static func numeralInk(past: Bool, scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        if contrast == .increased {
            return past ? (scheme == .dark ? Color(white: 0.84) : Color(white: 0.23)) : .primary
        }
        if scheme == .light { return past ? Color(white: 0.33) : .primary }
        return past ? Color(red: 189/255, green: 193/255, blue: 198/255) : Color(red: 248/255, green: 248/255, blue: 249/255)
    }

    static func selectionInk(scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color {
        scheme == .dark && contrast == .standard ? Color(red: 249/255, green: 249/255, blue: 251/255) : .primary
    }

    static func selectionWidth(contrast: ColorSchemeContrast) -> CGFloat { contrast == .increased ? 2 : 1.5 }

    static func bandShape(height: CGFloat, leading: Bool, trailing: Bool) -> UnevenRoundedRectangle {
        let left = leading ? height / 2 : 0
        let right = trailing ? height / 2 : 0
        return UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left,
                                      bottomTrailingRadius: right, topTrailingRadius: right)
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let todayLabel {
                    CalendarTodayMarker(label: todayLabel, size: todaySize)
                        .foregroundStyle(Self.numeralInk(past: false, scheme: scheme, contrast: contrast))
                        .padding(.bottom, 2)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: topInset, alignment: .bottom)
            .accessibilityHidden(true)

            Text(number.formatted())
                .font(font.monospacedDigit().weight(todayLabel != nil || emphasized ? .semibold : .regular))
                .foregroundStyle(Self.numeralInk(past: isPast, scheme: scheme, contrast: contrast))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, typeSize.isAccessibilitySize ? 4 : 0)
                .frame(minWidth: 0, maxWidth: .infinity)
                .frame(height: numberHeight)
                .overlay { outline }
        }
    }

    @ViewBuilder private var outline: some View {
        let ink = Self.selectionInk(scheme: scheme, contrast: contrast)
        let width = Self.selectionWidth(contrast: contrast)
        switch selection {
        case .none:
            EmptyView()
        case .band(let leading, let trailing):
            Self.bandShape(height: numberHeight, leading: leading, trailing: trailing)
                .strokeBorder(ink, lineWidth: width)
        case .unbanded:
            Circle().strokeBorder(ink, lineWidth: width).aspectRatio(1, contentMode: .fit)
        case .startDate(let color):
            Capsule().strokeBorder(color, lineWidth: width).frame(maxWidth: numberHeight)
        }
    }
}
