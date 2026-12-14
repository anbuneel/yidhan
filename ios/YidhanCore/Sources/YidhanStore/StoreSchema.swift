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
