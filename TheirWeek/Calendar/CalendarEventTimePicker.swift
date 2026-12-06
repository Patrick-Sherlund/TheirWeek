import SwiftUI

struct CalendarEventTimePicker: View {
    let title: LocalizedStringKey
    let date: Date
    let day: FamilyDay
    let apply: (Int) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var minute: Int

    init(title: LocalizedStringKey, date: Date, day: FamilyDay, minute: Int, apply: @escaping (Int) -> Void) {
        self.title = title
        self.date = date
        self.day = day
        self.apply = apply
        _minute = State(initialValue: minute)
    }

    var body: some View {
        CalendarEventPickerSheet(title: title, doneID: "event-time-done", initialContentHeight: 236, apply: { apply(minute) }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(day.format(date, style: .dateTime.weekday(.wide).month(.wide).day().locale(locale)))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("event-time-context")
                DatePicker(title, selection: clock, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .environment(\.timeZone, day.calendar.timeZone)
                    .frame(maxWidth: .infinity)
                    .frame(height: typeSize > .large ? nil : 190)
                    .clipped()
                    .background(ModalSheetColors.card, in: .rect(cornerRadius: 16))
                    .accessibilityIdentifier("event-time-wheel")
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 4)
        }
    }

    private var clock: Binding<Date> {
        Binding {
            day.eventTime(on: date, minute: minute)
        } set: { selected in
            minute = day.calendar.component(.hour, from: selected) * 60 + day.calendar.component(.minute, from: selected)
        }
    }
}
