import SwiftUI

/// Calendar edits and counterproposals use the same draft editor as family setup.
struct ScheduleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.requestConfirmationOnReturn) private var confirmationOnReturn
    var counter: FamilyRecord?
    var childIDs: Set<String>?
    var resumeSetup = false
    var onSaved: ((ScheduleDraft) -> Void)?
    var confirmOnCalendar: ((AppConfirmation) -> Void)?

    var body: some View {
        CustodySetupScreen(onSaved: { plan, notice in
            if let notice {
                if let confirmOnCalendar { confirmOnCalendar(notice.confirmation) }
                else { confirmationOnReturn?.wrappedValue = notice.confirmation }
            }
            onSaved?(plan)
            dismiss()
        }, onBack: { dismiss() }, childScope: counter?.payload["child"].map { Set([$0]) } ?? childIDs,
                           resumesFamilySetup: resumeSetup, counter: counter)
        .modalSheetSurface()
    }
}

extension AppStore {
    /// Keep individual Calendar edits on the existing proposal, counter and retry paths.
    @MainActor func saveCalendarSchedule(_ schedule: ScheduleDraft, counter: FamilyRecord?) async throws -> ScheduleDraft {
        let id = schedule.childID
        let scope = calendarDraftScope
        guard role == "parent", schedule.isValidForSetup,
              (id.isEmpty ? children.isEmpty : children.contains(where: { $0.id == id })) else {
            throw WeekError("The family changed. Reopen the schedule to review it.")
        }
        var plan = schedule
        plan.childName = children.first { $0.id == id }?.payload["name"]
        plan.savedAt = .now
        let previous = savedCustodySchedule(for: id)
        plan.setupMode = previous?.setupMode ?? schedule.setupMode
        let rules = records.filter { $0.kind == "proposal" && $0.payload["type"] == "cycle" && $0.payload["child"] == id }
        let pending = rules.first { $0.payload["status"] == "pending" }
        let approved = rules.filter { $0.payload["status"] == "approved" }.max {
            (Int($0.payload["baseRevision"] ?? "") ?? -1) < (Int($1.payload["baseRevision"] ?? "") ?? -1)
        }
        if let counter {
            try await save(custodyProposal(plan, for: id, counter: counter))
        } else if let shared = pending ?? approved {
            if let pending, ScheduleRequestScope.senderID(for: pending) != accountID {
                throw WeekError("Review the incoming schedule request before changing these nights.")
            }
            let wanted = plan.cycle(parent: accountID, coParent: coParentID ?? "co-parent")
            if CustodyCycle.decode(shared.payload)?.relative(to: accountID) != wanted {
                try await save(custodyProposal(plan, for: id, counter: pending))
            }
        } else {
            if let previous, let attempt = previous.shareAttempt,
               previous.cycle(parent: accountID, coParent: attempt.coParentID) == plan.cycle(parent: accountID, coParent: attempt.coParentID) {
                plan.shareAttempt = attempt
            }
            if online, familyID != nil, coParentID != nil, !id.isEmpty {
                plan = try preparingToShare(plan, for: id)
            }
            if coParentID == nil, organizerCalendarMembership?.organizerPlans != nil {
                try await saveOrganizerCalendar([plan])
            }
            try CalendarDraftVault.updateApplied(plan, for: scope)
            if plan.shareAttempt != nil { Task { await DeviceCustodySharing.shared.send(plan, store: self) } }
        }
        if counter == nil, calendarDraftScope == scope,
           let unfinished = CalendarDraftVault.load(for: scope), unfinished.childID == id {
            CalendarDraftVault.remove(for: scope)
        }
        return plan
    }
}
