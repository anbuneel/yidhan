import Foundation
import GRDB

/// The local database's migrations, numbered and explicit. Add a new one at the end;
/// never edit one that has shipped. A file with a migration this list does not know was
/// written by a newer build and is refused, never downgraded.
///
/// Column sources (web): `LocalNote` and `SyncQueueEntry` in `src/lib/offlineDb.ts`,
/// at Dexie version 5, as `createEncryptedNote` and `updateEncryptedNote` in
/// `src/services/encryptedNotes.ts` fill them. Server columns: `notes` in
/// `docs/technical-spec.md`.
///
/// Stricter than the web:
/// - No `title` or `content` column. The web keeps both, always empty, in IndexedDB.
/// - The encryption fields are NOT NULL and non-empty. The web allows null (Dexie v4
///   added them as nullable for notes written before E2EE).
/// - A queued note create or update must carry empty `title` and `content` and a
///   non-empty `encrypted_payload` in its payload.
/// - `STRICT` tables: a value of the wrong type is refused, not converted.
enum StoreSchema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1-notes-and-sync-queue") { db in
            try db.execute(sql: """
                CREATE TABLE notes (
                  id TEXT NOT NULL PRIMARY KEY CHECK (length(id) = 36 AND id = lower(id)),
                  userId TEXT NOT NULL CHECK (length(userId) = 36 AND userId = lower(userId)),
                  pinned INTEGER NOT NULL DEFAULT 0 CHECK (pinned IN (0, 1)),
                  deletedAt INTEGER,
                  createdAt INTEGER NOT NULL,
                  updatedAt INTEGER NOT NULL,
                  syncStatus TEXT NOT NULL CHECK (syncStatus IN ('synced', 'pending', 'conflict')),
                  lastSyncedAt INTEGER,
                  serverUpdatedAt INTEGER,
                  localUpdatedAt INTEGER NOT NULL,
                  encryptedPayload TEXT NOT NULL CHECK (encryptedPayload <> ''),
                  encryptionIv TEXT NOT NULL CHECK (encryptionIv <> ''),
                  encryptionVersion INTEGER NOT NULL,
                  contentHash TEXT NOT NULL CHECK (contentHash <> ''),
                  confirmedContentHash TEXT
                ) STRICT;

                CREATE INDEX notes_syncStatus ON notes (syncStatus);
                CREATE INDEX notes_deletedAt ON notes (deletedAt);
                CREATE INDEX notes_updatedAt ON notes (updatedAt);

                CREATE TABLE syncQueue (
                  id INTEGER PRIMARY KEY AUTOINCREMENT,
                  clientMutationId TEXT NOT NULL UNIQUE,
                  operation TEXT NOT NULL CHECK (operation IN (
                    'create', 'update', 'delete', 'soft_delete', 'restore', 'pin', 'add_tag', 'remove_tag'
                  )),
                  entityType TEXT NOT NULL CHECK (entityType IN ('note', 'tag', 'noteTag')),
                  entityId TEXT NOT NULL,
                  payload TEXT NOT NULL CHECK (json_valid(payload)),
                  createdAt INTEGER NOT NULL,
                  retryCount INTEGER NOT NULL DEFAULT 0,
                  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'blocked')),
                  lastError TEXT,
                  lastAttemptAt INTEGER,
                  blockedAt INTEGER,
                  updatedAt INTEGER NOT NULL,
                  CHECK (
                    entityType <> 'note' OR operation NOT IN ('create', 'update') OR (
                      json_extract(payload, '$.title') = '' AND
                      json_extract(payload, '$.content') = '' AND
                      coalesce(json_extract(payload, '$.encrypted_payload'), '') <> ''
                    )
                  )
                ) STRICT;

                CREATE INDEX syncQueue_entity ON syncQueue (entityType, entityId);
                CREATE INDEX syncQueue_status ON syncQueue (status);
                CREATE INDEX syncQueue_createdAt ON syncQueue (createdAt);
                CREATE INDEX syncQueue_blockedAt ON syncQueue (blockedAt);
                """)
        }
        // 168-2: what the server writes need.
        // - `notes.serverUpdatedAtRaw`: the server's `updated_at` exactly as it was sent,
        //   kept beside the millisecond columns. A write compares and filters on the raw
        //   string; parsing it drops Postgres microseconds.
        // - `tags` and `noteTags` (`LocalTag` and `LocalNoteTag` in `offlineDb.ts`): a
        //   rebuilt note re-queues its tag links from here, and a tag name clash
        //   re-points them. The tag screens come later (172-1). No foreign keys, as Dexie
        //   has none: a link may name a tag a pull has not stored yet.
        // - `noteConflicts`: the server version a write found in conflict, as the web
        //   hands it to its conflict handler. 168-4 shows and resolves it. Ciphertext
        //   only, like every other table.
        migrator.registerMigration("2-server-writes") { db in
            try db.execute(sql: """
                ALTER TABLE notes ADD COLUMN serverUpdatedAtRaw TEXT;

                CREATE TABLE tags (
                  id TEXT NOT NULL PRIMARY KEY CHECK (length(id) = 36 AND id = lower(id)),
                  userId TEXT NOT NULL CHECK (length(userId) = 36 AND userId = lower(userId)),
                  name TEXT NOT NULL CHECK (name <> ''),
                  color TEXT NOT NULL CHECK (color IN ('terracotta', 'gold', 'forest', 'stone', 'indigo', 'clay', 'sage', 'plum')),
                  createdAt INTEGER NOT NULL,
                  syncStatus TEXT NOT NULL CHECK (syncStatus IN ('synced', 'pending', 'conflict')),
                  lastSyncedAt INTEGER,
                  serverUpdatedAt INTEGER,
                  localUpdatedAt INTEGER NOT NULL
                ) STRICT;

                CREATE INDEX tags_name ON tags (name);

                CREATE TABLE noteTags (
                  noteId TEXT NOT NULL CHECK (length(noteId) = 36 AND noteId = lower(noteId)),
                  tagId TEXT NOT NULL CHECK (length(tagId) = 36 AND tagId = lower(tagId)),
                  syncStatus TEXT NOT NULL CHECK (syncStatus IN ('synced', 'pending', 'conflict')),
                  lastSyncedAt INTEGER,
                  PRIMARY KEY (noteId, tagId)
                ) STRICT;

                CREATE INDEX noteTags_tagId ON noteTags (tagId);

                CREATE TABLE noteConflicts (
                  noteId TEXT NOT NULL PRIMARY KEY CHECK (length(noteId) = 36 AND noteId = lower(noteId)),
                  serverUpdatedAtRaw TEXT NOT NULL,
                  serverPinned INTEGER NOT NULL CHECK (serverPinned IN (0, 1)),
                  serverDeletedAt TEXT,
                  serverDisplayUpdatedAt TEXT,
                  serverEncryptedPayload TEXT NOT NULL CHECK (serverEncryptedPayload <> ''),
                  serverEncryptionIv TEXT NOT NULL CHECK (serverEncryptionIv <> ''),
                  serverEncryptionVersion INTEGER NOT NULL,
                  serverContentHash TEXT NOT NULL CHECK (serverContentHash <> ''),
                  detectedAt INTEGER NOT NULL
                ) STRICT;
                """)
        }
        // 168-3: the pull cursors, kept apart from the rows. The web takes its cursor
        // from the newest synced row's `lastSyncedAt`, which a push acknowledgement also
        // moves: another device's write that lands between a pull and a push is then
        // behind the cursor and never pulled (Codex finding on #348). Here a cursor moves
        // only when a pull has read its table whole, to the newest `updated_at` read.
        migrator.registerMigration("3-pull-cursors") { db in
            try db.execute(sql: """
                CREATE TABLE pullCursors (
                  entity TEXT NOT NULL PRIMARY KEY CHECK (entity IN ('notes', 'tags')),
                  cursor INTEGER NOT NULL
                ) STRICT;
                """)
        }
        // 168-4: delete conflicts and hydration.
        // - `noteConflicts` is rebuilt so it can hold a delete conflict: a realtime delete
        //   of a note with unsynced work keeps the note and records that the other
        //   device deleted it (`deleteNoteFromServer`; the web keeps that server version,
        //   `hard_deleted: true`, in memory only). Such a row has `serverDeleted = 1` and
        //   no server fields. Any other row must have them all, as before. Existing rows
        //   are copied over unchanged.
        // - `hydration`: one row, the web's hydration meta record (`HYDRATION_META_KEY`
        //   in `offlineNotes.ts`). `needsHydration` reads it.
        migrator.registerMigration("4-realtime-conflicts") { db in
            try db.execute(sql: """
                CREATE TABLE noteConflicts_new (
                  noteId TEXT NOT NULL PRIMARY KEY CHECK (length(noteId) = 36 AND noteId = lower(noteId)),
                  serverDeleted INTEGER NOT NULL DEFAULT 0 CHECK (serverDeleted IN (0, 1)),
                  serverUpdatedAtRaw TEXT,
                  serverPinned INTEGER NOT NULL DEFAULT 0 CHECK (serverPinned IN (0, 1)),
                  serverDeletedAt TEXT,
                  serverDisplayUpdatedAt TEXT,
                  serverEncryptedPayload TEXT,
                  serverEncryptionIv TEXT,
                  serverEncryptionVersion INTEGER,
                  serverContentHash TEXT,
                  detectedAt INTEGER NOT NULL,
                  CHECK (serverDeleted = 1 OR (
                    serverUpdatedAtRaw IS NOT NULL AND
                    coalesce(serverEncryptedPayload, '') <> '' AND
                    coalesce(serverEncryptionIv, '') <> '' AND
                    serverEncryptionVersion IS NOT NULL AND
                    coalesce(serverContentHash, '') <> ''
                  )),
                  CHECK (serverDeleted = 0 OR (
                    serverUpdatedAtRaw IS NULL AND serverEncryptedPayload IS NULL AND
                    serverEncryptionIv IS NULL AND serverEncryptionVersion IS NULL AND serverContentHash IS NULL
                  ))
                ) STRICT;

                INSERT INTO noteConflicts_new (
                  noteId, serverDeleted, serverUpdatedAtRaw, serverPinned, serverDeletedAt, serverDisplayUpdatedAt,
                  serverEncryptedPayload, serverEncryptionIv, serverEncryptionVersion, serverContentHash, detectedAt
                )
                SELECT noteId, 0, serverUpdatedAtRaw, serverPinned, serverDeletedAt, serverDisplayUpdatedAt,
                  serverEncryptedPayload, serverEncryptionIv, serverEncryptionVersion, serverContentHash, detectedAt
                FROM noteConflicts;

                DROP TABLE noteConflicts;
                ALTER TABLE noteConflicts_new RENAME TO noteConflicts;

                CREATE TABLE hydration (
                  id INTEGER NOT NULL PRIMARY KEY CHECK (id = 1),
                  status TEXT NOT NULL CHECK (status IN ('never', 'in_progress', 'complete')),
                  lastHydratedAt INTEGER,
                  cacheVersion INTEGER NOT NULL,
                  updatedAt INTEGER NOT NULL
                ) STRICT;
                """)
        }
        return migrator
    }
}

/// File placement for the database: excluded from iCloud backup, and on iOS under
/// `completeUntilFirstUserAuthentication` protection, as the plan's milestone 168 names.
enum StoreFiles {
    static func prepareDirectory(_ url: URL) throws {
        #if os(iOS)
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        // createDirectory does not change a directory that already exists.
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
        #else
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try mutable.setResourceValues(values)
    }

    /// New files in a protected directory take its class. The database file is set too,
    /// in case it was made before the directory was protected.
    static func protect(_ file: URL) throws {
        #if os(iOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: file.path
        )
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = file
        try mutable.setResourceValues(values)
    }
}
