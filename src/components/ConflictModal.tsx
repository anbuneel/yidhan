/**
 * Conflict Modal - "Two Paths"
 *
 * Modal for resolving sync conflicts between local and server versions.
 * Displays both versions side-by-side with clear resolution options.
 */

import { useState, useEffect, useMemo, useRef } from 'react';
import DOMPurify from 'dompurify';
import type { ConflictInfo, NoteConflictServerVersion } from '../services/syncEngine';
import { useModalFocusTrap } from '../hooks/useModalFocusTrap';
import { paragraphs, paragraphChanges, wordCount } from '../utils/conflictPreview';
import { ModalBackdropButton } from './ModalBackdropButton';

interface ConflictModalProps {
  conflict: ConflictInfo | null;
  onResolve: (choice: 'local' | 'server' | 'both') => Promise<void>;
  onDismiss: () => void;
}

/**
 * Safely extract plain text from HTML content using DOMPurify.
 * Strips all HTML tags and returns only text content.
 */
function getPlainTextPreview(html: string, maxLength: number = 200): string {
  // Use DOMPurify with no allowed tags to get plain text
  const plainText = DOMPurify.sanitize(html, { ALLOWED_TAGS: [] });
  if (plainText.length <= maxLength) return plainText;
  return plainText.slice(0, maxLength).trim() + '...';
}

function formatDate(timestamp: number | string) {
  const date = new Date(timestamp);
  return date.toLocaleString(undefined, {
    month: 'short',
    day: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
  });
}

export function ConflictModal({ conflict, onResolve, onDismiss }: ConflictModalProps) {
  const [isResolving, setIsResolving] = useState(false);
  const [resolvedChoice, setResolvedChoice] = useState<'local' | 'server' | 'both' | null>(null);
  // Sync can open this dialog while the reader is typing, so land initial focus
  // on the dialog container rather than an action button (Space/Enter do nothing).
  const modalRef = useRef<HTMLDialogElement>(null);
  useModalFocusTrap({
    isOpen: Boolean(conflict && conflict.entityType === 'note'),
    onClose: isResolving ? undefined : onDismiss,
    dialogRef: modalRef,
    initialFocusRef: modalRef,
  });

  // Reset state when conflict changes
  useEffect(() => {
    // Schedule state reset to avoid synchronous setState in effect
    const timeout = setTimeout(() => {
      setIsResolving(false);
      setResolvedChoice(null);
    }, 0);
    return () => clearTimeout(timeout);
  }, [conflict]);

  // Parsing both versions is the slow part, so do it once per conflict, not per render.
  const diff = useMemo(
    () => conflict?.entityType === 'note'
      ? paragraphChanges(paragraphs(conflict.localVersion.content), paragraphs(conflict.serverVersion.content))
      : { removed: [], added: [] },
    [conflict],
  );

  if (!conflict) return null;

  // Only handle note conflicts (tags use last-write-wins)
  if (conflict.entityType !== 'note') return null;

  const localNote = conflict.localVersion;
  const serverNote: NoteConflictServerVersion = conflict.serverVersion;
  const isHardDeletedConflict = serverNote.hard_deleted === true;
  const isFadedElsewhereConflict = !isHardDeletedConflict && serverNote.deleted_at != null && localNote.deletedAt == null;
  const headerText = isHardDeletedConflict
    ? 'You edited this note here, but it was deleted on another device.'
    : isFadedElsewhereConflict
      ? 'You edited this note here, but it was faded on another device. Choose which version to keep.'
      : 'Choose which version to keep. You can also keep both.';
  const localActionLabel = isHardDeletedConflict ? 'Restore this note' : 'Keep this';
  const localActionAriaLabel = isHardDeletedConflict ? 'Restore local note' : "Keep this device's version";
  const localResolvingLabel = isHardDeletedConflict ? 'Restoring...' : 'Keeping...';
  const serverHeading = isHardDeletedConflict
    ? 'Deleted on another device'
    : serverNote.title || 'Untitled';
  const serverPreview = isHardDeletedConflict
    ? 'Choosing this accepts the deletion and removes the original note from this device.'
    : getPlainTextPreview(serverNote.content);
  const serverActionLabel = isHardDeletedConflict ? 'Accept deletion' : 'Keep this';
  const serverActionAriaLabel = isHardDeletedConflict ? 'Accept note deletion' : "Keep other device's version";
  const serverResolvingLabel = isHardDeletedConflict ? 'Accepting...' : 'Keeping...';
  const bothActionLabel = isHardDeletedConflict
    ? 'Keep a copy instead'
    : 'Keep both as separate notes';
  const bothHelperText = isHardDeletedConflict
    ? 'A copy will be kept here while the deleted original stays gone.'
    : 'One will be saved as a copy';

  const handleResolve = async (choice: 'local' | 'server' | 'both') => {
    setIsResolving(true);
    setResolvedChoice(choice);

    try {
      await onResolve(choice);
      // Small delay to show the resolve animation before closing
      await new Promise((resolve) => setTimeout(resolve, 600));
      onDismiss();
    } catch (error) {
      console.error('Failed to resolve conflict:', error);
      setIsResolving(false);
      setResolvedChoice(null);
    }
  };

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center p-4 modal-backdrop"
    >
      <ModalBackdropButton
        label="Dismiss conflict dialog"
        disabled={isResolving}
        onClick={onDismiss}
      />
      <dialog
        open
        ref={modalRef}
        tabIndex={-1}
        className={`
          relative z-10 w-full max-w-3xl max-h-[90vh] overflow-y-auto
          p-6 md:p-8
          shadow-[var(--shadow-lg)]
          border-0
          ${resolvedChoice ? 'animate-[resolve-glow_600ms_ease-out]' : 'animate-[modal-enter_300ms_ease-out]'}
        `}
        style={{
          background: 'var(--color-bg-primary)',
          borderRadius: 'var(--radius-plain)',
          border: resolvedChoice
            ? '2px solid var(--color-accent)'
            : '1px solid var(--glass-border)',
          margin: 0,
        }}
        aria-modal="true"
        aria-labelledby="conflict-title"
      >
        {/* Header - Zen messaging */}
        <div className="text-center mb-8">
          <h2
            id="conflict-title"
            className="text-2xl md:text-3xl font-normal mb-3"
            style={{
              fontFamily: 'var(--font-display)',
              color: 'var(--color-text-primary)',
            }}
          >
            This note changed on two devices
          </h2>
          <p
            className="text-sm md:text-base"
            style={{
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-text-secondary)',
            }}
          >
            {headerText}
          </p>
        </div>

        {/* Side-by-side comparison */}
        <div className="grid md:grid-cols-2 gap-4 md:gap-6 mb-8">
          {/* Local version */}
          <div
            className="p-4 md:p-5 rounded-lg transition-all duration-200"
            style={{
              background: 'var(--color-bg-secondary)',
              border: resolvedChoice === 'local'
                ? '2px solid var(--color-accent)'
                : '1px solid var(--glass-border)',
              opacity: resolvedChoice && resolvedChoice !== 'local' && resolvedChoice !== 'both' ? 0.5 : 1,
            }}
          >
            <div className="flex items-center justify-between mb-3">
              <span
                className="text-sm"
                style={{ color: 'var(--color-text-secondary)' }}
              >
                This device
              </span>
              <span
                className="text-xs"
                style={{ color: 'var(--color-text-secondary)' }}
              >
                {formatDate(localNote.localUpdatedAt || localNote.updatedAt)}
              </span>
            </div>
            <h3
              className="text-lg font-medium mb-2 line-clamp-2"
              style={{
                fontFamily: 'var(--font-display)',
                color: 'var(--color-text-primary)',
              }}
            >
              {localNote.title || 'Untitled'}
            </h3>
            <p
              className="text-sm line-clamp-4"
              style={{
                fontFamily: 'var(--font-note)',
                color: 'var(--color-text-secondary)',
              }}
            >
              {getPlainTextPreview(localNote.content)}
            </p>
            <p className="mt-2 text-xs text-[var(--color-text-secondary)]">{wordCount(localNote.content)} words</p>
            <button type="button"
              onClick={() => handleResolve('local')}
              disabled={isResolving}
              className="
                mt-4 w-full py-2.5 px-4
                rounded-[var(--radius-button)] text-sm font-medium
                transition-all duration-200
                disabled:opacity-50 disabled:cursor-not-allowed
              "
              style={{
                fontFamily: 'var(--font-ui)',
                background: resolvedChoice === 'local' ? 'var(--color-accent)' : 'transparent',
                color: resolvedChoice === 'local' ? 'var(--color-on-accent)' : 'var(--color-accent-text)',
                border: '1px solid var(--color-accent)',
              }}
              onMouseEnter={(e) => {
                if (!isResolving && resolvedChoice !== 'local') {
                  e.currentTarget.style.background = 'var(--color-accent)';
                  e.currentTarget.style.color = 'var(--color-on-accent)';
                }
              }}
              onMouseLeave={(e) => {
                if (!isResolving && resolvedChoice !== 'local') {
                  e.currentTarget.style.background = 'transparent';
                  e.currentTarget.style.color = 'var(--color-accent-text)';
                }
              }}
              aria-label={localActionAriaLabel}
            >
              {isResolving && resolvedChoice === 'local' ? (
                <span className="flex items-center justify-center gap-2">
                  <span
                    className="size-4 border-2 border-t-transparent rounded-full animate-spin"
                    style={{ borderColor: 'var(--color-on-accent)', borderTopColor: 'transparent' }}
                  />
                  {localResolvingLabel}
                </span>
              ) : (
                localActionLabel
              )}
            </button>
          </div>

          {/* Server version */}
          <div
            className="p-4 md:p-5 rounded-lg transition-all duration-200"
            style={{
              background: 'var(--color-bg-secondary)',
              border: resolvedChoice === 'server'
                ? '2px solid var(--color-accent)'
                : '1px solid var(--glass-border)',
              opacity: resolvedChoice && resolvedChoice !== 'server' && resolvedChoice !== 'both' ? 0.5 : 1,
            }}
          >
            <div className="flex items-center justify-between mb-3">
              <span
                className="text-sm"
                style={{ color: 'var(--color-text-secondary)' }}
              >
                Other device
              </span>
              <span
                className="text-xs"
                style={{ color: 'var(--color-text-secondary)' }}
              >
                {formatDate(serverNote.updated_at)}
              </span>
            </div>
            <h3
              className="text-lg font-medium mb-2 line-clamp-2"
              style={{
                fontFamily: 'var(--font-display)',
                color: 'var(--color-text-primary)',
              }}
            >
              {serverHeading}
            </h3>
            <p
              className="text-sm line-clamp-4"
              style={{
                fontFamily: 'var(--font-note)',
                color: 'var(--color-text-secondary)',
              }}
            >
              {serverPreview}
            </p>
            <p className="mt-2 text-xs text-[var(--color-text-secondary)]">{wordCount(serverNote.content)} words</p>
            <button type="button"
              onClick={() => handleResolve('server')}
              disabled={isResolving}
              className="
                mt-4 w-full py-2.5 px-4
                rounded-[var(--radius-button)] text-sm font-medium
                transition-all duration-200
                disabled:opacity-50 disabled:cursor-not-allowed
              "
              style={{
                fontFamily: 'var(--font-ui)',
                background: resolvedChoice === 'server' ? 'var(--color-accent)' : 'transparent',
                color: resolvedChoice === 'server' ? 'var(--color-on-accent)' : 'var(--color-accent-text)',
                border: '1px solid var(--color-accent)',
              }}
              onMouseEnter={(e) => {
                if (!isResolving && resolvedChoice !== 'server') {
                  e.currentTarget.style.background = 'var(--color-accent)';
                  e.currentTarget.style.color = 'var(--color-on-accent)';
                }
              }}
              onMouseLeave={(e) => {
                if (!isResolving && resolvedChoice !== 'server') {
                  e.currentTarget.style.background = 'transparent';
                  e.currentTarget.style.color = 'var(--color-accent-text)';
                }
              }}
              aria-label={serverActionAriaLabel}
            >
              {isResolving && resolvedChoice === 'server' ? (
                <span className="flex items-center justify-center gap-2">
                  <span
                    className="size-4 border-2 border-t-transparent rounded-full animate-spin"
                    style={{ borderColor: 'var(--color-on-accent)', borderTopColor: 'transparent' }}
                  />
                  {serverResolvingLabel}
                </span>
              ) : (
                serverActionLabel
              )}
            </button>
          </div>
        </div>

        {!isHardDeletedConflict && <details className="mb-6 text-sm text-[var(--color-text-primary)]" open>
          <summary>Paragraph changes</summary>
          {diff.removed.map((line, i) => <p key={'removed-' + i} className="mt-2"><span className="text-[var(--color-text-secondary)]">Other device: </span><del>{line}</del></p>)}
          {diff.added.map((line, i) => <p key={'added-' + i} className="mt-2"><span className="text-[var(--color-text-secondary)]">This device: </span><ins>{line}</ins></p>)}
          {!diff.removed.length && !diff.added.length && <p>The words match; formatting or order may differ.</p>}
          <p className="mt-3 text-[var(--color-text-secondary)]">The other version will remain as a separate copy.</p>
        </details>}
        {/* Keep both option */}
        <div className="text-center">
          <button type="button"
            onClick={() => handleResolve('both')}
            disabled={isResolving}
            className="
              py-3 px-6
              rounded-[var(--radius-button)] text-sm font-medium
              transition-all duration-200
              disabled:opacity-50 disabled:cursor-not-allowed
            "
            style={{
              fontFamily: 'var(--font-ui)',
              color: resolvedChoice === 'both' ? 'var(--color-on-accent)' : 'var(--color-text-secondary)',
              background: resolvedChoice === 'both' ? 'var(--color-accent)' : 'transparent',
              border: '1px solid var(--glass-border)',
            }}
            onMouseEnter={(e) => {
              if (!isResolving && resolvedChoice !== 'both') {
                e.currentTarget.style.borderColor = 'var(--color-text-secondary)';
              }
            }}
            onMouseLeave={(e) => {
              if (!isResolving && resolvedChoice !== 'both') {
                e.currentTarget.style.borderColor = 'var(--glass-border)';
              }
            }}
            aria-label={isHardDeletedConflict ? 'Keep a copy instead of the deleted original' : 'Keep both versions as separate notes'}
          >
            {isResolving && resolvedChoice === 'both' ? (
              <span className="flex items-center justify-center gap-2">
                <span
                  className="size-4 border-2 border-t-transparent rounded-full animate-spin"
                  style={{ borderColor: 'var(--color-on-accent)', borderTopColor: 'transparent' }}
                />
                Creating copy&hellip;
              </span>
            ) : (
              bothActionLabel
            )}
          </button>
          <p
            className="mt-2 text-xs"
            style={{ color: 'var(--color-text-secondary)' }}
          >
            {bothHelperText}
          </p>
          <button
            type="button"
            onClick={onDismiss}
            disabled={isResolving}
            className="mt-4 text-sm transition-colors duration-200 disabled:opacity-50 disabled:cursor-not-allowed"
            style={{
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-text-tertiary)',
              background: 'none',
              border: 'none',
              cursor: isResolving ? 'not-allowed' : 'pointer',
              textDecoration: 'underline',
              textDecorationStyle: 'dotted',
              textUnderlineOffset: '3px',
            }}
          >
            Not now
          </button>
        </div>
      </dialog>
    </div>
  );
}
