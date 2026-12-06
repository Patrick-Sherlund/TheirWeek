# TheirWeek

TheirWeek is an iPhone app for sharing custody schedules, meals, weekly school progress and private family photos. It supports iOS 17 and later. [Calendar tab](docs/previews/calendar-invitation/calendar-after-dismissal.png) · [Co-parent invitation](docs/previews/calendar-invitation/all-set.png) · [Animated appearance preview](docs/previews/appearance-motion.mp4)

## Run on this Mac

Open [TheirWeek.xcodeproj](TheirWeek.xcodeproj), select the **TheirWeek** scheme and an iPhone simulator, then press **⌘R**. Use **⌘U** to run the unit and interface tests. The project includes the native app and its tests. XcodeGen is only needed to regenerate the project after adding files or changing [project.yml](project.yml).

The default build keeps entries on this iPhone. First launch opens [Add your children](docs/previews/child-name-fields-light.png) in light mode. Enter a first and last name for each child, tap **Save and continue**, then enter the co-parent’s contact details. Saving a rotation such as 2–2–3 takes you to Appearance and confirms whose schedules were saved. Back reopens those settings. After onboarding, choose Calendar options → Edit schedule to make a correction. In a connected family, **Send invitation** emails the join link to the address you enter. On-device setup offers **Save contact** or **Sign in to invite**. After sign-in, review the filled form and tap Send invitation. When both parents have joined, they can share a rotation and approve it for their family calendar. A separate shared workspace opens at sign-in. To import saved iPhone records later, open **Settings → Family → Review records from this iPhone**. Local entries have no server backup.

## Connect a family beta

The backend uses Supabase Auth, Postgres, private Storage and Realtime. Edge Functions handle Apple credentials and deletion, photo finalization, Google calendar consent, co-parent invitation emails and scheduled delivery. The iPhone talks directly to authenticated database commands for ordinary reads and writes.

Follow the [backend setup and restore runbook](docs/backend-setup.md). Archive with the **TheirWeek Beta** scheme and its git-ignored `Config/Beta.local.xcconfig`. Use **TheirWeek App Store** with `Config/Production.local.xcconfig` for the public release. The **TheirWeek** scheme reads `Config/Local.xcconfig` for development. Use a hostname without a scheme for `SUPABASE_HOST` and the project's public client key for `SUPABASE_PUBLISHABLE_KEY`. Add `GOOGLE_WEB_CLIENT_ID` to enable direct Google calendar consent. Set `SUPPORT_URL` and `PRIVACY_URL` to the owner's HTTPS destinations before distribution. In an xcconfig, write an HTTPS URL as `https:/$()/example.com/path` to preserve both slashes.

Register the matching app identifier and select the Apple Developer team for signing. The project currently uses `app.theirweek.iphone`. Each hosted environment uses its own public configuration, operator credentials and encrypted backup destination. Keep service keys and provider private keys on the server.

## Verify and release

The [development plan](docs/development-plan.md) records completed local checks and the remaining two-phone and distribution checks. The [architecture](docs/architecture.md) defines family permissions, offline access, media sizes and performance targets. The [calendar sync guide](docs/calendar-sync.md) describes Apple and Google export, authorization and recovery.

The app includes a privacy manifest for its own use of preferences, cache file metadata and data linked to family accounts. Before submission, verify the deployed providers' processing, retention, support contact and App Store privacy answers against the actual configuration. [Apple privacy manifest guidance](https://developer.apple.com/documentation/bundleresources/describing-data-use-in-privacy-manifests)
