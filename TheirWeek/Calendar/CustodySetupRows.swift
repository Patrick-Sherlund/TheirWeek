import SwiftUI

struct CustodySaveNotice {
    let scope: String
    let text: String

    var confirmation: AppConfirmation { AppConfirmation(text: text, accessibilityID: "custody-save-confirmation") }

    init(draft: CustodySetupDraft, plans: [ScheduleDraft], scope: String, pendingChildren: Set<String> = [], entireFamily: Bool = true) {
        self.scope = scope
        let names = plans.map { draft.childLabel(for: $0.childID) }
        let plural = draft.mode == .separate && names.count > 1
        let subject = plural ? "Schedules" : "Schedule"
        let waiting = plans.filter { pendingChildren.contains($0.childID) }
        let allPending = !waiting.isEmpty && waiting.count == plans.count
        let summary: String
        if names.count <= 2 {
            let family = names.formatted(.list(type: .and))
            summary = allPending ? "\(subject) for \(family) awaiting approval" : "\(subject) saved for \(family)"
        } else if plural {
            summary = "\(names.count) schedules " + (allPending ? "awaiting approval" : "saved")
        } else {
            let children = (entireFamily ? "all " : "") + "\(names.count) children"
            summary = allPending ? "Schedule for \(children) awaiting approval" : "Schedule saved for \(children)"
        }
        text = waiting.isEmpty || allPending ? summary : summary + " · \(waiting.count) awaiting approval"
    }
}

extension View {
    func custodyCard(_ palette: FamilySetupPalette) -> some View {
        background(palette.cardColor, in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(palette.divider, lineWidth: palette.contrast == .increased ? 1.5 : 1).allowsHitTesting(false) }
    }
}

struct CustodySettingRow: View {
    let title: String
    let value: String
    let valueColor: Color
    var titleFont: Font = .body.weight(.medium)
    var arrow = "chevron.right"
    var personID: String?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(title).font(titleFont).fixedSize()
                Spacer(minLength: 8)
                trailing.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(titleFont)
                trailing
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 9).frame(maxWidth: .infinity, minHeight: 45)
        .contentShape(.rect)
    }

    private var trailing: some View {
        HStack(spacing: 7) {
            if let personID {
                CaregiverAvatarRow(personID: personID, name: value) { Text(value) }
            } else {
                Text(value)
            }
            Image(systemName: arrow).font(.footnote.weight(.semibold)).accessibilityHidden(true)
        }.foregroundStyle(valueColor)
    }
}
