import { useState, useEffect, useRef, useSyncExternalStore } from 'react';
import toast from 'react-hot-toast';
import type { Note, NoteShare } from '../types';
import { toBase64Url } from '../lib/encryption';
import {
  createNoteShare,
  getNoteShare,
  updateNoteShareExpiration,
  revokeNoteShare,
} from '../services/notes';
import {
  ClientOutdatedError,
  getClientVersionStatus,
  isClientOutdated,
  subscribeClientVersion,
} from '../services/schemaVersion';
import { useModalFocusTrap } from '../hooks/useModalFocusTrap';
import { ModalBackdropButton } from './ModalBackdropButton';

interface ShareModalProps {
  isOpen: boolean;
  onClose: () => void;
  note: Note;
  userId: string;
}

type ExpirationOption = 1 | 7 | 30;

const EXPIRATION_OPTIONS: { value: ExpirationOption; label: string }[] = [
  { value: 1, label: '1 day' },
  { value: 7, label: '7 days' },
  { value: 30, label: '30 days' },
];

interface ShareActionBarProps {
  revokeLabel: string;
  isRevoking: boolean;
  onRevoke: () => void;
  onClose: () => void;
}

function ShareActionBar({ revokeLabel, isRevoking, onRevoke, onClose }: ShareActionBarProps) {
  return (
    <div className="flex items-center justify-between pt-2">
      <button type="button"
        onClick={onRevoke}
        disabled={isRevoking}
        className="
          px-4 py-2
          text-sm font-medium
          transition-colors duration-200
          rounded-[var(--radius-button)]
          disabled:opacity-50
          flex items-center gap-2
        "
        style={{
          fontFamily: 'var(--font-ui)',
          color: 'var(--color-destructive)',
        }}
        onMouseEnter={(e) => {
          if (!isRevoking) {
            e.currentTarget.style.background = 'var(--color-error-light)';
          }
        }}
        onMouseLeave={(e) => {
          e.currentTarget.style.background = 'transparent';
        }}
      >
        {isRevoking && (
          <span
            className="size-3 border-2 border-t-transparent rounded-full animate-spin"
            style={{ borderColor: 'var(--color-destructive)', borderTopColor: 'transparent' }}
          />
        )}
        {isRevoking ? 'Stopping...' : revokeLabel}
      </button>
      <button type="button"
        onClick={onClose}
        className="
          px-5 py-2.5
          rounded-[var(--radius-button)]
          text-sm font-medium
          transition-all duration-200
        "
        style={{
          fontFamily: 'var(--font-ui)',
          color: 'var(--color-cta-text)',
          background: 'var(--color-cta-bg)',
        }}
        onMouseEnter={(e) => {
          e.currentTarget.style.background = 'var(--color-cta-bg-hover)';
        }}
        onMouseLeave={(e) => {
          e.currentTarget.style.background = 'var(--color-cta-bg)';
        }}
      >
        Close share dialog
      </button>
    </div>
  );
}

/** Lowercase, hyphenate, truncate to 60 chars — cosmetic URL slug for share links */
function generateSlug(title: string): string {
  return title
    .toLowerCase()
    .replace(/[^a-z0-9\s-]/g, '')
    .trim()
    .replace(/\s+/g, '-')
    .slice(0, 60)
    .replace(/-+$/, ''); // trim trailing hyphens
}

export function ShareModal({ isOpen, onClose, note, userId }: ShareModalProps) {
  const [share, setShare] = useState<NoteShare | null>(null);
  const [shareUrl, setShareUrl] = useState<string | null>(null);
  const [isLoading, setIsLoading] = useState(true);
  const [isCreating, setIsCreating] = useState(false);
  const [isRevoking, setIsRevoking] = useState(false);
  const [selectedExpiration, setSelectedExpiration] = useState<ExpirationOption>(7);
  const [includeSlug, setIncludeSlug] = useState(false);
  const [copied, setCopied] = useState(false);
  const [showPrivacyTip, setShowPrivacyTip] = useState(false);
  const clientVersion = useSyncExternalStore(subscribeClientVersion, getClientVersionStatus);
  const clientOutdated = isClientOutdated(clientVersion);
  const shareContextKeyRef = useRef<string | null>(null);
  const privacyTipRef = useRef<HTMLDivElement>(null);
  const isProcessing = isLoading || isCreating || isRevoking;
  const dialogRef = useModalFocusTrap({
    isOpen,
    onClose: isProcessing ? undefined : onClose,
  });

  const openShareContextKey = isOpen ? note.id : null;
  if (shareContextKeyRef.current !== openShareContextKey) {
    shareContextKeyRef.current = openShareContextKey;
    if (openShareContextKey) {
      setIsLoading(true);
      setCopied(false);
      setShareUrl(null);
      setShare(null);
    }
  }

  // Fetch existing share on modal open
  useEffect(() => {
    if (!isOpen) return;

    let isCurrent = true;
    getNoteShare(note.id)
      .then((existingShare) => {
        if (!isCurrent) return;
        setShare(existingShare);
        if (existingShare?.expiresAt) {
          const daysRemaining = Math.ceil(
            (existingShare.expiresAt.getTime() - Date.now()) / (24 * 60 * 60 * 1000)
          );
          if (daysRemaining <= 1) setSelectedExpiration(1);
          else if (daysRemaining <= 7) setSelectedExpiration(7);
          else setSelectedExpiration(30);
        }
      })
      .catch((error) => {
        if (!isCurrent) return;
        console.error('Failed to check existing share:', error);
        toast.error('Could not load share status');
      })
      .finally(() => {
        if (isCurrent) setIsLoading(false);
      });

    return () => {
      isCurrent = false;
    };
  }, [isOpen, note.id]);

  // Build share URL from token + key
  const buildShareUrl = (token: string, shareKey: Uint8Array) => {
    const slug = includeSlug ? `/${generateSlug(note.title)}` : '';
    return `${window.location.origin}/s/${token}${slug}#k=${toBase64Url(shareKey)}`;
  };

  // Create new share
  const handleCreateShare = async () => {
    setIsCreating(true);
    try {
      const { share: newShare, shareKey } = await createNoteShare(
        note.id,
        userId,
        note,
        selectedExpiration
      );
      setShare(newShare);
      setShareUrl(buildShareUrl(newShare.shareToken, shareKey));
    } catch (error) {
      console.error('Failed to create share:', error);
      toast.error(error instanceof ClientOutdatedError ? error.message : 'Failed to create share link');
    } finally {
      setIsCreating(false);
    }
  };

  // Update expiration
  const handleExpirationChange = async (value: ExpirationOption) => {
    setSelectedExpiration(value);
    if (share) {
      try {
        const updatedShare = await updateNoteShareExpiration(note.id, value);
        setShare(updatedShare);
      } catch (error) {
        console.error('Failed to update expiration:', error);
        toast.error(error instanceof ClientOutdatedError ? error.message : 'Failed to update expiration');
      }
    }
  };

  // Copy link to clipboard
  const handleCopy = async () => {
    if (!shareUrl) return;
    try {
      await navigator.clipboard.writeText(shareUrl);
      setCopied(true);
      toast.success('Link copied to clipboard');
      setTimeout(() => setCopied(false), 2000);
    } catch (error) {
      console.error('Failed to copy share link to clipboard:', error);
      toast.error('Failed to copy link');
    }
  };

  // Revoke share (soft-delete)
  const handleRevoke = async () => {
    setIsRevoking(true);
    try {
      await revokeNoteShare(note.id);
      setShare(null);
      setShareUrl(null);
      toast.success('Sharing stopped. The link no longer works.');
      onClose();
    } catch (error) {
      console.error('Failed to revoke share:', error);
      toast.error('Could not stop sharing. Try again.');
    } finally {
      setIsRevoking(false);
    }
  };

  // Revoke the old link, make a new one, and stay open to show it. The old key is
  // gone, so this is the only way to get a link you can copy again.
  const handleRevokeAndRecreate = async () => {
    setIsRevoking(true);
    try {
      await revokeNoteShare(note.id);
    } catch (error) {
      console.error('Failed to revoke share:', error);
      toast.error('Could not stop sharing. Try again.');
      setIsRevoking(false);
      return;
    }
    setShare(null);
    setShareUrl(null);
    // Disables "Create share link" in the view that shows while this runs.
    setIsCreating(true);
    try {
      const { share: newShare, shareKey } = await createNoteShare(
        note.id,
        userId,
        note,
        selectedExpiration
      );
      setShare(newShare);
      setShareUrl(buildShareUrl(newShare.shareToken, shareKey));
      toast.success('The old link no longer works. Here is the new one.');
    } catch (error) {
      // The old link is revoked either way. The create view is now showing.
      console.error('Failed to create share:', error);
      toast.error('The old link no longer works, but a new one could not be made.');
    } finally {
      setIsCreating(false);
      setIsRevoking(false);
    }
  };

  if (!isOpen) return null;

  // If a share exists but we don't have the URL (reopened modal), the key is gone
  const existingShareNoKey = share && !shareUrl;

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center modal-backdrop"
    >
      <ModalBackdropButton
        label="Close share dialog"
        disabled={isProcessing}
        onClick={onClose}
      />
      <dialog
        open
        ref={dialogRef}
        tabIndex={-1}
        className="
          relative z-10 w-full max-w-[420px] mx-4
          p-8
          shadow-[var(--shadow-lg)]
          animate-[modal-enter_300ms_ease-out]
          border-0
        "
        style={{
          background: 'var(--color-bg-primary)',
          borderRadius: 'var(--radius-plain)',
          border: '1px solid var(--glass-border)',
          margin: 0,
        }}
        aria-modal="true"
        aria-labelledby="share-modal-title"
      >
        {/* Header */}
        <div className="flex items-center justify-between mb-6">
          <h3
            id="share-modal-title"
            className="text-xl font-semibold"
            style={{
              fontFamily: 'var(--font-display)',
              color: 'var(--color-text-primary)',
            }}
          >
            Share as letter
          </h3>
          <button type="button"
            onClick={onClose}
            disabled={isProcessing}
            className="
              size-8
              rounded-full
              flex items-center justify-center
              transition-colors duration-200
              disabled:opacity-50
            "
            style={{ color: 'var(--color-text-tertiary)' }}
            onMouseEnter={(e) => {
              if (!isProcessing) {
                e.currentTarget.style.background = 'var(--color-bg-secondary)';
              }
            }}
            onMouseLeave={(e) => {
              e.currentTarget.style.background = 'transparent';
            }}
            aria-label="Close"
          >
            <svg className="size-5" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M6 18L18 6M6 6l12 12" />
            </svg>
          </button>
        </div>

        {/* Description */}
        <p
          className="mb-6 text-sm"
          style={{
            fontFamily: 'var(--font-ui)',
            color: 'var(--color-text-secondary)',
            lineHeight: 1.6,
          }}
        >
          Anyone with the full link can read this copy. They cannot edit it. The link holds the key, so Yidhan cannot read it. The link stops working when it expires or when you stop sharing.
        </p>

        {clientOutdated && (
          <div
            role="status"
            className="mb-6 p-3 rounded-[var(--radius-button)] text-xs"
            style={{
              background: 'var(--color-bg-secondary)',
              border: '1px solid var(--glass-border)',
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-text-secondary)',
            }}
          >
            Reload Yidhan to update before sharing a new letter. You can still stop sharing existing links.
          </div>
        )}

        {/* Loading state */}
        {isLoading && (
          <div className="flex items-center justify-center py-8">
            <div
              className="size-6 border-2 border-t-transparent rounded-full animate-spin"
              style={{ borderColor: 'var(--color-accent)', borderTopColor: 'transparent' }}
            />
          </div>
        )}

        {/* No share exists - show create form */}
        {!isLoading && !share && (
          <div className="space-y-6">
            {/* Expiration selector */}
            <div>
              <span
                className="block text-sm mb-2"
                style={{
                  fontFamily: 'var(--font-ui)',
                  color: 'var(--color-text-secondary)',
                }}
              >
                Link expires in
              </span>
              <div className="flex gap-2 flex-wrap">
                {EXPIRATION_OPTIONS.map((option) => (
                  <button type="button"
                    key={option.value}
                    onClick={() => setSelectedExpiration(option.value)}
                    className="
                      px-3 py-1.5
                      text-sm
                      rounded-[var(--radius-button)]
                      transition-all duration-200
                    "
                    style={{
                      fontFamily: 'var(--font-ui)',
                      background:
                        selectedExpiration === option.value
                          ? 'var(--color-accent)'
                          : 'var(--color-bg-secondary)',
                      color:
                        selectedExpiration === option.value
                          ? 'var(--color-on-accent)'
                          : 'var(--color-text-primary)',
                      border: '1px solid var(--glass-border)',
                    }}
                  >
                    {option.label}
                  </button>
                ))}
              </div>
            </div>

            {/* Include title slug toggle */}
            <label
              className="flex items-center gap-3 text-sm cursor-pointer"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-secondary)',
              }}
            >
              <input
                type="checkbox"
                checked={includeSlug}
                onChange={(e) => setIncludeSlug(e.target.checked)}
                className="size-4 rounded accent-[var(--color-accent)]"
              />
              Include note title in link
            </label>

            <p
              className="text-xs"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-tertiary)',
                lineHeight: 1.6,
              }}
            >
              Copy the whole link after you create it. The part after #k= is the key, and Yidhan does not keep it. Without that part, no one can open the shared note, and Yidhan cannot show the link again.
            </p>

            {/* Create button */}
            <button type="button"
              onClick={handleCreateShare}
              disabled={isCreating || clientOutdated}
              className="
                w-full
                px-5 py-3
                rounded-[var(--radius-button)]
                text-sm font-medium
                transition-all duration-200
                disabled:opacity-50
                flex items-center justify-center gap-2
              "
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-cta-text)',
                background: 'var(--color-cta-bg)',
              }}
              onMouseEnter={(e) => {
                if (!isCreating) {
                  e.currentTarget.style.background = 'var(--color-cta-bg-hover)';
                }
              }}
              onMouseLeave={(e) => {
                e.currentTarget.style.background = 'var(--color-cta-bg)';
              }}
            >
              {isCreating && (
                <span
                  className="size-4 border-2 border-t-transparent rounded-full animate-spin"
                  style={{ borderColor: 'var(--color-cta-text)', borderTopColor: 'transparent' }}
                />
              )}
              {isCreating ? 'Creating link...' : 'Create share link'}
            </button>
          </div>
        )}

        {/* Share exists with URL (just created) - show link */}
        {!isLoading && share && shareUrl && (
          <div className="space-y-6">
            {/* Share link */}
            <div>
              <div className="flex items-center gap-2 mb-2">
                <label
                  htmlFor="share-url"
                  className="text-sm"
                  style={{
                    fontFamily: 'var(--font-ui)',
                    color: 'var(--color-text-secondary)',
                  }}
                >
                  Share link
                </label>
                {/* Privacy info icon */}
                <div className="relative" ref={privacyTipRef}>
                  <button
                    type="button"
                    onClick={() => setShowPrivacyTip(!showPrivacyTip)}
                    onMouseEnter={() => setShowPrivacyTip(true)}
                    onMouseLeave={() => setShowPrivacyTip(false)}
                    onBlur={() => setShowPrivacyTip(false)}
                    onKeyDown={(e) => {
                      if (e.key === 'Escape' && showPrivacyTip) {
                        e.preventDefault();
                        e.stopPropagation();
                        setShowPrivacyTip(false);
                      }
                    }}
                    className="size-4 rounded-full flex items-center justify-center transition-colors"
                    style={{
                      color: 'var(--color-text-tertiary)',
                    }}
                    aria-label="Privacy information"
                    aria-describedby={showPrivacyTip ? 'share-privacy-tip' : undefined}
                  >
                    <svg className="size-4" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                      <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M13 16h-1v-4h-1m1-4h.01M21 12a9 9 0 11-18 0 9 9 0 0118 0z" />
                    </svg>
                  </button>
                  {showPrivacyTip && (
                    <div
                      id="share-privacy-tip"
                      className="absolute left-0 top-6 z-10 w-64 max-w-[calc(100vw-2rem)] p-3 rounded-lg shadow-[var(--shadow-lg)] text-xs"
                      role="tooltip"
                      style={{
                        background: 'var(--color-bg-tertiary)',
                        border: '1px solid var(--glass-border)',
                        color: 'var(--color-text-secondary)',
                        fontFamily: 'var(--font-ui)',
                      }}
                    >
                      The link shows the note as it was when you made it. Later edits do not appear. The key is the part after #k=. It never reaches Yidhan's server.
                    </div>
                  )}
                </div>
              </div>
              <div
                className="flex items-center gap-2 p-3 rounded-lg"
                style={{
                  background: 'var(--color-bg-secondary)',
                  border: '1px solid var(--glass-border)',
                }}
              >
                <input
                  id="share-url"
                  type="text"
                  value={shareUrl}
                  readOnly
                  className="flex-1 text-sm bg-transparent outline-none truncate"
                  style={{
                    fontFamily: 'var(--font-ui)',
                    color: 'var(--color-text-primary)',
                  }}
                />
                <button type="button"
                  onClick={handleCopy}
                  className="
                    px-3 py-1.5
                    text-sm font-medium
                    rounded-[var(--radius-button)]
                    transition-all duration-200
                    shrink-0
                  "
                  style={{
                    fontFamily: 'var(--font-ui)',
                    background: copied ? 'var(--color-success)' : 'var(--color-cta-bg)',
                    color: 'var(--color-cta-text)',
                  }}
                >
                  {copied ? 'Copied!' : 'Copy'}
                </button>
              </div>
            </div>

            {/* Expiration selector */}
            <div>
              <span
                className="block text-sm mb-2"
                style={{
                  fontFamily: 'var(--font-ui)',
                  color: 'var(--color-text-secondary)',
                }}
              >
                Expires in
              </span>
              <div className="flex gap-2 flex-wrap">
                {EXPIRATION_OPTIONS.map((option) => (
                  <button type="button"
                    key={option.value}
                    disabled={clientOutdated}
                    onClick={() => handleExpirationChange(option.value)}
                    className="
                      px-3 py-1.5
                      text-sm
                      rounded-[var(--radius-button)]
                      transition-all duration-200
                      disabled:opacity-50
                    "
                    style={{
                      fontFamily: 'var(--font-ui)',
                      background:
                        selectedExpiration === option.value
                          ? 'var(--color-accent)'
                          : 'var(--color-bg-secondary)',
                      color:
                        selectedExpiration === option.value
                          ? 'var(--color-on-accent)'
                          : 'var(--color-text-primary)',
                      border: '1px solid var(--glass-border)',
                    }}
                  >
                    {option.label}
                  </button>
                ))}
              </div>
            </div>

            <ShareActionBar
              revokeLabel="Stop sharing"
              isRevoking={isRevoking}
              onRevoke={handleRevoke}
              onClose={onClose}
            />
          </div>
        )}

        {/* Share exists but key is gone (reopened modal) */}
        {!isLoading && existingShareNoKey && (
          <div className="space-y-6">
            <div
              className="p-4 rounded-lg text-sm"
              style={{
                background: 'var(--color-bg-secondary)',
                border: '1px solid var(--glass-border)',
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-secondary)',
                lineHeight: 1.6,
              }}
            >
              This note is already shared. The full link was shown once, when you made it. Yidhan does not keep the key, so it cannot show the link again.
              <br /><br />
              To get a link you can copy, stop sharing and make a new one. The old link will stop working.
            </div>

            {/* Expiration info */}
            {share?.expiresAt && (
              <p
                className="text-sm"
                style={{
                  fontFamily: 'var(--font-ui)',
                  color: 'var(--color-text-tertiary)',
                }}
              >
                Expires: {share.expiresAt.toLocaleDateString()}
              </p>
            )}

            <ShareActionBar
              revokeLabel={clientOutdated ? 'Stop sharing' : 'Stop sharing and make a new link'}
              isRevoking={isRevoking}
              onRevoke={clientOutdated ? handleRevoke : handleRevokeAndRecreate}
              onClose={onClose}
            />
          </div>
        )}
      </dialog>
    </div>
  );
}
