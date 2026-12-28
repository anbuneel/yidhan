/**
 * Bringing work made before signing up into the account.
 *
 * Two paths, and they are not the same: a single draft typed into the landing page
 * hero (`yidhan-demo-content`, plain text), and a whole Practice Space of notes and
 * tags (`yidhan-demo-state`). Both wait for the vault keys, so nothing crosses into
 * the account unencrypted, and both guard against Strict Mode running them twice.
 */

import { useEffect, useRef, type Dispatch, type SetStateAction } from 'react';
import type { UpdateNotes } from './useNotesSync';
import { withNotesFirst } from '../utils/notesFirst';
import toast from 'react-hot-toast';
import type { Tag } from '../types';
import type { DerivedKeys } from '../lib/encryption';
import { DEMO_CONTENT_STORAGE_KEY, hasDemoState } from '../services/demoStorage';
import { forgetLandingDraft } from '../services/landingDraft';
import { createEncryptedNote } from '../services/encryptedNotes';
import { escapeHtml } from '../utils/sanitize';

export interface UseDemoMigrationOptions {
  userId: string | undefined;
  keys: DerivedKeys | null;
  isHydrating: boolean;
  setNotes: UpdateNotes;
  setTags: Dispatch<SetStateAction<Tag[]>>;
  /** Open the note the migration created. */
  onNoteCreated: (noteId: string) => void;
  /** Ask for a sync soon: a change is waiting in the queue. */
  triggerCoalescedSync: () => void;
}

export function useDemoMigration({
  userId,
  keys,
  isHydrating,
  setNotes,
  setTags,
  onNoteCreated,
  triggerCoalescedSync,
}: UseDemoMigrationOptions): void {
  const hasMigratedDemoContent = useRef(false);
  const hasMigratedDemoNotes = useRef(false);

  const onNoteCreatedRef = useRef(onNoteCreated);
  onNoteCreatedRef.current = onNoteCreated;

  // Migrate demo content from landing page to user's first note
  // Dependency: userId (string) instead of user (object) because:
  // 1. Using the full user object would cause unnecessary re-runs on any user property change
  // 2. We only care about identity (userId), not other user metadata
  // 3. String comparison is stable; object reference changes on every auth state update
  useEffect(() => {
    if (!userId) {
      hasMigratedDemoContent.current = false;
      return;
    }
    if (hasMigratedDemoContent.current) return;

    const demoContent = localStorage.getItem(DEMO_CONTENT_STORAGE_KEY);
    if (!demoContent?.trim()) {
      return;
    }

    // Wait for encryption keys before creating note so demo content is encrypted.
    if (!keys) return;

    hasMigratedDemoContent.current = true;

    // The draft is plain text: keep every character, and give Tiptap its paragraphs.
    const htmlContent = `<p>${escapeHtml(demoContent).replace(/\n/g, '</p><p>')}</p>`;
    createEncryptedNote(userId, 'My first note', htmlContent, keys)
      .then((newNote) => {
        triggerCoalescedSync();
        // Clear demo content from localStorage
        localStorage.removeItem(DEMO_CONTENT_STORAGE_KEY);
        // Show toast notification
        toast.success('Your first note has been saved!');
        // Add to notes list
        setNotes((prev) => withNotesFirst(prev, [newNote]));
        // Open the note in editor
        onNoteCreatedRef.current(newNote.id);
      })
      .catch((error: unknown) => {
        console.error('Failed to migrate demo content:', error);
        // Reset flag so user can try again
        hasMigratedDemoContent.current = false;
      });
  }, [userId, keys, setNotes, triggerCoalescedSync]);

  // Migrate demo notes to authenticated user's account
  // IMPORTANT: Must wait for hydration to complete to avoid:
  // 1. needsHydration returning false (skipping server pull)
  // 2. Hydration clearing IndexedDB and losing demo notes
  useEffect(() => {
    // Gate on hydration complete to avoid race conditions
    if (isHydrating) return;
    if (!userId) {
      hasMigratedDemoNotes.current = false;
      return;
    }
    forgetLandingDraft();
    if (hasMigratedDemoNotes.current) return;

    // Wait for encryption keys before migrating so demo notes are encrypted.
    if (!keys) return;

    // Check if user has demo notes to migrate
    if (!hasDemoState()) {
      hasMigratedDemoNotes.current = true;
      return;
    }

    hasMigratedDemoNotes.current = true;

    // Migrate demo data asynchronously
    (async () => {
      try {
        // On demand: most accounts never bring notes over. A chunk that does not load is
        // a failed migration, which keeps the practice notes.
        const { migrateDemoToAccount } = await import('../services/demoMigration');
        const { migratedNotes, newTags, failedCount } = await migrateDemoToAccount(userId, keys);
        if (migratedNotes.length > 0 || newTags.length > 0) triggerCoalescedSync();

        // Update React state with migrated data
        if (newTags.length > 0) {
          setTags((prev) => [...prev, ...newTags].sort((a, b) => a.name.localeCompare(b.name)));
        }
        const count = migratedNotes.length;
        if (count > 0) {
          setNotes((prev) => withNotesFirst(prev, migratedNotes));
          toast.success(
            count === 1 ? 'Your demo note has been migrated!' : `${count} demo notes have been migrated!`
          );
        }
        if (failedCount > 0) {
          toast.error(
            `Practice notes not moved: ${failedCount}. They are still in this browser. Reload to try again.`
          );
        }
      } catch (error) {
        console.error('Failed to migrate demo notes:', error);
        toast.error('Some notes could not be migrated. Please try refreshing.');
        // Don't clear demo state on error so user can retry
        hasMigratedDemoNotes.current = false;
      }
    })();
  }, [userId, isHydrating, keys, setNotes, setTags, triggerCoalescedSync]);
}
