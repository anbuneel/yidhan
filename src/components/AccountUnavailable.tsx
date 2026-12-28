import { useState } from 'react';
import { useAuth } from '../contexts/AuthContext';
import { useEncryption } from '../contexts/EncryptionContext';
import { AccountNotice } from './AccountNotice';
import { vaultQuietButtonStyle } from './vaultScreenStyles';

/**
 * Item 136: signed in, but the account's encryption fields could not be read and this
 * device holds no copy of them. Shown instead of the setup screen, because a setup here
 * would make a second key for an account that already has one.
 */
export function AccountUnavailable() {
  const { signOut, requestSignOut } = useAuth();
  const { retryVault, lockVault } = useEncryption();
  const [isRetrying, setIsRetrying] = useState(false);

  const handleRetry = async () => {
    setIsRetrying(true);
    await retryVault();
    // On success the gate has already replaced this screen.
    setIsRetrying(false);
  };

  return (
    <AccountNotice
      testId="account-unavailable"
      title="Could not reach your account."
      action="Try again"
      onAction={() => { void handleRetry(); }}
      isBusy={isRetrying}
      footer={
        <>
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
            className="focus-ring py-2 text-xs hover:underline"
            style={vaultQuietButtonStyle}
          >
            Sign out
          </button>
          <p>Signing out removes the notes kept on this device, including any that have not synced.</p>
        </>
      }
    >
      <p>
        Yidhan needs it once on this device before it can unlock your notes. Check your
        connection and try again. Nothing has changed.
      </p>
      <p>
        If it keeps happening, <a href="/support" className="focus-ring underline underline-offset-4">write to us</a>.
      </p>
    </AccountNotice>
  );
}
