import LinkPresentation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import YidhanCore

/// A file to hand out, held in memory only.
struct SharedFile {
    let name: String
    let data: Data
    let type: UTType

    init(name: String, data: Data, type: UTType) {
        self.name = name
        self.data = data
        self.type = type
    }

    init(_ file: ExportFile) {
        self.init(name: file.name, data: file.data, type: .json)
    }
}

/// What the system is asked to show: the share sheet, or the print panel.
enum ShareRequest {
    case share([SharedFile])
    case print(SharedFile)
}

/// Hands files to the system share sheet or the print panel as data, never as a file this
/// app writes.
///
/// Each shared file is an `NSItemProvider` with a data representation of its type and a
/// suggested name, so "Save to Files", Mail and AirDrop receive a named file while the
/// bytes stay in memory here. When the sheet closes, or this view goes away (a lock,
/// auto-lock or sign-out removes the screen under it), the sheet is dismissed and the
/// providers are let go.
///
/// The root view's privacy cover does not reach a system sheet, and the print panel shows
/// the pages. While one is up, a window above it covers the screen whenever the scene is
/// not active, so the App Switcher snapshot never shows a note.
struct ShareSheet: UIViewControllerRepresentable {
    /// Nil: nothing is shown.
    let request: ShareRequest?
    let onClose: () -> Void

    func makeUIViewController(context: Context) -> HostController {
        HostController()
    }

    func updateUIViewController(_ host: HostController, context: Context) {
        host.onClose = onClose
        switch request {
        case .share(let files)? where !files.isEmpty: host.share(files)
        case .print(let file)?: host.print(file)
        default: host.dismissSheet()
        }
    }

    static func dismantleUIViewController(_ host: HostController, coordinator: ()) {
        host.dismissSheet()
    }

    static func providers(for files: [SharedFile]) -> [NSItemProvider] {
        files.map { file in
            let provider = NSItemProvider()
            provider.suggestedName = file.name
            let data = file.data
            provider.registerDataRepresentation(forTypeIdentifier: file.type.identifier, visibility: .all) { completion in
                completion(data, nil)
                return nil
            }
            return provider
        }
    }

    /// The files, with their names for the sheet's header. Without this the header is an
    /// empty placeholder: the sheet does not read a name from in-memory data.
    static func configuration(for files: [SharedFile]) -> UIActivityItemsConfiguration {
        let configuration = UIActivityItemsConfiguration(itemProviders: providers(for: files))
        let names = files.map(\.name)
        configuration.perItemMetadataProvider = { index, key in
            guard key == .linkPresentationMetadata, names.indices.contains(index) else { return nil }
            let metadata = LPLinkMetadata()
            metadata.title = names[index]
            metadata.iconProvider = NSItemProvider(object: icon)
            return metadata
        }
        return configuration
    }

    /// A page symbol drawn to a bitmap: a symbol image loses its colour when the sheet,
    /// which is another process, draws it.
    private static var icon: UIImage {
        let size = CGSize(width: 60, height: 60)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let symbol = UIImage(systemName: "doc.text", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30))?
                .withTintColor(.darkGray, renderingMode: .alwaysOriginal)
            guard let symbol else { return }
            symbol.draw(at: CGPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2))
        }
    }

    /// An empty controller in the view tree that presents the share sheet over itself.
    final class HostController: UIViewController, UIPrintInteractionControllerDelegate {
        var onClose: (() -> Void)?
        private weak var sheet: UIActivityViewController?
        private var isPrinting = false
        /// What the print panel is presented over. Held because this view may already be
        /// out of the window when a lock dismisses the panel.
        private weak var printParent: UIViewController?
        private let cover = SheetCover()

        func share(_ files: [SharedFile]) {
            guard sheet == nil, !isPrinting else { return }
            let activity = UIActivityViewController(activityItemsConfiguration: ShareSheet.configuration(for: files))
            activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
                self?.finished()
            }
            activity.popoverPresentationController?.sourceView = view
            activity.popoverPresentationController?.sourceRect = view.bounds
            sheet = activity
            DispatchQueue.main.async { [weak self] in
                guard let self, self.sheet === activity, activity.presentingViewController == nil else { return }
                self.cover.start(in: self.view.window?.windowScene)
                self.present(activity, animated: true)
            }
        }

        func print(_ file: SharedFile) {
            guard sheet == nil, !isPrinting else { return }
            isPrinting = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isPrinting else { return }
                self.printParent = self.view.window?.rootViewController
                let panel = UIPrintInteractionController.shared
                let info = UIPrintInfo.printInfo()
                info.outputType = .general
                info.jobName = file.name
                panel.printInfo = info
                panel.printingItem = file.data
                panel.delegate = self
                self.cover.start(in: self.view.window?.windowScene)
                let shown = panel.present(animated: true) { [weak self] panel, _, _ in
                    panel.printingItem = nil
                    self?.finished()
                }
                if !shown { self.finished() }
            }
        }

        func dismissSheet() {
            cover.stop()
            if isPrinting {
                isPrinting = false
                let panel = UIPrintInteractionController.shared
                panel.dismiss(animated: false)
                panel.printingItem = nil
                // The panel has a share button of its own, and `dismiss` above leaves that
                // sheet, and the panel under it, on screen over a locked app.
                if printParent?.presentedViewController != nil { printParent?.dismiss(animated: false) }
                printParent = nil
            }
            guard let sheet else { return }
            self.sheet = nil
            sheet.completionWithItemsHandler = nil
            // Asked of the screen below, so it also takes what the sheet opened over
            // itself, such as Save to Files. Asked of the sheet, only that would close.
            sheet.presentingViewController?.dismiss(animated: false)
        }

        func printInteractionControllerParentViewController(_ panel: UIPrintInteractionController) -> UIViewController? {
            printParent
        }

        private func finished() {
            cover.stop()
            // Already dismissed by a lock: nothing to report.
            guard isPrinting || sheet != nil else { return }
            isPrinting = false
            onClose?()
        }
    }
}

/// Covers a system sheet while the scene is not active.
@MainActor
private final class SheetCover {
    private var window: UIWindow?
    private var observers: [NSObjectProtocol] = []

    func start(in scene: UIWindowScene?) {
        stop()
        guard let scene else { return }
        observers = [
            NotificationCenter.default.addObserver(forName: UIScene.willDeactivateNotification, object: scene, queue: nil) { [weak self, weak scene] _ in
                MainActor.assumeIsolated { self?.show(in: scene) }
            },
            NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: scene, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            },
        ]
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        hide()
    }

    private func show(in scene: UIWindowScene?) {
        guard let scene, window == nil else { return }
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        cover.rootViewController = UIHostingController(rootView: PrivacyCoverView())
        cover.isHidden = false
        window = cover
    }

    private func hide() {
        window?.isHidden = true
        window = nil
    }
}
