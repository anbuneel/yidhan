/**
 * Item 26: the recovery kit (design §2.4).
 *
 * - `prepareRecoveryKit` makes a recovery key and, once the writer has confirmed
 *   it, stores `wrap(RK, K)` as `vault.recoveryWrap`.
 * - `recoveryUnlock` opens the vault with a recovery key and verifies the vault
 *   key-check before handing back any key.
 * - `RecoveryReset.setPassphrase` then runs §2.1: a new passphrase wrap, both
 *   versions advanced, the legacy key-check retired, in one write.
 *
 * The recovery key itself never leaves the device. It is not logged, not sent to
 * telemetry and not stored; only the wrap is written.
 *
 * Each write names the revision it read (item 136). When another device wrote
 * first, the database changes nothing and the writer is told.
 *
 * Loaded with import() from `EncryptionContext`. Never import it statically from
 * app code.
 */

import type { DerivedKeys } from '../lib/encryption';
import { copyMasterKey, masterVerifiesVault, rewrapVault } from '../lib/vaultKey';
import { openVaultWithRecoveryKey, unwrapWithRecoveryKey, wrapWithRecoveryKey } from '../lib/recoveryKey';
import { formatRecoveryKey, generateRecoveryKey, parseRecoveryKey } from '../lib/recoveryKeyFormat';
import { readRecoveryWrap, readVaultMetadata } from '../lib/vaultMetadata';
import type { RecoveryWrapMetadata, VaultMetadata } from '../lib/vaultMetadata';
import { addReliabilityBreadcrumb, reportReliabilityIssue } from '../utils/reliabilityTelemetry';
import { migrationInFlight } from './vaultUnlock';
import type { VaultData, VaultRow, VaultStore } from './vaultStore';
import { updateVaultRow } from './vaultWrites';
import { KdfCancelledError, KdfLoadError } from '../lib/argon2';
import { ClientOutdatedError, assertClientCanSendWrite } from './schemaVersion';

/** `EncryptionContext` enforces the policy. Exported here, so the app shell does not carry it. */
export { validatePassphrasePolicy } from '../utils/passphrasePolicy';

/**
 * Why a recovery-kit step did not finish. The UI turns the code into copy.
 *
 * - `offline`: the server could not be reached, and no write was sent. Nothing changed.
 * - `unconfirmed`: a write was sent, now or in an earlier try, and nothing confirmed it.
 *   The server may hold it. Never shown as "nothing changed"; the next try reads first
 *   and recognises it.
 * - `not-ready`: the account has no usable vault yet (the migration has not landed).
 * - `changed`: the vault changed on another device since this one read it.
 * - `exists`: a recovery key exists and the caller did not ask to replace it.
 * - `unreadable`: the stored recovery wrap is damaged or from a newer app. It is never
 *   written over (`docs/reference/client-contract.md`, "Keys"). Nothing changed.
 * - `client-outdated`: this build is below `schema_version.min_web_version`. Reload to update.
 * - `failed`: anything else. Nothing is reported as done.
 */
export type RecoveryKitErrorCode =
  | 'offline'
  | 'unconfirmed'
  | 'not-ready'
  | 'changed'
  | 'exists'
  | 'unreadable'
  | 'client-outdated'
  | 'failed';

export class RecoveryKitError extends Error {
  readonly code: RecoveryKitErrorCode;
  constructor(code: RecoveryKitErrorCode, message: string) {
    super(message);
    this.name = 'RecoveryKitError';
    this.code = code;
  }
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

interface FreshVault {
  row: VaultRow;
  /** `row.data.vault` as stored, with any field this build does not know. */
  raw: Record<string, unknown>;
  vault: VaultMetadata;
}

/** Read the server's current vault for `userId`. Throws a `RecoveryKitError`. */
async function readFreshVault(store: VaultStore, userId: string): Promise<FreshVault> {
  const read = await store.read(userId);
  if (read.status === 'failed') {
    throw new RecoveryKitError(isOffline() ? 'offline' : 'failed', 'Could not read the account');
  }
  if (read.status === 'other-account') {
    throw new RecoveryKitError('changed', 'The signed-in account changed');
  }
  const raw = read.status === 'row' ? read.row.data.vault : undefined;
  const parsed = readVaultMetadata(raw);
  if (read.status !== 'row' || parsed.status !== 'valid') {
    throw new RecoveryKitError('not-ready', 'The account has no usable vault');
  }
  return { row: read.row, raw: raw as Record<string, unknown>, vault: parsed.vault };
}

/**
 * Write over the row `base` came from, and return the vault now stored. When another
 * write came first, `isOurs` decides whether it was this device's own, whose answer
 * was lost. Anything else is `changed`, and is never written over.
 */
async function saveVault(
  store: VaultStore,
  userId: string,
  base: FreshVault,
  data: VaultData,
  isOurs: (vault: VaultMetadata) => boolean
): Promise<VaultMetadata> {
  let row: VaultRow | null;
  try {
    row = await updateVaultRow(store, userId, base.row, data);
  } catch {
    throw new RecoveryKitError(isOffline() ? 'offline' : 'failed', 'The server did not accept the write');
  }
  const stored = row ? readVaultMetadata(row.data.vault) : null;
  const vault = stored?.status === 'valid' ? stored.vault : (await readFreshVault(store, userId)).vault;
  if (!isOurs(vault)) {
    throw new RecoveryKitError('changed', 'Another device changed the vault first');
  }
  return vault;
}

/** The stored recovery wrap, or null when there is none. Throws `unreadable` for any other. */
function storedRecoveryWrap(fresh: FreshVault): RecoveryWrapMetadata | null {
  const stored = readRecoveryWrap(fresh.raw.recoveryWrap);
  if (stored.status === 'valid') return stored.recoveryWrap;
  if (stored.status === 'absent') return null;
  throw new RecoveryKitError('unreadable', 'The stored recovery wrap cannot be read');
}

// ============================================================================
// Making a recovery key
// ============================================================================

export interface PreparedRecoveryKit {
  /** The recovery key, grouped. Shown once; nothing else keeps it. */
  readonly displayKey: string;
  /**
   * Store `wrap(RK, K)`. Resolves only once the server holds the new wrap. Can be
   * retried after a failure; the same key is written.
   */
  commit(): Promise<void>;
  /** Zero the recovery key and `K`. Safe to call more than once. */
  discard(): void;
}

/**
 * Make a recovery key for the unlocked vault.
 *
 * Copies `K` out of `keys` before its first await. Refuses up front, before any
 * key is shown, when the account has no usable vault yet, when `keys` no longer
 * verify it (a lock zeroed them), when the stored recovery wrap cannot be read, or
 * when a recovery key already exists and
 * `replace` is not set: a device with stale metadata must not silently replace a
 * key made elsewhere.
 */
export async function prepareRecoveryKit({
  store,
  keys,
  userId,
  replace = false,
}: {
  store: VaultStore;
  keys: DerivedKeys;
  userId: string;
  replace?: boolean;
}): Promise<PreparedRecoveryKit> {
  const master = copyMasterKey(keys);
  /** The stored wrap this kit replaces, or null. Checked again at commit. */
  let expected: string | null;
  try {
    await requireCurrentClient(userId);
    // An account that has just migrated has its vault only once the migration
    // lands: migrate first, then make the key. A failed migration retries only
    // on the next passphrase unlock, so a key shown now could never be saved.
    if ((await migrationInFlight(userId)) === false) {
      throw new RecoveryKitError('not-ready', 'The migration did not land');
    }
    const fresh = await readFreshVault(store, userId);
    if (!(await masterVerifiesVault(master, fresh.vault, userId))) {
      throw new RecoveryKitError('failed', 'The vault key is no longer available');
    }
    const existing = storedRecoveryWrap(fresh);
    if (existing && !replace) {
      throw new RecoveryKitError('exists', 'A recovery key already exists');
    }
    expected = existing?.wrappedKey ?? null;
  } catch (err) {
    master.fill(0);
    throw reportKitError('Preparing the recovery key failed', 'recovery_kit', err);
  }

  const rk = generateRecoveryKey();
  const displayKey = formatRecoveryKey(rk);
  let done = false;
  /** Every wrap this kit sent, so a landed write reported as an error is recognised. */
  const written = new Set<string>();

  const discard = () => {
    done = true;
    rk.fill(0);
    master.fill(0);
  };

  const commit = async () => {
    if (done) throw new RecoveryKitError('failed', 'This recovery key was already put away');
    // Work on copies taken before the first await: `discard` (an unmount, a lock)
    // zeroes the originals in place, and a wrap of zeroes must never be written.
    const ownRk = rk.slice();
    const ownMaster = master.slice();
    try {
      await requireCurrentClient(userId);
      const fresh = await readFreshVault(store, userId);
      const stored = storedRecoveryWrap(fresh);
      const current = stored?.wrappedKey ?? null;
      if (current !== null && written.has(current)) {
        // An earlier attempt landed and only its confirmation was lost.
        discard();
        return;
      }
      if (current !== expected) {
        throw new RecoveryKitError('changed', 'The recovery key changed on another device');
      }
      if (!(await masterVerifiesVault(ownMaster, fresh.vault, userId))) {
        throw new RecoveryKitError('changed', 'The vault key changed on another device');
      }
      const recoveryVersion = (stored?.recoveryVersion ?? 0) + 1;
      const recoveryWrap = await wrapWithRecoveryKey(ownRk, ownMaster, userId, recoveryVersion);

      // Self-check before writing: the wrap must open with this key to these bytes.
      const reopened = await unwrapWithRecoveryKey(ownRk, recoveryWrap, userId);
      try {
        if (!reopened || !reopened.every((b, i) => b === ownMaster[i])) {
          throw new RecoveryKitError('failed', 'The recovery wrap did not reopen');
        }
      } finally {
        reopened?.fill(0);
      }
      if (done) throw new RecoveryKitError('failed', 'The recovery key was put away before saving');

      written.add(recoveryWrap.wrappedKey);
      await saveVault(
        store,
        userId,
        fresh,
        { ...fresh.row.data, vault: { ...fresh.raw, recoveryWrap } },
        // Any of them holds the key on screen.
        (vault) => vault.recoveryWrap !== undefined && written.has(vault.recoveryWrap.wrappedKey)
      );

      addReliabilityBreadcrumb({
        category: 'vault',
        message: 'Recovery key saved',
        level: 'info',
        data: { source: 'recovery_kit', recoveryVersion },
      });
      discard();
    } catch (err) {
      throw reportKitError('Saving the recovery key failed', 'recovery_kit', err, written.size > 0);
    } finally {
      ownRk.fill(0);
      ownMaster.fill(0);
    }
  };

  return { displayKey, commit, discard };
}

/** Report a failure without the error's own text when it is ours, and return a `RecoveryKitError`. */
function reportKitError(
  message: string,
  source: string,
  err: unknown,
  /** A write went out, in this try or an earlier one, so the server may hold it. */
  writeSent = false
): RecoveryKitError | KdfCancelledError {
  // A lock, sign-out or account switch stopped the derivation. Not a failure:
  // nothing to report, and the caller shows nothing.
  if (err instanceof KdfCancelledError) return err;
  // An outdated client is an expected policy gate, not a bug.
  if (err instanceof RecoveryKitError && err.code === 'client-outdated') return err;
  // A key-derivation chunk that did not load while offline is the offline case.
  const ownCode = err instanceof RecoveryKitError
    ? err.code
    : err instanceof KdfLoadError && isOffline() ? 'offline' : 'failed';
  const code = writeSent && (ownCode === 'offline' || ownCode === 'failed') ? 'unconfirmed' : ownCode;
  reportReliabilityIssue({
    category: 'vault',
    message,
    level: 'warning',
    data: { source, code },
  }, err instanceof RecoveryKitError ? undefined : err);
  return err instanceof RecoveryKitError && err.code === code ? err : new RecoveryKitError(code, message);
}

// ============================================================================
// Unlocking with a recovery key
// ============================================================================

export interface RecoveryReset {
  /**
   * Re-wrap `K` under a new passphrase (§2.1). Resolves once the server holds
   * the new wrap. Throws `RecoveryKitError`; on `changed` the caller must drop
   * the recovery and ask the user to unlock again.
   */
  setPassphrase(passphrase: string): Promise<void>;
  /** Zero this reset's copy of `K`. */
  discard(): void;
}

export type RecoveryUnlockResult =
  | { status: 'ok'; keys: DerivedKeys; reset: RecoveryReset }
  /** Not a recovery key: the wrong length or characters. */
  | { status: 'invalid' }
  /** A well-formed key that does not open this vault. */
  | { status: 'wrong' }
  /** The account has no recovery key to open. */
  | { status: 'unavailable' };

/**
 * Unlock with a recovery key. On `ok` the keys have passed the vault key-check;
 * the caller holds them back until `reset.setPassphrase` succeeds.
 */
export async function recoveryUnlock({
  store,
  recoveryKey,
  userId,
  salt,
  metadata,
}: {
  store: VaultStore;
  recoveryKey: string;
  userId: string;
  /** The legacy `encryption_salt`, decoded. Carried on the keys, as on every unlock. */
  salt: Uint8Array;
  /** The fields this client already holds. Used when the server cannot be read. */
  metadata: Record<string, unknown> | undefined;
}): Promise<RecoveryUnlockResult> {
  const rk = parseRecoveryKey(recoveryKey);
  if (!rk) return { status: 'invalid' };

  try {
    // Prefer the server's current vault: a key made on another device after this
    // tab loaded is only there.
    let vault: VaultMetadata | null = null;
    try {
      vault = (await readFreshVault(store, userId)).vault;
    } catch (err) {
      if (err instanceof RecoveryKitError && err.code === 'changed') throw err;
      const local = readVaultMetadata(metadata?.vault);
      vault = local.status === 'valid' ? local.vault : null;
    }
    if (!vault?.recoveryWrap) return { status: 'unavailable' };

    const keys = await openVaultWithRecoveryKey(rk, vault, userId, salt);
    if (!keys) {
      addReliabilityBreadcrumb({
        category: 'vault',
        message: 'Recovery key did not open the vault',
        level: 'info',
        data: { source: 'recovery_unlock' },
      });
      return { status: 'wrong' };
    }

    addReliabilityBreadcrumb({
      category: 'vault',
      message: 'Vault opened with the recovery key',
      level: 'info',
      data: { source: 'recovery_unlock' },
    });
    return { status: 'ok', keys, reset: createRecoveryReset(store, keys, vault, userId, salt) };
  } finally {
    rk.fill(0);
  }
}

function createRecoveryReset(
  store: VaultStore,
  keys: DerivedKeys,
  unlockedVault: VaultMetadata,
  userId: string,
  legacySalt: Uint8Array
): RecoveryReset {
  const master = copyMasterKey(keys);
  /** The vault the next write is computed from. */
  let base = unlockedVault;
  /** Passphrase wraps this reset wrote, so a landed write reported as an error is recognised. */
  const ownWraps = new Set<string>();
  let discarded = false;

  const setPassphrase = async (passphrase: string) => {
    if (discarded) throw new RecoveryKitError('failed', 'This recovery was already closed');
    // A copy taken before the first await: `discard` (a lock, a sign-out, a user
    // change) zeroes `master` in place, and a wrap of zeroes must never be written.
    const own = master.slice();
    try {
      // Read before deriving, so a retry after a landed-but-unconfirmed write
      // builds on it with one Argon2id run, not two.
      let fresh = await readFreshVault(store, userId);
      if (fresh.vault.wrappedKey !== base.wrappedKey) {
        if (!ownWraps.has(fresh.vault.wrappedKey)) {
          throw new RecoveryKitError('changed', 'The passphrase was changed on another device');
        }
        base = fresh.vault;
      }

      const { vault: next, retiredLegacyKeyCheck } = await rewrapVault({
        passphrase,
        master: own,
        vault: base,
        legacySalt,
        userId,
      });

      // Read again as late as possible: Argon2id ran above, and the write follows.
      fresh = await readFreshVault(store, userId);
      if (fresh.vault.wrappedKey !== base.wrappedKey) {
        throw new RecoveryKitError('changed', 'The passphrase was changed on another device');
      }
      if (discarded) throw new RecoveryKitError('failed', 'The recovery was closed before saving');

      ownWraps.add(next.wrappedKey);
      // One write: the new wrap, both versions advanced, and the legacy
      // key-check retired. The stored recovery wrap is carried over untouched,
      // so whatever happens to this write the recovery key still opens the
      // vault.
      base = await saveVault(
        store,
        userId,
        fresh,
        { ...fresh.row.data, vault: { ...fresh.raw, ...next }, ...retiredLegacyKeyCheck },
        (vault) => vault.wrappedKey === next.wrappedKey
      );
      addReliabilityBreadcrumb({
        category: 'vault',
        message: 'New passphrase set after recovery',
        level: 'info',
        data: { source: 'recovery_reset', wrapVersion: next.wrapVersion },
      });
    } catch (err) {
      throw reportKitError('Setting a new passphrase after recovery failed', 'recovery_reset', err, ownWraps.size > 0);
    } finally {
      own.fill(0);
    }
  };

  return {
    setPassphrase,
    discard: () => {
      discarded = true;
      master.fill(0);
    },
  };
}
