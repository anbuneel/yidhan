import { createContext, use, useState, useCallback, useMemo, useEffect, useRef } from 'react';
import { useAuth } from './AuthContext';
import type { DerivedKeys, KeyCheckVersion, SessionKeyBlob } from '../lib/encryption';
import {
  KEY_CHECK_VERSION,
  exportSessionKeys,
  fromBase64,
  importSessionKeys,
  verifyKeyCheck,
} from '../lib/encryption';
import {
  addReliabilityBreadcrumb,
  reportReliabilityIssue,
} from '../utils/reliabilityTelemetry';
import { KdfCancelledError, cancelArgon2Derivations, preloadArgon2 } from '../lib/argon2';
import { useVaultStore } from '../hooks/useVaultStore';
import type { VaultStatus, VaultStore } from '../services/vaultStore';
// The vault code (metadata reader, crypto, unlock and migration) is loaded with
// import() on the paths that need it, so it stays out of the entry chunk. The
// chunks are precached, so offline unlock still works. Never import those
// modules statically from app code: Rollup would fold them back into the entry.

function loadVaultUnlock() {
  return import('../services/vaultUnlock');
}

function loadRecoveryKit() {
  return import('../services/recoveryKit');
}

function loadAccountSetup() {
  return import('../services/accountSetup');
}

// Types only: erased at build time, so they cost the entry chunk nothing.
import type { PreparedRecoveryKit, RecoveryReset, RecoveryUnlockResult } from '../services/recoveryKit';
export type { PreparedRecoveryKit };

/** What a recovery-key unlock found. `ok` means a new passphrase is now required. */
export type RecoveryUnlockStatus = RecoveryUnlockResult['status'];

const ACCOUNT_UNREACHABLE = 'Could not reach your account. Check your connection and try again.';

/**
 * The key-check a restore path verifies against: `vault.keyCheck` on a migrated
 * account (design §1.2), the legacy one otherwise. Takes the metadata as JSON so
 * the effects that call it can depend on a string, not an object identity.
 */
async function resolveRestoreKeyCheck(data: Record<string, unknown> | null) {
  const { selectKeyCheck } = await loadVaultUnlock();
  return selectKeyCheck(data ?? {});
}

export type LockReason = 'auto-lock' | 'manual' | 'sign-out';

interface EncryptionContextType {
  /** Derived encryption keys (null when locked) */
  keys: DerivedKeys | null;
  /** Whether the vault is unlocked (keys are in memory) */
  isUnlocked: boolean;
  /** Whether this client holds the account's encryption fields, from the server or its copy. */
  isEncryptionSetup: boolean;
  /**
   * Item 136: what is known about the account's vault row. Only `not-set-up` may lead
   * to the setup screen; a read that failed is `unavailable`.
   */
  vaultStatus: VaultStatus;
  /** The stored `vault` object, unparsed. For wording only, such as whether a recovery key exists. */
  storedVault: unknown;
  /** Read the vault row again, from the `unavailable` screen. */
  retryVault: () => Promise<void>;
  /**
   * The first key restore for this user (sessionStorage, then a remembered browser)
   * has not settled yet. App counts it as boot, so a reload does not paint the unlock
   * screen for the frames before the restored keys arrive (shell-size plan C7).
   */
  isRestoringKeys: boolean;
  /**
   * Item 27, step 1 to step 2: make the vault key and wrap it under `passphrase`.
   * Nothing is written until the setup is committed; that one write sets the account
   * up. `suggested`: this device made the passphrase, so the setup may go without a
   * recovery key. The caller must `discard` the setup.
   */
  beginAccountSetup: (passphrase: string, options?: { suggested?: boolean }) => Promise<AccountSetup>;
  /** Item 27: install the keys the setup wrote and leave for the library. */
  finishAccountSetup: () => void;
  /** Item 27: the setup is open in this tab, from step 1 until `finishAccountSetup`. */
  setupScreen: boolean;
  /** Item 27: the setup's write has landed and the library is about to open. */
  setupDone: boolean;
  /** Unlock with existing passphrase */
  unlockWithPassphrase: (passphrase: string) => Promise<boolean>;
  /** Clear keys from memory. Reason controls what storage is cleared. */
  lockVault: (reason?: LockReason) => void;
  /** Persist current in-memory keys to localStorage (when enabling remember-browser while unlocked) */
  persistToLocal: () => boolean;
  /**
   * Item 26. Open the vault with a recovery key. On `ok` the keys are verified
   * but held back: the vault stays locked until `setPassphraseAfterRecovery`.
   */
  unlockWithRecoveryKey: (recoveryKey: string) => Promise<RecoveryUnlockStatus>;
  /**
   * Which recovery screen the account gate shows, if any. `reset`: a recovery key
   * opened the vault and a new passphrase is required. `offer`: the reader chose to
   * make a recovery key from the library's reminder.
   */
  recoveryScreen: 'reset' | 'offer' | null;
  /** Save a new passphrase after a recovery-key unlock, then unlock. Throws `RecoveryKitError`. */
  setPassphraseAfterRecovery: (passphrase: string) => Promise<void>;
  /** Leave a recovery without setting a passphrase. Nothing on the server changed. */
  cancelRecovery: (reason?: LockReason) => void;
  /** Open the recovery-key screen over the library: the reader asked for it from the reminder. */
  openRecoveryKeyOffer: () => void;
  dismissRecoveryKeyOffer: () => void;
  /**
   * Make a recovery key for the unlocked vault. The caller must `discard` it.
   * Refuses with `exists` when one is stored, unless `replace` is set.
   */
  prepareRecoveryKit: (options?: { replace?: boolean }) => Promise<PreparedRecoveryKit>;
}

/** A setup in progress (item 27). */
export interface AccountSetup {
  /** Make the recovery key for step 2. Its `commit` sets the account up. */
  prepareRecoveryKit: () => PreparedRecoveryKit;
  /** Set the account up with no recovery key. Refused unless the setup began with `suggested`. */
  commitWithoutRecoveryKey: () => Promise<void>;
  /** The account's keys, once a commit has landed; null before, and after a lock drops them. For the starter notes. */
  committedKeys: () => DerivedKeys | null;
  /** True once a commit sent its write. The setup must not be put away for another then. */
  writeAttempted: () => boolean;
  /** Put the setup away. Before a commit this zeroes the key; after it, the context keeps the keys. */
  discard: () => void;
}

const EncryptionContext = createContext<EncryptionContextType | undefined>(undefined);

// sessionStorage key, namespaced per user
function sessionKey(userId: string): string {
  return `yidhan-${userId}-vault-session`;
}

/** Persist key material to sessionStorage (survives refresh, clears on tab close) */
function persistSession(userId: string, keys: DerivedKeys): void {
  try {
    const blob = exportSessionKeys(keys);
    sessionStorage.setItem(sessionKey(userId), JSON.stringify(blob));
  } catch (err) {
    console.warn('[EncryptionContext] Failed to persist vault session — refresh will require passphrase:', err);
  }
}

/** Clear session key material */
function clearSession(userId: string | null): void {
  if (!userId) return;
  try {
    sessionStorage.removeItem(sessionKey(userId));
  } catch (err) {
    console.error('[EncryptionContext] Failed to clear vault session from sessionStorage:', err);
  }
}

function clearKeyMaterial(keys: DerivedKeys | null): void {
  if (!keys) return;
  keys.rawEncryptionKey.fill(0);
  keys.rawHashKey.fill(0);
}

/** Keys opened by a recovery key, held back until a new passphrase is saved. */
interface PendingRecovery {
  userId: string;
  keys: DerivedKeys;
  reset: RecoveryReset;
  /** Set when a lock, sign-out or cancel dropped it, so a late save does not unlock. */
  dropped: boolean;
}

function dropRecovery(recovery: PendingRecovery | null): void {
  if (!recovery) return;
  recovery.dropped = true;
  recovery.reset.discard();
  clearKeyMaterial(recovery.keys);
}

/** Try to restore keys from sessionStorage */
async function restoreSession(userId: string): Promise<DerivedKeys | null> {
  try {
    const raw = sessionStorage.getItem(sessionKey(userId));
    if (!raw) return null;
    const blob: SessionKeyBlob = JSON.parse(raw);
    if (!blob.encKey || !blob.hashKey || !blob.salt) return null;
    return await importSessionKeys(blob);
  } catch (err) {
    console.warn('[EncryptionContext] Session restore blob corrupted, clearing:', err);
    reportReliabilityIssue({
      category: 'vault',
      message: 'Vault session restore failed',
      level: 'warning',
      data: { source: 'sessionStorage' },
    }, err);
    clearSession(userId);
    return null;
  }
}

// ============================================================================
// localStorage persistence (survives browser restarts when "Remember" is on)
// ============================================================================

function localKey(userId: string): string {
  return `yidhan-${userId}-vault-persisted-keys`;
}

/** Read the rememberBrowser setting directly from localStorage (avoids circular context dependency with useVaultSettings).
 *  Key format must match storageKey(userId, 'remember-browser') in useVaultSettings.ts */
function isRememberBrowserEnabled(userId: string | null): boolean {
  if (!userId) return false;
  try {
    return localStorage.getItem(`yidhan-${userId}-vault-remember-browser`) === 'true';
  } catch (err) {
    console.warn('[EncryptionContext] Failed to read remember-browser setting:', err);
    return false;
  }
}

function hasPersistedLocalKeys(userId: string | null): boolean {
  if (!userId) return false;
  try {
    return localStorage.getItem(localKey(userId)) !== null;
  } catch (err) {
    console.warn('[EncryptionContext] Failed to read persisted vault keys:', err);
    return false;
  }
}

/** Persist key material to localStorage (survives tab close + browser restart) */
function persistLocal(userId: string, keys: DerivedKeys): boolean {
  try {
    const blob = exportSessionKeys(keys);
    localStorage.setItem(localKey(userId), JSON.stringify(blob));
    return true;
  } catch (err) {
    console.warn('[EncryptionContext] Failed to persist vault keys to localStorage:', err);
    return false;
  }
}

/** Clear persisted key material from localStorage.
 *  SECURITY: If this fails, raw encryption key material remains in localStorage.
 *  Callers should be aware that clearing is best-effort. */
function clearLocal(userId: string | null): void {
  if (!userId) return;
  try {
    localStorage.removeItem(localKey(userId));
  } catch (err) {
    console.error('[EncryptionContext] SECURITY: Failed to clear vault keys from localStorage — key material may persist:', err);
  }
}

interface RestoreVerificationOptions {
  store: VaultStore;
  userId: string;
  restored: DerivedKeys | null;
  keyCheck?: string;
  keyCheckIv?: string;
  /** Parsed by `selectKeyCheck`; null for a format this client does not know. */
  keyCheckVersion: KeyCheckVersion | null;
  source: 'sessionStorage_restore' | 'localStorage_restore' | 'activity_gate';
  invalidMessage: string;
  missingMetadataMessage: string;
  cleanup: () => void;
  cleanupLabel: string;
}

async function verifyRestoredKeys({
  store,
  userId,
  restored,
  keyCheck,
  keyCheckIv,
  keyCheckVersion,
  source,
  invalidMessage,
  missingMetadataMessage,
  cleanup,
  cleanupLabel,
}: RestoreVerificationOptions): Promise<DerivedKeys | null> {
  if (!restored) {
    return null;
  }

  if (!keyCheck || !keyCheckIv) {
    reportReliabilityIssue({
      category: 'vault',
      message: missingMetadataMessage,
      level: 'warning',
      data: { source },
    });
    console.warn(`[EncryptionContext] Cannot verify ${cleanupLabel}: key-check metadata missing`);
    cleanup();
    return null;
  }

  if (keyCheckVersion === null) {
    reportReliabilityIssue({
      category: 'vault',
      message: 'Vault restore has unsupported key-check metadata version',
      level: 'warning',
      data: { source },
    });
    console.warn(`[EncryptionContext] Cannot verify ${cleanupLabel}: unsupported key-check version`);
    cleanup();
    return null;
  }

  const isValid = await verifyKeyCheck(
    restored.encryptionKey,
    keyCheck,
    keyCheckIv,
    userId,
    keyCheckVersion
  );
  if (!isValid) {
    reportReliabilityIssue({
      category: 'vault',
      message: invalidMessage,
      level: 'warning',
      data: { source },
    });
    console.warn(`[EncryptionContext] ${cleanupLabel} failed key-check — stale or corrupted, clearing`);
    cleanup();
    return null;
  }

  if (keyCheckVersion !== KEY_CHECK_VERSION) {
    // Not a security step (the v1 key-check still verifies), so a failed chunk
    // load only means the rewrite waits for the next unlock.
    void loadVaultUnlock()
      .then(({ upgradeLegacyKeyCheck }) => upgradeLegacyKeyCheck(store, userId, restored.encryptionKey, source))
      .catch(() => undefined);
  }

  return restored;
}

/** Try to restore keys from localStorage */
async function restoreLocal(userId: string): Promise<DerivedKeys | null> {
  try {
    const raw = localStorage.getItem(localKey(userId));
    if (!raw) return null;
    const blob: SessionKeyBlob = JSON.parse(raw);
    if (!blob.encKey || !blob.hashKey || !blob.salt) return null;
    return await importSessionKeys(blob);
  } catch (err) {
    console.warn('[EncryptionContext] localStorage restore blob corrupted, clearing:', err);
    reportReliabilityIssue({
      category: 'vault',
      message: 'Persisted vault restore failed',
      level: 'warning',
      data: { source: 'localStorage' },
    }, err);
    clearLocal(userId);
    return null;
  }
}

// Store keys alongside the userId they belong to, so a user change auto-locks.
// Discriminated union prevents invalid states (e.g. keys without userId).
type KeyState =
  | { keys: null; userId: null }
  | { keys: DerivedKeys; userId: string };

export function EncryptionProvider({ children }: { children: React.ReactNode }) {
  const { user, loading: authLoading } = useAuth();
  const [store, vaultState] = useVaultStore(user, authLoading);
  const [keyState, setKeyState] = useState<KeyState>({ keys: null, userId: null });
  const sessionRestoreAttemptedRef = useRef<string | null>(null);
  /** The user whose first restore attempt has finished, kept or not. */
  const [restoreSettledFor, setRestoreSettledFor] = useState<string | null>(null);
  /** Bumped by each restore attempt. Only the latest may settle `restoreSettledFor`. */
  const restoreAttemptRef = useRef(0);
  /**
   * The keys for `userId` were installed or held by a verified path (unlock, setup,
   * recovery), so no restore is wanted for it. Mark it attempted, so auto-lock does
   * not trigger a re-restore, and settled, so `isRestoringKeys` is false after a lock.
   * Every restore still verifies its key-check; this only stops waiting for one.
   */
  const markRestoreSettled = useCallback((userId: string) => {
    sessionRestoreAttemptedRef.current = userId;
    restoreAttemptRef.current++;
    setRestoreSettledFor(userId);
  }, []);
  /**
   * Bumped by every lock and every passphrase unlock. A recovery-key lookup still
   * in flight from before is stale: its keys are zeroed, never installed.
   */
  const recoveryAttemptRef = useRef(0);
  /** When true, vault was auto-locked — activity gate must fire before restore */
  const autoLockedRef = useRef(false);
  const [recovery, setRecovery] = useState<PendingRecovery | null>(null);
  const [recoveryOfferUserId, setRecoveryOfferUserId] = useState<string | null>(null);
  /**
   * Item 27: the user a setup screen is open for. Once its write has landed it
   * holds the keys, which are installed only when the setup screen closes, so
   * the library first loads after the starter notes are written.
   */
  const [setupFlow, setSetupFlow] = useState<{ userId: string; keys: DerivedKeys | null; epoch: number } | null>(null);
  /**
   * Bumped by every lock and user change. A setup write that lands, or a step 3
   * that finishes, after one has passed installs nothing.
   */
  const setupEpochRef = useRef(0);
  /**
   * Bumped by every passphrase unlock, lock and user change. Argon2id runs in a
   * worker, so the screen stays live while it does: an unlock that finishes after
   * a lock, a sign-out, another account, or a newer attempt installs nothing.
   */
  const unlockAttemptRef = useRef(0);

  const currentUserId = user?.id ?? null;
  const setupScreen = setupFlow !== null && setupFlow.userId === currentUserId;
  const setupDone = setupScreen && setupFlow.keys !== null;

  const vaultData = vaultState.data;
  const vaultStatus = vaultState.status;
  const isEncryptionSetup = vaultData !== null;

  // Clear keyState when user signs out or switches accounts.
  // Uses React's "adjusting state during render" pattern (not an effect).
  const prevUserIdRef = useRef<string | null>(null);
  if (prevUserIdRef.current !== currentUserId) {
    const previousUserId = prevUserIdRef.current;
    prevUserIdRef.current = currentUserId;
    // Always clear sessionStorage for the old user (even if in-memory keys are
    // null — an in-flight restore may not have completed yet).
    if (previousUserId) {
      clearSession(previousUserId);
      clearLocal(previousUserId);
    }
    if (keyState.keys !== null) {
      clearKeyMaterial(keyState.keys);
      setKeyState({ keys: null, userId: null });
    }
    if (recovery !== null) {
      dropRecovery(recovery);
      setRecovery(null);
    }
    if (setupFlow !== null) {
      clearKeyMaterial(setupFlow.keys);
      setSetupFlow(null);
    }
    if (recoveryOfferUserId !== null) setRecoveryOfferUserId(null);
  }

  // Reset auto-lock state when user changes (refs must not be mutated during render)
  useEffect(() => {
    autoLockedRef.current = false;
    // A recovery lookup for the previous account must not install its keys.
    recoveryAttemptRef.current++;
    setupEpochRef.current++;
    // A derivation for the previous account must not finish into this one.
    unlockAttemptRef.current++;
    cancelArgon2Derivations();
  }, [currentUserId]);

  // Start an empty Argon2id worker once the signed-in app is idle (item 61 step 7,
  // shell-size plan C1). It stays off the render path, but its code is in memory
  // before a lock screen needs it, so an offline unlock or one after a deploy does
  // not depend on fetching it then. Without Worker support it warms the fallback.
  useEffect(() => {
    if (!currentUserId) return;
    if (typeof window.requestIdleCallback === 'function') {
      const handle = window.requestIdleCallback(preloadArgon2, { timeout: 5000 });
      return () => window.cancelIdleCallback(handle);
    }
    const handle = window.setTimeout(preloadArgon2, 2000);
    return () => window.clearTimeout(handle);
  }, [currentUserId]);

  // Attempt to restore keys from sessionStorage (then localStorage) on mount/user change.
  // The fields come from the store, not from a dependency: the server's row arrives while
  // this runs, and a re-run would cancel the restore and leave the writer locked out.
  useEffect(() => {
    if (!currentUserId || !isEncryptionSetup || keyState.keys !== null) {
      return;
    }

    // Only attempt restore once per userId (activity gate handles post-auto-lock restores)
    if (sessionRestoreAttemptedRef.current === currentUserId) return;
    sessionRestoreAttemptedRef.current = currentUserId;

    let cancelled = false;
    const restoringFor = currentUserId;
    const attempt = ++restoreAttemptRef.current;
    (async () => {
      try {
        const { keyCheck, keyCheckIv, keyCheckVersion } = await resolveRestoreKeyCheck(store.getState().data);
        // Try sessionStorage first (fast path for page refresh)
        let restored = await restoreSession(currentUserId);
        restored = await verifyRestoredKeys({
          store,
          userId: currentUserId,
          restored,
          keyCheck,
          keyCheckIv,
          keyCheckVersion,
          source: 'sessionStorage_restore',
          invalidMessage: 'Vault session keys failed key-check',
          missingMetadataMessage: 'Vault session restore missing key-check metadata',
          cleanup: () => clearSession(currentUserId),
          cleanupLabel: 'sessionStorage keys',
        });
        const hadPersistedLocalKeys = isRememberBrowserEnabled(currentUserId)
          && hasPersistedLocalKeys(currentUserId);

        // Fall back to localStorage if rememberBrowser is enabled
        if (!restored && isRememberBrowserEnabled(currentUserId)) {
          restored = await restoreLocal(currentUserId);
          restored = await verifyRestoredKeys({
            store,
            userId: currentUserId,
            restored,
            keyCheck,
            keyCheckIv,
            keyCheckVersion,
            source: 'localStorage_restore',
            invalidMessage: 'Persisted vault keys failed key-check',
            missingMetadataMessage: 'Persisted vault restore missing key-check metadata',
            cleanup: () => clearLocal(currentUserId),
            cleanupLabel: 'localStorage keys',
          });

        }

        if (restored && !cancelled) {
          persistSession(currentUserId, restored);
          // Only rewrite localStorage when a remembered blob already exists.
          // This preserves checksum upgrades without recreating browser-restart
          // persistence after a manual/sign-out clear in another tab.
          if (hadPersistedLocalKeys && !persistLocal(currentUserId, restored)) {
            reportReliabilityIssue({
              category: 'vault',
              message: 'Failed to refresh persisted vault keys after restore',
              level: 'warning',
              data: { source: 'restore_upgrade' },
            });
          }
          setKeyState((prev) => prev.keys !== null ? prev : { keys: restored, userId: currentUserId });
        }
      } catch (err) {
        if (!cancelled) {
          reportReliabilityIssue({
            category: 'vault',
            message: 'Vault restore flow failed',
            level: 'warning',
            data: { source: 'restore_effect' },
          }, err);
          console.warn('[EncryptionContext] Session restore failed, passphrase required:', err);
          clearSession(currentUserId);
        }
      } finally {
        // Even when cancelled: the attempt runs once per user, so nothing else would
        // settle it, and a flag stuck on would hold the boot screen. But an attempt
        // overtaken by a newer one (another user's) must not settle over it.
        if (attempt === restoreAttemptRef.current) setRestoreSettledFor(restoringFor);
      }
    })();
    return () => { cancelled = true; };
  }, [store, currentUserId, isEncryptionSetup, keyState.keys]);

  // Activity-gated restore: after auto-lock with rememberBrowser, wait for user activity
  // before restoring keys from localStorage. Calls restoreLocal() directly because
  // useRef mutations don't trigger React re-renders (the restore effect above won't re-run).
  useEffect(() => {
    if (!autoLockedRef.current || !currentUserId || !isEncryptionSetup || keyState.keys !== null) {
      return;
    }
    if (!isRememberBrowserEnabled(currentUserId)) return;

    // Abort flag prevents a race where mousedown fires handleActivity (async)
    // and then click fires lockVault('sign-out') synchronously — the in-flight
    // restore could complete after sign-out, re-populating keys.
    let aborted = false;

    const handleActivity = async () => {
      // autoLockedRef guards against re-entry from a concurrent visibilitychange
      if (!autoLockedRef.current) return;
      autoLockedRef.current = false;
      detachListeners();

      try {
        const { keyCheck, keyCheckIv, keyCheckVersion } = await resolveRestoreKeyCheck(store.getState().data);
        if (aborted) return;
        let restored = await restoreLocal(currentUserId);
        if (aborted) return;
        if (!restored) {
          addReliabilityBreadcrumb({
            category: 'vault',
            message: 'Activity-gated restore found no persisted keys',
            level: 'warning',
            data: { source: 'activity_gate' },
          });
          console.warn('[EncryptionContext] Activity-gated restore: no keys found in localStorage, passphrase required');
          return;
        }

        restored = await verifyRestoredKeys({
          store,
          userId: currentUserId,
          restored,
          keyCheck,
          keyCheckIv,
          keyCheckVersion,
          source: 'activity_gate',
          invalidMessage: 'Activity-gated restore failed key-check',
          missingMetadataMessage: 'Activity-gated restore missing key-check metadata',
          cleanup: () => clearLocal(currentUserId),
          cleanupLabel: 'activity-gated localStorage keys',
        });
        if (aborted) return;
        if (!restored) {
          return;
        }

        // Valid — repopulate sessionStorage and unlock
        if (aborted) return;
        persistSession(currentUserId, restored);
        if (!persistLocal(currentUserId, restored)) {
          reportReliabilityIssue({
            category: 'vault',
            message: 'Failed to refresh persisted vault keys after activity-gated restore',
            level: 'warning',
            data: { source: 'activity_gate' },
          });
        }
        setKeyState((prev) => prev.keys !== null ? prev : { keys: restored, userId: currentUserId });
      } catch (err) {
        if (aborted) return;
        reportReliabilityIssue({
          category: 'vault',
          message: 'Activity-gated restore failed',
          level: 'warning',
          data: { source: 'activity_gate' },
        }, err);
        console.warn('[EncryptionContext] Activity-gated restore failed:', err);
        clearLocal(currentUserId);
      }
    };

    const onVisibility = () => {
      if (document.visibilityState === 'visible') handleActivity();
    };

    const events = ['mousedown', 'keydown', 'touchstart'] as const;
    events.forEach((e) => document.addEventListener(e, handleActivity, { once: true }));
    document.addEventListener('visibilitychange', onVisibility);

    function detachListeners() {
      events.forEach((e) => document.removeEventListener(e, handleActivity));
      document.removeEventListener('visibilitychange', onVisibility);
    }

    return () => {
      aborted = true;
      detachListeners();
    };
  }, [store, currentUserId, isEncryptionSetup, keyState.keys]);

  const keys = useMemo(() => {
    if (keyState.userId === null || keyState.userId !== currentUserId) {
      return null;
    }
    return keyState.keys;
  }, [keyState, currentUserId]);
  const isUnlocked = keys !== null;
  const isRestoringKeys =
    currentUserId !== null && isEncryptionSetup && !isUnlocked && restoreSettledFor !== currentUserId;

  /** Install keys the server has just confirmed, as every unlock does. */
  const installKeys = useCallback((userId: string, installed: DerivedKeys, source: string) => {
    recoveryAttemptRef.current++;
    setKeyState({ keys: installed, userId });
    persistSession(userId, installed);
    if (isRememberBrowserEnabled(userId) && !persistLocal(userId, installed)) {
      reportReliabilityIssue({
        category: 'vault',
        message: 'Failed to persist remembered vault keys',
        level: 'warning',
        data: { source },
      });
    }
    // Mark restore as attempted so auto-lock doesn't trigger immediate re-restore
    markRestoreSettled(userId);
  }, [markRestoreSettled]);

  /**
   * Item 27: set up a new account straight into the wrapped vault. Nothing is
   * written until the writer has shown that they kept their secret; then one write
   * stores the vault, its key-check and any recovery wrap together. The keys are held
   * until the starter notes are written, so the library's first load sees them.
   */
  const beginAccountSetup = useCallback(async (
    passphrase: string,
    { suggested = false }: { suggested?: boolean } = {}
  ): Promise<AccountSetup> => {
    if (!user) throw new Error('Must be logged in to set up encryption');
    if (isEncryptionSetup) throw new Error('Encryption is already set up for this account.');
    if (vaultStatus !== 'not-set-up') throw new Error(ACCOUNT_UNREACHABLE);

    const userId = user.id;
    // Taken before the await, so a lock during the chunk load makes this flow stale.
    const epoch = setupEpochRef.current;
    const { prepareAccountSetup, validatePassphrasePolicy } = await loadAccountSetup();
    const policyError = validatePassphrasePolicy(passphrase);
    if (policyError) throw new Error(policyError);
    if (epoch !== setupEpochRef.current) throw new KdfCancelledError();
    if (store.getState().status !== 'not-set-up') throw new Error('Encryption is already set up for this account.');
    // Keep this screen up until the library opens, whatever the vault row says.
    setSetupFlow((prev) => (prev?.userId === userId ? prev : { userId, keys: null, epoch }));
    /** End the setup screen, so the gate goes by the vault row again. */
    const endFlow = () => setSetupFlow((prev) => (prev?.userId === userId && prev.keys === null ? null : prev));
    let prepared: Awaited<ReturnType<typeof prepareAccountSetup>>;
    try {
      prepared = await prepareAccountSetup({ store, passphrase, userId, suggested });
    } catch (err) {
      endFlow();
      throw err;
    }
    /** Set when a lock or user change passed while the write was in flight. */
    let dropped = false;

    /** Runs the write that sets the account up, then holds its keys for the library. */
    const commitSetup = async (write: () => Promise<void>) => {
      const epoch = setupEpochRef.current;
      // The row counts as soon as it lands, before this returns. A new account
      // has no keys to restore, so do not let that start one.
      markRestoreSettled(userId);
      await write();
      if (epoch !== setupEpochRef.current || prevUserIdRef.current !== userId) {
        // Locked or signed out meanwhile. The account is set up on the
        // server; the next sign-in unlocks it. Hold nothing here.
        dropped = true;
        clearKeyMaterial(prepared.keys);
        return;
      }
      // The account is complete: a refresh from here restores into the
      // library, verified against the vault key-check like any restore.
      persistSession(userId, prepared.keys);
      setSetupFlow({ userId, keys: prepared.keys, epoch });
    };

    return {
      commitWithoutRecoveryKey: () => commitSetup(prepared.commitWithoutRecoveryKey),
      prepareRecoveryKit: () => {
        const kit = prepared.prepareRecoveryKit();
        return {
          displayKey: kit.displayKey,
          discard: kit.discard,
          commit: () => commitSetup(kit.commit),
        };
      },
      committedKeys: () => (prepared.committed && !dropped ? prepared.keys : null),
      writeAttempted: () => prepared.writeAttempted,
      discard: () => {
        prepared.discard();
        // Put away before its write was confirmed: the screen was left, or Back
        // was used. The gate goes by the vault row again: step 1 if nothing landed, the unlock screen if a write in flight did.
        // A setup whose write was confirmed stays open for a remount, which goes on to the library.
        if (!prepared.committed || dropped) endFlow();
      },
    };
  }, [user, store, vaultStatus, isEncryptionSetup, markRestoreSettled]);

  const finishAccountSetup = useCallback(() => {
    const flow = setupFlow;
    setSetupFlow(null);
    // A stale call (a lock passed since this render) installs nothing: the lock
    // has zeroed these keys.
    if (flow?.keys && flow.userId === currentUserId && flow.epoch === setupEpochRef.current) {
      installKeys(flow.userId, flow.keys, 'account_setup');
    }
  }, [setupFlow, currentUserId, installKeys]);

  /**
   * Unlock the vault with existing passphrase.
   * Returns true if the passphrase is correct, false if incorrect.
   * Throws when vault metadata/configuration is missing or unsupported.
   */
  const unlockWithPassphrase = useCallback(async (passphrase: string): Promise<boolean> => {
    if (!user) {
      throw new Error('You must be signed in to unlock your notes.');
    }
    if (vaultStatus === 'not-set-up') {
      throw new Error('Encryption is not set up for this account.');
    }

    const userId = user.id;
    // Taken before any await, so a lock during the chunk load also counts.
    const attempt = ++unlockAttemptRef.current;
    // A small chunk, fetched while Argon2id is about to run anyway. It is
    // precached, so offline unlock still works.
    const [{ passphraseUnlock, startMigration }, metadata] = await Promise.all([
      loadVaultUnlock(),
      // A passphrase changed on another device is only in the server's row.
      store.dataForUnlock(),
    ]);
    // A lock or account switch during the chunk load or the read: do not start a
    // derivation with this passphrase at all.
    if (attempt !== unlockAttemptRef.current || prevUserIdRef.current !== userId) {
      throw new KdfCancelledError();
    }
    if (!metadata) throw new Error(ACCOUNT_UNREACHABLE);
    const salt = fromBase64(metadata.encryption_salt as string);
    const result = await passphraseUnlock({ store, passphrase, salt, userId, metadata });
    if (attempt !== unlockAttemptRef.current || prevUserIdRef.current !== userId) {
      // Locked, signed out, switched account, or superseded by a newer attempt
      // while Argon2id ran. Not a wrong passphrase: install nothing, count nothing.
      if (result) {
        clearKeyMaterial(result.keys);
        result.migration?.master.fill(0);
      }
      throw new KdfCancelledError();
    }
    if (!result) return false;

    installKeys(userId, result.keys, 'unlock_passphrase');

    if (result.migration) {
      // Item 24: migrate on unlock, in the background. The unlock has already
      // succeeded; a failed or interrupted migration retries next time.
      // A recovery key made now waits for it (`services/recoveryKit.ts`).
      void startMigration({ ...result.migration, store, userId, passphrase, legacySalt: salt });
    }
    return true;
  }, [user, store, vaultStatus, installKeys]);

  const unlockWithRecoveryKey = useCallback(async (recoveryKey: string): Promise<RecoveryUnlockStatus> => {
    if (!user || !vaultData) return 'unavailable';
    // Taken before any await, so a lock during the chunk load also counts.
    const attempt = ++recoveryAttemptRef.current;
    const userId = user.id;
    const { recoveryUnlock } = await loadRecoveryKit();
    const result = await recoveryUnlock({
      store,
      recoveryKey,
      userId,
      salt: fromBase64(vaultData.encryption_salt as string),
      metadata: vaultData,
    });
    if (result.status !== 'ok') return result.status;
    if (attempt !== recoveryAttemptRef.current) {
      // Locked, or unlocked with the passphrase, while this ran. Drop it.
      result.reset.discard();
      clearKeyMaterial(result.keys);
      throw new Error('This recovery attempt was replaced.');
    }
    // Verified against the vault key-check, but not committed: no note is
    // decrypted and nothing is stored until a new passphrase is saved.
    setRecovery((prev) => {
      dropRecovery(prev);
      return { userId, keys: result.keys, reset: result.reset, dropped: false };
    });
    // No offer to clear: one is only ever set while unlocked, and a lock clears it.
    return 'ok';
  }, [user, store, vaultData]);

  const setPassphraseAfterRecovery = useCallback(async (passphrase: string): Promise<void> => {
    const pending = recovery;
    // Loaded already: the recovery key opened the vault through it.
    const { validatePassphrasePolicy } = await loadRecoveryKit();
    const policyError = validatePassphrasePolicy(passphrase);
    if (!pending || pending.userId !== currentUserId || policyError) {
      throw new Error(policyError ?? 'Unlock your notes first.');
    }
    // Throws `RecoveryKitError`. The recovery stays pending, so the screen can
    // say what happened; on `changed` the writer leaves it with Cancel.
    await pending.reset.setPassphrase(passphrase);

    if (pending.dropped) {
      // Locked or signed out while the write was in flight. The new passphrase
      // is saved; the keys are already zeroed, so do not unlock with them.
      throw new Error('Your new passphrase is saved. Unlock with it.');
    }

    // The server holds the new wrap. Now unlock.
    pending.reset.discard();
    setRecovery(null);
    setKeyState({ keys: pending.keys, userId: pending.userId });
    persistSession(pending.userId, pending.keys);
    // A failed write here only means the next restart asks for the passphrase.
    if (isRememberBrowserEnabled(pending.userId)) persistLocal(pending.userId, pending.keys);
    markRestoreSettled(pending.userId);
  }, [recovery, currentUserId, markRestoreSettled]);

  const prepareRecoveryKit = useCallback(async (options?: { replace?: boolean }): Promise<PreparedRecoveryKit> => {
    const current = keyState;
    if (current.keys === null || current.userId !== currentUserId) {
      throw new Error('Unlock your notes first.');
    }
    // Copied before the await: a lock zeroes the originals in place.
    const { prepareRecoveryKit: prepare } = await loadRecoveryKit();
    // `prepare` copies K before its own first await. A lock during the import
    // above zeroes the keys first; `prepare` then refuses, because zeroed bytes
    // fail the vault key-check, and no key is ever shown.
    return prepare({ store, keys: current.keys, userId: current.userId, replace: options?.replace });
  }, [store, keyState, currentUserId]);

  /**
   * Lock the vault — clear keys from memory.
   * @param reason Controls what persistent storage is cleared:
   *   - 'auto-lock': preserve localStorage (keys restore on user activity)
   *   - 'manual': clear everything (user explicitly locked)
   *   - 'sign-out': clear everything (security boundary)
   */
  const lockVault = useCallback((reason: LockReason = 'manual') => {
    if (keyState.keys) {
      clearKeyMaterial(keyState.keys);
    }
    // Use currentUserId (from auth) instead of keyState.userId for storage cleanup.
    // After auto-lock, keyState.userId is null but currentUserId still holds the
    // authenticated user's ID — ensuring sign-out from locked state clears localStorage.
    recoveryAttemptRef.current++;
    // Stop a passphrase derivation still running: its result is discarded.
    unlockAttemptRef.current++;
    cancelArgon2Derivations();
    const effectiveUserId = currentUserId ?? keyState.userId;
    clearSession(effectiveUserId);
    setRecovery((prev) => {
      dropRecovery(prev);
      return null;
    });
    setRecoveryOfferUserId(null);
    // A lock ends a setup screen. Before its write the setup is simply gone; after
    // it the account is complete and the unlock screen takes over.
    setupEpochRef.current++;
    setSetupFlow((prev) => {
      clearKeyMaterial(prev?.keys ?? null);
      return null;
    });
    if (reason === 'auto-lock') {
      // Preserve localStorage — activity gate will restore on user return
      autoLockedRef.current = true;
    } else {
      // Manual lock or sign-out — clear everything
      clearLocal(effectiveUserId);
      autoLockedRef.current = false;
    }
    setKeyState({ keys: null, userId: null });
  }, [currentUserId, keyState.userId, keyState.keys]);

  /**
   * Persist current in-memory keys to localStorage.
   * Called when user enables "Remember this browser" in Settings while already unlocked.
   */
  const persistToLocal = useCallback((): boolean => {
    if (keyState.keys && keyState.userId) {
      return persistLocal(keyState.userId, keyState.keys);
    }
    return false;
  }, [keyState.keys, keyState.userId]);

  // Unlocked implies a current user, so a stale offer for another user never matches.
  const recoveryScreen = recovery !== null && recovery.userId === currentUserId
    ? 'reset'
    : isUnlocked && recoveryOfferUserId === currentUserId ? 'offer' : null;

  const contextValue = useMemo<EncryptionContextType>(() => ({
      keys,
      isUnlocked,
      isEncryptionSetup,
      vaultStatus,
      storedVault: vaultData?.vault,
      retryVault: async () => { await store.refresh(); },
      isRestoringKeys,
      beginAccountSetup,
      finishAccountSetup,
      setupScreen,
      setupDone,
      unlockWithPassphrase,
      lockVault,
      persistToLocal,
      unlockWithRecoveryKey,
      recoveryScreen,
      setPassphraseAfterRecovery,
      // Leaving a recovery is a manual lock: it drops the held keys too.
      cancelRecovery: lockVault,
      openRecoveryKeyOffer: () => setRecoveryOfferUserId(currentUserId),
      dismissRecoveryKeyOffer: () => setRecoveryOfferUserId(null),
      prepareRecoveryKit,
  }), [
    keys,
    currentUserId,
    isUnlocked,
    isEncryptionSetup,
    vaultStatus,
    vaultData,
    store,
    isRestoringKeys,
    beginAccountSetup,
    finishAccountSetup,
    setupScreen,
    setupDone,
    unlockWithPassphrase,
    lockVault,
    persistToLocal,
    unlockWithRecoveryKey,
    recoveryScreen,
    setPassphraseAfterRecovery,
    prepareRecoveryKit,
  ]);

  return (
    <EncryptionContext.Provider value={contextValue}>
      {children}
    </EncryptionContext.Provider>
  );
}

// eslint-disable-next-line react-refresh/only-export-components
export function useEncryption() {
  const context = use(EncryptionContext);
  if (context === undefined) {
    throw new Error('useEncryption must be used within an EncryptionProvider');
  }
  return context;
}

/**
 * The encryption context where there may be none (such as isolated hook tests).
 */
// eslint-disable-next-line react-refresh/only-export-components
export function useOptionalEncryption(): EncryptionContextType | null {
  return use(EncryptionContext) ?? null;
}
