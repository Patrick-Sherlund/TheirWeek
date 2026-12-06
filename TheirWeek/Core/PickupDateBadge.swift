import SwiftUI

/// Home and Day Details use the receiving caregiver’s calendar palette for the date tile.
struct PickupDateBadge: View {
    enum Placement { case home, dayDetails }

    let date: Date
    let day: FamilyDay
    let parent: CalendarMonthParent?
    var placement: Placement = .home

    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    var body: some View {
        let width: CGFloat = placement == .home ? 53 : 51
        let stripHeight: CGFloat = placement == .home ? 16 : 15
        let bodyHeight: CGFloat = placement == .home ? 30 : 28
        let weekday = day.format(date, style: .dateTime.weekday(.abbreviated).locale(locale))
        let monthDay = day.format(date, style: .dateTime.month(.abbreviated).day().locale(locale))
        let shape = RoundedRectangle(cornerRadius: 10)
        // Both appearances use the saturated caregiver band behind the white weekday.
        let band = parent.map {
            CalendarMonthParent.calendarBandColor(scheme: .dark, contrast: contrast, sage: $0.isSage)
        } ?? Color(white: 0.35)
        let swatch = parent.map { CalendarMonthParent.color(scheme: scheme, sage: $0.isSage, swatch: true) } ?? .secondary
        VStack(spacing: 0) {
            Text(weekday.uppercased(with: locale))
                .font(.system(size: 10 * textScale, weight: .bold))
                .tracking(textScale)
                .foregroundStyle(.white)
                .padding(.horizontal, typeSize.isAccessibilitySize ? 4 : 0)
                .frame(minHeight: 13 * textScale)
                .frame(maxWidth: .infinity, minHeight: stripHeight * textScale)
                .background(band)
            Text(monthDay)
                .font(.system(size: 14 * textScale, weight: .semibold))
                .padding(.horizontal, typeSize.isAccessibilitySize ? 4 : 0)
                .frame(minHeight: 17 * textScale)
                .frame(maxWidth: .infinity, minHeight: bodyHeight * textScale)
                .background(swatch.opacity(0.16))
        }
        .multilineTextAlignment(.center)
        .frame(minWidth: min(width, width * textScale), maxWidth: typeSize.isAccessibilitySize ? nil : width * textScale)
        .fixedSize(horizontal: typeSize.isAccessibilitySize, vertical: true)
        .clipShape(shape)
        .overlay { shape.strokeBorder(swatch.opacity(0.34), lineWidth: 1) }
        .accessibilityHidden(true)
    }
}
