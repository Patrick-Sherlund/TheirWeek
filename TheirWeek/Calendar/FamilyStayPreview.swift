import Foundation

/// The effective overnight ranges are shared independently of who drives each child.
struct FamilyStayPreview {
    var current: FamilyCustodyStay
    let next: CustodyStay?
    var transportation: [StayTransportLine]

    mutating func add(child: CustodySetupChild, stay: CustodyStay, transport: StayTransportLine?) {
        var pickups = current.pickups
        for handoff in stay.handoffs {
            if let index = pickups.firstIndex(where: { $0.id == handoff.id }) {
                let shared = pickups[index]
                pickups[index] = CustodyStayPickup(pickup: shared.pickup, childIDs: shared.childIDs + [child.id],
                                                   sourceZone: shared.sourceZone, agreement: shared.agreement,
                                                   direction: shared.direction, hasRecordedTime: shared.hasRecordedTime,
                                                   hasRecordedDriver: shared.hasRecordedDriver)
            } else {
                pickups.append(handoff)
            }
        }
        current = FamilyCustodyStay(stay: current.stay, days: current.days, children: current.children + [child],
                                    pickups: pickups)
        if let transport {
            if let index = transportation.firstIndex(where: { $0.arrangement == transport.arrangement }) {
                transportation[index].childIDs.append(child.id)
            } else {
                transportation.append(transport)
            }
        }
    }
}

struct StayTransportLine {
    enum Arrangement: Hashable {
        case starts(Date)
        case handoff(localDate: String, instant: Date?, direction: HandoffDirection, driver: String?, location: String)
    }

    let arrangement: Arrangement
    var childIDs: [String]

    init(start: Date, childID: String) {
        arrangement = .starts(start)
        childIDs = [childID]
    }

    init(dayHandoff: DayStayHandoff, dateKey: String, childIDs: [String]) {
        arrangement = .handoff(localDate: dateKey, instant: dayHandoff.time, direction: dayHandoff.direction,
                               driver: dayHandoff.hasRecordedDriver ? dayHandoff.collectorID : nil,
                               location: dayHandoff.location ?? "")
        self.childIDs = childIDs
    }

    init(pickup: CustodyStayPickup) {
        let clock = FamilyDay(zone: pickup.sourceZone)
        let term = pickup.pickup
        arrangement = .handoff(localDate: clock.key(term.time), instant: pickup.hasRecordedTime ? term.time : nil,
                               direction: pickup.direction, driver: pickup.hasRecordedDriver ? term.parentID : nil,
                               location: term.location ?? "")
        childIDs = pickup.childIDs
    }

    init(handoff: ScheduledHandoff) {
        let driver = handoff.hasRecordedDriver ? handoff.current.actorID : nil
        arrangement = .handoff(localDate: handoff.current.date, instant: handoff.scheduledInstant, direction: handoff.drivingDirection,
                               driver: driver, location: handoff.current.location)
        childIDs = handoff.childIDs
    }

    func text(day: FamilyDay, now: Date, locale: Locale, children: String? = nil,
              missingDriverLabel: String? = nil, name: (String) -> String) -> String {
        func dateLabel(_ date: Date) -> String {
            var style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
            if !day.calendar.isDate(now, equalTo: date, toGranularity: .year) { style = style.year() }
            return day.format(date, style: style.locale(locale))
        }
        switch arrangement {
        case .starts(let date):
            if let children { return String(localized: "Pickup not set for \(children)", locale: locale) }
            return String(localized: "Starts \(dateLabel(date))", locale: locale)
        case let .handoff(key, instant, direction, driver, location):
            guard let date = instant ?? day.date(key) else { return "" }
            let past = instant.map { $0 < now } ?? (day.key(date) < day.key(now))
            let when: String
            if day.calendar.isDate(date, inSameDayAs: now) {
                when = String(localized: "today", locale: locale)
            } else if day.calendar.isDate(date, inSameDayAs: day.adding(1, to: now)) {
                when = String(localized: "tomorrow", locale: locale)
            } else {
                when = String(localized: "on \(dateLabel(date))", locale: locale)
            }
            let verb: String
            if let driver {
                let person = name(driver)
                if past {
                    switch direction {
                    case .pickup: verb = String(localized: "Scheduled pickup by \(person)", locale: locale)
                    case .dropoff: verb = String(localized: "Scheduled drop-off by \(person)", locale: locale)
                    }
                } else {
                    switch direction {
                    case .pickup: verb = String(localized: "\(person) picks up", locale: locale)
                    case .dropoff:
                        let subject = children ?? (childIDs.count == 1 ? String(localized: "the child", locale: locale)
                                                  : String(localized: "the children", locale: locale))
                        verb = String(localized: "\(person) drops \(subject) off", locale: locale)
                    }
                }
            } else {
                verb = past ? String(localized: "Scheduled handoff", locale: locale) : String(localized: "Handoff", locale: locale)
            }
            var phrase = verb
            if let children {
                if past || driver == nil { phrase = String(localized: "\(phrase) for \(children)", locale: locale) }
                else if direction == .pickup { phrase = String(localized: "\(phrase) \(children)", locale: locale) }
            }
            phrase = String(localized: "\(phrase) \(when)", locale: locale)
            if let instant {
                let clock = day.format(instant, style: .dateTime.hour().minute().locale(locale))
                phrase = String(localized: "\(phrase) at \(clock)", locale: locale)
            }
            var details = [phrase]
            if instant == nil { details.append(String(localized: "Time not set", locale: locale)) }
            if driver == nil { details.append(missingDriverLabel ?? String(localized: "Driver not set", locale: locale)) }
            if !location.isEmpty { details.append(location) }
            return details.joined(separator: " · ")
        }
    }
}
