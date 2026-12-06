# Pickup and overnight review

## Calendar flow

From the December month grid, Patrick taps Dec 24, Adjust schedule, Pickup/drop-off, and Alexis’s Dec 25 pickup. He opens Children, deselects Elijah and Jordon, and taps Done. He chooses House in Location, sets the pickup date to Saturday, and taps Review overnight change. This takes 15 taps from the December grid to review and one more to send. The existing 9:00 AM time needs no edit. Back reopens the same draft.

The sender review and recipient receipt use the same stored terms. Approval applies the handoff and all listed overnight changes as one request. Reopening the accepted request in History shows those terms again.

## Simulator captures

| State | What to check |
| --- | --- |
| [Conflict](christmas-01-conflict.png) | Moving Alexis’s pickup to Saturday changes Friday night for Everett and Julio. |
| [Patrick’s review](christmas-02-review.png) | Friday changes from Alexis to Patrick. The pickup moves to Saturday at 9:00 AM at House. |
| [Alexis’s receipt](christmas-03-recipient.png) | Alexis sees Patrick’s request, the two children, both comparisons and the Accept and Decline actions. The More menu holds Counterproposal. |
| [Two-night review](christmas-04-multiple-nights.png) | The Sunday pickup changes Friday and Saturday nights. Both children share one dated comparison. |

## Verification

- Patrick sent the Saturday proposal from the native editor using a signed session against local PostgREST and PostgreSQL. Alexis synced the pending request on a separate iPhone simulator. Friday still showed the original pickup for all four children and the agreed night with Alexis. After Alexis accepted, Patrick relaunched and verified Everett and Julio’s Friday night with Patrick and Saturday pickup at House. Elijah and Jordon kept Friday’s pickup and night with Alexis.
- The Sunday proposal changed two nights for the selected children and preserved Sunday night with Alexis. Returning the draft to Saturday reduced the comparison to one night. Returning it to Friday at 10:00 AM made the ordinary pickup action available.
- Separate decline and withdrawal runs preserved the original calendar. A counterproposal changed Saturday to Sunday and returned the two-night decision to Patrick. Additional checks covered an earlier drop-off, reversed roles, one child, all four children, split schedules, a delegated adult, another intervening transfer and a child-specific reservation.
- The simulator Debug build and unsigned device Release build passed. The Swift test run passed 153 tests across 10 suites. Five PostgreSQL suites and 27 Deno tests passed. Authenticated request tests exercised duplicate sends, stale approvals and competing accept and withdraw actions.
- UI checks covered light and dark appearance and maximum Dynamic Type on a compact iPhone. The visual comparison led to tighter spacing on the recipient receipt so the full location row and both actions fit at the default text size. A VoiceOver check led to placing the pinned footer after the scrolling content in reading order. Default forward navigation spoke both caregivers, dates, locations, the acceptance message and “Send request to Alexis.” On Alexis’s receipt it reached “Accept request,” its approval hint, and “Decline request” in order.

The service verification used a disposable local backend. The hosted release requires the handoff migration and matching dispatch worker described in [backend setup](../../backend-setup.md).

## Files changed

| Area | Files |
| --- | --- |
| Calendar editor and review | `TheirWeek/Calendar/ScheduledHandoffEditor.swift`, `StaySwapEditor.swift`, `HandoffOvernightReview.swift`, `SwapReview.swift` |
| Request detail, lists and history | `TheirWeek/Calendar/PendingScheduleRequestDetail.swift`, `CalendarScheduleRequests.swift`, `ScheduleRequestHistory.swift` |
| Occurrences, overnight effects, draft and approvals | `TheirWeek/Calendar/ScheduledHandoff.swift`, `CalendarDraftVault.swift`, `ScheduleRequestScope.swift`, `SwapComposerRows.swift`, `PickupRequestEditor.swift`, `TheirWeek/Core/AppStore.swift` |
| Xcode project | `TheirWeek.xcodeproj/project.pbxproj` |
| Backend and export | `supabase/migrations/20261128000400_handoff_overnights.sql`, `supabase/functions/_shared/calendar.ts`, `docs/backend-setup.md` |
| Tests | `Tests/CalendarTests.swift`, `UITests/ScheduledHandoffFlowTests.swift`, `UITests/HandoffAccessibilityTests.swift`, `supabase/tests/calendar_test.ts`, `supabase/tests/schedule_request_races.py`, `supabase/tests/run_combined_handoff_iphone.py` |
| Verification artifacts | This report and the four linked simulator screenshots in `docs/previews/handoff-editor/`. |
