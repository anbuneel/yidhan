/**
 * The faded view: the notes themselves, their loading state, and the three things that
 * can happen to one.
 *
 * The *count* deliberately lives in the data layer instead, because realtime updates
 * it from another device; this hook owns only what the view shows.
 */

import { useCallback, useEffect, useState } from 'react';
import type { UpdateNotes } from './useNotesSync';
import { withNotesFirst } from '../utils/notesFirst';
import toast from 'react-hot-toast';
import type { Note } from '../types';
import type { DerivedKeys } from '../lib/encryption';
import { fetchDecryptedFadedNotes } from '../services/encryptedNotes';
import {
  fetchFadedNotesOffline,
  restoreNoteOffline,
  permanentDeleteNoteOffline,
} from '../services/offlineNotes';

export interface UseFadedNotesOptions {
  userId: string | undefined;
  keys: DerivedKeys | null;
  /** True while the faded route is showing, which is what triggers the load. */
  isViewingFaded: boolean;
  setNotes: UpdateNotes;
  refreshFadedNotesCount: () => Promise<void>;
  triggerCoalescedSync: () => void;
  /** Opens a note's waiting conflict. False when there is none to show. */
  offerConflicts: (noteId: string) => Promise<boolean>;
}

export interface FadedNotes {
  fadedNotes: Note[];
  fadedNotesLoading: boolean;
  handleRestoreNote: (id: string) => Promise<void>;
  handlePermanentDelete: (id: string) => Promise<void>;
  handleEmptyFadedNotes: () => Promise<void>;
  /** Read the list again behind what is on screen, after a conflict was settled over it. */
  reloadFadedNotes: () => Promise<void>;
}

export function useFadedNotes({
  userId,
  keys,
  isViewingFaded,
  setNotes,
  refreshFadedNotesCount,
  triggerCoalescedSync,
  offerConflicts,
}: UseFadedNotesOptions): FadedNotes {
  const [fadedNotes, setFadedNotes] = useState<Note[]>([]);
  const [fadedNotesLoading, setFadedNotesLoading] = useState(false);

  // The list is per-user; a sign-out must not leave the previous account's notes
  // sitting in memory behind the landing page.
  useEffect(() => {
    if (!userId) setFadedNotes([]);
  }, [userId]);

  // Restore a note from Faded Notes
  const handleRestoreNote = async (id: string) => {
    if (!userId) return;

    try {
      await restoreNoteOffline(userId, id);
      triggerCoalescedSync();
      // Find the note in fadedNotes and move it back
      const restoredNote = fadedNotes.find((n) => n.id === id);
      if (restoredNote) {
        setFadedNotes((prev) => prev.filter((n) => n.id !== id));
        setNotes((prev) => withNotesFirst(prev, [{ ...restoredNote, deletedAt: null }]));
      }
      await refreshFadedNotesCount();
      toast.success('Note restored');
    } catch (error) {
      console.error('Failed to restore note:', error);
      toast.error('Failed to restore note');
    }
  };

  // A note in conflict is not deleted for good: the other device's version would go too.
  // Its conflict opens instead, and the reader can delete the note once they have chosen.
  const askAboutConflict = async (id: string) => {
    if (await offerConflicts(id)) return;
    toast.error('This note changed on two devices. Choose a version before you delete it.');
  };

  // Permanently delete a note
  const handlePermanentDelete = async (id: string) => {
    if (!userId) return;

    try {
      if (!await permanentDeleteNoteOffline(userId, id)) {
        await askAboutConflict(id);
        return;
      }
      triggerCoalescedSync();
      setFadedNotes((prev) => prev.filter((n) => n.id !== id));
      await refreshFadedNotesCount();
      toast.success('Note permanently deleted');
    } catch (error) {
      console.error('Failed to permanently delete note:', error);
      toast.error('Failed to delete note');
    }
  };

  // Empty all faded notes
  const handleEmptyFadedNotes = async () => {
    if (!userId) return;

    try {
      // Each delete is queued, so it reaches a note whose fade has not synced yet. A note
      // restored on another device since this list loaded is no longer faded, and is kept.
      const stillFaded = new Set((await fetchFadedNotesOffline(userId)).map((note) => note.id));
      let firstInConflict: string | undefined;
      let anyQueued = false;
      try {
        for (const { id } of fadedNotes) {
          if (stillFaded.has(id)) {
            if (!await permanentDeleteNoteOffline(userId, id)) {
              firstInConflict ??= id;
              continue;
            }
            anyQueued = true;
          }
          setFadedNotes((prev) => prev.filter((note) => note.id !== id));
        }
      } finally {
        // Also when a delete failed part-way: the ones before it are queued.
        if (anyQueued) triggerCoalescedSync();
      }
      await refreshFadedNotesCount();
      if (firstInConflict !== undefined) {
        await askAboutConflict(firstInConflict);
        return;
      }
      toast.success('All faded notes deleted');
    } catch (error) {
      console.error('Failed to empty faded notes:', error);
      toast.error('Failed to empty faded notes');
    }
  };

  // `/faded` is an address now, so the fetch hangs off being *on* the route rather
  // than off the click that used to be the only way to get there. Direct entry, a
  // refresh, and Back into the view all load the same way.
  const loadFadedNotes = useCallback(async (quietly = false) => {
    if (!userId || !keys) return;
    if (!quietly) setFadedNotesLoading(true);
    try {
      setFadedNotes(await fetchDecryptedFadedNotes(userId, keys));
    } catch (error) {
      console.error('Failed to fetch faded notes:', error);
      toast.error('Failed to load faded notes');
    } finally {
      setFadedNotesLoading(false);
    }
  }, [userId, keys]);

  useEffect(() => {
    if (isViewingFaded) void loadFadedNotes();
  }, [isViewingFaded, loadFadedNotes]);

  return {
    fadedNotes,
    fadedNotesLoading,
    handleRestoreNote,
    handlePermanentDelete,
    handleEmptyFadedNotes,
    reloadFadedNotes: async () => {
      await loadFadedNotes(true);
      await refreshFadedNotesCount();
    },
  };
}
