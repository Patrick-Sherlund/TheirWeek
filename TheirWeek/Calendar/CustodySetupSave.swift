import Foundation

struct OrganizerCalendarPlan: Codable, Equatable {
    let cycle: CustodyCycle
    let setupMode: CustodySetupMode?
}

/// The same immutable records are sent again if the server's response or the final disk write is lost.
private struct CustodySetupSubmission: Codable {
    let operationID: String
    let coParent: String
    let schedules: [ScheduleDraft]
    let proposals: [FamilyRecord]

    func matches(_ requested: [ScheduleDraft], parentID: String, coParentID: String) -> Bool {
        guard coParent == coParentID, schedules.count == requested.count else { return false }
        let byID = Dictionary(uniqueKeysWithValues: requested.map { ($0.childID, $0) })
        return schedules.allSatisfy { saved in
            guard let current = byID[saved.childID] else { return false }
            return saved.cycle(parent: parentID, coParent: coParentID) == current.cycle(parent: parentID, coParent: coParentID)
        }
    }
}

extension CalendarDraftVault {
    static func updateApplied(_ incoming: [ScheduleDraft], for scope: String) throws {
        guard !incoming.isEmpty, Set(incoming.map(\.childID)).count == incoming.count,
              incoming.allSatisfy({ !$0.childID.isEmpty && $0.isValidForSetup }) else {
            throw WeekError("Review every child’s schedule before saving.")
        }
        var schedules = try applied(for: scope)
        for draft in incoming { schedules[draft.childID] = draft }
        try write(schedules, to: url(for: scope, prefix: "applied-"))
    }

    static func custodySubmissionURL(for scope: String, editingChildIDs: Set<String>?) -> URL {
        guard let editingChildIDs else { return url(for: scope, prefix: "custody-submit-") }
        let key = url(for: editingChildIDs.sorted().joined(separator: "|")).lastPathComponent
        return url(for: scope, prefix: "custody-edit-submits-").appending(path: key)
    }

    static func removeCustodySubmission(for scope: String) {
        try? FileManager.default.removeItem(at: custodySubmissionURL(for: scope, editingChildIDs: nil))
        try? FileManager.default.removeItem(at: url(for: scope, prefix: "custody-edit-submits-"))
    }
}

extension AppStore {
    @MainActor
    func saveCustodySetup(_ requested: [ScheduleDraft], editingChildIDs: Set<String>? = nil, organizerSetup: Bool = false) async throws -> [ScheduleDraft] {
        guard !custodySetupSaving else { throw WeekError("The schedules are already saving.") }
        custodySetupSaving = true
        defer { custodySetupSaving = false }
        let scope = calendarDraftScope
        let childIDs = editingChildIDs ?? Set(children.map(\.id))
        func childScopeIsCurrent() -> Bool {
            let familyChildren = Set(children.map(\.id))
            return editingChildIDs == nil ? childIDs == familyChildren : childIDs.isSubset(of: familyChildren)
        }
        guard role == "parent", !childIDs.isEmpty, childScopeIsCurrent(), requested.count == childIDs.count,
              Set(requested.map(\.childID)) == childIDs, requested.allSatisfy(\.isValidForSetup) else {
            throw WeekError("The family or its schedules changed. Review the children and try again.")
        }

        let hasSharedSchedules = records.contains {
            $0.kind == "proposal" && $0.payload["type"] == "cycle" && ["approved", "pending"].contains($0.payload["status"])
                && $0.payload["child"].map(childIDs.contains) == true
        }
        if familyID != nil, coParentID == nil, hasSharedSchedules {
            throw WeekError("Connect a co-parent to change the shared schedule.")
        }
        let savedAt = Date.now
        let names = Dictionary(uniqueKeysWithValues: children.map { ($0.id, $0.payload["name"] ?? "Child") })
        var plans = requested.map { draft in
            var plan = draft
            plan.childName = names[draft.childID]
            plan.savedAt = savedAt
            plan.shareAttempt = nil
            return plan
        }
        let journalURL = CalendarDraftVault.custodySubmissionURL(for: scope, editingChildIDs: editingChildIDs)
        if let familyID, let coParentID {
            let journal = FileManager.default.fileExists(atPath: journalURL.path)
                ? try JSONDecoder().decode(CustodySetupSubmission.self, from: Data(contentsOf: journalURL)) : nil
            if online {
                let submission: CustodySetupSubmission
                if let journal, journal.matches(plans, parentID: accountID, coParentID: coParentID) {
                    submission = journal
                } else {
                    if let journal {
                        // The parent amended the draft following a lost response. Resolve the previous
                        // transaction before replacing the IDs needed to replay their original Save.
                        await refresh()
                        guard online, role == "parent", calendarDraftScope == scope, self.coParentID == coParentID,
                              childScopeIsCurrent() else {
                            throw WeekError("Reconnect and review the family before saving changes.")
                        }
                        let previous = Set(journal.proposals.map(\.id))
                        let receipts = Set(journal.proposals.compactMap { sent -> String? in
                            // Amendments reuse a record ID. Its presence alone does not prove this edit was received.
                            guard let record = records.first(where: { $0.id == sent.id }),
                                  record.revision > sent.revision,
                                  record.payload["cycle"] == sent.payload["cycle"] else { return nil }
                            return record.id
                        })
                        if !previous.isEmpty && receipts == previous && journal.coParent == coParentID {
                            try CalendarDraftVault.updateApplied(journal.schedules, for: scope)
                        } else if !receipts.isEmpty && receipts != previous {
                            throw WeekError("The previous schedule receipt was incomplete. Refresh and try again.")
                        }
                    }
                    submission = try prepareCustodySetup(plans, coParent: coParentID)
                    try CalendarDraftVault.write(submission, to: journalURL)
                }
                do {
                    try await sendCustodySetup(submission.proposals, childIDs: childIDs, entireFamily: editingChildIDs == nil,
                                               operationID: submission.operationID, family: familyID)
                } catch let error as BackendError where (400..<500).contains(error.status) && error.status != 408 && error.status != 429 {
                    // This transaction rolled back. A retry can prepare against the current family revision.
                    try? FileManager.default.removeItem(at: journalURL)
                    await refresh()
                    throw error
                }
                let savedByID = Dictionary(uniqueKeysWithValues: submission.schedules.map { ($0.childID, $0) })
                plans = try plans.map { plan in
                    guard var saved = savedByID[plan.childID] else { throw WeekError("Review the children and try again.") }
                    saved.setupMode = plan.setupMode
                    return saved
                }
            } else if journal != nil || hasSharedSchedules {
                throw WeekError("Reconnect to review and save the family’s shared schedules.")
            }
        }
        if signedIn, familyID != nil, coParentID == nil,
           (organizerSetup && organizerCalendarMembership?.isSetupOrganizer != false) || organizerCalendarMembership?.organizerPlans != nil {
            try await saveOrganizerCalendar(plans)
        }
        guard calendarDraftScope == scope, role == "parent", childScopeIsCurrent() else { throw CancellationError() }
        try CalendarDraftVault.updateApplied(plans, for: scope)
        try? FileManager.default.removeItem(at: journalURL)
        if editingChildIDs == nil {
            CalendarDraftVault.removeCustodySetup(for: scope)
            if let legacy = CalendarDraftVault.load(for: scope), legacy.childID.isEmpty || childIDs.contains(legacy.childID) {
                CalendarDraftVault.remove(for: scope)
            }
        }
        return plans
    }

    private func prepareCustodySetup(_ drafts: [ScheduleDraft], coParent: String) throws -> CustodySetupSubmission {
        var proposals: [FamilyRecord] = []
        var plans: [ScheduleDraft] = []
        for var plan in drafts {
            let rules = records.filter { $0.kind == "proposal" && $0.payload["type"] == "cycle" && $0.payload["child"] == plan.childID }
            let wanted = plan.cycle(parent: accountID, coParent: coParent)
            let approved = rules.filter { $0.payload["status"] == "approved" }
                .max { (Int($0.payload["baseRevision"] ?? "") ?? -1) < (Int($1.payload["baseRevision"] ?? "") ?? -1) }
                .flatMap { CustodyCycle.decode($0.payload) }?.relative(to: accountID)
            if let pending = rules.first(where: { $0.payload["status"] == "pending" }) {
                guard (pending.payload["proposer"] ?? pending.author) == accountID else {
                    // An edit to a sibling can leave this agreement and its incoming request intact.
                    if approved == wanted {
                        plans.append(plan)
                        continue
                    }
                    let child = children.first { $0.id == plan.childID }?.childPickerName(in: children) ?? "this child"
                    throw WeekError("Review the pending schedule for \(child) before sending a new one.")
                }
                var proposal = pending
                if CustodyCycle.decode(pending.payload)?.relative(to: accountID) != wanted {
                    proposal = try custodyProposal(plan, for: plan.childID, counter: pending)
                    proposals.append(proposal)
                }
                plan.shareAttempt = CustodyShareAttempt(record: proposal, coParentID: coParent)
            } else if approved != wanted {
                let proposal = try custodyProposal(plan, for: plan.childID)
                plan.shareAttempt = CustodyShareAttempt(record: proposal, coParentID: coParent)
                proposals.append(proposal)
            }
            plans.append(plan)
        }
        return CustodySetupSubmission(operationID: UUID().uuidString.lowercased(), coParent: coParent, schedules: plans, proposals: proposals)
    }
}

extension CustodyCycle {
    func relative(to parentID: String) -> CustodyCycle {
        guard parentB == parentID else { return self }
        var rule = self
        rule.parentA = parentB
        rule.parentB = parentA
        rule.startsWithA.toggle()
        rule.alternateChoiceA.toggle()
        rule.blocks = blocks.map { CustodyBlock(firstParent: !$0.firstParent, days: $0.days) }
        return rule
    }
}
