import PhotosUI
import SwiftUI

struct ProfilePhotoControl: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @State private var pickerItem: PhotosPickerItem?
    @State private var edit: Edit?
    @State private var attempt: UUID?
    @State private var busy = false
    @State private var errorMessage: String?

    // Keep the exact encoded payload and operation ID when a network response is lost.
    private struct Edit {
        var operationID = UUID()
        let item: PhotosPickerItem?
        let scope: ParentPhotoScope
        var expectedRevision: String?
        var jpeg: Data?
    }

    var body: some View {
        let parent = CalendarMonthParent.family(in: store).first { $0.isSelf }
        if let parent {
            HStack(spacing: 4) {
                let action = store.hasOwnParentPhoto ? "Change photo" : "Add photo"
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    row(parent: parent, action: action)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Profile photo for \(parent.name)")
                .accessibilityValue(busy ? "Saving" : store.hasOwnParentPhoto ? "Photo set" : "Initial")
                .accessibilityHint(action)
                .accessibilityIdentifier("settings.profilePhoto")
                if store.hasOwnParentPhoto {
                    Menu {
                        Button("Remove photo", role: .destructive) { begin(with: nil) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("More profile photo options")
                    .accessibilityIdentifier("settings.profilePhoto.options")
                }
            }
            .disabled(busy)
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                begin(with: item)
                pickerItem = nil
            }
            .task(id: attempt) {
                guard attempt != nil, busy, var edit else { return }
                do {
                    if let item = edit.item, edit.jpeg == nil {
                        guard let imported = try await item.loadTransferable(type: ImportedPicture.self) else { throw PhotoFailure.invalid }
                        edit.jpeg = try await PhotoPreparation.prepareAvatar(file: imported.url)
                        try Task.checkCancellation()
                        self.edit = edit
                    }
                    try Task.checkCancellation()
                    try await store.setParentPhoto(edit.jpeg, scope: edit.scope, operationID: edit.operationID,
                                                   expectedRevision: edit.expectedRevision)
                    try Task.checkCancellation()
                    self.edit = nil
                    busy = false
                } catch {
                    guard !Task.isCancelled, edit.scope == store.parentPhotoScope else { return }
                    if let conflict = error as? BackendError, conflict.status == 409 {
                        await store.refresh()
                        guard !Task.isCancelled, edit.scope == store.parentPhotoScope else { return }
                        if store.online {
                            edit.expectedRevision = store.ownPhotoRevision
                            edit.operationID = UUID()
                            self.edit = edit
                        }
                        errorMessage = "The profile photo changed. Retry to apply the edit."
                    } else {
                        errorMessage = error.localizedDescription
                    }
                    busy = false
                }
            }
            if let errorMessage {
                VStack(alignment: .leading, spacing: 4) {
                    Text(errorMessage).font(.subheadline)
                    Button("Retry") { startAttempt() }
                        .frame(minHeight: 44)
                        .accessibilityLabel("Retry saving profile photo")
                        .accessibilityIdentifier("settings.profilePhoto.retry")
                }
            }
        }
    }

    private func row(parent: CalendarMonthParent, action: String) -> some View {
        HStack(spacing: 12) {
            ParentAvatar(name: parent.name, color: CalendarMonthParent.color(scheme: scheme, sage: parent.isSage, swatch: true),
                         photo: store.parentPhoto(for: parent.id))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text("Profile photo").foregroundStyle(.primary).fixedSize()
                    Spacer(minLength: 0)
                    actionView(action).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Profile photo").foregroundStyle(.primary)
                    actionView(action)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
    }

    @ViewBuilder private func actionView(_ title: String) -> some View {
        if busy { ProgressView().accessibilityLabel("Saving profile photo") }
        else { Text(title).foregroundStyle(.tint) }
    }

    private func begin(with item: PhotosPickerItem?) {
        edit = Edit(item: item, scope: store.parentPhotoScope, expectedRevision: store.ownPhotoRevision)
        startAttempt()
    }

    private func startAttempt() {
        busy = true
        errorMessage = nil
        attempt = UUID()
    }
}
