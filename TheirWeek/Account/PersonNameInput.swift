import Foundation

struct PersonNameInput: Codable, Equatable {
    var firstName = ""
    var lastName = ""

    /// Structured fields preserve compound given names. An old unstructured label
    /// can stand on its own, but cannot tell us which words belong to a surname.
    static func givenName(firstName: String?, legacyName: String? = nil) -> String? {
        func clean(_ value: String?) -> String? {
            guard let name = value?.trimmed, !name.isEmpty, !name.contains("@"),
                  !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  let first = name.split(whereSeparator: \.isWhitespace).first,
                  !["me", "you"].contains(first.lowercased()) else { return nil }
            return name
        }
        if let given = clean(firstName) { return given }
        guard let label = clean(legacyName), !label.contains(where: \.isWhitespace),
              label.contains(where: \.isLetter), UUID(uuidString: label) == nil,
              !label.contains("://") else { return nil }
        return label
    }

    static func providerName(givenName: String?, familyName: String?) -> Self? {
        let first = givenName?.trimmed ?? ""
        let last = familyName?.trimmed ?? ""
        guard !first.isEmpty || !last.isEmpty else { return nil }
        return Self(firstName: first, lastName: last)
    }

    var displayName: String {
        [firstName.trimmed, lastName.trimmed].filter { !$0.isEmpty }.joined(separator: " ")
    }

    var isValid: Bool { !firstName.trimmed.isEmpty && displayName.unicodeScalars.count <= 100 }
}

enum ParentProfileState: Equatable {
    case loading
    case needsName(PersonNameInput)
    case ready(PersonNameInput)
    case unavailable
}
