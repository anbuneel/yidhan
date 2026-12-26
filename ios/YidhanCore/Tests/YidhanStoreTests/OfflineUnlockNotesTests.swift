import Foundation
import Testing
@testable import YidhanCore
@testable import YidhanStore
@testable import YidhanSupabase

// The notes after an unlock without a connection: the real session, gateway, store and
// sync against the fake server. The same cases as Android's `OfflineUnlockNotesTest.kt`.
// Every id, passphrase and word here is made up.

private final class MemoryKeyRecords: KeyRecordStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func load() -> Data? { lock.withLock { data } }
    func save(_ data: Data) -> Bool { lock.withLock { self.data = data }; return true }
    func delete() -> Bool { lock.withLock { data = nil }; return true }
}

/// A phone with note 1 on it and on the server.
@MainActor
private final class OfflinePhone {
    static let passphrase = "Fake old passphrase 01"
    static let newPassphrase = "Fake new passphrase 02"
    private static let salt = Data((0..<16).map { UInt8($0) })

    let harness: HostHarness
    let storage = MemoryKeyRecords()
    let defaultsName = "yidhan-test-offline-\(UUID().uuidString)"
    var session: AppSession
    let id: LowercaseUUID
    private var vault: VaultMetadata

    var fake: FakeWriteServer { harness.fake }
    var sync: NoteSyncSession? { harness.host.session }

    /// - Parameter retryPolicy: `.immediate` where a test sends again without a connection
    ///   that returned, which is what ends a wait.
    init(retryPolicy: RetryPolicy = .standard) async throws {
        harness = try await HostHarness(retryPolicy: retryPolicy)
        let check = try KeyCheck.create(keys: Kit.key(), userId: Kit.testUser)
        vault = try VaultBuilder.migratedVault(
            passphrase: PassphraseBytes(Self.passphrase), master: Kit.key(), legacySalt: Self.salt, userId: Kit.testUser,
            legacyKeyCheck: LegacyKeyCheckFields(keyCheck: check.keyCheck, keyCheckIv: check.keyCheckIv, format: check.format), now: Kit.now, random: .system
        )
        id = LowercaseUUID(try harness.serverNote(title: "One", html: "<p>words</p>"))!
        session = AppSession(gateway: nil)
        storeVault()
    }

    deinit { UserDefaults().removePersistentDomain(forName: defaultsName) }

    private func storeVault() {
        fake.userMetadata[Kit.testUser.value] = [
            "encryption_salt": .string(Self.salt.base64EncodedString()),
            "vault": .object(vault.jsonFields),
        ]
    }

    /// The app started, or started again, on this phone.
    func launch() async {
        harness.host.vaultClosing()
        session = AppSession(
            gateway: harness.write.gateway,
            keyRecords: KeyRecordCopy(storage: storage, defaults: UserDefaults(suiteName: defaultsName)!)
        )
        session.attachSync(harness.host)
        await session.start()
        #expect(session.screen == .locked)
    }

    func unlock(_ passphrase: String = OfflinePhone.passphrase) async {
        await session.unlock(passphrase: passphrase)
        await session.followUpsFinished()
    }

    func unlockOffline() async {
        await launch()
        await unlock()
        await sync?.settle()
        #expect((try? sync?.store.counts())??.notes == 1)
        session.lock()
        fake.isDown = true
        await launch()
        await unlock()
        #expect(session.screen == .unlocked)
        await sync?.settle()
        fake.clearLog()
    }

    /// The same `K`, wrapped again under a new passphrase.
    func changePassphraseElsewhere() throws {
        vault = try VaultBuilder.rewrappedVault(
            passphrase: PassphraseBytes(Self.newPassphrase), master: Kit.key(), vault: vault, legacySalt: Self.salt, userId: Kit.testUser, random: .system
        ).vault
        storeVault()
    }

    /// The connection is back, and the phone notices.
    func goOnline() {
        fake.isDown = false
        harness.reachability.report(false)
        harness.reachability.report(true)
    }

    /// The open note, saved on a lock as the app's open note screens are.
    func edit() throws -> (saver: NoteAutosaver, editor: EditorSession, observation: KeyClearObservation) {
        let opened = try #require(sync?.openNote(id, keys: Kit.key()))
        guard case .editable(let note) = opened.opening else { throw HostHarness.OpenFailure.notEditable }
        let editor = EditorSession(note: note.note, storage: NSMutableAttributedString())
        let holder = session.keyHolder
        let saver = NoteAutosaver(note: note, session: editor, store: opened.store, keys: { holder.heldKeys }, scheduler: NeverScheduler())
        return (saver, editor, holder.observeWillClear { _ = saver.flush(.lock) })
    }

    func type(_ words: String, _ saver: NoteAutosaver, _ editor: EditorSession) {
        StoreTestKit.typeAtEnd(words, editor)
        saver.editorDidChange()
    }

    var contentOnServer: String? {
        fake.note(id.value).flatMap { row in
            try? NoteCipher.decrypt(ciphertext: row.encryptedPayload, iv: row.encryptionIv, noteId: id, userId: Kit.testUser, keys: Kit.key()).content
        }
    }

    var accountReads: Int { fake.requests.filter { $0.path == "/auth/v1/user" }.count }
}

@MainActor
@Suite("Notes after an unlock without a connection", .serialized)
struct OfflineUnlockNotesTests {
    @Test func aPassphraseChangedOnAnotherDeviceLocksTheNotesAndNoUnsentWordIsLost() async throws {
        let phone = try await OfflinePhone()
        await phone.unlockOffline()
        let (saver, editor, observation) = try phone.edit()
        defer { observation.cancel() }
        phone.type(" saved", saver, editor)
        #expect(saver.flush(.checkpoint))
        await phone.sync?.settle()
        // Still only on screen when the connection comes back.
        phone.type(" typed", saver, editor)
        try phone.changePassphraseElsewhere()
        phone.goOnline()
        await phone.harness.until { phone.session.screen == .locked }
        #expect(phone.session.screen == .locked)
        #expect(phone.session.unlockNoticeText == UnlockCopy.changedElsewhere)
        #expect(phone.session.keyHolder.isEmpty)
        #expect(phone.storage.load() == nil)
        #expect(phone.session.library.notes.isEmpty)
        // Nothing went out, and nothing goes out while the vault is locked.
        #expect(phone.fake.restRequests.isEmpty)
        #expect(phone.contentOnServer == "<p>words</p>")

        await phone.unlock(OfflinePhone.passphrase)
        #expect(phone.session.screen == .locked)
        await phone.unlock(OfflinePhone.newPassphrase)
        #expect(phone.session.screen == .unlocked)
        await phone.sync?.settle()
        #expect(phone.contentOnServer == "<p>words saved typed</p>")
        #expect(try phone.sync?.store.queueEntries().isEmpty == true)
    }

    @Test func whileTheAccountCannotBeReadNothingGoesOutAndLaterItDoes() async throws {
        let phone = try await OfflinePhone(retryPolicy: .immediate)
        await phone.unlockOffline()
        let (saver, editor, observation) = try phone.edit()
        defer { observation.cancel() }
        phone.type(" mine", saver, editor)
        #expect(saver.flush(.checkpoint))
        // The notes can be reached and the account cannot.
        phone.fake.accountFails = true
        phone.goOnline()
        await phone.harness.until { phone.accountReads > 0 }
        await phone.sync?.settle()
        #expect(phone.fake.restRequests.isEmpty)
        #expect(phone.session.screen == .unlocked)
        let entry = try #require(try phone.sync?.store.queueEntries().first)
        #expect(entry.status == "pending")
        #expect(entry.retryCount == 0)

        phone.fake.accountFails = false
        await phone.sync?.syncAndWait()
        await phone.sync?.settle()
        #expect(phone.contentOnServer == "<p>words mine</p>")
        #expect(phone.session.screen == .unlocked)
    }

    @Test func theNotesOpenOfflineAndAnEditIsNotCalledSyncedBeforeItIs() async throws {
        let phone = try await OfflinePhone()
        await phone.unlockOffline()
        await phone.session.loadLibrary()
        #expect(phone.session.library.notes.map(\.title) == ["One"])
        let (saver, editor, observation) = try phone.edit()
        defer { observation.cancel() }
        phone.type(" typed", saver, editor)
        #expect(saver.flush(.checkpoint))
        await phone.sync?.settle()
        let hash = try #require(phone.sync?.storedNote(phone.id)?.contentHash)
        #expect(phone.sync?.isConfirmed(phone.id, contentHash: hash) == false)
        #expect(try phone.sync?.store.queueCounts().pending == 1)
        #expect(phone.fake.restRequests.isEmpty)

        phone.fake.clearLog()
        phone.goOnline()
        await phone.harness.until { phone.sync?.isConfirmed(phone.id, contentHash: hash) == true }
        #expect(phone.contentOnServer == "<p>words typed</p>")
        #expect(phone.accountReads == 1)
        #expect(phone.fake.requests.first { !$0.path.hasPrefix("/auth/v1/token") }?.path == "/auth/v1/user")
        #expect(phone.session.screen == .unlocked)
    }

    @Test func aPushFromTheBackgroundAsksFirstToo() async throws {
        let phone = try await OfflinePhone(retryPolicy: .immediate)
        await phone.unlockOffline()
        let (saver, editor, observation) = try phone.edit()
        defer { observation.cancel() }
        phone.type(" typed", saver, editor)
        #expect(saver.flush(.background))
        await phone.sync?.settle()
        try phone.changePassphraseElsewhere()
        phone.fake.isDown = false
        phone.fake.clearLog()
        phone.session.sceneDidChange(to: .background)
        await phone.harness.until { phone.session.screen == .locked }
        #expect(phone.session.screen == .locked)
        #expect(phone.fake.restRequests.isEmpty)
        #expect(phone.harness.background.running.isEmpty)
        phone.session.sceneDidChange(to: .active)
        #expect(phone.session.unlockNoticeText == UnlockCopy.changedElsewhere)
        await phone.unlock(OfflinePhone.newPassphrase)
        await phone.sync?.settle()
        #expect(phone.contentOnServer == "<p>words typed</p>")
    }

    @Test func aSignOutLeavesNoCopy() async throws {
        let phone = try await OfflinePhone()
        await phone.unlockOffline()
        #expect(phone.storage.load() != nil)
        await phone.session.signOut()
        #expect(phone.storage.load() == nil)
        #expect(phone.harness.files().isEmpty)
    }
}
