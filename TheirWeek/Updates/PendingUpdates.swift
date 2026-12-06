import SwiftUI
import CryptoKit

@MainActor protocol PendingWriteSession: AnyObject {
    var familyID: String? { get }
    var accountID: String { get }
    var signedIn: Bool { get }
    var members: [FamilyMember] { get }
    var presentationGeneration: Int { get }
    var online: Bool { get }
    func save(_ record: FamilyRecord) async throws
    func saveQueuedStory(_ record: FamilyRecord, recipientMemberships: [String:String]) async throws
    func remove(_ record: FamilyRecord) async throws
    func storePicture(_ picture: PreparedPicture) async throws
}

extension AppStore: PendingWriteSession {
    func submitOrdinaryEvent(_ event: FamilyRecord, deleting: Bool = false, description: String? = nil) async throws {
        guard event.kind == "event", role == "parent", event.familyID.isEmpty || event.familyID == familyID else { throw PhotoFailure.sessionChanged }
        try await PendingUpdates.shared.submit(event, picture: nil, store: self, deleting: deleting, description: description)
    }
}

/// Keeps each submitted draft and its protected files until the server acknowledges the write.
@MainActor @Observable final class PendingUpdates {
    static let shared = PendingUpdates()
    private(set) var revision = 0
    private(set) var sending: Set<String> = []
    private(set) var uploading: Set<String> = []
    @ObservationIgnored private var manifests: [URL: [Entry]] = [:]
    @ObservationIgnored private var authorizedDirectories: [URL: String]?
    @ObservationIgnored private var workers: [String:Task<Void, Never>] = [:]
    @ObservationIgnored private var waiting: [Entry] = []
    @ObservationIgnored private weak var requestedSession: (any PendingWriteSession)?
    private let transferLimit = 2
    private let fm = FileManager.default
    private let root: URL
    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TheirWeekPendingUpdates", isDirectory: true)
    }
    struct Entry: Codable, Identifiable {
        var id: String { record.id }
        var record: FamilyRecord
        var accountID: String
        var memberID: String
        var audienceMemberships: [String:String]
        var asset: String?
        var bytes: Int
        // Optional properties keep previously saved draft manifests decodable.
        var deleting: Bool?
        var displayTitle: String?
        var attempts: Int?
        var nextRetry: Date?
        var failure: String?
        var mediaReady: Bool?
        var requiresDiscard: Bool?
    }
    private func directory(_ store: any PendingWriteSession) throws -> URL {
        guard let family = store.familyID, let member = store.members.first(where: { $0.id == store.accountID && $0.familyID == family }) else { throw PhotoFailure.sessionChanged }
        return directory(for: member)
    }
    private func directory(for member: FamilyMember) -> URL {
        let hash = SHA256.hash(data: Data((member.id + "|" + member.familyID + "|" + member.memberID).utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(hash, isDirectory: true)
    }
    func entries(for store: any PendingWriteSession, kind: String? = nil) -> [Entry] {
        _ = revision
        guard let path = try? directory(store) else { return [] }
        if manifests[path] == nil, let folders = try? fm.contentsOfDirectory(at: path, includingPropertiesForKeys: nil) {
            let loaded: [Entry] = folders.compactMap { folder in
                guard let bytes = try? Data(contentsOf: folder.appendingPathComponent("entry.json")) else { return nil }
                return try? JSONDecoder().decode(Entry.self, from: bytes)
            }
            manifests[path] = loaded.sorted { $0.record.createdAt < $1.record.createdAt }
        }
        let cached = manifests[path, default: []]
        guard let kind else { return cached }
        return cached.filter { $0.record.kind == kind }
    }
    func retainAuthorized(_ memberships: [FamilyMember]) {
        var allowed: [URL: String] = [:]
        for member in memberships where member.role == "parent" || member.role == "contributor" {
            allowed[directory(for: member)] = member.role
        }
        guard allowed != authorizedDirectories else { return }
        authorizedDirectories = allowed
        guard let scopes = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for scope in scopes {
            guard let role = allowed[scope] else { try? fm.removeItem(at: scope); continue }
            if role == "contributor", let folders = try? fm.contentsOfDirectory(at: scope, includingPropertiesForKeys: nil) {
                for folder in folders {
                    guard let bytes = try? Data(contentsOf: folder.appendingPathComponent("entry.json")),
                          let entry = try? JSONDecoder().decode(Entry.self, from: bytes),
                          entry.record.kind == "story", entry.record.payload["status"] == "pending" else {
                        try? fm.removeItem(at: folder)
                        continue
                    }
                }
            }
        }
        manifests.removeAll()
        revision += 1
    }
    func clear() {
        pauseDelivery()
        authorizedDirectories = nil
        try? fm.removeItem(at: root)
        manifests.removeAll()
        revision += 1
    }
    func discard(_ entry: Entry, store: any PendingWriteSession) {
        guard !sending.contains(entry.id), let dir = try? directory(store) else { return }
        try? fm.removeItem(at: dir.appendingPathComponent(entry.id))
        manifests.removeAll()
        revision += 1
    }
    func submit(_ record: FamilyRecord, picture: PreparedPicture?, store: any PendingWriteSession, deleting: Bool = false, description: String? = nil) async throws {
        if !store.signedIn {
            if deleting { try await store.remove(record) }
            else {
                var local = record
                if let picture {
                    try await store.storePicture(picture)
                    local.variants = picture.variants
                }
                try await store.save(local)
            }
            return
        }
        let dir = try directory(store).appendingPathComponent(record.id, isDirectory: true)
        guard !sending.contains(record.id), record.familyID.isEmpty || record.familyID == store.familyID else { throw WeekError("This change is already being sent or the family has changed.") }
        let newPhotoPost = picture != nil && record.revision == 0 && ["story", "meal", "school"].contains(record.kind)
        if let prior = entries(for: store, kind: record.kind).first(where: { $0.id == record.id }) {
            guard prior.record.payload == record.payload, prior.record.recipients == record.recipients, prior.record.revision == record.revision, prior.asset == picture?.id, (prior.deleting ?? false) == deleting else { throw WeekError("This entry already has a pending change. Retry or discard it before editing it again.") }
            if newPhotoPost { resumeDue(store: store) }
            else if store.online { try await send(prior, store: store) }
            return
        }
        guard let family = store.familyID, let member = store.members.first(where: { $0.id == store.accountID && $0.familyID == family }) else { throw PhotoFailure.sessionChanged }
        var accepted = false
        defer { if !accepted { try? fm.removeItem(at: dir) } }
        var parent = dir.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try parent.setResourceValues(values)
        if let picture {
            let dest = dir.appendingPathComponent(picture.id, isDirectory: true)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            try picture.copyFiles(to: dest)
        }
        var scoped = record
        scoped.familyID = family
        if let picture { scoped.variants = picture.variants }
        let entry = Entry(record: scoped, accountID: store.accountID, memberID: member.memberID, audienceMemberships: Dictionary(uniqueKeysWithValues: store.members.filter { record.recipients.contains($0.id) }.map { ($0.id, $0.memberID) }), asset: picture?.id, bytes: picture?.byteCount ?? 0, deleting: deleting, displayTitle: description)
        try persist(entry, in: dir)
        accepted = true
        if newPhotoPost {
            resumeDue(store: store)
        } else if store.online {
            do { try await send(entry, store: store) }
            catch {
                // The operation remains visible as pending after a lost connection.
                if !Self.transient(error) { throw error }
            }
        }
    }

    private struct AudienceChanged: LocalizedError {
        var errorDescription: String? { "Story recipients changed. Discard this draft and choose who can see the picture again." }
    }

    private func checkRecipients(_ entry: Entry, store: any PendingWriteSession) throws {
        guard entry.requiresDiscard != true, entry.record.recipients.allSatisfy({ id in
            store.members.contains { $0.familyID == entry.record.familyID && $0.id == id && $0.memberID == entry.audienceMemberships[id] }
        }) else { throw AudienceChanged() }
    }

    func canSend(_ entry: Entry) -> Bool {
        !sending.contains(entry.id) && entry.requiresDiscard != true && (entry.asset == nil || entry.mediaReady == true || uploading.count < transferLimit)
    }

    func send(_ entry: Entry, store: any PendingWriteSession) async throws {
        guard store.signedIn, store.accountID == entry.accountID, store.familyID == entry.record.familyID,
              let member = store.members.first(where: { $0.familyID == store.familyID && $0.memberID == entry.memberID && $0.id == entry.accountID }),
              member.role == "parent" || (member.role == "contributor" && entry.record.kind == "story" && entry.record.payload["status"] == "pending")
        else { throw PhotoFailure.sessionChanged }
        guard store.online else { throw PhotoFailure.onlineRequired }
        if entry.requiresDiscard == true { throw AudienceChanged() }
        guard canSend(entry) else { throw WeekError("Other changes are sending. Try again in a moment.") }
        let scope = try directory(store)
        let dir = scope.appendingPathComponent(entry.id)
        let generation = store.presentationGeneration
        sending.insert(entry.id)
        defer {
            sending.remove(entry.id)
            uploading.remove(entry.id)
        }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("entry.json")),
              var state = try? JSONDecoder().decode(Entry.self, from: data),
              state.accountID == entry.accountID, state.memberID == entry.memberID, state.record == entry.record,
              state.asset == entry.asset, state.deleting == entry.deleting else {
            throw WeekError("This pending change was discarded or replaced.")
        }
        do {
            try checkRecipients(state, store: store)
            if let asset = state.asset, state.mediaReady != true {
                uploading.insert(entry.id)
                let picture = PreparedPicture(id: asset, directory: dir.appendingPathComponent(asset), byteCount: state.bytes,
                                              variants: state.record.variants ?? PhotoSize.identityVariants)
                try await store.storePicture(picture)
                uploading.remove(entry.id)
                guard generation == store.presentationGeneration, try directory(store) == scope else { throw PhotoFailure.sessionChanged }
                state.mediaReady = true
                try persist(state, in: dir)
            }
            try Task.checkCancellation()
            guard generation == store.presentationGeneration, try directory(store) == scope else { throw PhotoFailure.sessionChanged }
            guard store.online else { throw PhotoFailure.onlineRequired }
            try checkRecipients(state, store: store)
            if state.deleting == true { try await store.remove(state.record) }
            else if state.record.kind == "story", state.record.revision == 0 {
                do { try await store.saveQueuedStory(state.record, recipientMemberships: state.audienceMemberships) }
                catch let response as BackendError where response.status == 409 && response.message == "Story audience changed. Review recipients before publishing." { throw AudienceChanged() }
            } else { try await store.save(state.record) }
            try? fm.removeItem(at: dir)
            manifests.removeAll()
            revision += 1
        } catch {
            guard generation == store.presentationGeneration, (try? directory(store)) == scope else { throw error }
            let attempts = min((state.attempts ?? 0) + 1, 12)
            state.attempts = attempts
            state.failure = error.localizedDescription
            if error is AudienceChanged { state.requiresDiscard = true }
            state.nextRetry = Self.transient(error) ? Date.now.addingTimeInterval(min(600, pow(2, Double(attempts)) * 3) + Double.random(in: 0...2)) : nil
            try persist(state, in: dir)
            throw error
        }
    }

    private static func transient(_ error: Error) -> Bool {
        if error is URLError || error is CancellationError { return true }
        if let error = error as? PhotoFailure, error == .onlineRequired { return true }
        if let response = error as? BackendError { return response.status >= 500 || [408, 429].contains(response.status) }
        return false
    }

    private func persist(_ entry: Entry, in directory: URL) throws {
        try JSONEncoder().encode(entry).write(to: directory.appendingPathComponent("entry.json"), options: [.atomic, .completeFileProtection])
        manifests.removeAll()
        revision += 1
    }

    /// Keeps the writer independent of a composer or selected tab. New submissions wake it again.
    func resumeDue(store: any PendingWriteSession, now: Date = .now) {
        guard store.signedIn && store.online else { return }
        requestedSession = store
        waiting = dueEntries(store: store, now: now)
        fillWorkers()
    }

    private func dueEntries(store: any PendingWriteSession, now: Date) -> [Entry] {
        entries(for: store).filter { entry in
            guard workers[entry.id] == nil, !sending.contains(entry.id), entry.requiresDiscard != true else { return false }
            return entry.failure == nil || entry.nextRetry.map { $0 <= now } == true
        }
    }

    private func fillWorkers() {
        guard let store = requestedSession, store.signedIn && store.online else { waiting.removeAll(); return }
        while workers.count < transferLimit && !waiting.isEmpty {
            let entry = waiting.removeFirst()
            guard workers[entry.id] == nil, canSend(entry) else { continue }
            workers[entry.id] = Task {
                if !Task.isCancelled { try? await send(entry, store: store) }
                workers[entry.id] = nil
                fillWorkers()
            }
        }
    }

    func pauseDelivery() {
        requestedSession = nil
        waiting.removeAll()
        for worker in workers.values { worker.cancel() }
    }

    func retryDue(store: any PendingWriteSession, now: Date = .now) async {
        resumeDue(store: store, now: now)
        while let worker = workers.values.first { await worker.value }
    }
}

struct PendingUpdateSection: View {
    @Environment(AppStore.self) private var store
    let kind: String
    private var entries: [PendingUpdates.Entry] { PendingUpdates.shared.entries(for: store, kind: kind) }
    @State private var error: String?
    var body: some View {
        Group {
            if !entries.isEmpty {
                Section(kind == "event" ? "Pending sync" : "Waiting to share") {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            let text = entry.displayTitle ?? entry.record.payload["title"] ?? entry.record.payload["foods"] ?? entry.record.payload["observation"] ?? entry.record.payload["caption"] ?? ""
                            Text(text.isEmpty ? "Family picture" : text).lineLimit(2)
                            if let failed = entry.failure {
                                Text(failed).font(.footnote).foregroundStyle(.secondary)
                                if let next = entry.nextRetry { Text("Automatic retry after \(next, style: .time)").font(.footnote).foregroundStyle(.secondary) }
                            }
                            if PendingUpdates.shared.sending.contains(entry.id) { ProgressView("Sending…") }
                            else {
                                HStack {
                                    if entry.requiresDiscard != true {
                                        Button("Retry") {
                                            Task {
                                                do { try await PendingUpdates.shared.send(entry, store: store) }
                                                catch { self.error = error.localizedDescription }
                                            }
                                        }.buttonStyle(.borderless).disabled(!store.online || !PendingUpdates.shared.canSend(entry))
                                    }
                                    Spacer()
                                    Button("Discard", role: .destructive) { PendingUpdates.shared.discard(entry, store: store) }.buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                    if let error { UpdateIssue(message: error) }
                }
            }
        }
    }
}
