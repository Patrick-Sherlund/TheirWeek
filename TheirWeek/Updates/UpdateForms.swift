import Foundation
import SwiftUI
import PhotosUI
import UIKit
import AVFoundation

extension AppStore {
    var updateChildren: [CustodySetupChild] {
        children.map(CustodySetupChild.init)
    }
    func updateAuthorID(_ record: FamilyRecord) -> String? {
        if let membership = record.authorMembershipID {
            guard members.contains(where: { $0.memberID == membership && $0.id == record.author && $0.familyID == record.familyID })
            else { return nil }
        }
        return record.author.isEmpty ? nil : record.author
    }

    func updateAuthor(_ record: FamilyRecord) -> String {
        let snapshot = record.authorDisplayName ?? record.payload["authorName"]
        return caregiverDisplayName(for: updateAuthorID(record))
            ?? PersonNameInput.givenName(firstName: record.authorFirstName, legacyName: snapshot)
            ?? String(localized: "Family member")
    }
}

struct UpdateAuthorByline: View {
    @Environment(AppStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let record: FamilyRecord
    var details: String?
    var date: Date?

    var body: some View {
        let name = store.updateAuthor(record)
        CaregiverAvatarRow(personID: store.updateAuthorID(record), name: name) {
            VStack(alignment: .leading, spacing: 2) {
                if let date {
                    ViewThatFits(in: .horizontal) {
                        Text(name + " · " + date.formatted(date: .abbreviated, time: .omitted))
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                            Text(date.formatted(date: .abbreviated, time: .omitted))
                        }
                    }
                } else {
                    Text(name)
                    if let details, !details.isEmpty { Text(details) }
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(contrast == .increased ? Color.primary : FamilySetupPalette(scheme: scheme, contrast: contrast).secondaryInk)
        .accessibilityElement(children: .combine)
    }
}

enum UpdateDay {
    static func parse(_ text: String?) -> Date? {
        let parts = (text ?? "").split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
    static func weekOf(_ date: Date, zone: TimeZone = .current) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        cal.firstWeekday = 2
        return cal.dateInterval(of: .weekOfYear, for: date)?.start ?? date
    }
}

struct PictureInput: View {
    @Binding var picture: PreparedPicture?
    @Binding var loading: Bool
    var required = false
    @State private var selected: PhotosPickerItem?
    @State private var camera = false
    @State private var cameraFile: URL?
    @State private var issue: String?
    @State private var thumb: UIImage?
    var body: some View {
        Section {
            if let thumb {
                Image(uiImage: thumb).resizable().scaledToFit().frame(maxHeight: 160)
                    .accessibilityLabel("Selected photo")
            }
            PhotosPicker(selection: $selected, matching: .images) {
                Text(picture == nil ? "Choose photo" : "Replace photo")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    Task {
                        if await AVCaptureDevice.requestAccess(for: .video) { camera = true }
                        else { issue = "Allow camera access in Settings, or choose an existing photo." }
                    }
                } label: {
                    Text("Take photo")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
            if loading { ProgressView("Preparing picture…") }
            if let issue { UpdateIssue(message: issue) }
            if picture != nil {
                Button("Remove photo", role: .destructive) {
                    selected = nil; cameraFile = nil; picture?.discard(); picture = nil; thumb = nil
                }
            }
        } header: {
            if !required { Text("Photo (optional)") }
        }
        .task(id: selected) {
            guard let selected else { return }
            await importPhoto {
                guard let result = try await selected.loadTransferable(type: ImportedPicture.self) else { throw PhotoFailure.invalid }
                return result.url
            }
        }
        .task(id: cameraFile) {
            guard let cameraFile else { return }
            await importPhoto { cameraFile }
        }
        .sheet(isPresented: $camera) {
            PictureCamera { file, error in
                camera = false
                if let file { selected = nil; cameraFile = file }
                if let error { issue = error }
            }.ignoresSafeArea()
        }
    }
    @MainActor private func importPhoto(source: () async throws -> URL) async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        issue = nil
        do {
            let url = try await source()
            let staged = try await PhotoPreparation.prepare(file: url)
            if Task.isCancelled { staged.discard(); return }
            thumb = UIImage(contentsOfFile: staged.file(.thumb).path)
            picture?.discard()
            picture = staged
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
}

private struct PictureCamera: UIViewControllerRepresentable {
    var completion: (URL?, String?) -> Void
    func makeCoordinator() -> Delegate { Delegate(completion: completion) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}
    final class Delegate: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let completion: (URL?, String?) -> Void
        init(completion: @escaping (URL?, String?) -> Void) { self.completion = completion }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { completion(nil, nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let image = info[.originalImage] as? UIImage, let jpeg = image.jpegData(compressionQuality: 0.94) else {
                completion(nil, PhotoFailure.invalid.localizedDescription); return
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            do { try jpeg.write(to: url, options: [.atomic, .completeFileProtection]); completion(url, nil) }
            catch { completion(nil, error.localizedDescription) }
        }
    }
}

struct UpdateIssue: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.callout).foregroundStyle(.primary)
    }
}

private struct UpdateScrollArea {
    let proxy: ScrollViewProxy
    let height: CGFloat
}

private struct UpdateScrollAreaKey: EnvironmentKey {
    static var defaultValue: UpdateScrollArea? { nil }
}

private extension EnvironmentValues {
    var updateScrollArea: UpdateScrollArea? {
        get { self[UpdateScrollAreaKey.self] }
        set { self[UpdateScrollAreaKey.self] = newValue }
    }
}

private struct UpdateInputVisibility: ViewModifier {
    @Environment(\.updateScrollArea) private var area
    let id: String
    let focused: Bool

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _ in reveal() }
            .onChange(of: focused) { reveal() }
            .onChange(of: area?.height) { reveal() }
            .id(id)
    }

    private func reveal() {
        if focused { area?.proxy.scrollTo(id, anchor: .bottom) }
    }
}

extension View {
    func keepUpdateInputVisible(_ id: String, focused: Bool) -> some View {
        modifier(UpdateInputVisibility(id: id, focused: focused))
    }
}

struct UpdateEditForm<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    var title: String
    var actionName = "Save"
    var valid: Bool
    var submit: () async throws -> Void
    var nextField: (() -> Void)?
    var finishTyping: (() -> Void)?
    @ViewBuilder var content: () -> Content
    @State private var saving = false
    @State private var error: String?
    @State private var visibleHeight: CGFloat = 0
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { scroll in
                    Form {
                        content()
                            .listRowBackground(ModalSheetColors.card)
                        if let error {
                            Section { UpdateIssue(message: error) }
                                .listRowBackground(ModalSheetColors.card)
                        }
                    }
                    .environment(\.updateScrollArea, UpdateScrollArea(proxy: scroll, height: visibleHeight))
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { visibleHeight = $0 }
                    .scrollDismissesKeyboard(.interactively)
                    .disabled(saving)
                }
                if let finishTyping {
                    HStack(spacing: 18) {
                        Spacer()
                        if let nextField {
                            Button("Next field", action: nextField)
                                .frame(minHeight: 44).accessibilityIdentifier("update-next-field")
                        }
                        Button("Done", action: finishTyping)
                            .frame(minHeight: 44).accessibilityIdentifier("update-done-typing")
                    }
                    .padding(.horizontal)
                    .background(.bar)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                    .tint(.primary).disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView().accessibilityLabel("Saving") }
                    else {
                        Button(actionName) {
                            finishTyping?()
                            saving = true
                            error = nil
                            Task {
                                do { try await submit(); dismiss() }
                                catch { self.error = error.localizedDescription }
                                saving = false
                            }
                        }
                        .buttonStyle(PrimaryAction(.toolbar))
                        .disabled(!valid)
                    }
                }
                .withoutSharedToolbarBackground()
            }
        }
        .modalSheetSurface()
        .interactiveDismissDisabled(saving)
        .modalSheetBackdrop(onDismiss: cancel)
    }

    private func cancel() {
        guard !saving else { return }
        finishTyping?()
        dismiss()
    }
}

private struct RemoveUpdate: ViewModifier {
    @Environment(AppStore.self) private var store
    @Binding var record: FamilyRecord?
    @State private var issue: String?
    func body(content: Content) -> some View {
        content
            .confirmationDialog("Remove this entry?", isPresented: Binding(get: { record != nil }, set: { if !$0 { record = nil } }), presenting: record) { entry in
                Button("Remove", role: .destructive) {
                    Task {
                        do { try await store.remove(entry); store.removeLocalPicture(of: entry) }
                        catch { issue = error.localizedDescription }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Couldn’t remove entry", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
                Button("OK") { issue = nil }
            } message: { Text(issue ?? "") }
    }
}

extension View {
    func confirmRemovingUpdate(_ record: Binding<FamilyRecord?>) -> some View {
        modifier(RemoveUpdate(record: record))
    }
}
