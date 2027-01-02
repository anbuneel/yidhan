import { useState, useSyncExternalStore } from 'react';
import { useAuth } from '../contexts/AuthContext';
import { useEncryption } from '../contexts/EncryptionContext';
import { readRecoveryWrap, readVaultMetadata } from '../lib/vaultMetadata';
import {
  getClientVersionStatus,
  isClientOutdated,
  subscribeClientVersion,
} from '../services/schemaVersion';
import { RecoveryKeyKit } from './RecoveryKeyKit';
import { UNREADABLE_RECOVERY_KEY } from './recoveryKeyCopy';

/**
 * Item 26: make or replace the recovery key from Settings, inline, so an open
 * draft is never unmounted. Rendered only while the vault is unlocked.
 */
export function RecoveryKeySettings() {
  const { user } = useAuth();
  const { prepareRecoveryKit, storedVault } = useEncryption();
  const [isOpen, setIsOpen] = useState(false);
  const [saved, setSaved] = useState(false);
  const clientVersion = useSyncExternalStore(subscribeClientVersion, getClientVersionStatus);
  const clientOutdated = isClientOutdated(clientVersion);

  const vaultRead = readVaultMetadata(storedVault);
  const recovery = vaultRead.status === 'valid'
    ? readRecoveryWrap((storedVault as Record<string, unknown>).recoveryWrap)
    : { status: 'absent' as const };
  const hasKey = recovery.status === 'valid';
  // A damaged recovery wrap, or one from a newer app: leave it alone, and say so.
  const isUnreadable = recovery.status === 'unsupported' || recovery.status === 'malformed';

  const textStyle = { fontFamily: 'var(--font-ui)', color: 'var(--color-text-tertiary)' } as const;

  return (
    <div>
      {/* The "Recovery key" heading is the Settings section's. */}
      {isOpen ? (
        <div className="mt-2 p-4" style={{ border: '1px solid var(--glass-border)', borderRadius: 'var(--radius-plain)' }}>
          {hasKey && (
            <p className="text-xs mb-3" style={textStyle}>
              The new key replaces your current one once it is saved.
            </p>
          )}
          <RecoveryKeyKit
            prepare={() => prepareRecoveryKit({ replace: true })}
            onDone={() => { setIsOpen(false); setSaved(true); }}
            onSkip={() => setIsOpen(false)}
            skipLabel="Cancel"
            titleAs="h3"
            accountEmail={user?.email ?? undefined}
          />
        </div>
      ) : (
        <>
          <p className="text-xs mb-2" style={textStyle}>
            {clientOutdated
              ? 'Reload Yidhan to update before making or replacing a recovery key.'
              : saved
                ? 'Recovery key saved.'
                : hasKey
                  ? 'You have a recovery key. It opens your notes if you forget your passphrase.'
                  : isUnreadable ? UNREADABLE_RECOVERY_KEY : 'You don’t have a recovery key. Without one, no one can open your notes if you lose your passphrase.'}
          </p>
          {!clientOutdated && !isUnreadable && vaultRead.status !== 'unsupported' && (
            <button
              type="button"
              onClick={() => { setSaved(false); setIsOpen(true); }}
              className="px-3 py-1.5 rounded-[var(--radius-button)] text-xs font-medium"
              style={{
                fontFamily: 'var(--font-ui)',
                background: 'var(--color-bg-secondary)',
                border: '1px solid var(--glass-border)',
                color: 'var(--color-text-secondary)',
              }}
            >
              {hasKey ? 'Make a new recovery key' : 'Make a recovery key'}
            </button>
          )}
        </>
      )}
    </div>
  );
}
