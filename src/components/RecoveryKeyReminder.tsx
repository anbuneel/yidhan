import { useState } from 'react';
import { useAuth } from '../contexts/AuthContext';
import { useEncryption } from '../contexts/EncryptionContext';
import { readRecoveryWrap, readVaultMetadata } from '../lib/vaultMetadata';
import { dismissRecoveryReminder, isRecoveryReminderDismissed } from '../utils/recoveryReminder';

/**
 * A quiet line in the library for an account with no recovery key. `App` renders it once
 * the library holds enough notes to be worth protecting, and never beside the update
 * banner. "Not now" ends it for this account in this browser; Settings keeps the way.
 */
export function RecoveryKeyReminder() {
  const { user } = useAuth();
  const { storedVault, openRecoveryKeyOffer } = useEncryption();
  const [dismissedFor, setDismissedFor] = useState<string | null>(null);

  if (!user || dismissedFor === user.id || isRecoveryReminderDismissed(user.id)) return null;
  // Only a readable vault with no wrap at all. A damaged or newer wrap is left alone.
  if (readVaultMetadata(storedVault).status !== 'valid') return null;
  if (readRecoveryWrap((storedVault as Record<string, unknown>).recoveryWrap).status !== 'absent') return null;

  return (
    <section
      aria-label="Recovery key"
      data-testid="recovery-key-reminder"
      className="w-full px-4 py-2.5 flex flex-wrap items-center justify-between gap-3 text-sm"
      style={{
        background: 'var(--color-bg-secondary)',
        borderBottom: '1px solid var(--glass-border)',
        fontFamily: 'var(--font-ui)',
      }}
    >
      <p className="m-0 leading-snug" style={{ color: 'var(--color-text-secondary)' }}>
        If you lose your passphrase, only a recovery key can open your notes. You don’t have one yet.
      </p>
      <div className="flex items-center gap-2 shrink-0">
        <button
          type="button"
          onClick={() => {
            dismissRecoveryReminder(user.id);
            setDismissedFor(user.id);
          }}
          className="focus-ring px-3 py-1.5 rounded-[var(--radius-button)] text-xs font-medium"
          style={{ background: 'transparent', color: 'var(--color-text-secondary)' }}
        >
          Not now
        </button>
        <button
          type="button"
          onClick={openRecoveryKeyOffer}
          className="focus-ring px-3 py-1.5 rounded-[var(--radius-button)] text-xs font-medium"
          style={{
            background: 'transparent',
            border: '1px solid var(--glass-border)',
            color: 'var(--color-text-primary)',
          }}
        >
          Make a recovery key
        </button>
      </div>
    </section>
  );
}
