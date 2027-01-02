import ContactsUI
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// A photo or video from the library, copied to a temporary file without loading it into memory.
struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { try copy($0) }
        FileRepresentation(contentType: .image) { SentTransferredFile($0.url) } importing: { try copy($0) }
    }

    private static func copy(_ received: ReceivedTransferredFile) throws -> PickedMedia {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(received.file.lastPathComponent)
        try FileManager.default.copyItem(at: received.file, to: target)
        return PickedMedia(url: target)
    }
}

/// The system contact picker runs out of process, so no contacts permission is needed.
struct ContactPicker: UIViewControllerRepresentable {
    let picked: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(picked: picked) }

    func makeUIViewController(context: Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: CNContactPickerViewController, context: Context) {}

    final class Coordinator: NSObject, CNContactPickerDelegate {
        let picked: (URL) -> Void
        init(picked: @escaping (URL) -> Void) { self.picked = picked }

        func contactPicker(_ picker: CNContactPickerViewController, didSelect contacts: [CNContact]) {
            guard let first = contacts.first, let data = try? CNContactVCardSerialization.data(with: contacts) else { return }
            let name = contacts.count == 1
                ? CNContactFormatter.string(from: first, style: .fullName) ?? "contact"
                : "contacts"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(PathRules.safeName(name) + ".vcf")
            do {
                try data.write(to: url)
                picked(url)
            } catch {}
        }
    }
}
