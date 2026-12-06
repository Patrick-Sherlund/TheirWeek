import SwiftUI
import UserNotifications

struct SettingsScreen: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var confirmLogout = false
    @State private var confirmDelete = false
    @State private var reauthenticate = false
    @State private var deletionSignIn = AccountSignIn()
    @State private var running = false
    @State private var alertsEnabled = false
    var body: some View {
        Form {
            Section {
                NavigationLink("Family", value: FamilySettingsRoute.family)
                if store.role == "parent" {
                    NavigationLink("Children") { Form { ChildProfiles() }.navigationTitle("Children") }
                    NavigationLink("Calendar sync") { CalendarSyncScreen() }
                    if store.signedIn {
                        Toggle("Custody alerts",isOn:Binding(get:{alertsEnabled},set:{ enabled in Task { await setNotifications(enabled) } }))
                    }
                }
                NavigationLink("Appearance") {
                    let screen = GeometryReader { viewport in
                        ScrollView {
                            let width = max(0, viewport.size.width - 40)
                            let height = min(viewport.size.height * 0.54, width * 1.02)
                            AppearanceControls(portraitPreviewHeight: height)
                                .padding(.horizontal, 20).padding(.vertical, 16)
                        }
                    }
                    .background(Color(uiColor: .systemGroupedBackground))
                    .navigationTitle("Appearance")
                    .navigationBarTitleDisplayMode(.inline)
                    if typeSize.isAccessibilitySize {
                        screen.toolbarBackground(Color(uiColor: .systemGroupedBackground), for: .navigationBar)
                            .toolbarBackground(.visible, for: .navigationBar)
                    } else {
                        screen
                    }
                }
            }
            if let support = Self.serviceURL("SupportURL") { Link("Contact support",destination:support) }
            if let privacy = Self.serviceURL("PrivacyURL") { Link("Privacy policy",destination:privacy) }
            if store.signedIn {
                Section {
                    if case .ready(let name) = store.parentProfile {
                        NavigationLink("Parent profile") {
                            ParentProfileScreen(name: name, account: store.accountID, editing: true)
                        }
                    }
                    if store.role == "parent" { ProfilePhotoControl().id(store.parentPhotoScope) }
                    if store.familyID != nil { NavigationLink("Family access") { FamilySafety() } }
                    if store.isManualFamilyPreview {
                        Button("Return to Welcome") { Task { await store.signOut() } }
                    } else {
                        Button("Sign out") { confirmLogout = true }
                        Button("Delete account",role:.destructive) { confirmDelete = true }
                    }
                }
            } else {
                Section {
                    ProfilePhotoControl().id(store.parentPhotoScope)
                    Text("On this iPhone").foregroundStyle(.secondary)
                    Button("Return to Welcome", action: store.returnToWelcome)
                } footer: {
                    Text("Local entries stay on this iPhone. Sign in to share new entries with the family.")
                }
            }
        }.navigationTitle("Settings")
            .onAppear { alertsEnabled = UserDefaults.standard.bool(forKey:"alerts."+store.accountID) }
            .confirmationDialog("Sign out and clear private downloads?",isPresented:$confirmLogout) {
                Button("Sign out",role:.destructive) { Task { await store.signOut() } }
            }
            .confirmationDialog("Delete this account?",isPresented:$confirmDelete) {
                Button(store.signInProvider == "google" ? "Verify with Google" : "Verify with Apple",role:.destructive) { reauthenticate = true }
            } message: { Text("This account’s personal entries and photos will be removed. Agreed custody dates stay for the other parent. If this is the last parent account, the family and its media will be deleted.") }
            .sheet(isPresented:$reauthenticate) {
                NavigationStack {
                    VStack(alignment:.leading,spacing:18) {
                        Text("Confirm account deletion").font(.title2.bold())
                        if store.signInProvider == "google" {
                            Text("Sign in again with the same Google account to delete this account’s TheirWeek data.")
                            Button("Verify with Google") { deletionSignIn.startGoogle(in: store) { reauthenticate = false } }
                                .buttonStyle(PrimaryAction()).disabled(deletionSignIn.isBusy)
                            if let error = deletionSignIn.errorMessage { Text(error) }
                        } else {
                            Text("Sign in again with the same Apple account to delete this account’s TheirWeek data.")
                            AppleDeletionConfirmation(onDelete: { reauthenticate = false })
                        }
                    }.padding().toolbar { Button("Cancel") { reauthenticate = false } }
                }
                .modalSheetSurface()
                .onDisappear { deletionSignIn.cancel() }
                .presentationDetents([.medium])
                .modalSheetBackdrop { reauthenticate = false }
            }
    }

    private static func serviceURL(_ key: String) -> URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey:key) as? String,
              let url = URL(string:raw), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    private func setNotifications(_ enabled: Bool) async {
        do {
            if enabled {
                guard try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound,.badge]) else {
                    throw WeekError("Allow notifications for TheirWeek in iPhone Settings to receive custody alerts.")
                }
                UIApplication.shared.registerForRemoteNotifications()
            } else { try await store.unlinkInstallation() }
            UserDefaults.standard.set(enabled,forKey:"alerts."+store.accountID)
            alertsEnabled = enabled
            if enabled { try await store.linkInstallationIfNeeded() }
        } catch { store.message = error.localizedDescription }
    }
}
