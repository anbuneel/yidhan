import { useState } from 'react';
import toast from 'react-hot-toast';
import { useAuth } from '../contexts/AuthContext';
import { useModalFocusTrap } from '../hooks/useModalFocusTrap';
import { REAUTH_FOR_SENSITIVE_ACTIONS } from '../config/featureFlags';
import { ReAuthModal } from './ReAuthModal';
import {
  describeOmittedNotes,
  describeSplitExport,
  downloadExportFiles,
  downloadMarkdownZip,
  exportAccountDataFiles,
  exportNotesToJSONFiles,
  partitionExportableNotes,
} from '../utils/exportImport';
import { showExportNotice } from '../utils/exportNotice';
import { buildBackupFilename, createEncryptedBackup, MAX_BACKUP_PAYLOAD_SIZE } from '../utils/encryptedBackup';
import { KdfCancelledError } from '../lib/argon2';
import { BackupPassphraseModal } from './BackupPassphraseModal';
import { fetchAllNoteShares } from '../services/notes';
import type { Note, Tag } from '../types';
import { ModalBackdropButton } from './ModalBackdropButton';
import { formatDeletionDate } from '../utils/deletionCopy';

type PendingAction = 'fullBackup' | 'encryptedBackup' | 'letGo' | null;

interface LettingGoModalProps {
  isOpen: boolean;
  onClose: () => void;
  notes: Note[];
  tags: Tag[];
}

export function LettingGoModal({ isOpen, onClose, notes, tags }: LettingGoModalProps) {
  const { initiateOffboarding, signOut, user, isRecentlyReauthed } = useAuth();
  const [isLoading, setIsLoading] = useState(false);
  const [isExportingFull, setIsExportingFull] = useState(false);
  // The encrypted `.yidhan` backup needs a passphrase before anything is written.
  const [showBackupPassphrase, setShowBackupPassphrase] = useState(false);
  const [isSealingBackup, setIsSealingBackup] = useState(false);

  // Re-auth state
  const [showReAuthModal, setShowReAuthModal] = useState(false);
  const [pendingAction, setPendingAction] = useState<PendingAction>(null);
  const dialogRef = useModalFocusTrap({
    isOpen,
    onClose: isLoading ? undefined : onClose,
  });

  /** The next step here deletes the account, so say what a download leaves out. */
  const reportExport = (fileCount: number) => {
    showExportNotice(describeOmittedNotes(partitionExportableNotes(notes).omittedCount));
    showExportNotice(describeSplitExport(fileCount));
  };

  const handleExportJSON = async () => {
    try {
      const files = exportNotesToJSONFiles(notes, tags);
      const date = new Date().toISOString().split('T')[0];
      await downloadExportFiles(files, `yidhan-keepsakes-${date}.json`, 'application/json');
      toast.success('Notes downloaded (JSON)');
      reportExport(files.length);
    } catch (error) {
      console.error('JSON export failed:', error);
      toast.error('Could not save the JSON export');
    }
  };

  const handleExportMarkdown = async () => {
    try {
      await downloadMarkdownZip(notes);
      toast.success('Notes downloaded (Markdown)');
      reportExport(1);
    } catch (error) {
      console.error('Markdown export failed:', error);
      toast.error('Could not save the Markdown export');
    }
  };

  // Initiate full backup - may require re-auth
  const handleExportFullBackup = () => {
    if (!user) return;

    if (REAUTH_FOR_SENSITIVE_ACTIONS && !isRecentlyReauthed()) {
      // Require re-auth first
      setPendingAction('fullBackup');
      setShowReAuthModal(true);
    } else {
      performFullBackup();
    }
  };

  // Actually perform the full backup export
  const performFullBackup = async () => {
    if (!user) return;

    setIsExportingFull(true);
    try {
      // Fetch all share links for the user
      const shareLinks = await fetchAllNoteShares();

      // Prepare profile data
      const profile = {
        displayName: user.user_metadata?.full_name || null,
        email: user.email || '',
      };

      // Generate full account export
      const files = exportAccountDataFiles(notes, tags, shareLinks, profile);
      const now = new Date();
      const date = now.toISOString().split('T')[0];
      const time = now.toTimeString().slice(0, 8).replace(/:/g, ''); // HHMMSS
      await downloadExportFiles(files, `yidhan-full-backup-${date}-${time}.json`, 'application/json');

      toast.success('Full backup saved');
      reportExport(files.length);
    } catch (error) {
      console.error('Failed to export full backup:', error);
      toast.error('Failed to create backup. Please try again.');
    } finally {
      setIsExportingFull(false);
    }
  };

  const handleExportEncryptedBackup = () => {
    if (!user) return;

    if (REAUTH_FOR_SENSITIVE_ACTIONS && !isRecentlyReauthed()) {
      setPendingAction('encryptedBackup');
      setShowReAuthModal(true);
      return;
    }
    setShowBackupPassphrase(true);
  };

  /**
   * Seal a full account export into a `.yidhan` file (item 38).
   *
   * The same payload as the plain JSON backup — notes, tags, pinned state, original
   * timestamps — but encrypted before it reaches the disk, so a backup on a shared
   * machine or a cloud drive is not a plaintext copy of everything the reader wrote.
   */
  const performEncryptedBackup = async (passphrase: string) => {
    if (!user) return;

    setIsSealingBackup(true);
    try {
      const shareLinks = await fetchAllNoteShares();
      const profile = {
        displayName: user.user_metadata?.full_name || null,
        email: user.email || '',
      };

      const payloads = exportAccountDataFiles(notes, tags, shareLinks, profile, MAX_BACKUP_PAYLOAD_SIZE);
      // Every part is sealed before the first is saved, so a failure leaves no half backup.
      const sealed: string[] = [];
      for (const payload of payloads) sealed.push(await createEncryptedBackup(payload, passphrase));
      await downloadExportFiles(sealed, buildBackupFilename(), 'application/octet-stream');

      setShowBackupPassphrase(false);
      toast.success('Encrypted backup saved');
      reportExport(sealed.length);
    } catch (error) {
      // The vault locked while the key was derived. Nothing was saved; say nothing.
      if (error instanceof KdfCancelledError) return;
      console.error('Failed to create encrypted backup:', error);
      toast.error('Failed to create the encrypted backup. Please try again.');
    } finally {
      setIsSealingBackup(false);
    }
  };

  // Initiate account departure - requires re-auth
  const handleLetGo = () => {
    setPendingAction('letGo');
    setShowReAuthModal(true);
  };

  // Actually perform the account departure
  const performLetGo = async (confirmationToken?: string) => {
    if (!confirmationToken) {
      toast.error('Please verify before beginning departure.');
      return;
    }

    setIsLoading(true);
    try {
      const { error } = await initiateOffboarding(confirmationToken);
      if (error) {
        toast.error('Something went wrong. Please try again.');
        return;
      }

      // Show farewell toast
      toast(`Your account will be deleted on ${formatDeletionDate()}. Sign in before then to cancel.`, {
        duration: 5000,
        style: {
          background: 'var(--color-bg-secondary)',
          color: 'var(--color-text-primary)',
          border: '1px solid var(--glass-border)',
        },
      });

      // Sign out and close modal
      onClose();
      await signOut();
    } finally {
      setIsLoading(false);
    }
  };

  // Handle successful re-authentication
  const handleReAuthSuccess = (confirmationToken?: string) => {
    setShowReAuthModal(false);

    // Execute the pending action
    if (pendingAction === 'fullBackup') {
      performFullBackup();
    } else if (pendingAction === 'encryptedBackup') {
      setShowBackupPassphrase(true);
    } else if (pendingAction === 'letGo') {
      performLetGo(confirmationToken);
    }

    setPendingAction(null);
  };

  // Handle re-auth cancellation
  const handleReAuthCancel = () => {
    setShowReAuthModal(false);
    setPendingAction(null);
  };

  if (!isOpen) return null;

  // Determine action description for ReAuthModal
  function getActionDescription(): string {
    switch (pendingAction) {
      case 'fullBackup':
        return 'download your full backup';
      case 'letGo':
        return 'begin your departure';
      default:
        return 'continue';
    }
  }

  return (
    <>
      {/* Re-authentication Modal */}
      <ReAuthModal
        isOpen={showReAuthModal}
        onSuccess={handleReAuthSuccess}
        onCancel={handleReAuthCancel}
        actionDescription={getActionDescription()}
        sensitiveAction={pendingAction === 'letGo' ? 'account_deletion' : undefined}
      />

      {/* Backup passphrase — asked for before a `.yidhan` file is written (item 38) */}
      <BackupPassphraseModal
        mode="create"
        isOpen={showBackupPassphrase}
        isBusy={isSealingBackup}
        onSubmit={(passphrase) => void performEncryptedBackup(passphrase)}
        onCancel={() => setShowBackupPassphrase(false)}
      />

      <div
      className="fixed inset-0 z-50 flex items-center justify-center px-4 modal-backdrop"
    >
      <ModalBackdropButton label="Close letting go dialog" onClick={onClose} disabled={isLoading} />
      <dialog
        open
        ref={dialogRef}
        tabIndex={-1}
        className="
          relative z-10 w-full max-w-md
          shadow-[var(--shadow-lg)]
          animate-[modal-enter_300ms_ease-out]
          p-0 border-0
        "
        style={{
          background: 'var(--color-bg-primary)',
          borderRadius: 'var(--radius-plain)',
          border: '1px solid var(--glass-border)',
          margin: 0,
        }}
        aria-modal="true"
        aria-labelledby="letting-go-title"
      >
        {/* Header */}
        <div
          className="px-8 py-6 border-b"
          style={{ borderColor: 'var(--glass-border)' }}
        >
          <div className="flex items-center justify-between">
            <h2
              id="letting-go-title"
              className="text-2xl italic"
              style={{
                fontFamily: 'var(--font-display)',
                color: 'var(--color-text-primary)',
              }}
            >
              Letting go
            </h2>
            <button type="button"
              onClick={onClose}
              disabled={isLoading}
              aria-label="Close account departure dialog"
              className="
                size-8
                flex items-center justify-center
                rounded-full
                transition-colors duration-200
                disabled:opacity-50
              "
              style={{ color: 'var(--color-text-tertiary)' }}
              onMouseEnter={(e) => {
                e.currentTarget.style.background = 'var(--color-bg-secondary)';
              }}
              onMouseLeave={(e) => {
                e.currentTarget.style.background = 'transparent';
              }}
            >
              <svg className="size-5" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M6 18L18 6M6 6l12 12" />
              </svg>
            </button>
          </div>
        </div>

        {/* Content */}
        <div className="px-8 py-6">
          {/* What happens */}
          <p
            className="text-center text-lg mb-2"
            style={{
              fontFamily: 'var(--font-display)',
              color: 'var(--color-text-primary)',
            }}
          >
            Your account and notes will be deleted on {formatDeletionDate()}.
          </p>

          {/* Explanation */}
          <p
            className="text-center text-sm mb-6"
            style={{
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-text-secondary)',
              lineHeight: 1.6,
            }}
          >
            Until then, you can sign back in and choose "Stay" to cancel. After that date, your account and notes are permanently deleted.
          </p>

          {/* Keepsakes section */}
          <div
            className="p-4 rounded-lg mb-6"
            style={{
              background: 'var(--color-bg-secondary)',
              border: '1px solid var(--glass-border)',
            }}
          >
            <p
              className="text-sm mb-1"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-primary)',
              }}
            >
              Download your notes first{' '}
              <span style={{ color: 'var(--color-text-tertiary)' }}>(optional)</span>
            </p>
            <p
              className="text-xs mb-3"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-tertiary)',
              }}
            >
              Your notes are yours to keep.
            </p>
            <div className="flex gap-2 mb-2">
              <button type="button"
                onClick={handleExportMarkdown}
                className="
                  flex-1 py-2 px-3
                  text-sm
                  rounded-[var(--radius-button)]
                  transition-all duration-200
                "
                style={{
                  fontFamily: 'var(--font-ui)',
                  background: 'var(--color-bg-tertiary)',
                  color: 'var(--color-text-primary)',
                  border: '1px solid var(--glass-border)',
                }}
                onMouseEnter={(e) => {
                  e.currentTarget.style.borderColor = 'var(--color-accent)';
                }}
                onMouseLeave={(e) => {
                  e.currentTarget.style.borderColor = 'var(--glass-border)';
                }}
              >
                Markdown
              </button>
              <button type="button"
                onClick={handleExportJSON}
                className="
                  flex-1 py-2 px-3
                  text-sm
                  rounded-[var(--radius-button)]
                  transition-all duration-200
                "
                style={{
                  fontFamily: 'var(--font-ui)',
                  background: 'var(--color-bg-tertiary)',
                  color: 'var(--color-text-primary)',
                  border: '1px solid var(--glass-border)',
                }}
                onMouseEnter={(e) => {
                  e.currentTarget.style.borderColor = 'var(--color-accent)';
                }}
                onMouseLeave={(e) => {
                  e.currentTarget.style.borderColor = 'var(--glass-border)';
                }}
              >
                JSON
              </button>
            </div>
            <button type="button"
              onClick={handleExportFullBackup}
              disabled={isExportingFull}
              className="
                w-full py-2 px-3
                text-sm
                rounded-[var(--radius-button)]
                transition-all duration-200
                disabled:opacity-50
              "
              style={{
                fontFamily: 'var(--font-ui)',
                background: 'var(--color-cta-bg)',
                color: 'var(--color-cta-text)',
              }}
              onMouseEnter={(e) => {
                if (!isExportingFull) {
                  e.currentTarget.style.background = 'var(--color-cta-bg-hover)';
                }
              }}
              onMouseLeave={(e) => {
                e.currentTarget.style.background = 'var(--color-cta-bg)';
              }}
            >
              {isExportingFull ? 'Preparing...' : 'Full backup'}
            </button>
            <button type="button"
              onClick={handleExportEncryptedBackup}
              disabled={isSealingBackup}
              className="
                w-full mt-2 py-2 px-3
                text-sm
                rounded-[var(--radius-button)]
                transition-all duration-200
                disabled:opacity-50
              "
              style={{
                fontFamily: 'var(--font-ui)',
                background: 'transparent',
                border: '1px solid var(--glass-border)',
                color: 'var(--color-text-primary)',
              }}
              onMouseEnter={(e) => {
                if (!isSealingBackup) {
                  e.currentTarget.style.borderColor = 'var(--color-accent)';
                }
              }}
              onMouseLeave={(e) => {
                e.currentTarget.style.borderColor = 'var(--glass-border)';
              }}
            >
              {isSealingBackup ? 'Encrypting...' : 'Encrypted Backup (.yidhan)'}
            </button>
            <p
              className="mt-2 text-xs"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-tertiary)',
                lineHeight: 1.5,
              }}
            >
              Includes notes, tags, and share metadata. Existing share decryption keys are not included.
            </p>
          </div>

          {/* Action buttons */}
          <div className="flex gap-3">
            <button type="button"
              onClick={onClose}
              disabled={isLoading}
              className="
                flex-1 py-3
                rounded-[var(--radius-button)]
                font-medium
                transition-all duration-200
                disabled:opacity-50
              "
              style={{
                fontFamily: 'var(--font-ui)',
                background: 'transparent',
                color: 'var(--color-text-secondary)',
                border: '1px solid var(--glass-border)',
              }}
              onMouseEnter={(e) => {
                e.currentTarget.style.borderColor = 'var(--color-accent)';
                e.currentTarget.style.color = 'var(--color-text-primary)';
              }}
              onMouseLeave={(e) => {
                e.currentTarget.style.borderColor = 'var(--glass-border)';
                e.currentTarget.style.color = 'var(--color-text-secondary)';
              }}
            >
              Cancel
            </button>
            <button type="button"
              onClick={handleLetGo}
              disabled={isLoading}
              className="
                flex-1 py-3
                rounded-[var(--radius-button)]
                font-medium
                transition-all duration-200
                disabled:opacity-50
              "
              style={{
                fontFamily: 'var(--font-ui)',
                background: 'var(--color-destructive)',
                color: 'var(--color-destructive-text)',
              }}
              onMouseEnter={(e) => {
                if (!isLoading) {
                  e.currentTarget.style.opacity = '0.85';
                }
              }}
              onMouseLeave={(e) => {
                if (!isLoading) {
                  e.currentTarget.style.opacity = '1';
                }
              }}
            >
              {isLoading ? 'Letting go...' : 'Let go'}
            </button>
          </div>
        </div>
      </dialog>
    </div>
    </>
  );
}
