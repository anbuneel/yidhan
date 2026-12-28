import { useModalFocusTrap } from '../hooks/useModalFocusTrap';
import { ModalBackdropButton } from './ModalBackdropButton';

export interface UnsentSignOutModalProps {
  isOpen: boolean;
  onCancel: () => void;
  onConfirmSignOut: () => void;
}

/**
 * Warns the reader before a voluntary sign-out discards unsent local changes.
 *
 * Shown only when IndexedDB holds queued writes, blocked changes, unresolved
 * conflicts, or held in-memory edits.
 */
export function UnsentSignOutModal({
  isOpen,
  onCancel,
  onConfirmSignOut,
}: UnsentSignOutModalProps) {
  const dialogRef = useModalFocusTrap({
    isOpen,
    onClose: onCancel,
  });

  if (!isOpen) return null;

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center px-4 modal-backdrop">
      <ModalBackdropButton label="Keep working" onClick={onCancel} />
      <dialog
        open
        ref={dialogRef}
        tabIndex={-1}
        className="relative z-10 w-full max-w-sm shadow-[var(--shadow-lg)] animate-[modal-enter_300ms_ease-out] p-0 border-0"
        style={{
          background: 'var(--color-bg-primary)',
          borderRadius: 'var(--radius-plain)',
          border: '1px solid var(--glass-border)',
          margin: 0,
        }}
        aria-modal="true"
        aria-labelledby="unsent-signout-title"
      >
        <div className="px-6 py-5 border-b" style={{ borderColor: 'var(--glass-border)' }}>
          <h2
            id="unsent-signout-title"
            className="text-xl"
            style={{
              fontFamily: 'var(--font-display)',
              color: 'var(--color-text-primary)',
            }}
          >
            Unsent changes on this device
          </h2>
        </div>

        <div className="px-6 py-5">
          <p
            className="text-sm mb-6"
            style={{
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-text-secondary)',
              lineHeight: 1.6,
            }}
          >
            You have changes that have not synced yet. Signing out removes local notes from this device, and unsent changes will be lost. Export your notes or reload to update first if you want to keep them.
          </p>

          <div className="flex gap-3">
            <button
              type="button"
              onClick={onCancel}
              className="focus-ring flex-1 py-2.5 px-4 rounded-[var(--radius-button)] text-sm font-medium transition-all duration-200"
              style={{
                fontFamily: 'var(--font-ui)',
                background: 'var(--color-cta-bg)',
                color: 'var(--color-cta-text)',
              }}
            >
              Cancel
            </button>
            <button
              type="button"
              onClick={onConfirmSignOut}
              className="focus-ring flex-1 py-2.5 px-4 rounded-[var(--radius-button)] text-sm font-medium transition-all duration-200"
              style={{
                fontFamily: 'var(--font-ui)',
                background: 'transparent',
                color: 'var(--color-destructive)',
                border: '1px solid var(--glass-border)',
              }}
            >
              Sign out anyway
            </button>
          </div>
        </div>
      </dialog>
    </div>
  );
}
