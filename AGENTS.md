# TheirWeek

I’m building an iPhone-only app for iOS 17 and later. It helps co-parents to coordinate a calendar, follow progression, and share pictures privately. I want a parent who opens it between other things to see what matters, understand what they can do, and finish without hunting. User experience is my first priority. I want the app to feel clear, clean, sleek, and familiar on an iPhone.

Our first features are custody and school calendars, shared meal notes, weekly schoolwork updates and private family stories. I want to test them with my co-parent on two iPhones before releasing publicly. Follow the [development plan](docs/development-plan.md) for milestone order and acceptance checks. Build against the [product architecture](docs/architecture.md), including its role permissions, cache rules, media sizes and release gates. Follow the [backend setup](docs/backend-setup.md) and [external calendar sync contract](docs/calendar-sync.md) for those integrations. Treat upstream skill examples as implementation guidance within this scope.

## Design for the person holding the phone

- Start each screen with the question the parent came to answer or the action they came to take. Give that content visual priority. Use alignment, spacing, and system typography to make the screen easy to scan.
- Every visible word, symbol, badge, divider, card, and control needs a job. Remove repeated headings, captions that restate button labels, decorative icons, and containers that group nothing. Keep text that identifies an action, resolves ambiguity, explains an error, or tells a parent who will see something they share.
- Choose familiar Apple controls first. Build screens in SwiftUI and use UIKit or a system picker when it provides the better native interaction. Use current public APIs supported by the deployment target. Let standard navigation, toolbars, sheets, and controls adopt the system appearance, including Liquid Glass where available. Keep calendar entries and pictures legible. [Designing for iOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-ios) · [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
- Use saved first or preferred given names for family members in everyday copy and accessibility labels. Preserve multiword given names. Pickers distinguish namesakes and target person IDs. Keep surnames in profile-editing fields and preserve user-authored text.
- For text entry, put a persistent label above a clearly outlined field. Use primary text in both appearances, stack personal names in reading order, and make keyboard navigation follow that order. Check empty, focused, filled, and invalid states at large text sizes.
- Fit new and updated form sheets to their header, visible fields, and primary action by default. When the keyboard or larger text limits the available height, let the fields scroll above the action.
- Open related calendar records in the current sheet’s navigation stack. Back returns to the prior date, child filter, and scroll position. Close dismisses the whole sheet. Use the shared Day and Close controls for future detail screens.
- Make the result of an action visible. Saving custody during onboarding should confirm the children and advance directly. Back reopens their saved settings. Calendar offers Edit schedule after setup. Build addressed co-parent invitations into family setup and keep shared approval explicit. In Appearance, let the owl demonstrate the active mode and offer one color control for what the parent sees.
- Use an SF Symbol when its meaning is familiar in context. If a parent could reasonably guess the wrong action, use a short visible label. Preserve VoiceOver names, comfortable touch targets, Dynamic Type, and cues that work without color.

Keep first-use setup short and specific to the person’s role. Guide parents through calendar setup during onboarding. Make each step skippable, use defaults for personal preferences, and leave shared custody unscheduled until both parents agree. Let people resume unfinished setup in the relevant screen. Offer System, Light and Dark in onboarding and Settings. Keep light surfaces light and dark surfaces dark, and limit personal color choices to accessible accents.

## Review every design decision twice

1. **Before implementation, walk the proposed flow.** Write a short tap map from the parent’s actual starting point through the result they can see. Name each control and what happens when tapped. Count the taps, including menu openings, selections, and confirmations. Identify where the parent can go back, cancel, or recover from an error. For each proposed element, ask what the parent would lose if it disappeared. Remove steps that repeat a choice. Keep the steps that prevent a meaningful mistake, such as sharing with the wrong person.
2. **After implementation, walk the actual flow.** Open the changed screen on an iPhone simulator or device and take the same path. Compare the actual taps and result with the map. Look again at every label, symbol, control, and visual treatment in context. Check whether the next action is discoverable, back or cancel behaves as expected, and the layout holds up with larger text. Remove anything that competes with the task or makes the parent guess. Repeat the affected path after edits.

For a design-only task, do the second pass on the finished mockup or flow map and identify what still needs an iPhone check. When reporting UI work, briefly state the path reviewed, what changed because of the reviews, and which checks were actually run.

## Project skills

Read the matching `SKILL.md` in `.agents/skills/` before doing the work below. Combine skills when a change crosses responsibilities. For example, a photo-sharing screen uses `swiftui-pro` for the interaction and `family-data-sharing` for the audience and transfer behavior. Use `swift-concurrency` when implementing cancellation or resolving actor isolation. Apply platform guidance to iPhone and use an iPhone destination for simulator checks. The source links identify the installed revisions.

| Task | Skill | Source |
| --- | --- | --- |
| Build or review native iPhone screens and navigation | `swiftui-pro` | [Paul Hudson](https://github.com/twostraws/SwiftUI-Agent-Skill/tree/f2920b63995263f57b3e198674e89a602efba6d2/swiftui-pro) |
| Model shared schedules, progression, photo imports, family membership, and sync behavior | `family-data-sharing` | [Project skill with Apple references](.agents/skills/family-data-sharing/SKILL.md) |
| Implement cancellable transfers or diagnose task and actor isolation issues | `swift-concurrency` | [Antoine van der Lee](https://github.com/AvdLee/Swift-Concurrency-Agent-Skill/tree/3b1580d8398e0b5408b3bf0bada0e941a1cfc642/skills/swift-concurrency) |
| Write or debug tests for recurrence, progress updates, and sharing | `swift-testing-expert` | [Antoine van der Lee](https://github.com/AvdLee/Swift-Testing-Agent-Skill/tree/798e9b1a2bcac164d4f0c781908199e754f0bab6/swift-testing-expert) |
| Build, run, or test with Xcode and an iPhone simulator | `building-apple-platform-products` | [Kyle Hughes](https://github.com/kylehughes/apple-platform-build-tools-claude-code-plugin/tree/d36ee325744460c66d17bb3618b3052637991d76/skills/building-apple-platform-products) |
| Review VoiceOver navigation, Dynamic Type, and accessible calendar states | `swiftui-accessibility-auditor` | [Apple Accessibility Skills](https://github.com/rgmez/apple-accessibility-skills/tree/2fff4d8bcf82d5f1a99e31ac8fda72698d5ff3a3/skills/swiftui-accessibility-auditor) |
| Perform a requested security review of threats to family records, invitations, or photos | `security-threat-model` | [OpenAI](https://github.com/openai/skills/tree/49f948faa9258a0c61caceaf225e179651397431/skills/.curated/security-threat-model) |
