import Foundation
import Supabase
import YidhanCore

/// The three realtime streams over supabase-swift's Realtime (milestone 168, session 4).
///
/// The same channels the web opens (`subscribeToNotes`, `subscribeToTags`,
/// `subscribeToNoteTags`): `notes` and `tags` filtered on `user_id=eq.<id>`, and
/// `note_tags`, which has no `user_id` column and is scoped by the
/// `note_tags_select_own` row-level security policy, which Realtime enforces.
///
/// Refused unless `EditingPermission` allows the user. Before it subscribes, it checks
/// that the stored session is that user's, as every write does. Each row is turned into
/// a `RealtimeEvent` by `RealtimeRows`; every rule about what the row may change is the
/// store's. Nothing here decrypts or holds a key.
///
/// No test opens a socket: the tests drive `RealtimeRows` with recorded rows, and the
/// store tests use a fake source. 168-5 builds this next to `SessionFactory.makeSession`
/// with the gateway's client.
public final class SupabaseRealtimeSource: RealtimeSource, @unchecked Sendable {
    public let userId: LowercaseUUID
    private let client: SupabaseClient
    private let testAccount: TestAccountSetting
    private let gate: RequestGate

    init(client: SupabaseClient, gate: RequestGate, userId: LowercaseUUID, testAccount: TestAccountSetting) throws {
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount) else {
            throw SyncFailure.writesNotAllowed
        }
        self.client = client
        self.gate = gate
        self.userId = userId
        self.testAccount = testAccount
    }

    public func subscribe(_ handler: @escaping @Sendable (RealtimeEvent) -> Void) async throws -> any RealtimeHandle {
        try await subscribe(handler, onEnded: {})
    }

    /// `onEnded` runs once when a joined channel drops to `unsubscribed` without our
    /// cancel: the server closed it (`phx_close`) or it failed (`phx_error`). supabase-swift
    /// rejoins channels after a socket reconnect on its own, but never a channel the
    /// server closed, and nothing told the app. A socket drop also passes through
    /// `unsubscribed`, so it ends the streams here too; the session opens new ones.
    public func subscribe(
        _ handler: @escaping @Sendable (RealtimeEvent) -> Void,
        onEnded: @escaping @Sendable () -> Void
    ) async throws -> any RealtimeHandle {
        guard EditingPermission.allowsEditing(userId: userId, testAccount: testAccount) else { throw SyncFailure.writesNotAllowed }
        // Before the socket opens: it goes out with the token, like any request.
        do {
            try await gate.pass()
        } catch let error as URLError {
            throw SyncFailure.transport(error)
        } catch {
            throw SyncFailure.cancelled
        }
        guard let session = client.auth.currentSession else { throw SyncFailure.sessionEnded }
        guard LowercaseUUID(session.user.id) == userId else { throw SyncFailure.accountChanged }

        let owner = userId.value
        let notes = client.channel("notes-\(owner)")
        let tags = client.channel("tags-\(owner)")
        let links = client.channel("note-tags-\(owner)")
        var tokens: [RealtimeSubscriptionToken] = []
        for (channel, table, filter) in [
            (notes, RealtimeRows.Table.notes, Optional(RealtimePostgresFilter.eq("user_id", value: owner))),
            (tags, .tags, Optional(RealtimePostgresFilter.eq("user_id", value: owner))),
            (links, .noteTags, nil),
        ] {
            let token = channel.onPostgresChange(AnyAction.self, schema: "public", table: table.rawValue, filter: filter) { action in
                let event: RealtimeEvent?
                switch action {
                case .insert(let insert): event = RealtimeRows.event(table: table, record: insert.record, oldRecord: [:], deleted: false)
                case .update(let update): event = RealtimeRows.event(table: table, record: update.record, oldRecord: update.oldRecord, deleted: false)
                case .delete(let delete): event = RealtimeRows.event(table: table, record: [:], oldRecord: delete.oldRecord, deleted: true)
                }
                if let event { handler(event) }
            }
            tokens.append(RealtimeSubscriptionToken(token))
        }
        let subscription = SupabaseRealtimeSubscription(client: client, channels: [notes, tags, links], tokens: tokens)
        do {
            try await notes.subscribeWithError()
            try await tags.subscribeWithError()
            try await links.subscribeWithError()
        } catch {
            await subscription.cancel()
            throw SyncFailure.transport(URLError(.cannotConnectToHost))
        }
        subscription.watch(onEnded: onEnded)
        return subscription
    }
}

/// Keeps the callback tokens alive until the channels are removed.
private struct RealtimeSubscriptionToken: @unchecked Sendable {
    let token: Realtime.RealtimeSubscription
    init(_ token: Realtime.RealtimeSubscription) { self.token = token }
}

private final class SupabaseRealtimeSubscription: RealtimeHandle, @unchecked Sendable {
    private let client: SupabaseClient
    private let lock = NSLock()
    private var channels: [RealtimeChannelV2]
    private var tokens: [RealtimeSubscriptionToken]
    private var watchers: [Task<Void, Never>] = []
    private var cancelled = false
    private var endReported = false

    init(client: SupabaseClient, channels: [RealtimeChannelV2], tokens: [RealtimeSubscriptionToken]) {
        self.client = client
        self.channels = channels
        self.tokens = tokens
    }

    /// Watches each channel's status after its join. The first drop to `unsubscribed`
    /// calls `onEnded`, once. Our own cancel stops the watch first.
    ///
    /// The channels join one after another and the watch starts after the last. A
    /// channel that dropped while a later one was joining is still seen:
    /// `statusChange` yields the current status first to each new subscriber
    /// (supabase-swift 2.55.8, `RealtimeChannel+Status.swift`, `continuation.yield(lastStatus)`).
    /// That end then arrives before `subscribe` returns, and the session treats it as an
    /// end, not a success.
    func watch(onEnded: @escaping @Sendable () -> Void) {
        let channels = lock.withLock { self.channels }
        let tasks = channels.map { channel in
            Task { [weak self] in
                for await status in channel.statusChange where status == .unsubscribed {
                    guard let self, !Task.isCancelled, self.claimEnd() else { return }
                    onEnded()
                    return
                }
            }
        }
        let late = lock.withLock {
            watchers += tasks
            return cancelled
        }
        if late { tasks.forEach { $0.cancel() } }
    }

    private func claimEnd() -> Bool {
        lock.withLock {
            guard !cancelled, !endReported else { return false }
            endReported = true
            return true
        }
    }

    func cancel() async {
        let (channels, tokens, watchers): ([RealtimeChannelV2], [RealtimeSubscriptionToken], [Task<Void, Never>]) = lock.withLock {
            cancelled = true
            defer {
                self.channels = []
                self.tokens = []
                self.watchers = []
            }
            return (self.channels, self.tokens, self.watchers)
        }
        watchers.forEach { $0.cancel() }
        tokens.forEach { $0.token.cancel() }
        for channel in channels { await client.removeChannel(channel) }
    }
}

/// Turns a realtime row into a `RealtimeEvent`. A row that cannot name its note or tag
/// is dropped here; every other check is the store's, so realtime and pull agree.
public enum RealtimeRows {
    public enum Table: String, Sendable {
        case notes
        case tags
        case noteTags = "note_tags"
    }

    public static func event(table: Table, record: [String: AnyJSON], oldRecord: [String: AnyJSON], deleted: Bool) -> RealtimeEvent? {
        switch (table, deleted) {
        case (.notes, false):
            return decode(ServerNoteRow.self, record).map(RealtimeEvent.noteUpserted)
        case (.notes, true):
            return string(oldRecord["id"]).map { RealtimeEvent.noteDeleted(id: $0) }
        case (.tags, false):
            return decode(ServerTagVersion.self, record).map { RealtimeEvent.tagUpserted($0, userId: string(record["user_id"])) }
        case (.tags, true):
            return string(oldRecord["id"]).map { RealtimeEvent.tagDeleted(id: $0) }
        case (.noteTags, _):
            return (string(record["note_id"]) ?? string(oldRecord["note_id"])).map { RealtimeEvent.noteTagsChanged(noteId: $0) }
        }
    }

    private static func string(_ value: AnyJSON?) -> String? {
        if case .string(let text)? = value { return text }
        return nil
    }

    private static func decode<Row: Decodable>(_ type: Row.Type, _ record: [String: AnyJSON]) -> Row? {
        guard let data = try? JSONEncoder().encode(record) else { return nil }
        return try? JSONDecoder().decode(Row.self, from: data)
    }
}
