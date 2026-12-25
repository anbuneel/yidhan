/**
 * The three things a reader can do to sync itself: resolve a conflict, pull to refresh,
 * and retry the writes that blocked.
 *
 * All three end the same way — re-read notes and tags from IndexedDB, because the
 * authoritative copy after any of them is the local database, not React state.
 */

import { useCallback, useEffect, useState } from 'react';
import toast from 'react-hot-toast';
import type { DerivedKeys } from '../lib/encryption';
import { resolveConflict, type useSyncEngine } from './useSyncEngine';
import type { NotesSync } from './useNotesSync';
import {
  getBlockedSyncReason,
  retryBlockedSyncEntries,
} from '../services/offlineNotes';
import { describeSyncFailure } from '../utils/syncErrorMessages';

type SyncConflict = ReturnType<typeof useSyncEngine>['conflicts'][number];

export interface UseSyncActionsOptions {
  userId: string | undefined;
  keys: DerivedKeys | null;
  /** The guarded re-read from IndexedDB (useNotesSync). */
  reloadFromStorage: NotesSync['reloadFromStorage'];
  conflicts: SyncConflict[];
  removeConflict: (entityId: string) => void;
  dismissConflict: ReturnType<typeof useSyncEngine>['dismissConflict'];
  offerConflicts: ReturnType<typeof useSyncEngine>['offerConflicts'];
  triggerSync: ReturnType<typeof useSyncEngine>['triggerSync'];
  openNoteId: string | null;
  openNoteIdRef: React.RefObject<string | null>;
  /** Close the editor when conflict resolution leaves its note without a version. */
  onOpenNoteClosed: () => void;
}

export interface SyncActions {
  activeConflict: SyncConflict | null;
  isRetryingBlockedChanges: boolean;
  handleConflictResolve: (choice: 'local' | 'server' | 'both') => Promise<void>;
  handleConflictDismiss: () => void;
  handleRefresh: () => Promise<void>;
  handleRetryBlockedChanges: () => Promise<void>;
}

export function useSyncActions({
  userId,
  keys,
  reloadFromStorage,
  conflicts,
  removeConflict,
  dismissConflict,
  offerConflicts,
  triggerSync,
  openNoteId,
  openNoteIdRef,
  onOpenNoteClosed,
}: UseSyncActionsOptions): SyncActions {
  const [isRetryingBlockedChanges, setIsRetryingBlockedChanges] = useState(false);

  // The first one waiting. Read from the list, not copied, so it goes when the list is
  // cleared at sign-out.
  const activeConflict = conflicts[0] ?? null;

  // Opening a note offers its waiting conflict again.
  useEffect(() => {
    if (openNoteId) void offerConflicts(openNoteId);
  }, [openNoteId, offerConflicts]);

  // Conflict resolution handler. Rethrows a failure, which keeps the screen open for
  // another try.
  const handleConflictResolve = async (choice: 'local' | 'server' | 'both') => {
    if (!activeConflict || !userId) return;
    if (!keys) {
      toast.error('Please unlock your vault before resolving sync conflicts');
      return;
    }

    const conflictToResolve = activeConflict;

    try {
      const outcome = await resolveConflict(userId, conflictToResolve, choice, keys);
      if (outcome === 'changed') {
        removeConflict(conflictToResolve.entityId);
        if (await offerConflicts(conflictToResolve.entityId)) {
          toast('This note changed again. Choose from the newest versions.', { duration: 5000 });
        }
        return;
      }
      removeConflict(conflictToResolve.entityId);
    } catch (error) {
      toast.error('Failed to resolve conflict. Please try again.');
      throw error;
    }

    // The choice is stored here. Send it now rather than at the next 60-second sync.
    void triggerSync();

    // Refresh notes from IndexedDB after conflict resolution. If this reload did not
    // apply, a later one does. A note gone by then is closed by App, with its "no
    // longer here" notice, rather than silently here.
    try {
      const reload = await reloadFromStorage();
      if (reload.status !== 'applied') return;

      const resolvedOriginalMissing = !reload.notes.some(
        (note) => note.id === conflictToResolve.entityId
      );
      if (
        openNoteIdRef.current === conflictToResolve.entityId &&
        resolvedOriginalMissing
      ) {
        onOpenNoteClosed();
      }
    } catch (error) {
      console.error(error);
      toast.error('Resolved. Pull to refresh to see it.');
    }
  };

  const handleConflictDismiss = () => {
    if (activeConflict) dismissConflict(activeConflict);
  };

  // Pull-to-refresh handler - syncs with server first, then rehydrates state
  const handleRefresh = useCallback(async () => {
    if (!userId) return;
    if (!keys) {
      toast.error('Please unlock your vault first');
      return;
    }

    try {
      // Sync with server first (push + pull)
      const { outcome } = await triggerSync();

      // Rehydrate React state from IndexedDB (now has fresh server data). The vault
      // may have locked during the sync: then nothing is shown and nothing is said.
      // A reload superseded or deferred still applies later, so the outcome is shown.
      const reload = await reloadFromStorage();
      if (reload.status === 'ended') return;
      await offerConflicts();

      // Show outcome-specific feedback
      switch (outcome) {
        case 'ok':
          toast.success('Notes refreshed', { duration: 1500 });
          break;
        case 'partial':
          toast('Refreshed, but some changes couldn\u2019t sync', {
            duration: 3000,
            icon: '\u26A0\uFE0F',
          });
          break;
        case 'offline':
          toast('You\u2019re offline. Showing local notes.', {
            duration: 2000,
          });
          break;
        case 'error':
          toast.error('Couldn\u2019t reach server. Showing local notes.', {
            duration: 3000,
          });
          break;
      }
    } catch (error) {
      console.error('Refresh failed:', error);
      toast.error('Failed to refresh notes');
    }
  }, [userId, triggerSync, keys, reloadFromStorage, offerConflicts]);

  const handleRetryBlockedChanges = useCallback(async () => {
    if (!userId || isRetryingBlockedChanges) {
      return;
    }

    setIsRetryingBlockedChanges(true);
    try {
      const retriedCount = await retryBlockedSyncEntries(userId);
      if (retriedCount === 0) {
        return;
      }

      const { outcome } = await triggerSync();

      if (outcome === 'ok') {
        toast.success('Blocked changes sent again', { duration: 2000 });
        return;
      }

      if (outcome === 'offline') {
        toast('Queued blocked changes for the next connection.', {
          duration: 2500,
        });
        return;
      }

      // Say why. A bare "still need attention" is what left blocked changes
      // undiagnosable — the reason is already recorded on the queue entry.
      // The raw Postgres text goes to the console; the toast stays readable.
      const rawReason = await getBlockedSyncReason(userId);
      if (rawReason) console.warn('[sync] blocked entry:', rawReason);
      const reason = describeSyncFailure(rawReason);
      toast(
        reason
          ? `Some changes are still blocked. ${reason}`
          : 'Retried blocked changes, but some still need attention.',
        {
          duration: 6000,
          icon: '\u26A0\uFE0F',
        }
      );
    } catch (error) {
      console.error('Failed to retry blocked changes:', error);
      toast.error('Failed to retry blocked changes');
    } finally {
      setIsRetryingBlockedChanges(false);
    }
  }, [userId, triggerSync, isRetryingBlockedChanges]);


  return {
    activeConflict,
    isRetryingBlockedChanges,
    handleConflictResolve,
    handleConflictDismiss,
    handleRefresh,
    handleRetryBlockedChanges,
  };
}
