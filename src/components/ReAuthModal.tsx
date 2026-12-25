import { useState, useRef } from 'react';
import { useAuth } from '../contexts/AuthContext';
import { useModalFocusTrap } from '../hooks/useModalFocusTrap';
import { ModalBackdropButton } from './ModalBackdropButton';
import { PasswordInput } from './PasswordInput';

interface ReAuthModalProps {
  isOpen: boolean;
  onSuccess: (confirmationToken?: string) => void;
  onCancel: () => void;
  /** Action description shown to user (e.g., "export your data") */
  actionDescription?: string;
  sensitiveAction?: 'account_deletion';
}

/**
 * Re-authentication modal for step-up auth before sensitive actions.
 *
 * For email/password users: prompts for current password.
 * For OAuth users requesting account deletion: sends and verifies an email OTP
 * before minting the same server-side confirmation token.
 *
 * Uses zen-inspired messaging to match Yidhan's aesthetic.
 */
export function ReAuthModal({
  isOpen,
  onSuccess,
  onCancel,
  actionDescription = 'continue',
  sensitiveAction,
}: ReAuthModalProps) {
  const {
    user,
    verifyPassword,
    confirmAccountDeletion,
    startAccountDeletionOtp,
    confirmAccountDeletionOtp,
  } = useAuth();
  const [input, setInput] = useState('');
  const [otpSent, setOtpSent] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [isLoading, setIsLoading] = useState(false);
  const wasOpenRef = useRef(isOpen);
  const inputRef = useRef<HTMLInputElement>(null);

  // Check if user signed up with OAuth (Google, GitHub, etc.)
  const provider = user?.app_metadata?.provider;
  const isOAuthUser =
    provider === 'google' ||
    provider === 'github' ||
    user?.identities?.some((identity) => identity.provider !== 'email');
  const providerLabel = provider === 'google' ? 'Google' : provider === 'github' ? 'GitHub' : 'your sign-in provider';
  const isAccountDeletion = sensitiveAction === 'account_deletion';
  const usesEmailOtp = isAccountDeletion && isOAuthUser;

  if (isOpen !== wasOpenRef.current) {
    wasOpenRef.current = isOpen;
    if (isOpen) {
      setInput('');
      setOtpSent(false);
      setError(null);
      setIsLoading(false);
    }
  }

  const dialogRef = useModalFocusTrap({
    isOpen,
    onClose: isLoading ? undefined : onCancel,
    initialFocusRef: inputRef,
  });

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError(null);

    if (!input.trim()) {
      setError(usesEmailOtp ? 'Please enter the verification code' : 'Please enter your password');
      return;
    }

    setIsLoading(true);

    try {
      if (isAccountDeletion) {
        const result = usesEmailOtp
          ? await confirmAccountDeletionOtp(input.trim())
          : await confirmAccountDeletion(input);
        if (result.success && result.confirmationToken) {
          onSuccess(result.confirmationToken);
        } else {
          setError(result.error ?? "That doesn't seem right. Try again?");
        }
      } else {
        const result = await verifyPassword(input);
        if (result.success) {
          onSuccess();
        } else {
          setError("That doesn't seem right. Try again?");
        }
      }
    } finally {
      setIsLoading(false);
    }
  };

  const handleSendOtp = async () => {
    setError(null);
    setIsLoading(true);

    try {
      const result = await startAccountDeletionOtp();
      if (result.success) {
        setOtpSent(true);
        setInput('');
        setTimeout(() => inputRef.current?.focus(), 100);
      } else {
        setError(result.error ?? 'Could not send verification code');
      }
    } finally {
      setIsLoading(false);
    }
  };

  if (!isOpen) return null;

  // Shared by the code field and the password field; only the password gets a toggle.
  const reauthFieldProps = {
    id: 'reauth-input',
    ref: inputRef,
    value: input,
    onChange: (e: React.ChangeEvent<HTMLInputElement>) => setInput(e.target.value),
    className: 'w-full px-4 py-3 rounded-lg outline-none transition-all duration-200',
    style: {
      fontFamily: 'var(--font-ui)',
      background: 'var(--color-bg-secondary)',
      border: '1px solid var(--color-input-border)',
      color: 'var(--color-text-primary)',
    },
    onFocus: (e: React.FocusEvent<HTMLInputElement>) => {
      e.currentTarget.style.borderColor = 'var(--color-accent)';
    },
    onBlur: (e: React.FocusEvent<HTMLInputElement>) => {
      e.currentTarget.style.borderColor = 'var(--color-input-border)';
    },
  };

  return (
    <div
      className="fixed inset-0 z-[60] flex items-center justify-center px-4 modal-backdrop"
    >
      {/* A cancel during the check would not stop it, so nothing offers one (Escape neither). */}
      <ModalBackdropButton label="Cancel verification" onClick={onCancel} disabled={isLoading} />
      <dialog
        open
        ref={dialogRef}
        tabIndex={-1}
        className="
          relative z-10 w-full max-w-sm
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
        aria-labelledby="reauth-title"
      >
        {/* Header */}
        <div
          className="px-6 py-5 border-b"
          style={{ borderColor: 'var(--glass-border)' }}
        >
          <div className="flex items-center justify-between">
            <h2
              id="reauth-title"
              className="text-xl italic"
              style={{
                fontFamily: 'var(--font-display)',
                color: 'var(--color-text-primary)',
              }}
            >
              Confirm it's you
            </h2>
            <button type="button"
              onClick={onCancel}
              disabled={isLoading}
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
              aria-label="Cancel"
            >
              <svg className="size-5" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M6 18L18 6M6 6l12 12" />
              </svg>
            </button>
          </div>
        </div>

        {/* Content */}
        <form onSubmit={handleSubmit} className="px-6 py-5">
          {/* Message */}
          <p
            className="text-center text-sm mb-5"
            style={{
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-text-secondary)',
              lineHeight: 1.6,
            }}
          >
            Before you {actionDescription}, please confirm it's you.
          </p>

          {usesEmailOtp && (
            <p
              className="text-sm mb-4"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-secondary)',
                lineHeight: 1.6,
              }}
            >
              You signed in with {providerLabel}. We&apos;ll send a one-time code to
              {user?.email ? ` ${user.email}` : ' your account email'} before beginning
              departure.
            </p>
          )}

          {/* Input */}
          {(!usesEmailOtp || otpSent) && (
          <div className="mb-4">
            <label
              htmlFor="reauth-input"
              className="block text-sm mb-2"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-text-secondary)',
              }}
            >
              {usesEmailOtp ? 'Verification code' : 'Your password'}
            </label>
            {usesEmailOtp ? (
              <input
                {...reauthFieldProps}
                type="text"
                placeholder="Enter the code from your email"
                autoComplete="one-time-code"
              />
            ) : (
              <PasswordInput
                {...reauthFieldProps}
                revealLabel="password"
                placeholder="Enter your password"
                autoComplete="current-password"
              />
            )}
          </div>
          )}

          {/* Error message */}
          {error && (
            <p
              role="alert"
              className="mb-4 text-sm text-center"
              style={{ color: 'var(--color-error)' }}
            >
              {error}
            </p>
          )}

          {/* Action buttons */}
          <div className="flex gap-3">
            <button
              type="button"
              onClick={onCancel}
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
            <button
              type={usesEmailOtp && !otpSent ? 'button' : 'submit'}
              onClick={usesEmailOtp && !otpSent ? handleSendOtp : undefined}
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
                background: 'var(--color-cta-bg)',
                color: 'var(--color-cta-text)',
              }}
              onMouseEnter={(e) => {
                if (!isLoading) {
                  e.currentTarget.style.background = 'var(--color-cta-bg-hover)';
                }
              }}
              onMouseLeave={(e) => {
                e.currentTarget.style.background = 'var(--color-cta-bg)';
              }}
            >
              {isLoading ? 'Verifying...' : usesEmailOtp && !otpSent ? 'Send code' : 'Confirm'}
            </button>
          </div>
        </form>
      </dialog>
    </div>
  );
}
