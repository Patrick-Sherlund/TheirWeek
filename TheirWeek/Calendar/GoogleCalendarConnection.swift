import SwiftUI
import AuthenticationServices

@MainActor
final class GoogleCalendarConsent: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var anchor: ASPresentationAnchor?
    func present(_ url: URL) async throws {
        guard url.scheme == "https", url.host?.lowercased() == "accounts.google.com" else {
            throw WeekError("The calendar service returned an invalid Google authorization address.")
        }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow else {
            throw WeekError("Return to TheirWeek to connect the calendar.")
        }
        anchor = window
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let flow = ASWebAuthenticationSession(url: url, callbackURLScheme: "theirweek") { [weak self] callback, error in
                Task { @MainActor in
                    defer { self?.session = nil; self?.anchor = nil }
                    if let error { continuation.resume(throwing: error) }
                    else if callback?.scheme == "theirweek", callback?.host == "google-complete" { continuation.resume() }
                    else { continuation.resume(throwing: WeekError("The Google calendar connection could not be completed.")) }
                }
            }
            flow.presentationContextProvider = self
            self.session = flow
            if !flow.start() {
                self.session = nil
                self.anchor = nil
                continuation.resume(throwing: WeekError("Could not open Google authorization. Try again."))
            }
        }
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor ?? ASPresentationAnchor() }
    func cancel() { session?.cancel() }
}

private struct GoogleStatus: Decodable {
    var status: String
    var updatedAt: Date?
    enum CodingKeys: String, CodingKey { case status, updatedAt = "updated_at" }
}

enum GoogleCalendarSetup {
    static var configured: Bool {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "GoogleWebClientID") as? String else { return false }
        return id.hasSuffix(".apps.googleusercontent.com")
    }
}

struct GoogleCalendarControls: View {
    @Environment(AppStore.self) private var store
    @State private var connection: GoogleStatus?
    @State private var recoveryCalendarID = ""
    @FocusState private var recoveryIDFocused: Bool
    @State private var working = false
    @State private var errorText: String?
    @State private var confirmDisconnect = false
    @State private var consent = GoogleCalendarConsent()
    let hasNativeGoogle: Bool
    var changed: (Bool) -> Void
    var body: some View {
        Section {
            if hasNativeGoogle {
                Text("Disconnect the Google calendar on this iPhone before switching to automatic updates.")
            } else if let connection {
                switch connection.status {
                case "connected":
                    LabeledContent("TheirWeek calendar", value: "Connected")
                    if let date = connection.updatedAt { LabeledContent("Updated", value: date.formatted(date:.abbreviated,time:.shortened)) }
                    Button("Sync now") { execute { _ = try await command("sync") } }
                        .buttonStyle(PrimaryAction(.compact))
                    Button("Disconnect Google Calendar", role:.destructive) { confirmDisconnect = true }
                case "disconnecting": Label("Disconnecting", systemImage:"clock")
                case "recovery":
                    Text("Copy the Calendar ID from the TheirWeek calendar’s settings in Google Calendar.")
                    WeekInput("Calendar ID", focus: $recoveryIDFocused) {
                        TextField("", text: $recoveryCalendarID, axis: .vertical)
                            .focused($recoveryIDFocused)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit { recoveryIDFocused = false }
                            .onChange(of: recoveryCalendarID) { _, value in
                                if value.contains(where: \.isNewline) {
                                    recoveryCalendarID = value.filter { !$0.isNewline }
                                    recoveryIDFocused = false
                                }
                            }
                            .accessibilityLabel("Calendar ID")
                    }
                    Button("Recover calendar") { execute { _ = try await command("recover", calendarID: recoveryCalendarID.trimmingCharacters(in: .whitespacesAndNewlines)) } }
                        .buttonStyle(PrimaryAction(.compact))
                        .disabled(recoveryCalendarID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Disconnect Google Calendar", role:.destructive) { confirmDisconnect = true }
                case "authorizing","reconnect":
                    Button("Reconnect Google Calendar") { execute { try await connect() } }
                        .buttonStyle(PrimaryAction(.compact))
                    Button("Disconnect Google Calendar", role:.destructive) { confirmDisconnect = true }
                default:
                    Button("Connect Google Calendar") { execute { try await connect() } }
                        .buttonStyle(PrimaryAction(.compact))
                }
            } else {
                Button("Check Google Calendar connection") { execute { try await refresh() } }
            }
            if working { ProgressView().accessibilityLabel("Updating Google connection") }
            if let errorText { Text(errorText).foregroundStyle(.primary) }
        } header: {
            Text("Google Calendar")
        } footer: {
            Text("Approved dates sync to a dedicated Google calendar even while TheirWeek is closed.")
        }
        .disabled(working || !store.online)
        .task(id: store.calendarDraftScope) {
            connection = nil
            guard store.online, store.role == "parent", !hasNativeGoogle else { return }
            do { try await refresh() } catch { errorText = error.localizedDescription }
        }
        .onDisappear { consent.cancel() }
        .confirmationDialog("Disconnect Google Calendar?", isPresented:$confirmDisconnect, titleVisibility:.visible) {
            Button("Disconnect and keep copies") { execute { _ = try await command("disconnect", remove:false) } }
            Button("Disconnect and remove copies", role:.destructive) { execute { _ = try await command("disconnect", remove:true) } }
        }
    }
    private func execute(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        errorText = nil
        Task {
            defer { working = false }
            do { try await action(); try await refresh() }
            catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin { try? await refresh() }
            catch { errorText = error.localizedDescription; try? await refresh() }
        }
    }
    private func command(_ action: String, remove: Bool? = nil, calendarID: String? = nil) async throws -> Data {
        guard let backend = store.backend, let family = store.familyID, store.role == "parent", store.online else {
            throw WeekError("Connect to the family before updating Google Calendar.")
        }
        var body: [String: Any] = ["action":action, "family_id":family]
        if let remove { body["remove_events"] = remove }
        if let calendarID { body["calendar_id"] = calendarID }
        return try await backend.request("/functions/v1/google-calendar", method:"POST", body:JSONSerialization.data(withJSONObject:body))
    }
    private func connect() async throws {
        let scope = store.calendarDraftScope
        struct Reply: Decodable { let url: URL }
        let result = try JSONDecoder().decode(Reply.self, from: await command("start"))
        guard scope == store.calendarDraftScope, store.online else { throw CancellationError() }
        try await consent.present(result.url)
    }
    private func refresh() async throws {
        guard let family = store.familyID else { return }
        let scope = store.calendarDraftScope
        let result = try JSONDecoder.familyDecoder().decode(GoogleStatus.self, from: await store.rpc("google_status", ["p_family_id":family]))
        guard store.calendarDraftScope == scope, store.role == "parent" else { return }
        connection = result
        changed(result.status != "inactive")
    }
}
