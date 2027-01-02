#if DEBUG
import SwiftUI
// Testable: `-StoreFlowAccount other` reads the editing switch as off.
@testable import YidhanCore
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
/// With `-StoreFlowAccount other`, the gallery reads the editing switch as off, as a build
/// with it off would, and the fake user is not the test account: the check the store also
/// makes says no, so the note opens in the reader and no database is made. With the switch
/// on, every account edits.
///
/// For a scripted run: `-StoreFlowType <text>` types the text at the end of the note
/// through the text view, and `-StoreFlowLockAfter <seconds>` presses Lock after that
/// many seconds. Each change of the readout is also printed as a `STORE-FLOW` line.
///
/// The note screen (167-5) shows the note in one of its three states:
///
///     -EditorFixture editable-subset     editable: title, body, status line
///     -EditorFixture mixed               read-only: outside the v1 subset
///     -StoreFlowLocked                   locked: sealed with another fake key
///     -StoreFlowFailWrites               every write fails until "Writes on" is pressed
///     -StoreFlowPaste <name>             pastes a built-in source (`StoreFlowPaste`)
///     -StoreFlowTitle <text>             types the text into the title field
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
                if let model = flow.model, flow.autosaver != nil {
                    ToolbarItem(placement: .topBarLeading) { NoteSaveStatus(model: model) }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button(flow.failWrites ? "Writes on" : "Fail writes") { flow.failWrites.toggle() }
                            .accessibilityIdentifier("store-flow-fail")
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
        case .note(let model):
            NoteScreen(model: model) { NoteTagLine(tags: [], onTap: {}) }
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
        case note(NoteScreenModel)
        case reading(NoteDocument)
        case closed
        case message(String)
    }

    let fixture = EditorGallery.argument(after: "-EditorFixture") ?? "mixed"
    let isTestAccount = EditorGallery.argument(after: "-StoreFlowAccount") != "other"
    let sealsWithAnotherKey = ProcessInfo.processInfo.arguments.contains("-StoreFlowLocked")
    private(set) var screen: Screen = .starting
    var autosaver: NoteAutosaver? { model?.autosaver }
    private(set) var model: NoteScreenModel?
    /// Every write fails while this is on (`-StoreFlowFailWrites`, or the toolbar).
    var failWrites = ProcessInfo.processInfo.arguments.contains("-StoreFlowFailWrites") {
        didSet { failSwitch?.failing = failWrites }
    }
    /// The built-in source pasted by `-StoreFlowPaste`, shown in the readout.
    private(set) var pastedSource = ""
    private(set) var counts: (notes: Int, queue: Int) = (0, 0)
    private(set) var lastQueue = ""
    private(set) var payloadHex = ""
    private(set) var storeNote = ""

    @ObservationIgnored private var store: LocalNoteDatabase?
    @ObservationIgnored private var keys: MasterKey?
    @ObservationIgnored private var failSwitch: FailSwitchStore?

    func start() async {
        guard case .starting = screen else { return }
        let user = StoreFlowGallery.fakeUser
        let setting = isTestAccount ? TestAccountSetting(userId: user) : TestAccountSetting.none.withSwitchOff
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
                // `-StoreFlowLocked` seals with another fake key, so the note does not open.
                let sealKey = sealsWithAnotherKey
                    ? try KeyDerivation.legacyMasterKey(passphrase: "another fake debug passphrase", salt: Data(repeating: 0x17, count: 16))
                    : key
                let sealed = try NoteCipher.encrypt(ValidatedNote(title: "Fake fixture \(fixture)", content: html), noteId: noteId, userId: user, keys: sealKey)
                try store.insertSyncedNoteForDebug(noteId: noteId, encrypted: sealed, at: Date())
            }
            let row = try store.note(id: noteId)!
            let failSwitch = FailSwitchStore(inner: store, failing: failWrites)
            self.failSwitch = failSwitch
            let opening = try NoteScreenOpening.open(row.fields, noteId: noteId, userId: user, keys: key, mayEdit: true)
            let model = NoteScreenModel(opening: opening) { [weak self] note, session in
                NoteAutosaver(note: note, session: session, store: failSwitch, keys: {
                    guard let keys = self?.keys else { return nil }
                    return HeldKeys(keys: keys, userId: user)
                })
            }
            model.onClose = { [weak self] in
                self?.screen = .closed
                self?.refresh()
            }
            self.model = model
            screen = .note(model)
            if let controller = model.controller { runScript(controller, model: model) }
            refresh()
        } catch {
            screen = .message("Could not start: \(error)")
        }
    }

    private func runScript(_ controller: NoteEditorController, model: NoteScreenModel) {
        let typed = EditorGallery.argument(after: "-StoreFlowType")
        let lockAfter = EditorGallery.argument(after: "-StoreFlowLockAfter").flatMap(Double.init)
        let title = EditorGallery.argument(after: "-StoreFlowTitle")
        let paste = EditorGallery.argument(after: "-StoreFlowPaste").flatMap { StoreFlowPaste.sources[$0] }
        guard typed != nil || lockAfter != nil || title != nil || paste != nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            if let title {
                model.titleView.becomeFirstResponder()
                model.titleView.selectedRange = NSRange(location: 0, length: (model.titleView.text as NSString).length)
                model.titleView.insertText(title)
            }
            if let paste {
                pastedSource = paste
                controller.placeCaretAtEnd()
                controller.paste(.html(paste))
            }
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
        model?.flush(.lock)
        keys?.wipe()
        keys = nil
        refresh()
    }

    /// Close goes through the note screen, which saves first and asks when a failed
    /// save still holds words.
    func closeEditor() {
        guard let model else {
            screen = .closed
            refresh()
            return
        }
        model.requestClose()
        refresh()
    }

    func didEnterBackground() {
        model?.flush(.background)
        refresh()
    }
}

private struct StoreFlowReadout: View {
    let flow: StoreFlow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: "Account: \(flow.isTestAccount ? "test account" : "not the test account, switch off")")
            Text(verbatim: "Save: \(stateText)")
                .accessibilityIdentifier("store-flow-state")
            Text(verbatim: "Rows: \(flow.counts.notes)  Queue: \(flow.counts.queue)  [\(flow.lastQueue)]")
                .accessibilityIdentifier("store-flow-counts")
            Text(verbatim: "Writes: \(flow.autosaver?.writeCount ?? 0)  Payload: \(flow.payloadHex)")
            Text(verbatim: flow.storeNote)
                .lineLimit(2)
            if !flow.pastedSource.isEmpty {
                Text(verbatim: "Pasted source: \(flow.pastedSource)")
                    .lineLimit(6)
                    .accessibilityIdentifier("store-flow-pasted-source")
            }
        }
        .font(.caption2.monospaced())
        // Debug text: it stays small at the largest text sizes, so the note keeps the room.
        .dynamicTypeSize(...DynamicTypeSize.large)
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
/// A store that fails every write while `failing` is on: a full disk, for the failed
/// save screen. It passes every other write to the real store.
final class FailSwitchStore: NoteWriteStore {
    struct DebugWriteFailure: Error {}

    let inner: any NoteWriteStore
    var failing: Bool

    init(inner: any NoteWriteStore, failing: Bool) {
        self.inner = inner
        self.failing = failing
    }

    var userId: LowercaseUUID { inner.userId }

    func apply(_ write: NoteWrite) throws {
        if failing { throw DebugWriteFailure() }
        try inner.apply(write)
    }
}

/// Built-in pasteboard sources for `-StoreFlowPaste`, made up for the debug screen.
enum StoreFlowPaste {
    static let sources: [String: String] = [
        "mixed": #"<h2 style="color:red">Pasted heading</h2><p>A <a href="javascript:alert(1)">link</a>, <b>bold</b>, <i>italic</i>, <u>underline</u> and <span style="font-family:Georgia;font-size:30px">a font</span>.</p><img src="https://example.com/a.png"><table><tr><td>cell one</td><td>cell two</td></tr></table><script>hidden()</script><style>p{}</style><ul><li>item one</li><li>item two</li></ul>"#,
        "list": "<ol><li><p>first</p></li><li><p>second</p></li></ol>",
    ]
}
#endif
