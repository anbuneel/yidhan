/**
 * Sync Engine Hook
 *
 * Integrates the sync engine with React.
 * Triggers sync on reconnect and provides sync state.
 */

import { useEffect, useCallback, useState, useRef } from 'react';
import { MAX_NOTE_TITLE_LENGTH } from '../utils/validation';
import { addReliabilityBreadcrumb } from '../utils/reliabilityTelemetry';
import { useAuth } from '../contexts/AuthContext';
import { useNetworkStatus } from './useNetworkStatus';
import {
  fullSync,
  processQueue,
  setConflictHandler,
  isSyncInProgress,
  clearSyncState,
  getDisplayUpdatedAt,
  reportConflict,
  type SyncResult,
  type ConflictInfo,
  type FullSyncResult,
  type PullError,
  type NoteConflictServerVersion,
} from '../services/syncEngine';
import { getPendingSyncCount } from '../services/offlineNotes';
import { createPendingSyncQueueEntry, getOfflineDb } from '../lib/offlineDb';
import { decryptNote, type DerivedKeys } from '../lib/encryption';
import { createEncryptedNote } from '../services/encryptedNotes';
import {
  hasEmptyPlaintextColumns,
  hasRequiredCamelEncryptionFields,
  isLaunchEncryptedDbNote,
} from '../utils/noteEncryptionInvariant';
import { withCrossTabSyncLock } from '../services/syncLock';
import {
  conflictsToOffer,
  dismissStoredConflict,
  newConflictCopyId,
  removeStoredConflict,
  storedConflict,
} from '../services/noteConflicts';

export type SyncOutcome = 'ok' | 'partial' | 'offline' | 'error';

export interface TriggerSyncResult {
  outcome: SyncOutcome;
  result?: FullSyncResult;
}

export interface SyncState {
  /** Whether a sync is currently in progress */
  isSyncing: boolean;
  /** Number of pending operations */
  pendingCount: number;
  /** Last sync result */
  lastResult: SyncResult | null;
  /** Last sync timestamp */
  lastSyncAt: Date | null;
  /** Any unresolved conflicts */
  conflicts: ConflictInfo[];
  /** Trigger a full sync (pull remote changes, then push local queue) */
  triggerSync: () => Promise<TriggerSyncResult>;
  /** Push queued local changes without pulling remote state */
  triggerPush: () => Promise<TriggerSyncResult>;
  /** Remove a conflict after resolution */
  removeConflict: (entityId: string) => void;
  /** "Not now": close this conflict and keep it, quiet until it is offered again. */
  dismissConflict: (conflict: ConflictInfo) => void;
  /** Open the conflicts that wait in storage: every one, or one note's. False when none does. */
  offerConflicts: (noteId?: string) => Promise<boolean>;
}

/**
 * Map a FullSyncResult to a SyncOutcome.
 *
 * Deterministic mapping based on unique failed entities in data pulls only.
 * Membership-query failures map to 'partial' (not 'error') since they only
 * affect reconciliation, not data freshness.
 *
 * Key: even when both entities report data errors, if partial data was
 * applied (mid-pagination success), we classify as 'partial' not 'error'.
 */
export function mapSyncOutcome(result: FullSyncResult): SyncOutcome {
  const failedDataEntities = new Set(
    result.pullErrors
      .filter((e: PullError) => e.operation === 'data')
      .map((e: PullError) => e.entity)
  );
  const hasMembershipErrors = result.pullErrors.some(
    (e: PullError) => e.operation === 'membership'
  );
  const totalPulled = result.pulled.notes + result.pulled.tags;

  // Both note and tag DATA pulls failed AND zero data was actually applied
  if (failedDataEntities.size === 2 && totalPulled === 0) return 'error';

  // Some failures (data errors with partial data, push failures, or membership issues)
  if (failedDataEntities.size > 0 || result.failed > 0 || result.blocked > 0 || hasMembershipErrors) {
    return 'partial';
  }

  return 'ok';
}

type SyncMode = 'push' | 'full';
type PendingSyncMode = 'none' | SyncMode;

/**
 * Hook that manages the sync engine lifecycle
 */
export function useSyncEngine(
  onSyncComplete?: (result: FullSyncResult) => void,
  onSyncPullComplete?: (result: FullSyncResult) => void
): SyncState {
  const { user, isHydrating } = useAuth();
  const { isOnline, onReconnect } = useNetworkStatus();
  const userId = user?.id;

  const [isSyncing, setIsSyncing] = useState(false);
  const [pendingCount, setPendingCount] = useState(0);
  const [lastResult, setLastResult] = useState<SyncResult | null>(null);
  const [lastSyncAt, setLastSyncAt] = useState<Date | null>(null);
  const [conflicts, setConflicts] = useState<ConflictInfo[]>([]);

  // Track if we're mounted and which user currently owns the hook
  const mountedRef = useRef(true);
  const currentUserIdRef = useRef(userId);
  currentUserIdRef.current = userId;

  // Stable refs for callbacks to avoid re-creating sync handlers on every render
  const onSyncCompleteRef = useRef(onSyncComplete);
  onSyncCompleteRef.current = onSyncComplete;
  const onSyncPullCompleteRef = useRef(onSyncPullComplete);
  onSyncPullCompleteRef.current = onSyncPullComplete;

  // Re-run latch: when triggerPush or triggerSync is called while a sync is in
  // progress, keep the strongest mode requested ('full' > 'push' > 'none'). A
  // queued 'full' sync is never downgraded to 'push'.
  const syncRequestedWhileRunningRef = useRef<PendingSyncMode>('none');

  // Track the in-flight sync promise, mode, and token so callers can await it
  // and a late finish from an earlier account cannot clear a newer run's state.
  const activeSyncPromiseRef = useRef<Promise<TriggerSyncResult> | null>(null);
  const activeSyncModeRef = useRef<PendingSyncMode>('none');
  const activeSyncTokenRef = useRef<symbol | null>(null);
  const queuedFullSyncPromiseRef = useRef<Promise<TriggerSyncResult> | null>(null);
  const rerunTimeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const runSyncRef = useRef<(mode: SyncMode) => Promise<TriggerSyncResult>>(
    async () => ({ outcome: 'offline' })
  );

  // Core sync function — runs push-only queue drain or full pull+push sync.
  const runSync = useCallback(async (mode: SyncMode): Promise<TriggerSyncResult> => {
    if (!user || isHydrating || !isOnline) {
      return { outcome: 'offline' };
    }
    if (isSyncInProgress() || activeSyncPromiseRef.current !== null) {
      // Signal re-run after current sync completes without downgrading 'full' to 'push'
      if (mode === 'full' || syncRequestedWhileRunningRef.current === 'none') {
        syncRequestedWhileRunningRef.current = mode;
      }
      // If a full sync is requested while only a push is in flight, wait for the
      // push to finish and then run the full sync so callers (like handleRefresh)
      // get the pull's real outcome instead of the push's result.
      if (mode === 'full' && activeSyncModeRef.current === 'push' && activeSyncPromiseRef.current) {
        if (!queuedFullSyncPromiseRef.current) {
          const inFlightPush = activeSyncPromiseRef.current;
          const ownerUserId = user.id;
          let queuedFull: Promise<TriggerSyncResult> | null = null;
          queuedFull = inFlightPush.then(async (): Promise<TriggerSyncResult> => {
            const isStillQueued = queuedFullSyncPromiseRef.current === queuedFull;
            if (isStillQueued) {
              queuedFullSyncPromiseRef.current = null;
            }
            if (!isStillQueued || !mountedRef.current || currentUserIdRef.current !== ownerUserId) {
              return { outcome: 'offline' };
            }
            if (rerunTimeoutRef.current) {
              clearTimeout(rerunTimeoutRef.current);
              rerunTimeoutRef.current = null;
            }
            syncRequestedWhileRunningRef.current = 'none';
            return runSyncRef.current('full');
          });
          queuedFullSyncPromiseRef.current = queuedFull;
        }
        return queuedFullSyncPromiseRef.current;
      }
      // Await the in-flight sync so callers get the actual result
      // (prevents handleRefresh from showing false "Notes refreshed")
      if (activeSyncPromiseRef.current) {
        return activeSyncPromiseRef.current;
      }
      return { outcome: 'ok' };
    }

    const runToken = Symbol('sync-run');
    activeSyncTokenRef.current = runToken;
    activeSyncModeRef.current = mode;
    setIsSyncing(true);

    // Store the promise so concurrent callers can await the same sync
    const syncExecution = (async (): Promise<TriggerSyncResult> => {
      try {
        let result: FullSyncResult;
        if (mode === 'full') {
          result = await fullSync(user.id);
          // The pull may have changed faded membership even when nothing needs a full
          // library rehydrate. Let consumers reconcile their small derived values.
          if (mountedRef.current && currentUserIdRef.current === user.id) {
            onSyncPullCompleteRef.current?.(result);
          }
        } else {
          const pushResult = await processQueue(user.id);
          result = {
            ...pushResult,
            pulled: { notes: 0, tags: 0 },
            deleted: { notes: 0, tags: 0 },
            pullErrors: [],
          };
        }

        if (mountedRef.current && currentUserIdRef.current === user.id) {
          setLastResult(result);
          setLastSyncAt(new Date());

          // Refresh pending count
          const count = await getPendingSyncCount(user.id);
          if (mountedRef.current && currentUserIdRef.current === user.id) {
            setPendingCount(count);

            // Conditional rehydration: only call when sync had meaningful changes.
            // Push-only runs still fire when processed > 0 or conflicts > 0 so React
            // picks up confirmedContentHash (Editor's "Synced" badge) and any server
            // metadata or conflict state adopted during push.
            if (result.processed > 0 || result.conflicts > 0 ||
                result.pulled.notes > 0 || result.pulled.tags > 0 ||
                result.deleted.notes > 0 || result.deleted.tags > 0) {
              onSyncCompleteRef.current?.(result);
            }
          }
        }

        const outcome = mapSyncOutcome(result);
        if (outcome !== 'ok') {
          addReliabilityBreadcrumb({
            category: 'sync',
            message: mode === 'full'
              ? 'Sync completed with non-ideal outcome'
              : 'Push sync completed with non-ideal outcome',
            level: outcome === 'error' ? 'error' : 'warning',
            data: {
              mode,
              outcome,
              processed: result.processed,
              failed: result.failed,
              blocked: result.blocked,
              pullErrors: result.pullErrors.length,
            },
          });
        }
        return { outcome, result };
      } catch (error) {
        console.error('Sync failed:', error);
        return { outcome: 'error' };
      } finally {
        const isCurrentRun = activeSyncTokenRef.current === runToken;
        if (isCurrentRun) {
          activeSyncTokenRef.current = null;
          activeSyncPromiseRef.current = null;
          activeSyncModeRef.current = 'none';
          if (mountedRef.current) {
            setIsSyncing(false);
          }
        }

        // Check re-run latch: if sync was requested during this run, run again.
        // Skip the timer when a chained fullSync promise is already waiting on
        // this push to settle so it runs once immediately instead of twice.
        if (isCurrentRun && currentUserIdRef.current === user.id) {
          const queuedMode = syncRequestedWhileRunningRef.current;
          if (queuedMode !== 'none' && !queuedFullSyncPromiseRef.current) {
            syncRequestedWhileRunningRef.current = 'none';
            if (rerunTimeoutRef.current) {
              clearTimeout(rerunTimeoutRef.current);
            }
            // Use setTimeout to avoid stack overflow and allow React to update
            rerunTimeoutRef.current = setTimeout(() => {
              rerunTimeoutRef.current = null;
              if (mountedRef.current) {
                void runSyncRef.current(queuedMode);
              }
            }, 100);
          }
        }
      }
    })();

    activeSyncPromiseRef.current = syncExecution;
    return syncExecution;
  }, [user, isHydrating, isOnline]);

  runSyncRef.current = runSync;

  const doSync = useCallback(() => runSync('full'), [runSync]);
  const doPush = useCallback(() => runSync('push'), [runSync]);

  // Conflicts belong to the signed-in user. A sync that ends after sign-out can still report
  // one, so each is checked for its owner, and those waiting go when the user changes. A
  // note is listed once, with its latest versions.
  useEffect(() => {
    setConflictHandler((conflict) => {
      if (conflict.localVersion.userId !== userId) return;
      setConflicts((prev) => prev.some((c) => c.entityId === conflict.entityId)
        ? prev.map((c) => (c.entityId === conflict.entityId ? conflict : c))
        : [...prev, conflict]);
    });

    return () => {
      setConflictHandler(() => {});
      setConflicts([]);
    };
  }, [userId]);

  const offerConflicts = useCallback(async (noteId?: string) => {
    if (!userId) return false;
    try {
      const waiting = await conflictsToOffer(userId, noteId);
      // Through the handler, which checks the owner and lists each note once.
      waiting.forEach(reportConflict);
      return waiting.length > 0;
    } catch (error) {
      console.error('Failed to read waiting conflicts:', error);
      return false;
    }
  }, [userId]);

  // Offer what an earlier visit left open. The 60-second sync does not: the reader said
  // "Not now". Opening the note and a manual refresh do (useSyncActions).
  useEffect(() => {
    if (!isHydrating) void offerConflicts();
  }, [isHydrating, offerConflicts]);

  // Sync on reconnect
  useEffect(() => {
    let reconnectTimeout: ReturnType<typeof setTimeout> | null = null;
    const cleanup = onReconnect(() => {
      // Small delay to ensure network is stable
      if (reconnectTimeout) {
        clearTimeout(reconnectTimeout);
      }
      reconnectTimeout = setTimeout(doSync, 1000);
    });

    return () => {
      if (reconnectTimeout) {
        clearTimeout(reconnectTimeout);
      }
      cleanup();
    };
  }, [onReconnect, doSync]);

  // Initial sync after hydration
  useEffect(() => {
    if (user && !isHydrating && isOnline) {
      // Delay initial sync slightly
      const timeout = setTimeout(doSync, 2000);
      return () => clearTimeout(timeout);
    }
  }, [user, isHydrating, isOnline, doSync]);

  // Periodic sync every 60 seconds while online
  // Relaxed from 30s since local changes now ask for a push soon after — interval is a safety net.
  // If a push-only run is in flight when the timer ticks, still request doSync so the latch
  // upgrades to 'full' instead of skipping the periodic pull for another 60 seconds.
  useEffect(() => {
    if (!user || !isOnline) return;

    const interval = setInterval(() => {
      if (activeSyncModeRef.current === 'push' || (!isSyncInProgress() && activeSyncModeRef.current === 'none')) {
        void doSync();
      }
    }, 60000);

    return () => clearInterval(interval);
  }, [user, isOnline, doSync]);

  // Update pending count periodically
  useEffect(() => {
    if (!user) {
      setPendingCount(0);
      return;
    }

    const updateCount = async () => {
      try {
        const count = await getPendingSyncCount(user.id);
        if (mountedRef.current) {
          setPendingCount(count);
        }
      } catch (error) {
        console.error('Failed to get pending count:', error);
      }
    };

    updateCount();
    const interval = setInterval(updateCount, 5000);
    return () => clearInterval(interval);
  }, [user]);

  const resetInFlightState = useCallback(() => {
    syncRequestedWhileRunningRef.current = 'none';
    activeSyncTokenRef.current = null;
    activeSyncPromiseRef.current = null;
    activeSyncModeRef.current = 'none';
    queuedFullSyncPromiseRef.current = null;
    if (rerunTimeoutRef.current) {
      clearTimeout(rerunTimeoutRef.current);
      rerunTimeoutRef.current = null;
    }
  }, []);

  // Track mounted state for safe state updates
  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
      resetInFlightState();
      clearSyncState();
    };
  }, [resetInFlightState]);

  // Clear sync state on logout (user → null) or account switch. The hook lives at
  // the App root which never unmounts, so we react to `userId` changing instead.
  useEffect(() => {
    if (!userId) {
      resetInFlightState();
      setIsSyncing(false);
      clearSyncState();
    }
    return () => {
      resetInFlightState();
      if (mountedRef.current) {
        setIsSyncing(false);
      }
    };
  }, [userId, resetInFlightState]);

  // Remove a conflict after resolution
  const removeConflict = useCallback((entityId: string) => {
    setConflicts((prev) => prev.filter((c) => c.entityId !== entityId));
  }, []);

  // The modal also calls this shortly after a choice. A newer conflict for the same note can
  // be on screen by then, so close this one only.
  const dismissConflict = useCallback((conflict: ConflictInfo) => {
    if (!userId) return;
    setConflicts((prev) => prev.filter((c) => c !== conflict));
    dismissStoredConflict(userId, conflict.entityId).catch((error) => {
      console.error('Failed to store the dismissed conflict:', error);
    });
  }, [userId]);

  return {
    isSyncing,
    pendingCount,
    lastResult,
    lastSyncAt,
    conflicts,
    triggerSync: doSync,
    triggerPush: doPush,
    removeConflict,
    dismissConflict,
    offerConflicts,
  };
}

/** Whether two server versions hold the same words in the same state: present, faded or deleted. */
function isSameServerWork(a: NoteConflictServerVersion, b: NoteConflictServerVersion): boolean {
  return a.content_hash === b.content_hash &&
    (a.hard_deleted === true) === (b.hard_deleted === true) &&
    (a.deleted_at === null) === (b.deleted_at === null);
}

/**
 * Resolve a conflict by choosing a version.
 *
 * E2EE-aware: for encrypted notes, pushes encrypted fields (not empty
 * plaintext title/content) and preserves encryption metadata through
 * all resolution paths. The optional `keys` parameter is required for
 * the "both" path on encrypted notes (re-encrypts the copy with a new
 * noteId so AAD is correct). Hard-delete conflicts use a delete-aware
 * path: "local" recreates the note, "server" accepts the deletion,
 * and "both" keeps a copy while letting the original stay deleted.
 *
 * It writes nothing to the server. The choice is queued on top of the server version the
 * reader saw, and the push compares again, so an edit made on another device in the
 * meantime is never replaced.
 *
 * Returns 'changed', with nothing written, when either version has changed since the screen
 * opened: show the newest ones and ask again.
 */
export function resolveConflict(
  userId: string,
  conflict: ConflictInfo,
  choice: 'local' | 'server' | 'both',
  keys?: DerivedKeys
): Promise<'resolved' | 'changed'> {
  return withCrossTabSyncLock(userId, () =>
    resolveConflictWithQueueOwnership(userId, conflict, choice, keys)
  );
}

async function resolveConflictWithQueueOwnership(
  userId: string,
  conflict: ConflictInfo,
  choice: 'local' | 'server' | 'both',
  keys?: DerivedKeys
): Promise<'resolved' | 'changed'> {
  const db = getOfflineDb(userId);

  if (conflict.entityType !== 'note') {
    throw new Error('Only note conflicts are supported');
  }

  const localNote = conflict.localVersion;
  const current = await db.notes.get(conflict.entityId);
  const stored = (await storedConflict(userId, conflict.entityId))?.serverVersion as
    NoteConflictServerVersion | undefined;

  // Resolved in another tab.
  if (!current || (current.syncStatus !== 'conflict' && !stored)) return 'resolved';
  if (current.contentHash !== localNote.contentHash || (stored && !isSameServerWork(stored, conflict.serverVersion))) {
    return 'changed';
  }

  // The stored row can be newer by a pin or its time alone.
  const serverNote: NoteConflictServerVersion = stored ?? conflict.serverVersion;

  const isEncrypted = hasEmptyPlaintextColumns(localNote) && hasRequiredCamelEncryptionFields(localNote);
  const isHardDeletedConflict = serverNote.hard_deleted === true;
  const serverIsEncrypted = isLaunchEncryptedDbNote(serverNote);

  const getOriginalNoteTagLinks = async () =>
    db.noteTags.where('noteId').equals(localNote.id).toArray();

  const clearOriginalQueueEntries = async (includeTagLinks: boolean): Promise<void> => {
    const entryIds = (await db.syncQueue
      .filter((entry) =>
        (entry.entityType === 'note' && entry.entityId === localNote.id) ||
        (includeTagLinks &&
          entry.entityType === 'noteTag' &&
          entry.entityId.startsWith(`${localNote.id}:`))
      )
      .toArray())
      .map((entry) => entry.id)
      .filter((id): id is number => typeof id === 'number');

    if (entryIds.length > 0) {
      await db.syncQueue.bulkDelete(entryIds);
    }
  };

  const clearOriginalNoteWriteQueueEntries = () => clearOriginalQueueEntries(false);
  const clearOriginalNoteAndTagQueueEntries = () => clearOriginalQueueEntries(true);

  const deleteOriginalNoteLocalState = async (): Promise<void> => {
    await db.transaction('rw', [db.notes, db.noteTags, db.syncQueue, db.conflicts], async () => {
      await removeStoredConflict(userId, localNote.id);
      await db.notes.delete(localNote.id);
      await db.noteTags.where('noteId').equals(localNote.id).delete();
      await clearOriginalNoteAndTagQueueEntries();
    });
  };

  const acceptServerVersion = async (): Promise<void> => {
    if (!serverIsEncrypted) {
      throw new Error(`Refusing to keep plaintext server note ${serverNote.id}`);
    }

    // Sent even though the server showed this version: words from here can have landed on
    // it since, when an answer was lost. If another device wrote instead, the push takes
    // that row, because this device has no words of its own left in the note.
    const serverTime = new Date(serverNote.updated_at).getTime();
    await db.transaction('rw', [db.notes, db.syncQueue, db.conflicts], async () => {
      await clearOriginalNoteWriteQueueEntries();
      await removeStoredConflict(userId, localNote.id);
      await db.syncQueue.add(createPendingSyncQueueEntry({
        operation: 'update',
        entityType: 'note',
        entityId: localNote.id,
        payload: {
          title: '',
          content: '',
          pinned: serverNote.pinned,
          deleted_at: serverNote.deleted_at,
          display_updated_at: getDisplayUpdatedAt(serverNote),
          encrypted_payload: serverNote.encrypted_payload,
          encryption_iv: serverNote.encryption_iv,
          encryption_version: serverNote.encryption_version,
          content_hash: serverNote.content_hash,
        },
      }));
      await db.notes.update(localNote.id, {
        title: '',
        content: '',
        pinned: serverNote.pinned,
        deletedAt: serverNote.deleted_at ? new Date(serverNote.deleted_at).getTime() : null,
        updatedAt: new Date(getDisplayUpdatedAt(serverNote)).getTime(),
        localUpdatedAt: serverTime,
        encryptedPayload: serverNote.encrypted_payload,
        encryptionIv: serverNote.encryption_iv,
        encryptionVersion: serverNote.encryption_version,
        contentHash: serverNote.content_hash,
        confirmedContentHash: serverNote.content_hash,
        syncStatus: 'pending',
        lastSyncedAt: serverTime,
        serverUpdatedAt: serverTime,
      });
    });
  };

  // One version as a note of its own. Encrypted again, because the AAD includes the note's
  // id, and with a title within the limit, because no save of a longer one would work.
  // A retry after a failure finds the copy it already made, unless the reader has deleted it.
  const keepAsNewNote = async (
    version: { ciphertext: string; iv: string },
    withKeys: DerivedKeys,
    suffix: string
  ) => {
    const copyId = await newConflictCopyId(userId, localNote.id, version.iv, serverNote);
    if (copyId === null) return;
    const { title, content } = await decryptNote(localNote.id, userId, version, withKeys.encryptionKey);
    const copyTitle = title.slice(0, MAX_NOTE_TITLE_LENGTH - suffix.length).replace(/[\uD800-\uDBFF]$/, '') + suffix;
    await createEncryptedNote(userId, copyTitle, content, withKeys, false, copyId);
  };

  // Persist the unchosen version before touching either original. This uses the
  // existing encrypted copy path and requires no revision-history migration.
  if (!isHardDeletedConflict && choice !== 'both') {
    // Fail closed: choosing a version must never discard an unreadable opposite version.
    if (!keys || !isEncrypted || !serverIsEncrypted) throw new Error('Both encrypted versions must be available');
    const losing = choice === 'local'
      ? { ciphertext: serverNote.encrypted_payload!, iv: serverNote.encryption_iv! }
      : { ciphertext: localNote.encryptedPayload!, iv: localNote.encryptionIv! };
    await keepAsNewNote(losing, keys, ' (conflict copy)');
  }

  switch (choice) {
    case 'local': {
      const localNoteTags = await getOriginalNoteTagLinks();
      if (!isEncrypted) {
        throw new Error(`Refusing to keep plaintext local note ${localNote.id}`);
      }

      const notePayload = {
        title: '',
        content: '',
        pinned: localNote.pinned,
        // Keeping this version keeps its faded state too. A conflict with a soft
        // delete from another device would otherwise leave the server note faded.
        deleted_at: localNote.deletedAt == null ? null : new Date(localNote.deletedAt).toISOString(),
        encrypted_payload: localNote.encryptedPayload,
        encryption_iv: localNote.encryptionIv,
        encryption_version: localNote.encryptionVersion,
        content_hash: localNote.contentHash,
      };

      const queueRecreatedNote = async (): Promise<void> => {
        await db.transaction('rw', [db.notes, db.noteTags, db.syncQueue, db.conflicts], async () => {
          await clearOriginalNoteAndTagQueueEntries();
          await removeStoredConflict(userId, localNote.id);
          await db.syncQueue.add(createPendingSyncQueueEntry({
            operation: 'create',
            entityType: 'note',
            entityId: localNote.id,
            payload: notePayload,
          }));

          for (const noteTag of localNoteTags) {
            await db.syncQueue.add(createPendingSyncQueueEntry({
              operation: 'add_tag',
              entityType: 'noteTag',
              entityId: `${localNote.id}:${noteTag.tagId}`,
              payload: { noteId: localNote.id, tagId: noteTag.tagId },
            }));
          }

          await db.notes.update(localNote.id, {
            syncStatus: 'pending',
            deletedAt: null,
          });

          if (localNoteTags.length > 0) {
            await db.noteTags.where('noteId').equals(localNote.id).modify({
              syncStatus: 'pending',
              lastSyncedAt: null,
            });
          }
        });
      };

      if (isHardDeletedConflict) {
        await queueRecreatedNote();
      } else {
        // Replace every note write that waits, blocked ones too, with the chosen version.
        // The version the reader saw becomes the one this device last saw, so the push
        // raises a conflict only if the server has moved on since.
        const seenAt = new Date(serverNote.updated_at).getTime();
        await db.transaction('rw', [db.notes, db.syncQueue, db.conflicts], async () => {
          await clearOriginalNoteWriteQueueEntries();
          await removeStoredConflict(userId, localNote.id);
          await db.syncQueue.add(createPendingSyncQueueEntry({
            operation: 'update',
            entityType: 'note',
            entityId: localNote.id,
            payload: notePayload,
          }));
          await db.notes.update(localNote.id, {
            pinned: localNote.pinned,
            deletedAt: localNote.deletedAt,
            syncStatus: 'pending',
            lastSyncedAt: seenAt,
            serverUpdatedAt: seenAt,
            confirmedContentHash: serverNote.content_hash ?? null,
          });
        });
      }
      break;
    }

    case 'server': {
      if (isHardDeletedConflict) {
        await deleteOriginalNoteLocalState();
        break;
      }
      await acceptServerVersion();
      break;
    }

    case 'both': {
      if (!isHardDeletedConflict && !serverIsEncrypted) {
        throw new Error(`Refusing to keep plaintext server note ${serverNote.id}`);
      }
      if (!isEncrypted || !keys) {
        throw new Error(`Refusing to copy plaintext local note ${localNote.id}`);
      }

      // Keep both: update local with server version, create new note with local content
      await keepAsNewNote({ ciphertext: localNote.encryptedPayload!, iv: localNote.encryptionIv! }, keys, ' (copy)');

      if (isHardDeletedConflict) {
        await deleteOriginalNoteLocalState();
        break;
      }
      await acceptServerVersion();
      break;
    }
  }

  return 'resolved';
}
