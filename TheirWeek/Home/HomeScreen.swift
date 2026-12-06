import SwiftUI

/// The dashboard reads the same authorized workspace that supplies the family's Calendar.
struct HomeScreen: View {
    let openSettings: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: HomeDestination?
    @State private var cycles = [String: CustodyCycle]()
    @State private var scheduleReadFailed = false
    @State private var loadedScope: String?
    @State private var now = DevelopmentFixture.calendarNow

    var body: some View {
        let awaiting = store.calendarMembershipAwaitingSnapshot(for: store.accountID)
        let day = FamilyDay(zone: awaiting.flatMap { TimeZone(identifier: $0.zone) } ?? store.familyZone)
        let waitingForFamily = store.signedIn && store.lastChecked == nil && store.familyResolution != .ready
        let snapshot = !waitingForFamily && loadedScope == store.calendarDraftScope
            ? HomeSnapshot(store: store, now: now, deviceCycles: cycles) : nil
        // Keep the minute clock for the rest of Home, waking sooner at a pickup boundary.
        let nextMinute = day.calendar.dateInterval(of: .minute, for: now)?.end ?? now.addingTimeInterval(60)
        let deadline = scenePhase == .active ? min(nextMinute, snapshot?.nextPickupRefresh ?? nextMinute) : nil
        GeometryReader { geometry in
            let compact = geometry.size.width <= 369
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    heading(today: day.format(now, style: .dateTime.weekday(.wide).month(.wide).day().locale(locale)))
                    if waitingForFamily {
                        if store.familyResolution == .waiting {
                            ProgressView("Loading family calendar…").accessibilityIdentifier("home-loading")
                        } else {
                            retry("Couldn’t load your family calendar.", identifier: "home-load-retry")
                        }
                    } else if let snapshot {
                        if scheduleReadFailed {
                            retry("Couldn’t read the saved custody schedule.", identifier: "home-schedule-retry")
                        } else {
                            HomeCustodyCard(snapshot: snapshot, now: now, compact: compact)
                                .padding(.bottom, 4)
                        }
                        if store.signedIn && !store.online && store.lastChecked != nil {
                            Text("Offline · showing saved family data")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        HomeFeed(snapshot: snapshot, now: now, open: { selection = $0 })
                    } else {
                        ProgressView("Loading family calendar…")
                    }
                }
                .padding(.horizontal, compact ? 12 : 16)
                .padding(.top, 6)
                .padding(.bottom, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("home-scroll")
            .refreshable { await reload() }
        }
        .navigationTitle("Home")
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { readSchedules() }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willEnterForegroundNotification)) { _ in
            now = DevelopmentFixture.calendarNow
        }
        .task(id: deadline) {
            guard let deadline else { return }
            var instant = DevelopmentFixture.calendarNow
            while instant < deadline {
                do { try await Task.sleep(for: .seconds(deadline.timeIntervalSince(instant)), tolerance: .zero) }
                catch { return }
                instant = DevelopmentFixture.calendarNow
            }
            if !Task.isCancelled { now = instant }
        }
        .onChange(of: store.calendarDraftScope) {
            selection = nil
            readSchedules()
        }
        .onChange(of: store.organizerCalendarMembership?.organizerPlans) { readSchedules() }
        .onChange(of: store.approvedRevision) { readSchedules() }
        .onChange(of: store.children.map(\.id)) { readSchedules() }
        .onChange(of: store.coParentID) { readSchedules() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { readSchedules() }
        }
        .requestFeedbackSheet(item: $selection) { item in
            HomeDetail(destination: item, cycles: cycles, now: now, close: { selection = nil })
        }
    }

    private func heading(today: String) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Home").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Text(today).font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityIdentifier("home-date")
            }
            Spacer(minLength: 12)
            Button(action: openSettings) {
                Image(systemName: "gearshape").font(.title3.weight(.medium))
                    .frame(width: 44, height: 44)
                    .background(Color(uiColor: .secondarySystemBackground), in: .circle)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("open-settings")
        }
    }

    private func retry(_ message: LocalizedStringKey, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(message).foregroundStyle(.secondary)
            Button("Try again") { Task { await reload() } }.frame(minHeight: 44)
                .accessibilityIdentifier(identifier)
        }
    }

    private func readSchedules() {
        now = DevelopmentFixture.calendarNow
        loadedScope = store.calendarDraftScope
        do {
            cycles = try HomeSnapshot.deviceCycles(in: store)
            scheduleReadFailed = false
        } catch {
            cycles = [:]
            scheduleReadFailed = true
        }
    }

    private func reload() async {
        await store.refresh()
        readSchedules()
    }
}

enum HomeDestination: Identifiable {
    case request(String)
    case requests
    case activity
    case events
    case event(CalendarOccurrence)

    var id: String {
        switch self {
        case .request(let id): "request-" + id
        case .requests: "request-list"
        case .activity: "activity-history"
        case .events: "event-list"
        case .event(let event): "event-" + event.id
        }
    }
}

extension FamilyDay {
    func homeDate(_ date: Date, relativeTo now: Date, locale: Locale) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today", locale: locale) }
        if calendar.isDate(date, inSameDayAs: adding(-1, to: now)) { return String(localized: "Yesterday", locale: locale) }
        if calendar.isDate(date, inSameDayAs: adding(1, to: now)) { return String(localized: "Tomorrow", locale: locale) }
        let style: Date.FormatStyle = calendar.isDate(date, equalTo: now, toGranularity: .year)
            ? .dateTime.weekday(.abbreviated).month(.abbreviated).day()
            : .dateTime.month(.abbreviated).day().year()
        return format(date, style: style.locale(locale))
    }
}

func homeChildNames(_ ids: [String], family: [CustodySetupChild], locale: Locale) -> String {
    let affected = Set(ids)
    if family.count > 1, affected == Set(family.map(\.id)) {
        if family.count == 2 { return String(localized: "Both children", locale: locale) }
        return String(localized: "All \(family.count) children", locale: locale)
    }
    return family.filter { affected.contains($0.id) }.map { $0.pickerName(in: family) }
        .formatted(.list(type: .and).locale(locale))
}

struct HomeChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
            .accessibilityHidden(true)
    }
}
