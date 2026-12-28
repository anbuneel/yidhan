import { Suspense, useEffect, useState } from 'react';
import { useEncryption } from '../contexts/EncryptionContext';
import { useAuth } from '../contexts/AuthContext';
import { KdfCancelledError } from '../lib/argon2';
import { useVaultSettings } from '../hooks/useVaultSettings';
import { lazyWithRetry } from '../utils/lazyWithRetry';
import { vaultQuietButtonStyle } from './vaultScreenStyles';
import { PasswordInput } from './PasswordInput';

// Item 26. Loaded only when the writer asks for it, to keep the entry chunk small.
const RecoveryKeyUnlockForm = lazyWithRetry(() =>
  import('./RecoveryKeyUnlockForm').then((m) => ({ default: m.RecoveryKeyUnlockForm }))
);

const MAX_FAILED_UNLOCK_ATTEMPTS = 5;


const UNLOCK_LOCKOUT_MS = 60 * 1000;

interface UnlockLockoutState {
  failedAttempts: number;
  lockedUntil: number | null;
}

const DEFAULT_LOCKOUT_STATE: UnlockLockoutState = {
  failedAttempts: 0,
  lockedUntil: null,
};

function lockoutStorageKey(userId: string | null): string | null {
  return userId ? `yidhan-${userId}-vault-unlock-lockout` : null;
}

function readLockoutState(userId: string | null): UnlockLockoutState {
  const storageKey = lockoutStorageKey(userId);
  if (!storageKey) {
    return DEFAULT_LOCKOUT_STATE;
  }

  try {
    const raw = localStorage.getItem(storageKey);
    if (!raw) {
      return DEFAULT_LOCKOUT_STATE;
    }

    const parsed = JSON.parse(raw) as Partial<UnlockLockoutState>;
    const failedAttempts = typeof parsed.failedAttempts === 'number'
      ? Math.max(0, parsed.failedAttempts)
      : 0;
    const lockedUntil = typeof parsed.lockedUntil === 'number'
      ? parsed.lockedUntil
      : null;

    if (lockedUntil !== null && lockedUntil <= Date.now()) {
      localStorage.removeItem(storageKey);
      return DEFAULT_LOCKOUT_STATE;
    }

    return { failedAttempts, lockedUntil };
  } catch {
    return DEFAULT_LOCKOUT_STATE;
  }
}

function persistLockoutState(userId: string | null, state: UnlockLockoutState): void {
  const storageKey = lockoutStorageKey(userId);
  if (!storageKey) {
    return;
  }

  try {
    if (state.failedAttempts === 0 && state.lockedUntil === null) {
      localStorage.removeItem(storageKey);
      return;
    }

    localStorage.setItem(storageKey, JSON.stringify(state));
  } catch {
    // Lockout persistence is hardening only — fall back to in-memory state.
  }
}

function clearLockoutState(userId: string | null): UnlockLockoutState {
  persistLockoutState(userId, DEFAULT_LOCKOUT_STATE);
  return DEFAULT_LOCKOUT_STATE;
}

function recordFailedUnlockAttempt(userId: string | null): UnlockLockoutState {
  const current = readLockoutState(userId);
  const failedAttempts = current.failedAttempts + 1;
  const nextState: UnlockLockoutState = failedAttempts >= MAX_FAILED_UNLOCK_ATTEMPTS
    ? { failedAttempts, lockedUntil: Date.now() + UNLOCK_LOCKOUT_MS }
    : { failedAttempts, lockedUntil: null };
  persistLockoutState(userId, nextState);
  return nextState;
}

export function PassphraseUnlock() {
  const { unlockWithPassphrase, lockVault, storedVault } = useEncryption();
  const { user, signOut, requestSignOut } = useAuth();
  const userId = user?.id ?? null;
  const vaultSettings = useVaultSettings(user?.id ?? null);
  const [passphrase, setPassphrase] = useState('');
  const [error, setError] = useState('');
  const [isSubmitting, setIsSubmitting] = useState(false);
  const [lockoutState, setLockoutState] = useState<UnlockLockoutState>(() => readLockoutState(userId));
  const [lockoutNow, setLockoutNow] = useState(() => Date.now());
  const [useRecoveryKey, setUseRecoveryKey] = useState(false);
  // Only for the wording. The recovery-key option is always offered: this tab's
  // copy can predate a key made on another device, and the form reads the
  // server's vault and says so when there is none.
  const canUseRecoveryKey = (storedVault as { recoveryWrap?: unknown } | null | undefined)?.recoveryWrap != null;
  const isLockedOut = lockoutState.lockedUntil !== null && lockoutState.lockedUntil > lockoutNow;
  const remainingLockoutSeconds = isLockedOut
    ? Math.max(1, Math.ceil((lockoutState.lockedUntil! - lockoutNow) / 1000))
    : 0;

  useEffect(() => {
    setLockoutState(readLockoutState(userId));
    setLockoutNow(Date.now());
  }, [userId]);

  useEffect(() => {
    if (!isLockedOut) {
      return;
    }

    const intervalId = window.setInterval(() => {
      const now = Date.now();
      setLockoutNow(now);

      if (lockoutState.lockedUntil !== null && lockoutState.lockedUntil <= now) {
        setLockoutState(clearLockoutState(userId));
        setError('');
      }
    }, 1000);

    return () => window.clearInterval(intervalId);
  }, [isLockedOut, lockoutState.lockedUntil, userId]);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');

    if (!passphrase) {
      setError('Please enter your passphrase');
      return;
    }

    if (isLockedOut) {
      setError(`Too many incorrect attempts. Try again in ${remainingLockoutSeconds}s.`);
      return;
    }

    setIsSubmitting(true);
    try {
      const success = await unlockWithPassphrase(passphrase);
      if (!success) {
        const nextLockoutState = recordFailedUnlockAttempt(userId);
        setLockoutState(nextLockoutState);
        setLockoutNow(Date.now());
        if (nextLockoutState.lockedUntil !== null) {
          setError(`Too many incorrect attempts. Try again in ${Math.ceil(UNLOCK_LOCKOUT_MS / 1000)}s.`);
        } else {
          const attemptsRemaining = MAX_FAILED_UNLOCK_ATTEMPTS - nextLockoutState.failedAttempts;
          setError(
            `Incorrect passphrase. ${attemptsRemaining} ${
              attemptsRemaining === 1 ? 'attempt' : 'attempts'
            } remaining before a short lockout.`
          );
        }
        setPassphrase('');
      } else {
        setLockoutState(clearLockoutState(userId));
      }
    } catch (err) {
      // A lock, sign-out or account switch ended it. Not a failed attempt.
      if (err instanceof KdfCancelledError) return;
      const message = err instanceof Error ? err.message : 'An error occurred';
      console.error('Passphrase unlock failed:', err);
      setError(`Unlock failed: ${message}`);
    } finally {
      setIsSubmitting(false);
    }
  };

  return (
    <div
      className="min-h-screen flex items-center justify-center p-6"
      style={{ background: 'var(--page-background)' }}
    >
      <div
        className="w-full max-w-md p-8"
        style={{
          background: 'var(--color-bg-secondary)',
          borderRadius: 'var(--radius-plain)',
          border: '1px solid var(--glass-border)',
        }}
      >
        <h1
          className="text-2xl mb-2"
          style={{
            fontFamily: 'var(--font-display)',
            color: 'var(--color-text-primary)',
            fontWeight: 500,
          }}
        >
          Unlock your notes
        </h1>
        <p
          className="mb-6 text-sm"
          style={{ color: 'var(--color-text-secondary)' }}
        >
          {useRecoveryKey
            ? 'Enter your recovery key. You\u2019ll choose a new passphrase next.'
            : canUseRecoveryKey
              ? 'Enter your passphrase, or your recovery key if you\u2019ve forgotten it.'
              : 'Enter your passphrase to decrypt and access your notes. Without a recovery key, a forgotten passphrase cannot be recovered.'}
        </p>

        {useRecoveryKey ? (
          <Suspense fallback={null}>
            <RecoveryKeyUnlockForm onUsePassphrase={() => setUseRecoveryKey(false)} />
          </Suspense>
        ) : (
        <form onSubmit={handleSubmit} className="space-y-4">
          <div>
            <label
              htmlFor="passphrase"
              className="block text-xs mb-1"
              style={{ color: 'var(--color-text-secondary)', fontFamily: 'var(--font-ui)' }}
            >
              Passphrase
            </label>
            <PasswordInput
              id="passphrase"
              revealLabel="passphrase"
              autoComplete="current-password"
              value={passphrase}
              onChange={(e) => setPassphrase(e.target.value)}
              placeholder="Enter your passphrase"
              autoFocus
              className="w-full px-3 py-2 text-sm focus-ring"
              style={{
                background: 'var(--color-bg-primary)',
                color: 'var(--color-text-primary)',
                border: '1px solid var(--color-input-border)',
                borderRadius: 'var(--radius-input)',
                fontFamily: 'var(--font-ui)',
              }}
            />
          </div>

          {/* Remember this browser checkbox.
              Setting is written to localStorage synchronously so that unlockWithPassphrase()
              (which reads isRememberBrowserEnabled() from localStorage) sees the updated value. */}
          <label
            className="flex items-center gap-2 cursor-pointer select-none"
            style={{ color: 'var(--color-text-secondary)' }}
          >
            <input
              type="checkbox"
              checked={vaultSettings.settings.rememberBrowser}
              onChange={(e) => vaultSettings.setRememberBrowser(e.target.checked)}
              style={{ accentColor: 'var(--color-accent)' }}
            />
            <span
              className="text-xs leading-relaxed"
              style={{ fontFamily: 'var(--font-ui)' }}
            >
              Remember this browser
              <span
                className="block text-xs mt-0.5"
                style={{ color: 'var(--color-text-tertiary)' }}
              >
                Only use on personal devices. This stores unlocked vault keys on this device.
              </span>
            </span>
          </label>

          {error && (
            <p role="alert" className="text-xs" style={{ color: 'var(--color-destructive)' }}>
              {error}
            </p>
          )}

          <button
            type="submit"
            disabled={!passphrase || isSubmitting || isLockedOut}
            className="w-full py-2 text-sm transition-opacity"
            style={{
              background: 'var(--color-cta-bg)',
              color: 'var(--color-cta-text)',
              borderRadius: 'var(--radius-button)',
              fontFamily: 'var(--font-ui)',
              fontWeight: 500,
              opacity: passphrase && !isSubmitting && !isLockedOut ? 1 : 0.5,
              cursor: passphrase && !isSubmitting && !isLockedOut ? 'pointer' : 'not-allowed',
              border: 'none',
            }}
          >
            {isSubmitting ? 'Unlocking...' : isLockedOut ? `Locked for ${remainingLockoutSeconds}s` : 'Unlock'}
          </button>

          <button
            type="button"
            onClick={() => { setError(''); setUseRecoveryKey(true); }}
            className="w-full py-2 text-xs hover:underline"
            style={{ ...vaultQuietButtonStyle, color: 'var(--color-text-secondary)' }}
          >
            Use your recovery key
          </button>

          <button
            type="button"
            onClick={() => {
              if (requestSignOut) {
                void requestSignOut(() => lockVault('sign-out'));
              } else {
                lockVault('sign-out');
                void signOut();
              }
            }}
            className="w-full py-2 text-xs hover:underline"
            style={vaultQuietButtonStyle}
          >
            Sign out
          </button>
        </form>
        )}
      </div>
    </div>
  );
}
