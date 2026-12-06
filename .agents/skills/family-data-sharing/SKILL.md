---
name: family-data-sharing
description: Design, implement, and test the iPhone app’s shared family calendar, progression records, and private picture sharing. Use for recurring handoffs, progress history, household access, photo imports, and synchronization between co-parents.
---

# Family data sharing

Apply the guidance for the feature being changed. Follow the project’s chosen storage and account model. If the feature depends on a decision about who owns a record, who can edit it, or what “progression” measures, surface that decision before making it part of the data model.

## Calendar

- Distinguish date-only events from timed handoffs. For a recurring local-time handoff, store the recurrence’s time zone and compute dates using calendar arithmetic. Test a series across both daylight-saving transitions and view it from an iPhone in a different zone. [Foundation calendar policies](https://developer.apple.com/documentation/foundation/calendar/repeatedtimepolicy)
- When supporting edits to a single occurrence, give the exception a stable relationship to the original series so regeneration and offline retries preserve the change. Verify that moving one handoff leaves the adjacent occurrences on schedule.
- Keep the shared in-app calendar usable independently of the device’s Calendar permissions. If Apple Calendar export is requested, choose the API for the actual operation. On iOS 17 and later, a person can save through the system event editor without granting calendar access. Direct creation supports write-only access and reading existing events requires full access. [EventKit access levels](https://developer.apple.com/documentation/eventkit/accessing-the-event-store)

## Progression

- Derive the record type from the requested behavior. Dated milestones need an occurrence date and a stable ordering. A staged plan needs its defined transitions. Quantitative progress needs a unit and measurement date. Preserve the difference between a missing entry and a recorded zero.
- For shared updates, distinguish when something happened from when a parent entered or edited it. Verify a backdated entry and simultaneous edits from two accounts. If a chart is requested, provide meaningful units and VoiceOver values. [Apple’s chart guidance](https://developer.apple.com/design/human-interface-guidelines/charts)

## Private sharing and photos

- Enforce family membership and action permissions at the storage or service boundary for records, image originals, and thumbnails. Exercise an invited parent, an unrelated account, and a removed participant. Refresh or discard cached private data when the active family or account changes. If CloudKit is selected, use its private sharing model and test invite acceptance and permission changes with separate iCloud accounts. [Apple’s CloudKit sharing sample](https://developer.apple.com/documentation/cloudkit/sharing-cloudkit-data-with-other-icloud-users)
- Use the system Photos picker for importing images a person selects. Show the destination family before sharing, handle cancellation or an unavailable iCloud image, and check whether the exported photo carries location metadata. Include location only when the feature calls for it and the sender chooses to share it. [PhotosUI](https://developer.apple.com/documentation/photosui)
- Use a stable identifier for each upload so retrying an interrupted transfer produces one attachment. Verify that both parents can open it after sync, and that deletion removes access to both the full image and its preview through the app.
