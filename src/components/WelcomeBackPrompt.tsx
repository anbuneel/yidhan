import { useRef, useState } from 'react';
import toast from 'react-hot-toast';
import { useAuth } from '../contexts/AuthContext';
import { useModalFocusTrap } from '../hooks/useModalFocusTrap';
import {
  ACCOUNT_DELETION_ALREADY_PROCESSING_MESSAGE,
  isAccountDeletionAlreadyProcessingError,
} from '../services/accountDeletion';

interface WelcomeBackPromptProps {
  daysRemaining: number;
  onStay: () => void;
  onContinue: () => void;
}

export function WelcomeBackPrompt({ daysRemaining, onStay, onContinue }: WelcomeBackPromptProps) {
  const { cancelOffboarding, signOut } = useAuth();
  const [isLoading, setIsLoading] = useState(false);
  const dialogRef = useRef<HTMLDialogElement>(null);
  useModalFocusTrap({ isOpen: true, dialogRef, initialFocusRef: dialogRef });

  const handleStay = async () => {
    setIsLoading(true);
    try {
      const { error } = await cancelOffboarding();
      if (error) {
        toast.error(
          isAccountDeletionAlreadyProcessingError(error)
            ? ACCOUNT_DELETION_ALREADY_PROCESSING_MESSAGE
            : 'Something went wrong. Please try again.'
        );
        return;
      }

      toast.success('Welcome home');
      onStay();
    } finally {
      setIsLoading(false);
    }
  };

  const handleContinue = async () => {
    await signOut();
    onContinue();
  };

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center px-4 modal-backdrop"
    >
      <dialog
        open
        ref={dialogRef}
        tabIndex={-1}
        aria-modal="true"
        aria-labelledby="welcome-back-title"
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
      >
        {/* Content */}
        <div className="p-8 text-center">
          {/* Welcome back header */}
          <h2
            id="welcome-back-title"
            className="text-2xl mb-6"
            style={{
              fontFamily: 'var(--font-display)',
              color: 'var(--color-text-primary)',
            }}
          >
            Welcome back
          </h2>

          {/* Status message */}
          <p
            className="text-sm mb-2"
            style={{
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-text-secondary)',
            }}
          >
            Your account is set to be deleted.
          </p>

          {/* Days remaining */}
          <p
            className="text-sm mb-8"
            style={{
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-text-tertiary)',
            }}
          >
            {daysRemaining <= 0 ? 'Deleted today' : `Deleted in ${daysRemaining} ${daysRemaining === 1 ? 'day' : 'days'}`}, unless you choose Stay.
          </p>

          {/* Action buttons */}
          <div className="flex gap-3">
            <button type="button"
              onClick={handleContinue}
              className="
                flex-1 py-3
                rounded-[var(--radius-button)]
                font-medium
                transition-all duration-200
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
              Continue letting go
            </button>
            <button type="button"
              onClick={handleStay}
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
              {isLoading ? 'Staying...' : 'Stay'}
            </button>
          </div>
        </div>
      </dialog>
    </div>
  );
}
