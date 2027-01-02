import { RecoveryKeyOffer } from './RecoveryKeyOffer';
import { RecoveryPassphraseReset } from './RecoveryPassphraseReset';

/**
 * Item 26: the two full-screen recovery gates, behind one lazy import.
 * `reset`: a recovery key opened the vault and a new passphrase is required.
 * Otherwise: make a recovery key, asked for from the library's reminder.
 */
export default function RecoveryScreen({ reset }: { reset: boolean }) {
  return reset ? <RecoveryPassphraseReset /> : <RecoveryKeyOffer />;
}
