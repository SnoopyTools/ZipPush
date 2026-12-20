import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// File picker that works when the app is signed with a normal certificate
/// (sideloaded, LiveContainer, SideStore, AltStore).
///
/// SwiftUI's `.fileImporter` opens files "in place", which needs file-provider
/// access a sideloaded signature often doesn't get: files show greyed out,
/// or picking silently does nothing. This is the same fix as LiveContainer's
/// "Fix File Picker" option, built in: the picker is created with
/// `asCopy: true`, so iOS copies the chosen file into our sandbox first.
struct DocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    var multiple = false
    let onPick: ([URL]) -> Void
    var onCancel: () -> Void = {}

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = multiple
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var parent: DocumentPicker
        init(_ parent: DocumentPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }
    }
}

extension View {
    /// Drop-in replacement for `.fileImporter` that also works when signed with a certificate.
    func filePicker(isPresented: Binding<Bool>, types: [UTType], multiple: Bool = false,
                    onPick: @escaping ([URL]) -> Void) -> some View {
        sheet(isPresented: isPresented) {
            DocumentPicker(types: types, multiple: multiple,
                           onPick: { urls in
                               isPresented.wrappedValue = false
                               onPick(urls)
                           },
                           onCancel: { isPresented.wrappedValue = false })
                .ignoresSafeArea()
        }
    }
}
