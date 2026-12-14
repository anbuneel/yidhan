#if DEBUG
import SwiftUI
import YidhanCore
import YidhanStore

/// Debug only: the save pipeline end to end, with no network and no real account.
///
///     xcrun simctl launch booted com.yidhan.app -EditorStoreFlow
///     xcrun simctl launch booted com.yidhan.app -EditorStoreFlow -EditorFixture mixed
///     xcrun simctl launch booted com.yidhan.app -EditorStoreFlow -StoreFlowAccount other
///
/// It makes a fake key from a fixed fake passphrase, opens a fresh database in the app's
/// temporary folder for a fake user, stores the fixture there encrypted (as a pull
/// would), opens it from the row and puts it in the editor with autosave. The readout
/// shows the save state and the row and queue counts. "Lock" flushes, then wipes the key.
///
/// With `-StoreFlowAccount other`, the fake user is not the test account: the check the
/// store also makes says no, so the note opens in the reader and no database is made.
///
/// For a scripted run: `-StoreFlowType <text>` types the text at the end of the note
/// through the text view, and `-StoreFlowLockAfter <seconds>` presses Lock after that
/// many seconds. Each change of the readout is also printed as a `STORE-FLOW` line.
struct StoreFlowGallery: View {
    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("-EditorStoreFlow")
    }

    static let fakeUser = LowercaseUUID("00000000-0000-4000-8000-000000001676")!

    @State private var flow = StoreFlow()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                StoreFlowReadout(flow: flow)
                content
            }
            .background(Theme.cardBg)
            .navigationTitle(flow.fixture)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if flow.autosaver != nil {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("Lock") { flow.lock() }
                            .accessibilityIdentifier("store-flow-lock")
                        Button("Close") { flow.closeEditor() }
                            .accessibilityIdentifier("store-flow-close")
                    }
                }
            }
        }
        .task { await flow.start() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { flow.didEnterBackground() }
        }
    }

    @ViewBuilder private var content: some View {
        switch flow.screen {
        case .starting:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .editing(let controller):
            NoteEditorView(controller: controller)
        case .reading(let document):
            NoteDocumentView(document: document)
        case .closed:
            Text(verbatim: "Editor closed.")
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .message(let text):
            Text(verbatim: text)
                .foregroundStyle(Theme.textSecondary)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

@MainActor
@Observable
final class StoreFlow {
    enum Screen {
        case starting
        case editing(NoteEditorController)
        case reading(NoteDocument)
        case closed
        case message(String)
    }

    let fixture = EditorGallery.argument(after: "-EditorFixture") ?? "mixed"
    let isTestAccount = EditorGallery.argument(after: "-StoreFlowAccount") != "other"
    private(set) var screen: Screen = .starting
    private(set) var autosaver: NoteAutosaver?
    private(set) var counts: (notes: Int, queue: Int) = (0, 0)
    private(set) var lastQueue = ""
    private(set) var payloadHex = ""
    private(set) var storeNote = ""

    @ObservationIgnored private var store: LocalNoteDatabase?
    @ObservationIgnored private var keys: MasterKey?

    func start() async {
        guard case .starting = screen else { return }
        let user = StoreFlowGallery.fakeUser
        let setting = isTestAccount ? TestAccountSetting(userId: user) : .none
        do {
            let html = try RendererFixtures.html(named: fixture)
            // The same check the store makes, on the UI side.
            guard EditingPermission.allowsEditing(userId: user, testAccount: setting) else {
                storeNote = "Editing is off for this account. No database."
                screen = .reading(try NoteHTMLParser.parse(html))
                refresh()
                return
            }
            // Argon2id runs here, off the main actor: about a second.
            let key = try await Task.detached {
                try KeyDerivation.legacyMasterKey(passphrase: "fake debug passphrase 167-6", salt: Data(repeating: 0x16, count: 16))
            }.value
            keys = key

            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("167-6-store-flow", isDirectory: true)
            if !ProcessInfo.processInfo.arguments.contains("-StoreFlowKeep") {
                try? FileManager.default.removeItem(at: directory)
            }
            let store = try LocalNoteDatabase.open(userId: user, testAccount: setting, directory: directory)
            self.store = store
            storeNote = store.databaseURL.path

            let noteId = LowercaseUUID("00000000-0000-4000-8000-0000000016a1")!
            if try store.note(id: noteId) == nil {
                let sealed = try NoteCipher.encrypt(ValidatedNote(title: "Fake fixture \(fixture)", content: html), noteId: noteId, userId: user, keys: key)
                try store.insertSyncedNoteForDebug(noteId: noteId, encrypted: sealed, at: Date())
            }
            let row = try store.note(id: noteId)!
            switch try NoteForEditing.open(row.fields, noteId: noteId, userId: user, keys: key) {
            case .editable(let note):
                let controller = NoteEditorController(note: note.note)
                let saver = NoteAutosaver(note: note, session: controller.session, store: store, keys: { [weak self] in
                    guard let keys = self?.keys else { return nil }
                    return HeldKeys(keys: keys, userId: user)
                })
                controller.onEdit = { [weak saver] in saver?.editorDidChange() }
                autosaver = saver
                screen = .editing(controller)
                runScript(controller)
            case .readOnly(let reason):
                screen = .message("Read-only: \(reason.rawValue). Edit this note on the web.")
            case .locked:
                screen = .message("Locked: this note did not open.")
            }
            refresh()
        } catch {
            screen = .message("Could not start: \(error)")
        }
    }

    private func runScript(_ controller: NoteEditorController) {
        let typed = EditorGallery.argument(after: "-StoreFlowType")
        let lockAfter = EditorGallery.argument(after: "-StoreFlowLockAfter").flatMap(Double.init)
        guard typed != nil || lockAfter != nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            if let typed {
                controller.placeCaretAtEnd()
                controller.textView.insertText(" " + typed)
            }
            if let lockAfter {
                try? await Task.sleep(for: .seconds(lockAfter))
                lock()
            }
        }
    }

    func refresh() {
        defer {
            print("STORE-FLOW account=\(isTestAccount ? "test" : "other") state=\(autosaver.map { "\($0.state)" } ?? "editing-off") writes=\(autosaver?.writeCount ?? 0) rows=\(counts.notes) queue=\(counts.queue) ops=[\(lastQueue)]")
        }
        guard let store else { return }
        counts = (try? store.counts()) ?? (0, 0)
        let entries = (try? store.queueEntries()) ?? []
        lastQueue = entries.map(\.operation).joined(separator: ", ")
        if let row = try? store.note(id: LowercaseUUID("00000000-0000-4000-8000-0000000016a1")!),
           let bytes = Data(base64Encoded: row.encryptedPayload) {
            payloadHex = bytes.prefix(16).map { String(format: "%02x", $0) }.joined() + "… (\(bytes.count) bytes)"
        }
    }

    func lock() {
        autosaver?.flush(.lock)
        keys?.wipe()
        keys = nil
        refresh()
    }

    func closeEditor() {
        autosaver?.close()
        screen = .closed
        refresh()
    }

    func didEnterBackground() {
        autosaver?.flush(.background)
        refresh()
    }
}

private struct StoreFlowReadout: View {
    let flow: StoreFlow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: "Account: \(flow.isTestAccount ? "test account" : "not the test account")")
            Text(verbatim: "Save: \(stateText)")
                .accessibilityIdentifier("store-flow-state")
            Text(verbatim: "Rows: \(flow.counts.notes)  Queue: \(flow.counts.queue)  [\(flow.lastQueue)]")
                .accessibilityIdentifier("store-flow-counts")
            Text(verbatim: "Writes: \(flow.autosaver?.writeCount ?? 0)  Payload: \(flow.payloadHex)")
            Text(verbatim: flow.storeNote)
                .lineLimit(2)
        }
        .font(.caption2.monospaced())
        .foregroundStyle(Theme.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Theme.bgTertiary)
        .onChange(of: flow.autosaver?.writeCount) { flow.refresh() }
        .onChange(of: flow.autosaver?.state) { flow.refresh() }
    }

    private var stateText: String {
        guard let saver = flow.autosaver else { return "editing off" }
        switch saver.state {
        case .idle: return "idle"
        case .saving: return "saving"
        case .savedLocally: return "saved locally (not synced)"
        case .failed(let reason): return "failed: \(reason)"
        }
    }
}
#endif
