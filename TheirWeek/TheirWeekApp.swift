import GoogleSignIn
import SwiftUI

enum DevelopmentFixture {
    #if DEBUG && targetEnvironment(simulator)
    struct SwapParents: Decodable {
        let parent: FamilyMember
        let coParent: FamilyMember
    }

    // A saved QA family is available for an explicit review run. Its presence is not a login.
    static let manualSwap: SwapParents? = {
        guard ProcessInfo.processInfo.environment["TW_TEST_RUN"] == nil,
              ProcessInfo.processInfo.environment["TW_REVIEW_SWAP_FAMILY"] == "1" else { return nil }
        let file = URL.applicationSupportDirectory.appending(path: "TheirWeekSimulator/swap-parents.json")
        guard let data = try? Data(contentsOf: file),
              let family = try? JSONDecoder().decode(SwapParents.self, from: data),
              UUID(uuidString: family.parent.familyID) != nil,
              family.parent.familyID == family.coParent.familyID,
              family.parent.id != family.coParent.id,
              family.parent.role == "parent", family.coParent.role == "parent" else { return nil }
        return family
    }()
    #endif

    static var run: String? {
        #if DEBUG && targetEnvironment(simulator)
        return ProcessInfo.processInfo.environment["TW_TEST_RUN"].flatMap { UUID(uuidString:$0)?.uuidString.lowercased() }
            ?? manualSwap?.parent.familyID
        #else
        return nil
        #endif
    }
    static var usesDeviceWorkspace: Bool {
        #if DEBUG && targetEnvironment(simulator)
        guard run != nil, manualSwap == nil else { return false }
        return ProcessInfo.processInfo.environment["TW_TEST_DEVICE_WORKSPACE"] == "1" || skipsSetup
        #else
        return false
        #endif
    }
    static var skipsSetup: Bool { run != nil && ProcessInfo.processInfo.environment["TW_TEST_SKIP_SETUP"] == "1" }
    #if DEBUG && targetEnvironment(simulator)
    static var swapFamily: Bool {
        if manualSwap != nil { return true }
        guard joinedFamily != nil, let fixture = ProcessInfo.processInfo.environment["TW_TEST_SIBLING_STAY"] else { return false }
        return ["swap", "swap-week", "swap-tiles", "swap-long-stay", "pending-swaps", "avatar-stay", "event-dates", "handoffs", "weekly-agenda"].contains(fixture)
    }
    #endif
    static var calendarPreviewMonth: String? {
        #if DEBUG && targetEnvironment(simulator)
        return run != nil && ProcessInfo.processInfo.environment["TW_TEST_CALENDAR_NOVEMBER"] == "1" ? "2026-11-01" : nil
        #else
        return nil
        #endif
    }
    /// UI fixtures run the family calendar against an advancing clock, including across midnight.
    static var calendarNow: Date {
        #if DEBUG && targetEnvironment(simulator)
        if let calendarOffset { return Date(timeIntervalSinceNow: calendarOffset) }
        #endif
        return .now
    }
    #if DEBUG && targetEnvironment(simulator)
    private static let calendarOffset: TimeInterval? = {
        guard run != nil, let value = ProcessInfo.processInfo.environment["TW_TEST_CALENDAR_NOW"],
              let start = try? Date(value, strategy: .iso8601) else { return nil }
        return start.timeIntervalSinceNow
    }()

    static var joinedFamily: String? {
        ProcessInfo.processInfo.environment["TW_TEST_JOINED_FAMILY"] == "1" ? run : manualSwap?.parent.familyID
    }
    #endif
}

@main
@MainActor
struct TheirWeekApp: App {
    @UIApplicationDelegateAdaptor(PhoneDelegate.self) private var delegate
    @State private var store: AppStore
    private var defaults: UserDefaults { store.signedIn ? AccountSetupPreferences.shared(for: store.accountID) : AccountSetupPreferences.device }

    init() {
        #if THEIRWEEK_POSTGREST_INTEGRATION && DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["TW_WIRE_REVIEW"] == "1",
           WorkspaceChoice.saved(in: AccountSetupPreferences.device)?.allowsAccountRestoration != false {
            struct Account: Decodable { let gatewayURL: URL, id: String, jwt: String }
            let url = URL.cachesDirectory.appending(path: "TheirWeekReviewAccount.json")
            if let bytes = try? Data(contentsOf: url),
               let account = try? JSONDecoder().decode(Account.self, from: bytes),
               let client = try? BackendClient(fixtureURL: account.gatewayURL, authenticatedUser: account.id,
                                               accessToken: account.jwt) {
                // URL launches in the invitation UI test start a new app process.
                // Its runner retires the local-only session after both launches.
                if !ProcessInfo.processInfo.arguments.contains("-KeepWireAccountForLinkLaunches") {
                    try? FileManager.default.removeItem(at: url)
                }
                _store = State(initialValue: AppStore(fixtureClient: client, userID: account.id))
                return
            }
        }
        #endif
        _store = State(initialValue: AppStore())
    }

    var body: some Scene {
        WindowGroup {
            WeekSession(user: store.accountID, opensCalendarAfterSignIn: store.isInteractiveSignIn)
                .defaultAppStorage(defaults).id(store.accountID).id(store.showsWelcome).environment(store)
                .onReceive(NotificationCenter.default.publisher(for:.weekDeviceToken)) { event in
                    store.notificationToken = event.object as? String
                    Task { try? await store.linkInstallationIfNeeded() }
                }
                .onOpenURL { url in
                    if let google = GoogleAccountConfiguration.installed, url.scheme == google.callbackScheme {
                        _ = GIDSignIn.sharedInstance.handle(url)
                        return
                    }
                    guard url.scheme == "theirweek",url.host == "join",
                          let code = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first(where:{$0.name=="code"})?.value,
                          code.count == 12 else { return }
                    let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
                    store.receiveInvite(code, firstName: items.first { $0.name == "first" }?.value,
                                        lastName: items.first { $0.name == "last" }?.value)
                }
        }
    }
}

struct WeekSession: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var confirmations = ConfirmationPresenter()
    @State private var appearance: Appearance
    @State private var childSetupDraft = ChildSetupDraft()
    @AppStorage("setup.finished") private var finished = false
    @AppStorage("setup.started") private var started = false
    @AppStorage("setup.step") private var setupStep = 1
    @AppStorage("setup.invitingCoParent") private var invitingCoParent = false
    @State private var tab = "calendar"
    @State private var setupInvitation: OrganizerSetupOffer?
    @State private var familyTab = "family"
    @State private var settingsPaths: [String: [FamilySettingsRoute]] = [:]
    @AppStorage("settings.invitationConnecting") private var settingsConnection = false
    @AppStorage("settings.returnToInvitation") private var returnToInvitation = false
    private let sessionUser: String
    @State private var alertedProposal: FamilyRecord?
    @State private var swapCalendarDestination: SwapCalendarDestination?
    @State private var calendarBrowsing = CalendarBrowsingState()

    init(user: String, opensCalendarAfterSignIn: Bool) {
        sessionUser = user
        _appearance = State(initialValue:Appearance(user:user))
        let resumeInvite = user == AppStore.localID
            ? AccountSetupPreferences.device.bool(forKey: "settings.invitationConnecting")
            : AccountSetupPreferences.shared(for: user).bool(forKey: "settings.returnToInvitation")
        _tab = State(initialValue: user == AppStore.localID || opensCalendarAfterSignIn ? "calendar" : "home")
        if resumeInvite {
            _tab = State(initialValue: "home")
            _familyTab = State(initialValue: "settings")
            _settingsPaths = State(initialValue: ["settings": [.family, .coParent], "home": [.settings, .family, .coParent]])
        }
    }

    private var needsSetup: Bool {
        !finished && store.organizerOffer?.completed != true &&
        !DevelopmentFixture.skipsSetup && (!store.signedIn || started || store.familyID == nil) &&
        store.pendingJoinRequest == nil &&
        (!store.signedIn || store.familyID != nil || store.organizerSetupStatus == .eligible)
    }

    private var requiresParentProfile: Bool {
        guard store.signedIn else { return false }
        if case .ready = store.parentProfile { return false }
        return true
    }

    // An upgraded parent can still read a family already authorized by the offline lease.
    private var hasOfflineFamilyAccess: Bool {
        guard !store.online, store.role == "parent", store.familyID != nil,
              let checked = store.lastChecked else { return false }
        switch store.parentProfile {
        case .loading, .unavailable: break
        case .needsName, .ready: return false
        }
        return (0..<86400).contains(Date().timeIntervalSince(checked))
    }

    @ViewBuilder private var parentProfileStep: some View {
        switch store.parentProfile {
        case .needsName(let name):
            NavigationStack {
                ParentProfileScreen(name: name, account: sessionUser)
            }
        case .unavailable:
            VStack(spacing: 16) {
                Text("Couldn’t open your parent profile. Check your connection.")
                Button("Try again") { Task { await store.resolveParentProfile(for: sessionUser) } }
                Button("Sign out") { Task { if store.accountID == sessionUser { await store.signOut() } } }
            }.padding()
        case .loading:
            ProgressView("Opening your profile…")
        case .ready:
            EmptyView()
        }
    }

    private var destinations: some View {
        Group {
            if store.showsWelcome { WelcomeScreen() }
            else if !store.pendingCode.isEmpty { Color(uiColor: .systemBackground) }
            else if requiresParentProfile && !hasOfflineFamilyAccess { parentProfileStep }
            else if let membership = store.calendarMembershipAwaitingSnapshot(for: sessionUser) {
                familyTabs(awaiting: membership)
            } else if store.signedIn && store.familyResolution == .waiting {
                ProgressView("Opening your family…")
            } else if store.signedIn && store.familyResolution == .unavailable {
                VStack(spacing: 16) {
                    Text("Couldn’t load your family. Check your connection.")
                    Button("Try again") { Task { await store.refresh() } }
                    Button("Sign out") { Task { await store.signOut() } }
                }.padding()
            } else if needsSetup {
                SetupFlow(childDraft: childSetupDraft, onFinish: {
                    tab = "calendar"
                    confirmations.dismiss()
                })
                    .onAppear { started = true }
            }
            else if store.signedIn && store.familyID == nil {
                TabView(selection: $familyTab) {
                    NavigationStack {
                        if store.pendingJoinRequest != nil {
                            FamilyAccountScreen()
                        } else {
                            Form {
                                if store.organizerSetupStatus == .eligible {
                                    Button("Add children") {
                                        setupStep = 1
                                        invitingCoParent = false
                                        started = true
                                        finished = false
                                    }
                                } else {
                                    OrganizerAccessSection()
                                }
                                NavigationLink("Join with an invitation code") {
                                    FamilyAccountScreen(joiningByCode: true)
                                }
                                .accessibilityIdentifier("organizer-join-code")
                            }
                            .navigationTitle(store.organizerSetupStatus == .eligible ? "Family" : "Organizer access")
                        }
                    }
                    .tabItem { Label("Family", systemImage: "person.2") }.tag("family")
                    navigationRoot("settings", showsGear: false) { SettingsScreen() }
                        .tabItem { Label("Settings", systemImage: "gearshape") }.tag("settings")
                }
            }
            else { familyTabs() }
        }
    }

    private func familyTabs(awaiting membership: FamilyMember? = nil) -> some View {
        TabView(selection: $tab) {
            if (membership?.role ?? store.role) == "parent" {
                navigationRoot("home", showsGear: false) {
                    HomeScreen(openSettings: { openSettings(from: "home") })
                }
                .tabItem { Label("Home", systemImage: "house") }.tag("home")
                Group {
                    if let membership {
                        CalendarSnapshotStatus(browsing: $calendarBrowsing,
                                               day: FamilyDay(zone: TimeZone(identifier: membership.zone) ?? .gmt),
                                               isLoading: store.familyResolution == .waiting,
                                               retry: { Task { await store.refresh() } },
                                               signOut: { Task { if store.accountID == sessionUser { await store.signOut() } } })
                    } else {
                        authorizedCalendar
                    }
                }
                .tabItem { Label("Calendar", systemImage: "calendar") }.tag("calendar")
                navigationRoot("meals") { familyContent(awaiting: membership) { MealsScreen() } }
                    .tabItem { Label("Meals", systemImage: "fork.knife") }.tag("meals")
                navigationRoot("school") { familyContent(awaiting: membership) { SchoolScreen() } }
                    .tabItem { Label("School", systemImage: "book") }.tag("school")
            }
            navigationRoot("stories") { familyContent(awaiting: membership) { StoriesScreen() } }
                .tabItem { Label("Stories", systemImage: "photo.on.rectangle") }.tag("stories")
        }
        .id(store.presentationGeneration)
        .onAppear {
            if store.organizerOffer?.state == .pending && !returnToInvitation && !settingsConnection {
                tab = "calendar"
            }
        }
    }

    @ViewBuilder private func familyContent<Content: View>(awaiting membership: FamilyMember?,
                                                           @ViewBuilder content: () -> Content) -> some View {
        if membership == nil { content() }
        else if store.familyResolution == .waiting { ProgressView("Opening your family…") }
        else {
            VStack(spacing: 12) {
                Text("Couldn’t load your family. Check your connection.")
                Button("Try again") { Task { await store.refresh() } }
            }.padding()
        }
    }

    private var authorizedCalendar: some View {
        CalendarScreen(swapDestination: $swapCalendarDestination, browsing: $calendarBrowsing)
            .task(id: CalendarOfferCheck(offer: pendingCalendarOffer, checked: store.lastChecked)) {
                guard setupInvitation == nil, let offer = pendingCalendarOffer else { return }
                do {
                    let canOffer = try await store.canOfferSetupInvitation(in: store.coParentInviteScope)
                    guard !Task.isCancelled, pendingCalendarOffer == offer else { return }
                    if canOffer { setupInvitation = offer }
                    else { offer.resolve(shown: false) }
                } catch {
                    // An uncertain read keeps the pending offer for a later authenticated refresh.
                }
            }
            .requestFeedbackSheet(item: $setupInvitation) { offer in
                CalendarInvitationSheet(isSetupCompletion: true)
                    .onAppear { if offer == store.organizerOffer { offer.resolve(shown: true) } }
            }
    }

    private struct CalendarOfferCheck: Equatable {
        let offer: OrganizerSetupOffer?
        let checked: Date?
    }

    private var pendingCalendarOffer: OrganizerSetupOffer? {
        guard tab == "calendar", phase == .active, store.online, store.familyResolution == .ready,
              store.pendingCode.isEmpty, !settingsConnection, !returnToInvitation, alertedProposal == nil,
              let offer = store.organizerOffer, offer.state == .pending else { return nil }
        return offer
    }

    private func openSettings(from origin: String) {
        settingsPaths[origin] = [.settings]
    }

    private func navigationRoot<Content: View>(_ origin: String, showsGear: Bool = true,
                                                @ViewBuilder content: () -> Content) -> some View {
        NavigationStack(path: Binding(get: { settingsPaths[origin] ?? [] },
                                      set: { settingsPaths[origin] = $0 })) {
            content()
                .toolbar {
                    if showsGear {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Settings", systemImage: "gearshape") { openSettings(from: origin) }
                                .accessibilityIdentifier("open-settings")
                        }
                    }
                }
                .navigationDestination(for: FamilySettingsRoute.self) { route in
                    switch route {
                    case .settings: SettingsScreen()
                    case .family: FamilyAccountScreen(fromSettings: true)
                    case .coParent:
                        CoParentInvitationPage(startConnection: { settingsConnection = true })
                            .onChange(of: settingsConnection, initial: true) { _, connecting in
                                if !connecting, sessionUser == store.accountID, store.signedIn {
                                    returnToInvitation = false
                                }
                            }
                    }
                }
        }
    }

    private var themedDestinations: some View {
        destinations
        .overlay { if phase != .active && store.signedIn { Color(uiColor:.systemBackground).ignoresSafeArea().accessibilityHidden(true) } }
        .onAppear {
            if store.role != "parent", store.role != "pending", !settingsConnection, !returnToInvitation { tab = "stories" }
        }
        .onChange(of:store.role) { _,role in
            if settingsConnection || returnToInvitation {
                openInvitationDraft()
            } else if role == "pending" {
                return
            } else if role != "parent" {
                tab = "stories"
            } else if tab == "stories" {
                tab = "home"
            }
        }
        .onChange(of: store.calendarDraftScope) { setupInvitation = nil }
        .onChange(of: store.familyID ?? store.calendarMembershipAwaitingSnapshot(for: sessionUser)?.familyID) {
            calendarBrowsing = CalendarBrowsingState()
        }
        .onChange(of: store.presentationGeneration) { _, _ in
            guard sessionUser == store.accountID else { return }
            if returnToInvitation || (settingsConnection && store.coParentInviteBook.hasSignInHandoff(for: store.coParentInviteScope)) {
                openInvitationDraft()
            } else {
                settingsPaths = [:]
                settingsConnection = false
            }
        }
        .invitationConnection(isPresented: Binding(
            get: { !store.showsWelcome && !requiresParentProfile && settingsConnection },
            set: { settingsConnection = $0 }
        ), onReady: openInvitationDraft)
    }

    private func openInvitationDraft() {
        guard sessionUser == store.accountID else { return }
        familyTab = "settings"
        settingsPaths["settings"] = [.family, .coParent]
        if tab == "calendar" { tab = "home" }
        settingsPaths[tab] = [.settings, .family, .coParent]
    }

    private var activeSession: some View {
        themedDestinations
        .onChange(of:phase) { _, phase in
            if phase != .active && store.signedIn { confirmations.dismiss() }
            if phase == .background {
                confirmations.dismiss()
                PendingUpdates.shared.pauseDelivery()
                store.background()
            }
        }
        .task(id: "\(phase == .active):\(sessionUser)") {
            guard phase == .active, store.signedIn, store.accountID == sessionUser else { return }
            await store.resolveParentProfile(for: sessionUser)
        }
        .task(id:"\(phase == .active):\(store.accountID):\(store.familyID ?? ""):\(store.pendingCode)") {
            guard sessionUser == store.accountID, phase == .active, store.signedIn else { return }
            store.expireLeaseIfNeeded()
            await store.refresh()
            guard !Task.isCancelled else { return }
            PendingUpdates.shared.resumeDue(store: store)
            await openCalendarAlert()
            if store.role == "parent",store.online { try? await CalendarMirror.shared.sync(store) }
            if UserDefaults.standard.bool(forKey:"alerts."+store.accountID) { UIApplication.shared.registerForRemoteNotifications() }
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(25)) } catch { return }
                store.expireLeaseIfNeeded()
                await store.refresh()
                guard !Task.isCancelled else { return }
                PendingUpdates.shared.resumeDue(store: store)
            }
        }
        .task(id:"\(phase == .active):\(store.accountID):\(store.familyID ?? "")") {
            guard sessionUser == store.accountID, phase == .active, store.signedIn, let client = store.backend else { return }
            await LiveUpdates.listen(client: client, user: sessionUser) { @MainActor [store, sessionUser] in
                guard store.accountID == sessionUser else { return }
                await store.refresh()
            }
        }
        .task(id:"lease:\(store.lastChecked?.timeIntervalSince1970 ?? 0):\(store.role)") {
            guard store.signedIn, let checked = store.lastChecked else { return }
            let deadline = checked.addingTimeInterval(store.role == "parent" ? 86400 : 60)
            do { try await Task.sleep(for:.seconds(max(0,deadline.timeIntervalSinceNow))) } catch { return }
            store.expireLeaseIfNeeded()
        }
    }

    var body: some View {
        ZStack { activeSession.accessibilityHidden(!store.pendingCode.isEmpty) }
        .onReceive(NotificationCenter.default.publisher(for:.weekChanged)) { _ in Task { await store.refresh() } }
        .onReceive(NotificationCenter.default.publisher(for:.weekAlert)) { _ in Task { await store.refresh(); await openCalendarAlert() } }
        .requestFeedbackSheet(item: $alertedProposal) { ProposalDetail(proposalID: $0.id) }
        .sheet(isPresented: Binding(get: { !store.pendingCode.isEmpty }, set: { presented in
            if !presented && store.accountID == sessionUser { store.forgetInvite() }
        })) {
            Group {
                if requiresParentProfile {
                    parentProfileStep
                } else {
                    NavigationStack {
                        FamilyAccountScreen(incomingInvitation: true, onJoined: {
                            tab = "calendar"
                            settingsPaths = [:]
                        })
                    }
                }
            }
            .interactiveDismissDisabled(requiresParentProfile)
            .modalSheetSurface()
        }
        .alert("TheirWeek",isPresented:Binding(get:{store.message != nil},set:{ if !$0 { store.message = nil } })) {
            Button("OK") { store.message = nil }
        } message: { Text(store.message ?? "") }
        .environment(\.swapCalendarFocus, $swapCalendarDestination)
        .onChange(of: swapCalendarDestination) { _, destination in
            guard destination != nil else { return }
            alertedProposal = nil
            tab = "calendar"
        }
        .background {
            ConfirmationAttachment(presenter: confirmations, accent: appearance.tint(for: scheme))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            BackgroundPrivacyCover(signedIn: store.signedIn, backgrounded: phase == .background)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .environment(confirmations)
        .onDisappear { confirmations.dismiss() }
        .environment(appearance)
        .preferredColorScheme(store.showsWelcome && store.pendingCode.isEmpty ? .light : appearance.scheme)
        .tint(appearance.tint(for: scheme))
    }
    private func openCalendarAlert() async {
        guard store.signedIn, store.online, let target = PhoneDelegate.pendingAlert else { return }
        PhoneDelegate.pendingAlert = nil
        guard store.memberships.contains(where:{ $0.familyID == target.family && $0.role == "parent" }) else { return }
        if store.familyID != target.family { await store.chooseFamily(target.family) }
        guard store.familyID == target.family, store.role == "parent", store.online else { return }
        tab = "calendar"
        alertedProposal = store.records.first { $0.kind == "proposal" && $0.id == target.proposal }
    }

}

/// Cover the window that UIKit snapshots, including its sheet presentation.
/// Keeping the original presentation mounted preserves in-flight delivery.
private struct BackgroundPrivacyCover: UIViewRepresentable {
    let signedIn: Bool
    let backgrounded: Bool

    func makeUIView(context: Context) -> Attachment { Attachment() }
    func updateUIView(_ view: Attachment, context: Context) {
        view.signedIn = signedIn
        view.setCovered(backgrounded)
    }

    final class Attachment: UIView {
        var signedIn = false
        private let shield = UIView()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            shield.removeFromSuperview()
            guard let scene = window?.windowScene else { return }
            center.addObserver(self, selector: #selector(enteredBackground), name: UIScene.didEnterBackgroundNotification, object: scene)
            center.addObserver(self, selector: #selector(enteringForeground), name: UIScene.willEnterForegroundNotification, object: scene)
            setCovered(scene.activationState == .background)
        }

        @objc private func enteredBackground() { setCovered(true) }
        @objc private func enteringForeground() { setCovered(false) }

        func setCovered(_ covered: Bool) {
            guard signedIn, covered, let window else {
                shield.removeFromSuperview()
                return
            }
            shield.frame = window.bounds
            shield.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            shield.backgroundColor = .systemBackground
            shield.isUserInteractionEnabled = false
            shield.layer.zPosition = 1
            if shield.superview !== window { window.addSubview(shield) }
        }
    }
}
