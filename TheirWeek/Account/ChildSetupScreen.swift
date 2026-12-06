import SwiftUI

struct ChildSetupScreen: View {
    let draft: ChildSetupDraft
    let onContinue: () -> Void
    let onSkip: () -> Void

    @Environment(AppStore.self) private var store
    @Environment(Appearance.self) private var appearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @FocusState private var focused: NameField?
    @State private var confirmingSkip = false
    @State private var advancing = false

    private enum NameField: Hashable { case first(String), last(String) }
    private enum ScrollAnchor { case header }
    private var dark: Bool { scheme == .dark }
    private var accent: Color { appearance.familySetupAccent(for: scheme) }
    private var palette: FamilySetupPalette { FamilySetupPalette(scheme: scheme, contrast: contrast) }
    private var ink: Color { palette.ink }
    private var secondaryInk: Color { palette.secondaryInk }
    private var pageColor: Color { palette.pageColor }
    private var cardColor: Color { palette.cardColor }
    private var divider: Color { palette.divider }
    private var inlineSave: Bool { verticalSize == .compact || (typeSize.isAccessibilitySize && focused == nil) }

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                            .padding(.horizontal, 8)
                            .id(ScrollAnchor.header)
                        introduction(in: viewport.size)
                            .padding(.horizontal, 8)
                            .padding(.top, min(36, max(8, (viewport.size.height - 738) * 0.25)))
                        childCards(in: proxy)
                            .padding(.top, 24)
                        if let error = draft.error {
                            Text(error)
                                .font(.callout).foregroundStyle(ink)
                                .accessibilityIdentifier("child-name-error")
                                .padding(.top, 10)
                        }
                        addButton(in: proxy)
                            .padding(.top, 18)
                        if inlineSave { saveButton.padding(.top, 20) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !inlineSave {
                        saveButton
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                            .padding(.bottom, focused == nil ? 16 : 6)
                            .background(pageColor)
                            .confirmationActionBar()
                    }
                }
                .onChange(of: focused) {
                    if let focused { scrollToField(focused, in: proxy) }
                }
                .onChange(of: viewport.size.height) {
                    if let focused { scrollToField(focused, in: proxy) }
                }
            }
        }
        .background(pageColor.ignoresSafeArea())
        .tint(accent)
        .disabled(draft.saving || advancing)
        .onAppear { advancing = false }
        .onChange(of: store.calendarDraftScope, initial: true) {
            focused = nil
            draft.prepare(in: store)
        }
        .onChange(of: draft.error) {
            if let error = draft.error { AccessibilityNotification.Announcement(error).post() }
        }
        .alert("Discard entered names?", isPresented: $confirmingSkip) {
            Button("Keep editing", role: .cancel) { }
            Button("Discard and skip", role: .destructive) { skip() }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                familyHeading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 12)
                if draft.listedEntries.isEmpty { skipButton.fixedSize(horizontal: true, vertical: false) }
            }
            VStack(alignment: .leading, spacing: 0) {
                familyHeading
                if draft.listedEntries.isEmpty { skipButton }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private var familyHeading: some View {
        Text("Family setup").font(.headline.bold()).foregroundStyle(ink)
    }

    private var skipButton: some View {
        Button {
            if draft.hasUnsavedInput { confirmingSkip = true } else { skip() }
        } label: {
            Text("Skip for now").frame(minHeight: 44).contentShape(.rect)
        }
        .font(.body)
    }

    private func skip() {
        guard !advancing && !draft.saving else { return }
        advancing = true
        focused = nil
        draft.discardSubmission(in: store)
        onSkip()
    }

    private var instructions: String {
        let listed = draft.listedEntries
        guard let first = listed.first else {
            return "Enter a first and last name to continue or add another child."
        }
        if listed.contains(where: { $0.id == draft.expandedID }) {
            return "Edit the name, then tap Done."
        }
        if draft.newEntry?.isPartial == true {
            return "Enter both names, or cancel to continue."
        }
        if listed.count == 1 {
            if draft.newEntry?.complete == true {
                return "Add another child, or continue with both children."
            }
            let name = first.pickerChild.firstName
            return name == String(localized: "Child") ? "Add another child or continue." :
                "Add another child, or continue with \(name)."
        }
        return "Add another child, or continue with the children listed."
    }

    private func introduction(in size: CGSize) -> some View {
        let compact = size.width < 400 || verticalSize == .compact || typeSize.isAccessibilitySize
        let siblingOpen = !draft.listedEntries.isEmpty && draft.newEntry != nil
        return VStack(alignment: .leading, spacing: 8) {
            if !compact || !siblingOpen {
                ChildSetupCalendarArt()
                    .frame(width: 144, height: 99)
            }
            Text("Add your children")
                .font(.largeTitle.bold()).foregroundStyle(ink)
                .accessibilityAddTraits(.isHeader)
            Text(instructions)
                .font(.body).foregroundStyle(secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func childCards(in proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 10) {
            ForEach(Array(draft.entries.enumerated()), id: \.element.id) { index, entry in
                Group {
                    if entry.id == draft.expandedID {
                        editor(for: entry, number: index + 1, in: proxy)
                    } else if entry.isListed {
                        let name = entry.pickerChild.pickerName(in: draft.entries.map(\.pickerChild))
                        Button {
                            focused = nil
                            draft.edit(entry.id)
                            proxy.scrollTo(entry.id, anchor: .center)
                        } label: {
                            HStack(spacing: 12) {
                                Text(verbatim: name).font(.headline).foregroundStyle(ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Text("Edit").font(.body).foregroundStyle(accent)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit \(name)")
                    }
                }
                .background(cardColor, in: .rect(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(divider, lineWidth: contrast == .increased ? 1.5 : 0.85).allowsHitTesting(false) }
                .id(entry.id)
            }
        }
    }

    private func editor(for entry: ChildSetupDraft.Entry, number: Int, in proxy: ScrollViewProxy) -> some View {
        @Bindable var child = entry
        let title = "Child \(number)"
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "person")
                    .font(.title2.weight(.medium)).foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(title).font(.title3.bold()).foregroundStyle(ink)
                    .accessibilityAddTraits(.isHeader)
                if entry.isListed {
                    Spacer(minLength: 4)
                    Button {
                        focused = nil
                        draft.finishEditing()
                        showDraft(in: proxy)
                    } label: {
                        Text("Done").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                    .disabled(!draft.canFinishEditing)
                } else if draft.canCancelSibling {
                    Spacer(minLength: 4)
                    Button {
                        focused = nil
                        draft.cancelSibling()
                        showDraft(in: proxy)
                    } label: {
                        Text("Cancel").frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            WeekInput("First name", focus: $focused, equals: .first(entry.id), presentation: .familySetup) {
                TextField("", text: $child.name.firstName)
                    .textContentType(.givenName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focused, equals: .first(entry.id))
                    .submitLabel(.next)
                    .onSubmit { focused = .last(entry.id) }
                    .accessibilityIdentifier("child-first-name")
            }
            .id(NameField.first(entry.id))
            WeekInput("Last name", focus: $focused, equals: .last(entry.id), presentation: .familySetup) {
                TextField("", text: $child.name.lastName)
                    .textContentType(.familyName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .focused($focused, equals: .last(entry.id))
                    .submitLabel(.done)
                    .onSubmit { focused = nil }
                    .accessibilityIdentifier("child-last-name")
            }
            .id(NameField.last(entry.id))
            if draft.canRemove(entry.id) {
                Button(role: .destructive) {
                    focused = nil
                    draft.remove(entry.id)
                    showDraft(in: proxy)
                } label: {
                    Text("Remove child").frame(minHeight: 44).contentShape(.rect)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 25)
        .onChange(of: entry.name) { draft.error = nil }
    }

    private func scrollToField(_ field: NameField, in proxy: ScrollViewProxy) {
        proxy.scrollTo(field, anchor: UnitPoint(x: 0.5, y: 0.15))
    }

    private func showDraft(in proxy: ScrollViewProxy) {
        Task { @MainActor in
            await Task.yield()
            guard focused == nil else { return }
            if draft.listedEntries.count <= 1 {
                proxy.scrollTo(ScrollAnchor.header, anchor: .top)
            } else if let id = draft.expandedID ?? draft.listedEntries.last?.id {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    private func addButton(in proxy: ScrollViewProxy) -> some View {
        Button {
            focused = nil
            draft.add()
            showDraft(in: proxy)
        } label: {
            Label("Add another child", systemImage: "plus")
                .font(.headline)
                .foregroundStyle(draft.canAdd ? accent : secondaryInk.opacity(dark ? 0.72 : 0.80))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(.rect)
                .overlay {
                    RoundedRectangle(cornerRadius: 16)
                        .strokeBorder(draft.canAdd ? accent : divider, lineWidth: draft.canAdd ? 1.4 : 1)
                }
        }
        .buttonStyle(ChildOutlineActionStyle())
        .disabled(!draft.canAdd)
    }

    private var saveButton: some View {
        Button {
            guard !advancing && draft.canSave else { return }
            focused = nil
            advancing = true
            Task {
                if await draft.save(in: store) { onContinue() }
                else { advancing = false }
            }
        } label: {
            Text("Save and continue").font(.title3.bold())
        }
        .buttonStyle(PrimaryAction())
        .disabled(!draft.canSave)
    }
}

private struct ChildOutlineActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.82 : 1)
    }
}
