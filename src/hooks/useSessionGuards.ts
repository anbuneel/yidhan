/**
 * The two timers that can close the vault: the session timeout, which signs the reader
 * out, and the auto-lock, which only locks.
 *
 * They are separate on purpose. Auto-lock preserves a remembered device so the reader
 * can unlock silently; a sign-out clears it — see the lock-reason rule in `CLAUDE.md`.
 */

import { useEffect, useRef, useState } from 'react';
import toast from 'react-hot-toast';
import { hasStoredSessionTimeout, useSessionSettings } from './useSessionSettings';
import { useSessionTimeout } from './useSessionTimeout';
import { hasStoredVaultSettings, useVaultSettings } from './useVaultSettings';
import { useIdleTimer } from './useIdleTimer';
import { applySecurityPreset, DEFAULT_SECURITY_PRESET } from '../lib/securityPresets';
import type { SignOutOptions } from '../contexts/authState';
import { isClientOutdated } from '../services/schemaVersion';
import { hasUnsentOfflineWork } from '../services/offlineNotes';

export interface UseSessionGuardsOptions {
  userId: string | undefined;
  isEncryptionSetup: boolean;
  isUnlocked: boolean;
  /** The new-account setup screen is open. A new account starts on the default preset. */
  isAccountSetup?: boolean;
  /** May save first (issue #288); resolves once the vault is locked. */
  lockVault: (
    reason: 'auto-lock' | 'manual' | 'sign-out',
    options?: { saveFirst?: boolean }
  ) => void | Promise<void>;
  signOut: (options?: SignOutOptions) => Promise<void>;
  requestSignOut?: (onBeforeSignOut?: () => void | Promise<void>) => Promise<void>;
}

export interface SessionGuards {
  sessionSettings: ReturnType<typeof useSessionSettings>;
  vaultSettings: ReturnType<typeof useVaultSettings>;
  showSessionTimeoutModal: boolean;
  sessionMinutesRemaining: number | null;
  handleSessionStay: () => void;
  handleSessionSignOut: () => Promise<void>;
}

export function useSessionGuards({
  userId,
  isEncryptionSetup,
  isUnlocked,
  isAccountSetup = false,
  lockVault,
  signOut,
  requestSignOut,
}: UseSessionGuardsOptions): SessionGuards {
  const [showSessionTimeoutModal, setShowSessionTimeoutModal] = useState(false);

  // Session settings (timeout + trusted device, per-user)
  const sessionSettings = useSessionSettings(userId ?? null);
  const effectiveTimeout = sessionSettings.getEffectiveTimeout();

  // True while a timed-out session is being signed out
  const isEndingSessionRef = useRef(false);

  // Session timeout monitoring (configurable timeout, 5 min warning)
  const { extendSession, expireIfDue: expireSessionIfDue, minutesRemaining: sessionMinutesRemaining } = useSessionTimeout({
    timeoutMinutes: effectiveTimeout,
    warningMinutes: effectiveTimeout === null ? 0 : Math.min(5, Math.floor(effectiveTimeout / 6)),
    onWarning: () => setShowSessionTimeoutModal(true),
    onTimeout: async () => {
      setShowSessionTimeoutModal(false);
      isEndingSessionRef.current = true;
      try {
        const preserveOfflineData = Boolean(userId) && (
          isClientOutdated() || await hasUnsentOfflineWork(userId!).catch(() => false)
        );
        if (preserveOfflineData) {
          await lockVault('sign-out', { saveFirst: true });
          await signOut({ preserveOfflineData: true });
        } else {
          lockVault('sign-out');
          await signOut();
        }
      } finally {
        isEndingSessionRef.current = false;
      }
      toast('Your session has faded. Please sign in again.', {
        icon: '〇',
        duration: 4000,
        style: {
          background: 'var(--color-bg-secondary)',
          color: 'var(--color-text-primary)',
          border: '1px solid var(--glass-border)',
        },
      });
    },
    enabled: Boolean(userId),
  });

  // Vault settings (auto-lock, per-user)
  const vaultSettings = useVaultSettings(userId ?? null);

  // Vault auto-lock timer (separate from session timeout)
  useIdleTimer({
    minutes: vaultSettings.settings.autoLockMinutes,
    onIdle: async () => {
      // After a sleep both limits can have passed. Then only sign out: an auto-lock saves
      // first, and sign-out has deleted the database it would save to.
      if (isEndingSessionRef.current || expireSessionIfDue()) return;
      await lockVault('auto-lock');
      toast('Vault locked after inactivity', {
        icon: '🔒',
        duration: 3000,
        style: {
          background: 'var(--color-bg-secondary)',
          color: 'var(--color-text-primary)',
          border: '1px solid var(--glass-border)',
        },
      });
    },
    enabled: Boolean(userId) && isEncryptionSetup && isUnlocked,
  });

  // A new account starts on "My device" (J1). Only when nothing is stored on this
  // browser for the account, so an existing reader's choices never change, and once.
  const defaultAppliedForRef = useRef<string | null>(null);
  const { setAutoLockMinutes, setRememberBrowser } = vaultSettings;
  const { setTimeoutMinutes } = sessionSettings;
  useEffect(() => {
    if (!isAccountSetup || !userId || defaultAppliedForRef.current === userId) return;
    defaultAppliedForRef.current = userId;
    if (hasStoredVaultSettings(userId) || hasStoredSessionTimeout(userId)) return;
    applySecurityPreset(DEFAULT_SECURITY_PRESET, { setAutoLockMinutes, setRememberBrowser, setTimeoutMinutes });
  }, [isAccountSetup, userId, setAutoLockMinutes, setRememberBrowser, setTimeoutMinutes]);

  // Handle session timeout modal actions
  const handleSessionStay = () => {
    if (!extendSession()) return;
    setShowSessionTimeoutModal(false);
    toast.success('Session extended', { duration: 2000 });
  };

  const handleSessionSignOut = async () => {
    setShowSessionTimeoutModal(false);
    if (requestSignOut) {
      await requestSignOut(() => lockVault('sign-out'));
      return;
    }
    lockVault('sign-out');
    await signOut();
  };

  return {
    sessionSettings,
    vaultSettings,
    showSessionTimeoutModal,
    sessionMinutesRemaining,
    handleSessionStay,
    handleSessionSignOut,
  };
}
