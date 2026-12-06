import SwiftUI

/// The adjacent text supplies the person's accessible name and role.
struct ParentAvatar: View {
    enum Size {
        case prominent, primary, compact, small
        var diameter: CGFloat {
            switch self { case .prominent: 44; case .primary: 32; case .compact: 24; case .small: 19 }
        }
        var gap: CGFloat {
            switch self { case .prominent, .primary: 12; case .compact: 8; case .small: 7 }
        }
        var initialSize: CGFloat {
            switch self { case .prominent: 21; case .primary: 18; case .compact: 14; case .small: 11 }
        }
    }

    let name: String
    let color: Color
    let photo: UIImage?
    var size: Size = .primary
    @Environment(\.colorScheme) private var scheme

    private var initial: String { String(name.trimmed.prefix(1).uppercased().prefix(1)) }

    // Choose the higher-contrast foreground for the actual Calendar swatch.
    static func ink(for fill: UIColor) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        fill.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        return luminance > 0.179 ? .black : .white
    }

    var body: some View {
        Group {
            if let photo {
                Image(uiImage: photo).resizable().scaledToFill()
            } else {
                color.overlay {
                    Text(initial)
                        .font(.system(size: size.initialSize, weight: .bold))
                        .foregroundStyle(Color(uiColor: Self.ink(for: UIColor(color).resolvedColor(with:
                            UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)))))
                }
            }
        }
        .frame(width: size.diameter, height: size.diameter)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

extension AppStore {
    private func avatarMember(_ id: String?) -> FamilyMember? {
        guard let id, !id.isEmpty else { return nil }
        return members.first { $0.familyID == familyID && $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    func caregiverDisplayName(for id: String?, savedName: String? = nil) -> String? {
        let organizer = organizerCalendarMembership?.calendarOrganizer
        let memberID: String?
        if id == "co-parent", let organizer {
            memberID = members.first { $0.role == "parent" && $0.familyID == familyID && $0.id != organizer }?.id
        } else {
            memberID = id == "co-parent" ? coParentID : id
        }
        if let member = avatarMember(memberID) {
            if let given = member.configuredScheduleName { return given }
            if member.role == "parent", let organizer { return member.id == organizer ? "Parent" : "Co-parent" }
            return member.role == "parent" ? "Co-parent" : member.role.capitalized
        }
        if !signedIn, id == accountID, let given = PersonNameInput.givenName(firstName: localCustodyFirstName) {
            return given
        }
        if id == "co-parent", role == "parent", memberID == nil {
            let contact = coParentInviteBook.current(coParentInviteScope)?.contact
            return PersonNameInput.givenName(firstName: contact?.firstName) ?? "Co-parent"
        }
        return PersonNameInput.givenName(firstName: nil, legacyName: savedName)
    }

    func caregiverPickerName(for id: String, name: String, among people: [(id: String, name: String)]) -> String {
        let ids = Set(people.filter { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }.map(\.id)).sorted()
        guard ids.count > 1, let index = ids.firstIndex(of: id) else { return name }
        if let member = avatarMember(id), let matched = member.configuredScheduleName,
           matched.localizedCaseInsensitiveCompare(name) == .orderedSame {
            let label = member.pickerName(in: members)
            if label != matched { return label }
        }
        return "\(name) (Caregiver \(index + 1))"
    }

    fileprivate func avatarAppearance(for id: String?, scheme: ColorScheme) -> (color: Color, photo: UIImage?) {
        let member = avatarMember(id)
        let personID = member?.id ?? id
        let localRole = role == "parent" && personID == "co-parent" && coParentID == nil
        guard let personID, member?.role == "parent" || (!signedIn && personID == accountID) || localRole,
              let parent = CalendarMonthParent.family(in: self).first(where: { $0.id == personID }) else {
            return (Color(uiColor: .systemGray), nil)
        }
        return (CalendarMonthParent.color(scheme: scheme, sage: parent.isSage, swatch: true), parentPhoto(for: personID))
    }
}

struct CaregiverAvatarRow<Content: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    let personID: String?
    let name: String
    var size: ParentAvatar.Size = .compact
    var columnSize: ParentAvatar.Size?
    var alignment: VerticalAlignment = .center
    @ViewBuilder let content: () -> Content

    var body: some View {
        let appearance = store.avatarAppearance(for: personID, scheme: scheme)
        let column = columnSize ?? size
        HStack(alignment: alignment, spacing: column.gap) {
            ParentAvatar(name: name, color: appearance.color, photo: appearance.photo, size: size)
                .frame(width: column.diameter)
            content()
        }
    }
}

/// Native iOS menus consume a title and a UIImage, rather than arbitrary SwiftUI row content.
struct CaregiverMenuLabel: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.layoutDirection) private var direction
    let personID: String?
    let name: String

    var body: some View {
        let appearance = store.avatarAppearance(for: personID, scheme: scheme)
        Label {
            Text(name)
        } icon: {
            Image(uiImage: menuImage(color: appearance.color, photo: appearance.photo))
                .renderingMode(.original)
                .accessibilityHidden(true)
        }
    }

    private func menuImage(color: Color, photo: UIImage?) -> UIImage {
        let side = ParentAvatar.Size.compact.diameter
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = displayScale
        let renderer = UIGraphicsImageRenderer(size: rect.size, format: format)
        let image = renderer.image { _ in
            UIBezierPath(ovalIn: rect).addClip()
            if let photo, photo.size.width > 0, photo.size.height > 0 {
                let scale = max(side / photo.size.width, side / photo.size.height)
                let dimensions = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
                photo.draw(in: CGRect(x: (side - dimensions.width) / 2, y: (side - dimensions.height) / 2,
                                      width: dimensions.width, height: dimensions.height))
            } else {
                let fill = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
                fill.setFill()
                UIRectFill(rect)
                let letter = String(name.trimmed.prefix(1).uppercased().prefix(1)) as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.boldSystemFont(ofSize: ParentAvatar.Size.compact.initialSize),
                    .foregroundColor: ParentAvatar.ink(for: fill)
                ]
                let bounds = letter.size(withAttributes: attributes)
                letter.draw(at: CGPoint(x: (side - bounds.width) / 2, y: (side - bounds.height) / 2), withAttributes: attributes)
            }
        }.withRenderingMode(.alwaysOriginal)
        // UIKit reserves 12 pt between a menu image and its title. Move the circle
        // toward the title inside that slot, preserving its diameter in both directions.
        let offset = (12 - ParentAvatar.Size.compact.gap) * (direction == .leftToRight ? 1 : -1)
        return image.withAlignmentRectInsets(UIEdgeInsets(top: 0, left: -offset, bottom: 0, right: offset))
    }
}

struct CaregiverPickerOption<Value: Hashable>: Identifiable {
    let value: Value
    let name: String
    let personID: String?
    var showsAvatar = true
    var isEnabled = true
    var id: Value { value }
}

struct CaregiverPickerMenu<Value: Hashable, ControlLabel: View>: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var choosing = false
    let title: String
    @Binding var selection: Value
    let options: [CaregiverPickerOption<Value>]
    @ViewBuilder let label: () -> ControlLabel

    private func name(for option: CaregiverPickerOption<Value>) -> String {
        guard let id = option.personID else { return option.name }
        let people = options.compactMap { option in option.personID.map { (id: $0, name: option.name) } }
        return store.caregiverPickerName(for: id, name: option.name, among: people)
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            // Native menus omit their images at accessibility sizes.
            Button { choosing = true } label: { label() }
                .popover(isPresented: $choosing) {
                    ViewThatFits(in: .vertical) {
                        choices.fixedSize(horizontal: false, vertical: true)
                        ScrollView { choices }
                    }
                    .frame(idealWidth: 310)
                    .presentationCompactAdaptation(.popover)
                    .accessibilityAction(.escape) { choosing = false }
                }
        } else {
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(options) { option in
                        Group {
                            if option.showsAvatar {
                                CaregiverMenuLabel(personID: option.personID, name: name(for: option))
                            } else {
                                Text(name(for: option))
                            }
                        }
                        .tag(option.value)
                        .disabled(!option.isEnabled)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: { label() }
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(options) { option in
                Button {
                    selection = option.value
                    choosing = false
                } label: {
                    HStack(spacing: 8) {
                        if option.showsAvatar {
                            CaregiverAvatarRow(personID: option.personID, name: option.name) { Text(name(for: option)) }
                        } else {
                            Text(name(for: option))
                        }
                        Spacer(minLength: 0)
                        if selection == option.value {
                            Image(systemName: "checkmark").fontWeight(.semibold)
                                .foregroundStyle(.tint).accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!option.isEnabled)
                .accessibilityLabel(name(for: option))
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
    }
}
