import SwiftUI
import UIKit
import UniformTypeIdentifiers
import YidhanCore

/// Hands export files to the system share sheet as data, never as a file this app writes.
///
/// Each file is an `NSItemProvider` with a JSON data representation and a suggested
/// name, so "Save to Files", Mail and AirDrop receive a named `.json` file while the
/// bytes stay in memory here. When the sheet closes, or this view goes away (a lock,
/// auto-lock or sign-out removes the settings screen), the sheet is dismissed and the
/// providers are let go.
struct ExportShareSheet: UIViewControllerRepresentable {
    /// The files to share. Nil: no sheet.
    let files: [ExportFile]?
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> HostController {
        HostController()
    }

    func updateUIViewController(_ host: HostController, context: Context) {
        host.onClose = onClose
        if let files, !files.isEmpty {
            host.share(files)
        } else {
            host.dismissSheet()
        }
    }

    static func dismantleUIViewController(_ host: HostController, coordinator: ()) {
        host.dismissSheet()
    }

    static func providers(for files: [ExportFile]) -> [NSItemProvider] {
        files.map { file in
            let provider = NSItemProvider()
            provider.suggestedName = file.name
            let data = file.data
            provider.registerDataRepresentation(forTypeIdentifier: UTType.json.identifier, visibility: .all) { completion in
                completion(data, nil)
                return nil
            }
            return provider
        }
    }

    /// An empty controller in the view tree that presents the share sheet over itself.
    final class HostController: UIViewController {
        var onClose: (() -> Void)?
        private weak var sheet: UIActivityViewController?

        func share(_ files: [ExportFile]) {
            guard sheet == nil else { return }
            let activity = UIActivityViewController(activityItems: ExportShareSheet.providers(for: files), applicationActivities: nil)
            activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
                self?.onClose?()
            }
            activity.popoverPresentationController?.sourceView = view
            activity.popoverPresentationController?.sourceRect = view.bounds
            sheet = activity
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sheet === activity, activity.presentingViewController == nil else { return }
                self.present(activity, animated: true)
            }
        }

        func dismissSheet() {
            guard let sheet else { return }
            self.sheet = nil
            sheet.completionWithItemsHandler = nil
            sheet.dismiss(animated: false)
        }
    }
}
