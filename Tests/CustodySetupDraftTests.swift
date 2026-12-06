import Foundation
import Testing
@testable import TheirWeek

struct CustodySetupDraftTests {
    private func child(_ id: String, _ first: String, last: String = "Sherlund") -> CustodySetupChild {
        var record = FamilyRecord(kind: "child", payload: ["firstName": first, "lastName": last, "name": first + " " + last])
        record.id = id
        return CustodySetupChild(record)
    }
    private func setup(_ children: [CustodySetupChild], scope: String = UUID().uuidString) -> CustodySetupDraft {
        CustodySetupDraft(scope: scope, children: children,
                          sharedSchedule: ScheduleDraft(dateKey: "2026-11-30", zoneID: "America/Chicago"))
    }

    @Test func childLabelsRespectStructuredGivenNamesAndAmbiguousOlderRecords() {
        let given = child("one", "Anne-Marie José", last: "Lee")
        #expect(given.firstName == "Anne-Marie José")
        let legacy = FamilyRecord(kind: "child", payload: ["name": "Anne-Marie José Lee"])
        #expect(CustodySetupChild(legacy).firstName == "Child")
        let singleName = FamilyRecord(kind: "child", payload: ["name": "Sky"])
        #expect(CustodySetupChild(singleName).firstName == "Sky")
        let surnameOnly = FamilyRecord(kind: "child", payload: ["name": "Lee", "lastName": "Lee"])
        #expect(CustodySetupChild(surnameOnly).firstName == "Child")
    }

    @Test func inlineFortnightEndsOnItsLastAssignedNight() throws {
        let draft = ScheduleDraft(dateKey: "2026-11-28", zoneID: "America/Chicago")
        let cycle = draft.cycle(parent: "patrick-id", coParent: "co-parent")
        let children = [child("everett", "Everett"), child("elijah", "Elijah")]
        let preview = CalendarMonth(rotation: cycle, children: children)
        let cells = preview.weeks.flatMap { $0.days.compactMap { $0 } }
        let locale = Locale(identifier: "en_US")
        #expect(preview.rotationDateRangeLabel(day: cycle.days, locale: locale) == "Nov 28 – Dec 11, 2026")
        #expect(preview.weeks.map { cycle.days.key($0.id) } == ["2026-11-22", "2026-11-29", "2026-12-06"])
        #expect(cells.count == 20 && cells.last?.key == "2026-12-11")
        let lastWeek = try #require(preview.weeks.last)
        #expect(lastWeek.days.count == 7 && lastWeek.days[6] == nil)
        #expect(cells.prefix(6).allSatisfy { $0.sharedBand == nil && $0.overnightOwner == nil })
        let expected = Array("AABBAAABBAABBB").map { $0 == "A" ? "patrick-id" : "co-parent" }
        #expect(cells.dropFirst(6).compactMap(\.overnightOwner) == expected)
        #expect(cells.allSatisfy { $0.nights.map(\.childID) == children.map(\.id) })
        let firstOfDecember = try #require(cells.first { $0.key == "2026-12-01" })
        #expect(firstOfDecember.number == 1)
        let nextCycle = try #require(cycle.days.date("2026-12-12"))
        let picker = CalendarMonth(rotation: cycle, children: children, monthContaining: nextCycle)
        let december12 = try #require(picker.weeks.flatMap { $0.days.compactMap { $0 } }.first { $0.key == "2026-12-12" })
        #expect(december12.overnightOwner == "patrick-id")

        let calendar = CalendarMonth(containing: nextCycle, day: cycle.days, children: children, records: [], filter: "All") {
            _, date in cycle.custody(on: date)
        }
        let savedNight = try #require(calendar.weeks.flatMap { $0.days.compactMap { $0 } }.first { $0.key == "2026-12-12" })
        #expect(savedNight.overnightOwner == "patrick-id")
    }

    @Test(arguments: CustodyPattern.allCases)
    func inlineAndBrowsedDraftMonthsMatchTheApprovedCalendar(pattern: CustodyPattern) throws {
        var draft = ScheduleDraft(pattern: pattern, dateKey: "2026-11-28", zoneID: "America/Chicago")
        draft.blocks = [CustodyBlock(firstParent: true, days: 4), CustodyBlock(firstParent: false, days: 2)]
        draft.timed = true
        draft.handoffMinute = 12 * 60
        draft.initialPickupMinute = 9 * 60
        let children = [child("child-1", "Robin")]
        let first = draft.cycle(parent: "org-id", coParent: "other-id")
        draft.setFirstParent(isSelf: false)
        let reversed = draft.cycle(parent: "org-id", coParent: "other-id")
        draft.setFirstParent(isSelf: false)
        #expect(draft.cycle(parent: "org-id", coParent: "other-id") == reversed)

        for cycle in [first, reversed] {
            let anchor = try #require(cycle.days.date(cycle.anchor))
            let last = cycle.days.adding(cycle.cycleLength - 1, to: anchor)
            let record = FamilyRecord(kind: "proposal", payload: ["type": "cycle", "status": "approved",
                "start": cycle.anchor, "child": "child-1", "baseRevision": "0", "cycle": try cycle.encoded()])
            let saved = CustodyTimeline(records: [record], zone: cycle.days.calendar.timeZone)
            let firstCycleStays = cycle.previewIntervals
            let preview = CalendarMonth(rotation: cycle, children: children)
            let cycleCells = preview.weeks.flatMap { $0.days.compactMap { $0 } }.filter { $0.date >= anchor }
            #expect(cycleCells.count == cycle.cycleLength)
            #expect(cycleCells.last?.date == last)
            for cell in cycleCells {
                let owner = try #require(cell.overnightOwner)
                #expect(cell.sharedBand == CalendarMonth.Band(leadingOwner: owner, trailingOwner: owner))
                #expect(saved.custody(on: cell.date, child: "child-1").overnightOwner == owner)
                #expect(firstCycleStays.first { ($0.start...$0.end).contains(cell.date) }?.holder == owner)
                if cycle == reversed { #expect(first.holder(on: cell.date) != owner) }
                #expect(cell.events.isEmpty && cell.nights.allSatisfy { $0.custody.handoff == nil })
            }
            let january = try #require(cycle.days.date("2027-01-01"))
            let month = CalendarMonth(rotation: cycle, children: children, monthContaining: january)
            let januaryDays = month.weeks.flatMap { $0.days.compactMap { $0 } }
            #expect(month.weeks.count == 6 && januaryDays.count == 31)
            for cell in januaryDays {
                let approvedOwner = saved.custody(on: cell.date, child: "child-1").overnightOwner
                #expect(cell.overnightOwner == approvedOwner)
            }
        }
    }

    @Test func customWindowIsBoundedWhileFullCycleRetainsAllStays() throws {
        var schedule = ScheduleDraft(pattern: .custom, dateKey: "2026-11-28", zoneID: "America/Chicago")
        schedule.blocks = (0..<14).map { CustodyBlock(firstParent: $0.isMultiple(of: 2), days: 28) }
        let cycle = schedule.cycle(parent: "first", coParent: "second")
        let preview = CalendarMonth(rotation: cycle, children: [child("child-1", "Robin")])
        #expect(preview.weeks.count == 5)
        #expect(preview.weeks.last?.days.compactMap { $0 }.last?.key == "2026-12-25")
        #expect(preview.rotationDateRangeLabel(day: cycle.days, locale: Locale(identifier: "en_US")) == "Nov 28 – Dec 25, 2026")
        #expect(cycle.previewIntervals.count == 14)
        let anchor = try #require(cycle.days.date(cycle.anchor))
        let lastNight = cycle.days.adding(391, to: anchor)
        let nextNight = cycle.days.adding(1, to: lastNight)
        #expect(cycle.previewIntervals.last?.end == lastNight)
        for (date, expectedOwner) in [(lastNight, "second"), (nextNight, "first")] {
            let month = CalendarMonth(rotation: cycle, children: [], monthContaining: date)
            let days = month.weeks.flatMap { $0.days.compactMap { $0 } }
            #expect(days.first { $0.key == cycle.days.key(date) }?.overnightOwner == expectedOwner)
        }
    }

    @Test func eachChildsPreviewUsesTheirOwnDraftAndRestoresTheSharedRotation() throws {
        let profiles = [child("child-a", "Sam", last: "Adams"), child("child-b", "Sam", last: "Brown")]
        var draft = setup(profiles)
        func anchorCell(in draft: CustodySetupDraft) throws -> CalendarMonth.Day {
            let cycle = draft.activeSchedule.cycle(parent: "org-id", coParent: "other-id")
            let grid = CalendarMonth(rotation: cycle, children: draft.previewChildren)
            return try #require(grid.weeks.flatMap { $0.days.compactMap { $0 } }.first { $0.key == cycle.anchor })
        }
        let shared = try anchorCell(in: draft)
        #expect(shared.nights.map(\.childID) == ["child-a", "child-b"])
        #expect(shared.nights.map(\.name) == ["Sam (A.)", "Sam (B.)"])
        draft.switchMode(.separate)
        draft.selectChild("child-b")
        var secondSchedule = draft.activeSchedule
        secondSchedule.dateKey = "2026-12-02"
        secondSchedule.setFirstParent(isSelf: false)
        draft.updateActive(secondSchedule)
        let second = try anchorCell(in: draft)
        #expect(second.nights.map(\.childID) == ["child-b"] && second.key == "2026-12-02" && second.overnightOwner == "other-id")
        draft.selectChild("child-a")
        let first = try anchorCell(in: draft)
        #expect(first.nights.map(\.childID) == ["child-a"] && first.key == shared.key && first.overnightOwner == "org-id")
        draft.selectChild("child-b")
        #expect(try anchorCell(in: draft).overnightOwner == second.overnightOwner)
        draft.switchMode(.same)
        #expect(try anchorCell(in: draft).sharedBand == shared.sharedBand)
    }

    @Test func monthBrowsingKeepsAnchorAndEarlierSelectionCanReanchor() throws {
        var candidate = ScheduleDraft(dateKey: "2026-11-28", zoneID: "America/Chicago")
        let initial = candidate.cycle(parent: "first", coParent: "second")
        let december = try #require(initial.days.date("2026-12-01"))
        let model = CalendarMonth(rotation: initial, children: [], monthContaining: december)
        let dates = model.weeks.flatMap { $0.days.compactMap { $0 } }
        #expect(dates.count == 31 && dates.first?.key == "2026-12-01" && dates.first?.overnightOwner == "second")
        #expect(candidate.dateKey == "2026-11-28")
        candidate.dateKey = "2026-12-02"
        let later = CalendarMonth(rotation: candidate.cycle(parent: "first", coParent: "second"), children: [], monthContaining: december)
        let laterDays = later.weeks.flatMap { $0.days.compactMap { $0 } }
        #expect(laterDays.first?.overnightOwner == nil)
        #expect(laterDays.dropFirst().prefix(7).compactMap(\.overnightOwner) ==
            ["first", "first", "second", "second", "first", "first", "first"])
        candidate.dateKey = "2026-11-03"
        let earlier = CalendarMonth(rotation: candidate.cycle(parent: "first", coParent: "second"), children: [])
        #expect(earlier.weeks.first?.days[1]?.overnightOwner == nil)
        #expect(earlier.weeks.first?.days[2]?.overnightOwner == "first")
    }

    @Test(arguments: ["2026-03-07", "2026-10-31", "2028-02-25", "2026-12-28", "2027-01-01", "2026-11-29"])
    func previewWeeksUseFamilyCivilDatesAcrossClockAndYearChanges(anchor: String) throws {
        let cycle = ScheduleDraft(dateKey: anchor, zoneID: "America/Chicago").cycle(parent: "first", coParent: "second")
        let preview = CalendarMonth(rotation: cycle, children: [])
        let cells = preview.weeks.flatMap { $0.days.compactMap { $0 } }
        let first = try #require(cells.first)
        #expect(cycle.days.calendar.component(.weekday, from: first.date) == 1)
        for (offset, cell) in cells.enumerated() {
            #expect(cell.key == cycle.days.key(cycle.days.adding(offset, to: first.date)))
            #expect(cell.overnightOwner == cycle.holder(on: cell.date))
        }
        let locale = Locale(identifier: "en_US")
        if anchor == "2026-12-28" {
            #expect(preview.rotationDateRangeLabel(day: cycle.days, locale: locale) == "Dec 28, 2026 – Jan 10, 2027")
        } else if anchor == "2027-01-01" {
            #expect(preview.rotationDateRangeLabel(day: cycle.days, locale: locale) == "Jan 1 – Jan 14, 2027")
        } else if anchor == "2028-02-25" {
            #expect(cells.contains { $0.key == "2028-02-29" && $0.overnightOwner != nil })
        } else if anchor == "2026-11-29" {
            #expect(first.key == anchor && cells.count == 14)
        } else {
            let hours = zip(cells, cells.dropFirst()).map { $1.date.timeIntervalSince($0.date) / 3600 }
            #expect(hours.contains(anchor == "2026-03-07" ? 23 : 25))
        }
    }

    @Test(arguments: [1, 2, 5, 10])
    func sharedNamesAndSettingsCoverEveryChild(count: Int) throws {
        let children = (1...count).map { child("id-\($0)", "Child \($0)") }
        var draft = setup(children)
        #expect(draft.mode == .same && draft.nextChildID == nil)
        var settings = draft.activeSchedule
        settings.pattern = .weekly
        settings.timed = true
        settings.handoffMinute = 7 * 60 + 15
        settings.startsWithA = false
        draft.updateActive(settings)
        let plans = try draft.schedulesForSaving()
        #expect(plans.map(\.childID) == children.map(\.id))
        #expect(plans.map(\.childName) == children.map(\.fullName))
        #expect(plans.allSatisfy { $0.pattern == .weekly && $0.dateKey == "2026-11-30" &&
            !$0.startsWithA && $0.handoffMinute == 435 && $0.timed })
    }

    @Test func separateReviewCopyAndModeSwitchSurviveRelaunchWithoutApplying() throws {
        let profiles = ["Everett", "Avery", "Riley", "Quinn", "Jordan"].map { child($0.lowercased(), $0) }
        let scope = UUID().uuidString
        defer { CalendarDraftVault.eraseSession(for: scope) }
        var draft = setup(profiles, scope: scope)
        draft.switchMode(.separate)
        #expect(draft.candidateChildIDsForCopy.isEmpty)
        #expect(draft.nextChildID == "avery")
        draft.reviewAndAdvance()
        #expect(draft.reviewedIDs == ["everett"] && draft.selectedChildID == "avery")
        var avery = draft.activeSchedule
        avery.pattern = .weekly
        avery.startsWithA = false
        draft.updateActive(avery)
        draft.reviewAndAdvance()
        #expect(draft.selectedChildID == "riley")
        #expect(draft.candidateChildIDsForCopy == ["everett", "avery"])
        draft.copyFromSibling("everett")
        var riley = draft.activeSchedule
        riley.timed = true
        riley.handoffMinute = 8 * 60
        draft.updateActive(riley)
        #expect(draft.reviewedIDs == ["everett", "avery"])
        #expect(draft.nextChildID == "quinn")
        draft.selectChild("jordan")
        #expect(draft.nextChildID == "riley")
        draft.selectChild("riley")
        draft.switchMode(.same)
        var shared = draft.activeSchedule
        shared.pattern = .twoTwoFiveFive
        draft.updateActive(shared)
        #expect(try draft.schedulesForSaving().allSatisfy { $0.pattern == .twoTwoFiveFive })
        draft.switchMode(.separate)
        #expect(draft.selectedChildID == "riley" && draft.activeSchedule == riley)
        try CalendarDraftVault.saveCustodySetup(draft, for: scope)
        #expect(try CalendarDraftVault.applied(for: scope).isEmpty)
        let restored = try CalendarDraftVault.custodySetup(for: scope)
        draft = try #require(restored)
        #expect(draft.reviewedIDs == ["everett", "avery"])
        #expect(throws: WeekError.self) { try draft.schedulesForSaving() }
        draft.reviewAndAdvance()
        draft.reviewAndAdvance()
        let plans = try draft.schedulesForSaving()
        #expect(plans.map(\.childID) == profiles.map(\.id))
        #expect(plans.map(\.pattern) == [.twoTwoThree, .weekly, .twoTwoThree, .twoTwoThree, .twoTwoThree])
        #expect(plans.filter(\.timed).map(\.childID) == ["riley"])
        #expect(plans[2].handoffMinute == 480)
    }

    @Test func changingAReviewedChildRequiresReviewAgainAndInvalidValuesCannotAdvance() throws {
        let profiles = [child("a", "Everett"), child("b", "Avery")]
        var draft = setup(profiles)
        draft.switchMode(.separate)
        draft.reviewAndAdvance()
        draft.selectChild("a")
        var invalid = draft.activeSchedule
        invalid.pattern = .custom
        invalid.blocks = []
        draft.updateActive(invalid)
        #expect(!draft.isActiveValid && draft.reviewedIDs.isEmpty)
        draft.reviewAndAdvance()
        #expect(draft.selectedChildID == "a")
        #expect(throws: WeekError.self) { try draft.schedulesForSaving() }
        draft.selectChild("b")
        #expect(!draft.candidateChildIDsForCopy.contains("a"))
        var b = draft.activeSchedule
        b.dateKey = "2026-11-31"
        draft.updateActive(b)
        #expect(!draft.isActiveValid)
        b.dateKey = "2026-12-01"
        b.timed = true
        b.handoffMinute = 1500
        draft.updateActive(b)
        #expect(!draft.isActiveValid)
        b.handoffMinute = 0
        draft.updateActive(b)
        draft.reviewAndAdvance()
        draft.copyFromSibling("b")
        #expect(draft.selectedChildID == "a" && draft.isActiveValid && draft.reviewedIDs == ["b"])
        #expect(try draft.schedulesForSaving().allSatisfy { $0.dateKey == "2026-12-01" })
    }

    @Test func matchingNamesAndChangingChildListRetainIdentityAndOriginalSetupOrder() throws {
        let a = child("a", "Alex", last: "Lee")
        let b = child("b", "Alex", last: "Kim")
        let c = child("c", "Alex", last: "Lee")
        var draft = setup([a, b, c])
        #expect(draft.childLabel(for: "a") == "Alex (Child 1)")
        #expect(draft.childLabel(for: "b") == "Alex (K.)")
        #expect(draft.childLabel(for: "c") == "Alex (Child 3)")
        draft.switchMode(.separate)
        draft.selectChild("b")
        var changed = draft.activeSchedule
        changed.pattern = .weekly
        draft.updateActive(changed)
        draft.reviewAndAdvance()
        let renamedB = child("b", "Avery", last: "Kim")
        let d = child("d", "Jordan")
        draft.reconcile(with: [d, c, renamedB, a])
        #expect(draft.children.map(\.id) == ["a", "b", "c", "d"])
        #expect(draft.childLabel(for: "b") == "Avery" && draft.reviewedIDs == ["b"])
        #expect(draft.schedulesByChild["b"]?.pattern == .weekly)
        #expect(draft.schedulesByChild["a"]?.pattern == .twoTwoThree)
        draft.reconcile(with: [renamedB])
        #expect(draft.mode == .same && draft.selectedChildID == "b")
        #expect(try draft.schedulesForSaving().map(\.pattern) == [.weekly])
    }

    @Test func canCopyADifferentInheritedRotationBeforeTheSiblingReviewsIt() {
        var draft = setup([child("a", "Everett"), child("b", "Avery")])
        var shared = draft.activeSchedule
        shared.pattern = .twoTwoFiveFive
        draft.updateActive(shared)
        draft.switchMode(.separate)
        draft.selectChild("b")
        var changed = draft.activeSchedule
        changed.pattern = .weekly
        draft.updateActive(changed)
        #expect(draft.candidateChildIDsForCopy == ["a"])
        draft.copyFromSibling("a")
        #expect(draft.activeSchedule.pattern == .twoTwoFiveFive && draft.reviewedIDs.isEmpty)
    }

    @Test func existingChildrenKeepTheirDistinctRotationsAndANewChildInheritsTheSharedChoice() {
        let family = [child("new", "Riley"), child("everett", "Everett"), child("avery", "Avery")]
        let fallback = ScheduleDraft(dateKey: "2027-05-01", zoneID: "America/Chicago")
        var everett = ScheduleDraft(pattern: .weekly, dateKey: "2026-12-07", zoneID: "America/Los_Angeles",
                                    startsWithA: false, timed: true, handoffMinute: 1200, childID: "everett", savedAt: .now)
        var avery = everett
        avery.pattern = .custom
        avery.blocks = [CustodyBlock(firstParent: true, days: 5), CustodyBlock(firstParent: false, days: 10)]
        avery.childID = "avery"
        let known = CustodySetupDraft.existingSchedules(for: family, applied: ["everett": everett, "avery": avery],
                                                        records: [], parentID: "you", familyZoneID: nil)
        var draft = CustodySetupDraft(scope: UUID().uuidString, children: family, sharedSchedule: fallback, existingSchedules: known)
        #expect(draft.mode == .separate && draft.sharedSchedule.pattern == .weekly)
        #expect(draft.sharedSchedule.dateKey == "2026-12-07" && draft.sharedSchedule.zoneID == "America/Los_Angeles")
        #expect(!draft.sharedSchedule.startsWithA && draft.sharedSchedule.timed && draft.sharedSchedule.handoffMinute == 1200)
        #expect(draft.sharedSchedule.savedAt == nil && draft.sharedSchedule.childID.isEmpty)
        everett.pattern = .twoTwoFiveFive
        draft.updateActive(everett)
        #expect(draft.reviewedIDs == ["everett", "avery"] && draft.selectedChildID == "new")
        #expect(draft.activeSchedule.pattern == .twoTwoFiveFive)
        draft.selectChild("everett")
        #expect(draft.activeSchedule.pattern == .weekly)
        draft.selectChild("avery")
        #expect(draft.activeSchedule.pattern == .custom && draft.activeSchedule.blocks == avery.blocks)
    }

    @Test func aSavedSeparateModeRemainsSeparateEvenWhenSiblingsShareEveryNight() throws {
        let family = [child("first", "Everett"), child("second", "Elijah")]
        let scope = UUID().uuidString
        defer { CalendarDraftVault.eraseSession(for: scope) }
        var setup = self.setup(family, scope: scope)
        setup.switchMode(.separate)
        setup.reviewAndAdvance()
        let saved = try setup.schedulesForSaving()
        try CalendarDraftVault.updateApplied(saved, for: scope)
        var restored = CustodySetupDraft(scope: scope, children: family, sharedSchedule: setup.sharedSchedule,
                                         existingSchedules: try CalendarDraftVault.applied(for: scope))
        #expect(restored.mode == .separate && restored.nextChildID == nil)
        restored.selectChild("second")
        var edit = restored.activeSchedule
        edit.initialPickupMinute = 540
        restored.updateActive(edit)
        try CalendarDraftVault.updateApplied(restored.schedulesForSaving(), for: scope)
        let latest = try CalendarDraftVault.applied(for: scope)
        #expect(latest.count == 2 && latest["first"]?.initialPickupMinute == nil && latest["second"]?.initialPickupMinute == 540)
        #expect(latest["second"]?.timed == false)
        #expect(CustodySaveNotice(draft: restored, plans: saved, scope: scope).text == "Schedules saved for Everett and Elijah")
        #expect(CustodySaveNotice(draft: restored, plans: saved, scope: scope, pendingChildren: ["second"]).text ==
            "Schedules saved for Everett and Elijah · 1 awaiting approval")
    }

    @Test func latestAgreementUsesTheCurrentParentsPerspectiveAndTheFamilyCivilDate() throws {
        let children = [child("avery", "Avery"), child("riley", "Riley")]
        var cycle = CustodyCycle(pattern: .custom, anchor: "2026-11-30", zoneID: "America/Chicago", parentA: "other",
                                 parentB: "you", startsWithA: true, alternateChoiceA: false,
                                 blocks: [CustodyBlock(firstParent: true, days: 2), CustodyBlock(firstParent: false, days: 3)],
                                 handoffMinute: 540)
        func proposal(_ cycle: CustodyCycle, status: String, revision: String) throws -> FamilyRecord {
            FamilyRecord(kind: "proposal", payload: ["child": "avery", "type": "cycle", "status": status,
                                                     "baseRevision": revision, "cycle": try cycle.encoded()])
        }
        let agreed = try proposal(cycle, status: "approved", revision: "4")
        cycle.anchor = "2026-10-01"
        let older = try proposal(cycle, status: "approved", revision: "1")
        cycle.pattern = .weekly
        let pending = try proposal(cycle, status: "pending", revision: "5")
        let device = ScheduleDraft(dateKey: "2026-01-01", zoneID: "Europe/London")
        let known = CustodySetupDraft.existingSchedules(for: children, applied: ["avery": device, "riley": device],
                                                        records: [pending, agreed, older], parentID: "you", familyZoneID: "America/Chicago")
        let avery = try #require(known["avery"])
        #expect(avery.pattern == .custom && avery.dateKey == "2026-11-30" && avery.zoneID == "America/Chicago")
        #expect(!avery.startsWithA && avery.alternateChoiceA && avery.handoffMinute == 540)
        #expect(avery.blocks == [CustodyBlock(firstParent: false, days: 2), CustodyBlock(firstParent: true, days: 3)])
        #expect(known["riley"]?.dateKey == "2026-01-01" && known["riley"]?.zoneID == "America/Chicago")
    }

    @Test func crossFamilyDraftAccessAndProtectedFileErrorsAreDistinctFromFreshSetup() throws {
        let scope = UUID().uuidString, other = UUID().uuidString
        defer { CalendarDraftVault.eraseSession(for: scope) }
        let draft = setup([child("one", "Everett")], scope: scope)
        #expect(!CalendarDraftVault.hasCustodySetup(for: scope))
        try CalendarDraftVault.saveCustodySetup(draft, for: scope)
        #expect(CalendarDraftVault.hasCustodySetup(for: scope))
        #expect(try CalendarDraftVault.custodySetup(for: scope) == draft)
        #expect(try CalendarDraftVault.custodySetup(for: other) == nil)
        try Data([0]).write(to: CalendarDraftVault.url(for: scope, prefix: "family-setup-"))
        #expect(throws: DecodingError.self) { try CalendarDraftVault.custodySetup(for: scope) }
        CalendarDraftVault.eraseSession(for: scope)
        #expect(!CalendarDraftVault.hasCustodySetup(for: scope))
    }
}
