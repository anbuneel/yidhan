import { useAuth } from '../contexts/AuthContext';
import { useEncryption } from '../contexts/EncryptionContext';
import { RecoveryKeyKit } from './RecoveryKeyKit';
import { VaultScreenCard } from './VaultScreenCard';

/**
 * Item 26: make a recovery key, opened from the library's reminder. "Not now" goes back
 * to the library. The reminder stays there until it is dismissed or a key is saved.
 */
export function RecoveryKeyOffer() {
  const { prepareRecoveryKit, dismissRecoveryKeyOffer } = useEncryption();
  const { user } = useAuth();
  return (
    <VaultScreenCard>
      <RecoveryKeyKit
        prepare={prepareRecoveryKit}
        onDone={dismissRecoveryKeyOffer}
        onSkip={dismissRecoveryKeyOffer}
        titleAs="h1"
        accountEmail={user?.email ?? undefined}
      />
    </VaultScreenCard>
  );
}
