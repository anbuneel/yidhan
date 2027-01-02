/**
 * A new account is set up straight into the wrapped vault, in one write (item 27).
 *
 * - `prepareAccountSetup` runs at the end of step 1: it makes `K`, wraps it under
 *   the passphrase and keeps everything in memory. Nothing is written yet.
 * - With a passphrase this device made, `commitWithoutRecoveryKey` writes the account
 *   once the writer has shown that they kept the passphrase (`DECISIONS.md`, 2027-01-01).
 * - With a passphrase the writer chose, `prepareRecoveryKit` makes the recovery key, and
 *   the kit's `commit` writes the account once the writer has typed the key back.
 *
 * The write holds `encryption_salt`, a retired legacy key-check, and the whole vault with
 * its key-check and any `recoveryWrap`, as the account's one row in `account_vaults`.
 * Its primary key means a second device can never set the account up again. An
 * interruption before the write leaves an account that is not set up, and the next
 * sign-in starts setup again; after it, the account is complete.
 *
 * The passphrase and the recovery key never leave the device and are never
 * logged or sent to telemetry; only the wraps are written.
 *
 * Loaded with import() from `EncryptionContext`. Never import it statically from
 * app code.
 */

import type { DerivedKeys } from '../lib/encryption';
import { toBase64 } from '../lib/encryption';
import { isGeneratedPassphrase } from '../lib/passphraseGenerator';
import { buildNewVault } from '../lib/vaultKey';
import type { NewVault } from '../lib/vaultKey';
import { unwrapWithRecoveryKey, wrapWithRecoveryKey } from '../lib/recoveryKey';
import { formatRecoveryKey, generateRecoveryKey } from '../lib/recoveryKeyFormat';
import { readVaultMetadata } from '../lib/vaultMetadata';
import type { RecoveryWrapMetadata } from '../lib/vaultMetadata';
import { addReliabilityBreadcrumb, reportReliabilityIssue } from '../utils/reliabilityTelemetry';
import { RecoveryKitError } from './recoveryKit';
import { KdfCancelledError, KdfLoadError } from '../lib/argon2';
import type { PreparedRecoveryKit } from './recoveryKit';
import type { VaultData, VaultRow, VaultStore } from './vaultStore';
import { markMetadataMoved } from './vaultMarker';
import { insertVaultRow } from './vaultWrites';
import { ClientOutdatedError, assertClientCanSendWrite } from './schemaVersion';

/** `EncryptionContext` enforces the policy. Exported here, so the app shell does not carry it. */
export { validatePassphrasePolicy } from '../utils/passphrasePolicy';

/** The first recovery key an account has. */
const FIRST_RECOVERY_VERSION = 1;

export interface PreparedAccountSetup {
  /** The keys the account will open with. Valid until `discard`, or for good once a kit commits. */
  readonly keys: DerivedKeys;
  /**
   * Make a recovery key for step 2. Each call makes a new one and puts the
   * previous one away. Its `commit` is the write that sets the account up.
   */
  prepareRecoveryKit(): PreparedRecoveryKit;
  /**
   * Set the account up with no recovery key. Refused for a passphrase the writer
   * chose: those are easier to forget. The caller has checked that the writer kept
   * the passphrase. Can be retried after a failure.
   */
  commitWithoutRecoveryKey(): Promise<void>;
  /** True once a kit's commit has landed. */
  readonly committed: boolean;
  /**
   * True once a commit has sent its write, landed or not. From then on the server
   * may hold this setup, so the caller must not put it away to start another.
   */
  readonly writeAttempted: boolean;
  /** Zero `K` and the keys, unless a commit landed: then the caller owns the keys. */
  discard(): void;
}

function isOffline(): boolean {
  return typeof navigator !== 'undefined' && navigator.onLine === false;
}

async function requireCurrentClient(userId: string): Promise<void> {
  try {
    await assertClientCanSendWrite(userId);
  } catch (err) {
    if (err instanceof ClientOutdatedError) {
      throw new RecoveryKitError('client-outdated', err.message);
    }
    throw err;
  }
}

/** The account's fields, or null when nothing is set up. Throws a `RecoveryKitError`. */
async function readAccount(store: VaultStore, userId: string): Promise<VaultData | null> {
  const read = await store.read(userId);
  switch (read.status) {
    case 'row':
      return read.row.data;
    case 'none':
      return null;
    case 'failed':
      throw new RecoveryKitError(isOffline() ? 'offline' : 'failed', 'Could not read the account');
    case 'other-account':
      throw new RecoveryKitError('changed', 'The signed-in account changed');
    case 'stray':
      throw new RecoveryKitError('changed', 'The account was set up by an older version');
  }
}

/**
 * Whether `metadata` holds the setup this device wrote. With no recovery wrap sent, one
 * found there is not a difference: another device may have added a key since.
 */
function holdsSetup(
  metadata: Record<string, unknown>,
  built: NewVault,
  recoveryWrap: RecoveryWrapMetadata | null
): boolean {
  if (metadata.encryption_salt !== toBase64(built.legacySalt)) return false;
  const read = readVaultMetadata(metadata.vault);
  return read.status === 'valid'
    && read.vault.wrappedKey === built.vault.wrappedKey
    && read.vault.keyCheck === built.vault.keyCheck
    && (recoveryWrap === null || read.vault.recoveryWrap?.wrappedKey === recoveryWrap.wrappedKey);
}

/** Report without the error's own text when it is ours, and return a `RecoveryKitError`. */
function reportSetupError(message: string, err: unknown): RecoveryKitError | KdfCancelledError {
  // A lock, sign-out or account switch stopped the derivation. Not a failure:
  // nothing to report, and the caller shows nothing.
  if (err instanceof KdfCancelledError) return err;
  // An outdated client is an expected policy gate, not a bug.
  if (err instanceof RecoveryKitError && err.code === 'client-outdated') return err;
  // A key-derivation chunk that did not load while offline is the offline case.
  const code = err instanceof RecoveryKitError
    ? err.code
    : err instanceof KdfLoadError && isOffline() ? 'offline' : 'failed';
  reportReliabilityIssue({
    category: 'vault',
    message,
    level: 'warning',
    data: { source: 'account_setup', code },
  }, err instanceof RecoveryKitError ? undefined : err);
  return err instanceof RecoveryKitError ? err : new RecoveryKitError(code, message);
}

/**
 * Step 1 to step 2: make `K` and wrap it under `passphrase`. One Argon2id run.
 * The caller has checked the passphrase against the policy.
 */
export async function prepareAccountSetup({
  store,
  passphrase,
  userId,
  suggested = false,
}: {
  store: VaultStore;
  passphrase: string;
  userId: string;
  /** The passphrase is one this device made. Only then may the setup go without a recovery key. */
  suggested?: boolean;
}): Promise<PreparedAccountSetup> {
  if (suggested && !isGeneratedPassphrase(passphrase)) {
    throw new Error('Not a passphrase this device made');
  }
  let built: NewVault;
  try {
    await requireCurrentClient(userId);
    built = await buildNewVault({ passphrase, userId });
  } catch (err) {
    throw reportSetupError('Preparing the account setup failed', err);
  }
  const keys: DerivedKeys = built.keys;

  let committed = false;
  /** What the last commit sent, so a write that landed but reported an error is recognised. */
  let sent: { recoveryWrap: RecoveryWrapMetadata | null } | null = null;
  /** Set before the first await, so no recovery key can be made beside a setup without one. */
  let goesWithoutKey = false;
  let discarded = false;
  let currentKit: { discard(): void } | null = null;

  const discard = () => {
    discarded = true;
    currentKit?.discard();
    currentKit = null;
    built.master.fill(0);
    if (!committed) {
      keys.rawEncryptionKey.fill(0);
      keys.rawHashKey.fill(0);
    }
  };

  /** A first recovery wrap, checked to open with its key before it is ever written. */
  const makeRecoveryWrap = async (rk: Uint8Array, master: Uint8Array): Promise<RecoveryWrapMetadata> => {
    const recoveryWrap = await wrapWithRecoveryKey(rk, master, userId, FIRST_RECOVERY_VERSION);
    const reopened = await unwrapWithRecoveryKey(rk, recoveryWrap, userId);
    try {
      if (!reopened || !reopened.every((b, i) => b === master[i])) {
        throw new RecoveryKitError('failed', 'The recovery wrap did not reopen');
      }
    } finally {
      reopened?.fill(0);
    }
    return recoveryWrap;
  };

  /**
   * The one write that sets the account up, with or without a recovery wrap. Can be
   * retried: the same setup is sent again, or found to have landed.
   */
  const writeSetup = async (
    makeWrap: () => Promise<RecoveryWrapMetadata | null>,
    isPutAway: () => boolean
  ): Promise<void> => {
    await requireCurrentClient(userId);
    const before = await readAccount(store, userId);
    // Set up elsewhere (another tab or device) since this page loaded. Never
    // overwrite it: notes may already be written under that key.
    const takenElsewhere = () => new RecoveryKitError('changed', 'The account was set up on another device');
    if (before) {
      // Ours when the last attempt landed and only its confirmation was lost.
      if (!sent || !holdsSetup(before, built, sent.recoveryWrap)) throw takenElsewhere();
    } else {
      const recoveryWrap = sent ? sent.recoveryWrap : await makeWrap();
      if (isPutAway()) throw new RecoveryKitError('failed', 'The setup was put away before saving');

      sent = { recoveryWrap };
      // One write. The vault key-check travels with the vault, and a recovery
      // wrap with both, so the account is never half set up.
      let row: VaultRow | null;
      try {
        row = await insertVaultRow(store, userId, {
          encryption_salt: toBase64(built.legacySalt),
          ...built.retiredLegacyKeyCheck,
          encryption_version: 1,
          vault: recoveryWrap ? { ...built.vault, recoveryWrap } : { ...built.vault },
        });
      } catch {
        throw new RecoveryKitError(isOffline() ? 'offline' : 'failed', 'The server did not accept the write');
      }
      // Refused because a key is already there: another device's, or this one's
      // when the request was sent twice.
      const after = row?.data ?? await readAccount(store, userId);
      if (!after) throw new RecoveryKitError('failed', 'The setup was not persisted');
      if (!holdsSetup(after, built, recoveryWrap)) throw takenElsewhere();
    }

    // The row is stored. The setup has succeeded without this, so it is not waited for.
    void markMetadataMoved(userId);

    if (discarded) {
      // Put away while the write was in flight: the keys are already zeroed.
      // The account is set up on the server; the next sign-in unlocks it.
      throw new RecoveryKitError('failed', 'The setup was put away while saving');
    }

    committed = true;
    built.master.fill(0);
    addReliabilityBreadcrumb({
      category: 'vault',
      message: 'Account set up with a wrapped vault',
      level: 'info',
      data: { source: 'account_setup', recoveryKey: sent?.recoveryWrap ? 'made' : 'none' },
    });
  };

  const commitWithoutRecoveryKey = async () => {
    try {
      if (discarded) throw new RecoveryKitError('failed', 'This setup was already put away');
      if (committed) throw new RecoveryKitError('exists', 'This account is already set up');
      if (!suggested) throw new RecoveryKitError('failed', 'A passphrase the writer chose needs a recovery key');
      // The server may hold a wrap for a key the writer has saved: retry that kit.
      if (sent?.recoveryWrap) throw new RecoveryKitError('failed', 'This setup already sent a recovery key');
      goesWithoutKey = true;
      currentKit?.discard();
      currentKit = null;
      await writeSetup(async () => null, () => discarded);
    } catch (err) {
      throw reportSetupError('Saving the account setup failed', err);
    }
  };

  const prepareRecoveryKit = (): PreparedRecoveryKit => {
    if (discarded) throw new RecoveryKitError('failed', 'This setup was already put away');
    if (committed) throw new RecoveryKitError('exists', 'This account is already set up');
    // A write may have landed unconfirmed: retry that kit, never replace it.
    if (sent || goesWithoutKey) throw new RecoveryKitError('failed', 'This setup already sent its write');
    currentKit?.discard();

    const rk = generateRecoveryKey();
    const displayKey = formatRecoveryKey(rk);
    let kitDone = false;

    const kitDiscard = () => {
      kitDone = true;
      rk.fill(0);
    };

    const commit = async () => {
      if (kitDone || discarded) throw new RecoveryKitError('failed', 'This recovery key was already put away');
      // Copies taken before the first await: `discard` zeroes the originals in
      // place, and a wrap of zeroes must never be written.
      const ownRk = rk.slice();
      const ownMaster = built.master.slice();
      try {
        await writeSetup(
          () => makeRecoveryWrap(ownRk, ownMaster),
          () => kitDone || discarded
        );
        kitDiscard();
        currentKit = null;
      } catch (err) {
        throw reportSetupError('Saving the account setup failed', err);
      } finally {
        ownRk.fill(0);
        ownMaster.fill(0);
      }
    };

    const kit: PreparedRecoveryKit = { displayKey, commit, discard: kitDiscard };
    currentKit = kit;
    return kit;
  };

  return {
    keys,
    prepareRecoveryKit,
    commitWithoutRecoveryKey,
    get committed() { return committed; },
    get writeAttempted() { return sent !== null; },
    discard,
  };
}
