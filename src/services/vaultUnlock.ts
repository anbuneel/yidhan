/**
 * Item 24: passphrase unlock through the wrapped master key, and the migration
 * to it (design §3.1–§3.3).
 *
 * Loaded with import() from `EncryptionContext` on a passphrase unlock, so it
 * stays out of the entry chunk. Never import this module statically from app code.
 */

import { KEY_CHECK_VERSION, createKeyCheck, deriveKeys, verifyKeyCheck } from '../lib/encryption';
import type { DerivedKeys, KeyCheckVersion } from '../lib/encryption';
import { buildMigratedVault, copyMasterKey, unlockVault } from '../lib/vaultKey';
import { KdfCancelledError } from '../lib/argon2';
import { parseKeyCheckVersion, readRecoveryWrap, readVaultMetadata } from '../lib/vaultMetadata';
import type { VaultStore } from './vaultStore';
import { markMetadataMoved } from './vaultMarker';
import { updateVaultRow } from './vaultWrites';
import { isClientOutdated, refreshClientVersion } from './schemaVersion';

export { selectKeyCheck } from '../lib/vaultMetadata';
import {
  addReliabilityBreadcrumb,
  reportReliabilityIssue,
} from '../utils/reliabilityTelemetry';

function waitForIdle(): Promise<void> {
  return new Promise((resolve) => {
    if (typeof window !== 'undefined' && typeof window.requestIdleCallback === 'function') {
      window.requestIdleCallback(() => resolve(), { timeout: 2000 });
    } else {
      setTimeout(resolve, 0);
    }
  });
}

export interface MigrationOptions {
  store: VaultStore;
  userId: string;
  passphrase: string;
  /** 64 bytes of `K`, copied before the unlock committed. Zeroed when done. */
  master: Uint8Array;
  legacySalt: Uint8Array;
  legacyKeyCheck: { keyCheck: string; keyCheckIv: string; keyCheckVersion: KeyCheckVersion };
}

/**
 * Item 24: wrap the existing key under a passphrase-derived KEK and store it as
 * the row's `vault` (design §3.1).
 *
 * Runs after the unlock has committed and never affects it. One write carries the
 * whole vault object, so an interruption at any point leaves either no vault
 * (retried on the next passphrase unlock) or a complete one (§3.2). The legacy
 * fields are carried over as they are.
 */
async function migrateToWrappedKey({
  store,
  userId,
  passphrase,
  master,
  legacySalt,
  legacyKeyCheck,
}: MigrationOptions): Promise<boolean> {
  try {
    // The KEK derivation is a full Argon2id run, in a worker where one is
    // available. Let the unlocked library paint first either way.
    await waitForIdle();

    // Skip background vault migration silently on an outdated client.
    if (isClientOutdated() || isClientOutdated(await refreshClientVersion(userId))) {
      return false;
    }

    const vault = await buildMigratedVault({ passphrase, master, legacySalt, userId, legacyKeyCheck });

    if (isClientOutdated() || isClientOutdated(await refreshClientVersion(userId))) {
      return false;
    }

    // Twice at most: a legacy key-check upgrade can be written between the read and
    // the write. The second read shows it, and there is still no vault to overwrite.
    for (let attempt = 0; ; attempt++) {
      const current = await store.read(userId);
      if (current.status === 'other-account') {
        // A vault written into another account would not unwrap there (the AAD
        // binds the user id).
        addReliabilityBreadcrumb({
          category: 'vault',
          message: 'Vault migration skipped: session changed',
          level: 'info',
          data: { source: 'vault_migration' },
        });
        return false;
      }
      if (current.status !== 'row') {
        throw new Error('Could not read the vault row before migrating');
      }
      if (readVaultMetadata(current.row.data.vault).status !== 'absent') {
        // Another device migrated meanwhile. It wrapped the same K.
        addReliabilityBreadcrumb({
          category: 'vault',
          message: 'Vault migration skipped: vault already present',
          level: 'info',
          data: { source: 'vault_migration' },
        });
        return true;
      }
      // §3.1 step 4: the row that comes back is the stored one.
      if (await updateVaultRow(store, userId, current.row, { ...current.row.data, vault })) break;
      if (attempt > 0) throw new Error('The vault row kept changing while migrating');
    }

    addReliabilityBreadcrumb({
      category: 'vault',
      message: 'Vault migrated to wrapped master key',
      level: 'info',
      data: { source: 'vault_migration' },
    });
    return true;
  } catch (err) {
    // A lock or sign-out stopped the KEK derivation. The next unlock retries.
    if (err instanceof KdfCancelledError) return false;
    reportReliabilityIssue({
      category: 'vault',
      message: 'Vault migration to wrapped master key failed',
      level: 'warning',
      data: { source: 'vault_migration' },
    }, err);
    return false;
  } finally {
    master.fill(0);
  }
}

/**
 * Rewrite a v1-format legacy key-check in the current format. Reports, never throws.
 * Another write in between changes nothing: the next unlock tries again.
 */
export async function upgradeLegacyKeyCheck(
  store: VaultStore,
  userId: string,
  encryptionKey: CryptoKey,
  source: string
): Promise<void> {
  try {
    // Skip background key-check upgrade silently on an outdated client.
    if (isClientOutdated() || isClientOutdated(await refreshClientVersion(userId))) {
      return;
    }
    const current = await store.read(userId);
    if (current.status !== 'row') throw new Error('Could not read the vault row');
    const { data } = current.row;
    // Upgraded or retired by another device since this one read it. Leave it.
    if (parseKeyCheckVersion(data.encryption_key_check_version) === KEY_CHECK_VERSION) return;
    const { keyCheck, keyCheckIv, keyCheckVersion } = await createKeyCheck(encryptionKey, userId);
    await updateVaultRow(store, userId, current.row, {
      ...data,
      encryption_key_check: keyCheck,
      encryption_key_check_iv: keyCheckIv,
      encryption_key_check_version: keyCheckVersion,
    });
  } catch (err) {
    reportReliabilityIssue({
      category: 'vault',
      message: 'Failed to upgrade legacy key-check metadata',
      level: 'warning',
      data: { source, userId },
    }, err);
  }
}

interface LegacyUnlockResult {
  keys: DerivedKeys;
  keyCheck: { keyCheck: string; keyCheckIv: string; keyCheckVersion: KeyCheckVersion };
}

/**
 * The pre-item-24 unlock: derive from `encryption_salt` and verify
 * `encryption_key_check`. Returns null for a wrong passphrase.
 *
 * With `throwOnBadMetadata`, missing or unsupported key-check metadata throws,
 * because then the legacy path is the only path and a "wrong passphrase" answer
 * would be a lie. Without it (a vault was readable and did not open), the same
 * case is a wrong passphrase.
 */
async function unlockWithLegacyKeys(
  store: VaultStore,
  passphrase: string,
  salt: Uint8Array,
  userId: string,
  metadata: Record<string, unknown> | undefined,
  keyCheckVersion: KeyCheckVersion | null,
  throwOnBadMetadata: boolean
): Promise<LegacyUnlockResult | null> {
  const keyCheck = metadata?.encryption_key_check as string | undefined;
  const keyCheckIv = metadata?.encryption_key_check_iv as string | undefined;

  if (!keyCheck || !keyCheckIv) {
    if (!throwOnBadMetadata) return null;
    reportReliabilityIssue({
      category: 'vault',
      message: 'Passphrase unlock missing key-check metadata',
      level: 'warning',
      data: { source: 'unlock_passphrase', userId },
    });
    throw new Error('Vault metadata is incomplete. Please sign out and sign back in.');
  }

  if (keyCheckVersion === null) {
    if (!throwOnBadMetadata) return null;
    reportReliabilityIssue({
      category: 'vault',
      message: 'Passphrase unlock encountered unsupported key-check metadata version',
      level: 'warning',
      data: { source: 'unlock_passphrase', userId },
    });
    throw new Error('Vault metadata uses an unsupported format. Please sign out and sign back in.');
  }

  const keys = await deriveKeys(passphrase, salt);
  const isValid = await verifyKeyCheck(keys.encryptionKey, keyCheck, keyCheckIv, userId, keyCheckVersion);
  if (!isValid) {
    keys.rawEncryptionKey.fill(0);
    keys.rawHashKey.fill(0);
    return null;
  }

  if (keyCheckVersion !== KEY_CHECK_VERSION) {
    void upgradeLegacyKeyCheck(store, userId, keys.encryptionKey, 'unlock_passphrase');
  }

  return { keys, keyCheck: { keyCheck, keyCheckIv, keyCheckVersion } };
}

export interface PassphraseUnlockResult {
  keys: DerivedKeys;
  /** Set when the account has no vault: what the migration needs besides the passphrase. */
  migration: Pick<MigrationOptions, 'master' | 'legacyKeyCheck'> | null;
  /**
   * Item 26: the account could use a recovery key. The library's reminder decides for
   * itself (`RecoveryKeyReminder.tsx`); the shared vectors check this on every client. True when the vault opened
   * and holds no recovery wrap, or when the account is about to migrate. Never
   * when a recovery wrap exists in any form, or when the vault did not open.
   */
  offerRecoveryKey: boolean;
}

/**
 * Unlock with a passphrase. Returns null for a wrong passphrase. Throws when the
 * legacy metadata is missing or unsupported and there is no vault to use.
 *
 * Design §3.3: read the wrapped key first; fall back to the legacy derivation.
 */
export async function passphraseUnlock(options: PassphraseUnlockOptions): Promise<PassphraseUnlockResult | null> {
  const result = await openVault(options);
  // For a setup whose marker was lost. It writes only when `user_metadata` holds no key.
  // Skip silently on an outdated client; the unlock itself still succeeds.
  if (result && !isClientOutdated()) void markMetadataMoved(options.userId);
  return result;
}

interface PassphraseUnlockOptions {
  store: VaultStore;
  passphrase: string;
  salt: Uint8Array;
  userId: string;
  metadata: Record<string, unknown> | undefined;
}

async function openVault({
  store,
  passphrase,
  salt,
  userId,
  metadata,
}: PassphraseUnlockOptions): Promise<PassphraseUnlockResult | null> {
  const legacyKeyCheckVersion = parseKeyCheckVersion(metadata?.encryption_key_check_version);
  const vaultRead = readVaultMetadata(metadata?.vault);
  if (vaultRead.status === 'valid') {
    const vaultKeys = await unlockVault(passphrase, vaultRead.vault, userId, salt);
    if (vaultKeys) {
      const recovery = readRecoveryWrap((metadata?.vault as Record<string, unknown>).recoveryWrap);
      return {
        keys: vaultKeys,
        migration: null,
        offerRecoveryKey: !isClientOutdated() && recovery.status === 'absent',
      };
    }
    // Either a wrong passphrase or a vault that does not open. The legacy
    // fields still describe the same K, so try them before reporting a wrong
    // passphrase: a broken vault must not lock the user out (DECISIONS.md,
    // 2026-11-08). The vault is never overwritten here.
    const legacy = await unlockWithLegacyKeys(store, passphrase, salt, userId, metadata, legacyKeyCheckVersion, false);
    if (!legacy) return null;
    reportReliabilityIssue({
      category: 'vault',
      message: 'Wrapped vault key did not open; unlocked through the legacy key path',
      level: 'warning',
      data: { source: 'unlock_passphrase', userId },
    });
    return { keys: legacy.keys, migration: null, offerRecoveryKey: false };
  }

  if (vaultRead.status !== 'absent') {
    reportReliabilityIssue({
      category: 'vault',
      message: vaultRead.status === 'unsupported'
        ? 'Vault metadata has an unsupported version; using the legacy key path'
        : 'Vault metadata is malformed; using the legacy key path',
      level: 'warning',
      data: { source: 'unlock_passphrase', userId },
    });
  }

  const legacy = await unlockWithLegacyKeys(store, passphrase, salt, userId, metadata, legacyKeyCheckVersion, true);
  if (!legacy) return null;

  const outdated = isClientOutdated();
  return {
    keys: legacy.keys,
    // Copy K now: a lock zeroes the key bytes in place, and the migration runs
    // after the unlock has committed. Skipped silently when outdated.
    migration: !outdated && vaultRead.status === 'absent'
      ? { master: copyMasterKey(legacy.keys), legacyKeyCheck: legacy.keyCheck }
      : null,
    // Migrate first, then offer: the kit's save waits for the migration.
    offerRecoveryKey: !outdated && vaultRead.status === 'absent',
  };
}

/**
 * Migrations running in this page, by user id, so two unlocks do not race one.
 * A reload starts empty, which is when a hung write gets retried.
 */
const migrationsInFlight = new Map<string, Promise<boolean>>();

/**
 * Start the migration without waiting for it. A second call for the same user
 * while one is running is dropped, and its copy of `K` is zeroed. Resolves true
 * once a complete vault is on the server, false otherwise; never rejects.
 */
export function startMigration(options: MigrationOptions): Promise<boolean> {
  if (isClientOutdated()) {
    options.master.fill(0);
    return Promise.resolve(false);
  }
  const running = migrationsInFlight.get(options.userId);
  if (running) {
    options.master.fill(0);
    return running;
  }
  const done = migrateToWrappedKey(options).finally(() => {
    migrationsInFlight.delete(options.userId);
  });
  migrationsInFlight.set(options.userId, done);
  return done;
}

/** The migration running for this user in this page, if any. Never rejects. */
export function migrationInFlight(userId: string): Promise<boolean> | undefined {
  return migrationsInFlight.get(userId);
}
