import SwiftUI

struct AcceptedScheduleReceipt: View {
    let record: FamilyRecord
    let cycle: CustodyCycle?
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @Environment(\.swapCalendarFocus) private var calendarFocus

    var body: some View {
        let day = cycle?.days ?? FamilyDay(zone: store.familyZone)
        let childIDs = ScheduleRequestScope.childIDs(in: record)
        let dates = if let cycle { AcceptedScheduleDates(cycle: cycle, childIDs: childIDs) }
                    else { AcceptedScheduleDates(record: record, day: day) }
        let parents = ScheduleRequestScope.participants(for: record, store: store, cycle: cycle)
        let names = ScheduleRequestScope.childNames(for: record, children: store.children)
        let childNames = Dictionary(zip(childIDs, names),
                                    uniquingKeysWith: { first, _ in first })
        let senderID = ScheduleRequestScope.senderID(for: record)
        let sender = ScheduleRequestScope.participantName(senderID, in: record, store: store) ?? "Parent"
        // Legacy cycles may record the assignments and sender, but no decision participant.
        let acceptedByID = cycle == nil ? ScheduleRequestScope.recordedRecipientID(for: record) : record.payload["recipient"]
        let receiptID = cycle == nil ? "accepted-swap" : "accepted-cycle"

        receiptLayout(canDiscloseMonths: cycle != nil && dates.months.count > 1, scrollID: receiptID + "-scroll") { showsDisclosures in
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "checkmark.circle").fontWeight(.semibold)
                            .accessibilityHidden(true)
                        Text(cycle == nil ? "Swap accepted" : "Schedule accepted")
                            .accessibilityIdentifier("schedule-request-status")
                    }
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    Text("For \(names.formatted(.list(type: .and).locale(locale)))")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("schedule-request-children")
                }
                .padding(.bottom, cycle == nil ? 8 : 0)
                if let cycle {
                    cycleTerms(cycle)
                    attributions(senderID: senderID, sender: sender, acceptedByID: acceptedByID)
                }
                AcceptedScheduleDateCards(dates: dates, day: day, parents: parents, childNames: childNames,
                                          listIdentifier: receiptID + "-list", showsMonthDisclosures: showsDisclosures)
                if cycle == nil {
                    attributions(senderID: senderID, sender: sender, acceptedByID: acceptedByID)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SwapRequestFooter {} action: {
                Button("View in Calendar") {
                    if let first = dates.nights.first {
                        calendarFocus?.wrappedValue = SwapCalendarDestination(dateKey: first.id, childIDs: Set(dates.childIDs))
                    }
                }
                .buttonStyle(PrimaryAction())
                .disabled(dates.nights.isEmpty)
                .accessibilityIdentifier(receiptID + "-calendar")
            }
        }
    }

    @ViewBuilder private func attributions(senderID: String, sender: String, acceptedByID: String?) -> some View {
        let sent = CaregiverAvatarRow(personID: senderID, name: sender) {
            Text("Sent by \(sender)").accessibilityIdentifier("schedule-request-sender")
        }
        if let id = acceptedByID, !id.isEmpty {
            let name = ScheduleRequestScope.participantName(id, in: record, store: store) ?? "Co-parent"
            let accepted = CaregiverAvatarRow(personID: id, name: name) {
                Text("Accepted by \(name)")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    sent
                    accepted
                }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) {
                    sent
                    accepted
                }
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .accessibilityRepresentation {
                Text("Sent by \(sender) · Accepted by \(name)")
                    .accessibilityIdentifier(cycle == nil ? "accepted-swap-participants" : "accepted-cycle-participants")
            }
        } else {
            sent.font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func receiptLayout<Content: View>(
        canDiscloseMonths: Bool, scrollID: String, @ViewBuilder content: (Bool) -> Content
    ) -> some View {
        if canDiscloseMonths {
            // Always test the fully expanded receipt at its actual width. Toggling
            // a month in the scrolling version cannot change the fit decision.
            ViewThatFits(in: .vertical) {
                content(false).fixedSize(horizontal: false, vertical: true)
                ScrollView { content(true) }
                    .accessibilityIdentifier(scrollID)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ScrollView { content(false) }
                .accessibilityIdentifier(scrollID)
        }
    }

    private func cycleTerms(_ cycle: CustodyCycle) -> some View {
        let pattern = cycle.pattern == .weekly ? cycle.pattern.rawValue : cycle.pattern.rawValue + " rotation"
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(pattern) · \(Text(repeatInterval(for: cycle.cycleLength)).foregroundStyle(.secondary))")
                .accessibilityIdentifier("accepted-cycle-pattern")
            if let minute = cycle.handoffMinute {
                // Recurring terms describe a wall-clock time, including when the anchor falls on a DST transition.
                let clock = FamilyDay(zone: .gmt).format(Date(timeIntervalSince1970: Double(minute * 60)),
                                                        style: .dateTime.hour().minute().locale(locale))
                Text("Handoff time · \(clock)")
                    .accessibilityIdentifier("accepted-cycle-handoff")
            }
            if let minute = cycle.initialPickupMinute, let start = cycle.days.date(cycle.anchor) {
                Text("First-day pickup · \(cycle.days.clock(cycle.days.time(on: start, minute: minute)))")
            }
            if let note = record.payload["note"], !note.isEmpty { Text(note) }
        }
        .font(.subheadline)
    }

    private func repeatInterval(for nights: Int) -> LocalizedStringKey {
        if nights.isMultiple(of: 7) {
            let weeks = nights / 7
            return weeks == 1 ? "Repeats every week" : "Repeats every \(weeks) weeks"
        }
        return nights == 1 ? "Repeats every day" : "Repeats every \(nights) days"
    }
}
