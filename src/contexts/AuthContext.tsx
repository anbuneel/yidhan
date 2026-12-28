import { Suspense, lazy, useEffect, useState, useCallback, useMemo, useRef } from 'react';
import type { User, Session } from '@supabase/supabase-js';
import { supabase } from '../lib/supabase';
import {
  hydrateFromServer,
  clearOfflineData,
  closeOfflineData,
  hasUnsentOfflineWork,
  needsHydration,
} from '../services/offlineNotes';
import { clearSyncState } from '../services/syncEngine';
import { heldSaves } from '../stores/heldSaves';
import { dropIfForgotten, endSession, forgetSession, isSessionRemoval } from '../services/endSession';
import { reportReliabilityIssue } from '../utils/reliabilityTelemetry';
import { onForeground } from '../utils/userPresence';
import {
  cancelAccountDeletion,
  confirmAccountDeletionWithEmailOtp,
  confirmAccountDeletionWithPassword,
  fetchAccountDeletionRequest,
  isActiveAccountDeletionRequest,
  requestAccountDeletion,
  startAccountDeletionEmailOtp,
} from '../services/accountDeletion';
import type { DbAccountDeletionRequest } from '../types/database';
import { AuthContext, type AuthContextType, type SignOutOptions } from './authState';
import { SafeNoticeBoundary } from '../components/SafeNoticeBoundary';

const UnsentSignOutModal = /*#__PURE__*/ lazy(() =>
  import('../components/UnsentSignOutModal').then((m) => ({ default: m.UnsentSignOutModal }))
);



// Grace window: 10 minutes after re-auth, skip re-auth prompts
// Defined at module level to avoid recreating on each render
const REAUTH_GRACE_WINDOW_MS = 10 * 60 * 1000;

const signIn: AuthContextType['signIn'] = async (email, password) => {
  const { data, error } = await supabase.auth.signInWithPassword({
    email,
    password,
  });
  return { data, error };
};

const signInWithGoogle: AuthContextType['signInWithGoogle'] = async () => {
  const { error } = await supabase.auth.signInWithOAuth({
    provider: 'google',
    options: {
      redirectTo: window.location.origin,
    },
  });
  return { error };
};

const signInWithGitHub: AuthContextType['signInWithGitHub'] = async () => {
  const { error } = await supabase.auth.signInWithOAuth({
    provider: 'github',
    options: {
      redirectTo: window.location.origin,
    },
  });
  return { error };
};

const signUp: AuthContextType['signUp'] = async (email, password, fullName) => {
  const { error } = await supabase.auth.signUp({
    email,
    password,
    options: fullName ? {
      data: { full_name: fullName }
    } : undefined,
  });
  return { error };
};

const resetPassword: AuthContextType['resetPassword'] = async (email) => {
  const { error } = await supabase.auth.resetPasswordForEmail(email, {
    redirectTo: `${window.location.origin}/?reset=true`,
  });
  return { error };
};

const updatePassword: AuthContextType['updatePassword'] = async (newPassword) => {
  const { error } = await supabase.auth.updateUser({
    password: newPassword,
  });
  return { error };
};

export function AuthProvider({ children }: { children: React.ReactNode }) {
  const [user, setUser] = useState<User | null>(null);
  const [session, setSession] = useState<Session | null>(null);
  const [loading, setLoading] = useState(true);
  const [isPasswordRecovery, setIsPasswordRecovery] = useState(false);
  // Start as true to prevent race condition: App.tsx should wait for hydration check
  // before fetching notes from potentially empty IndexedDB
  const [isHydrating, setIsHydrating] = useState(true);
  // Counts downloads that ended after the app stopped waiting for them
  const [lateDownloads, setLateDownloads] = useState(0);
  // Track last re-authentication time for "recently reauthed" grace window
  const [lastReauthAt, setLastReauthAt] = useState<number | null>(null);
  const [accountDeletionRequest, setAccountDeletionRequest] = useState<DbAccountDeletionRequest | null>(null);
  const [showUnsentSignOutModal, setShowUnsentSignOutModal] = useState(false);
  const pendingSignOutBeforeRef = useRef<(() => void | Promise<void>) | undefined>(undefined);

  const userId = user?.id ?? null;

  // Track the current user ID to prevent race conditions during hydration
  const hydrationUserIdRef = useRef<string | null>(null);
  // Stops the download of a user who has gone. It must write nothing after a sign-out has
  // deleted the offline notes.
  const hydrationAbortRef = useRef<AbortController | null>(null);

  // The session as last reported, for a sign-out that has to end it without the server
  const sessionRef = useRef<Session | null>(null);

  const applySession = useCallback((next: Session | null) => {
    sessionRef.current = next;
    setSession(next);
    setUser(next?.user ?? null);
  }, []);

  // Track previous user ID to clear re-auth grace window on user change
  const prevUserIdRef = useRef<string | null>(null);

  // Clear re-auth grace window when user changes (security: prevent carryover)
  useEffect(() => {
    if (prevUserIdRef.current !== null && prevUserIdRef.current !== userId) {
      // User changed without explicit signOut - clear grace window
      setLastReauthAt(null);
    }
    prevUserIdRef.current = userId;
  }, [userId]);

  useEffect(() => {
    if (!userId) {
      setAccountDeletionRequest(null);
      return;
    }

    // Until one read succeeds, nothing can tell the reader that the account is still going
    // to be deleted. So a failed read is tried again: after a wait, when the connection is
    // back, and when the app comes to the foreground.
    let done = false;
    let isReading = false;
    let wait = 2_000;
    let retryTimer: ReturnType<typeof setTimeout> | undefined;

    const stop = () => {
      done = true;
      clearTimeout(retryTimer);
      window.removeEventListener('online', read);
      stopForeground();
    };

    async function read() {
      if (done || isReading) return;
      isReading = true;
      clearTimeout(retryTimer);
      const { request, error } = await fetchAccountDeletionRequest()
        .catch((error: unknown) => ({ request: null, error }));
      isReading = false;
      if (done) return;
      if (error) {
        console.warn('Failed to load account deletion status:', error);
        retryTimer = setTimeout(read, wait);
        wait = Math.min(wait * 2, 5 * 60_000);
        return;
      }
      stop();
      setAccountDeletionRequest(request);
    }

    window.addEventListener('online', read);
    const stopForeground = onForeground(read);
    void read();

    return stop;
  }, [userId]);

  // Hydrate offline database from server
  const hydrateOfflineDb = useCallback(async () => {
    if (!userId) return;

    hydrationUserIdRef.current = userId;
    hydrationAbortRef.current?.abort();
    const abort = new AbortController();
    hydrationAbortRef.current = abort;
    const { signal } = abort;

    // Timeout to prevent hanging forever (10 seconds). The download is not stopped: it goes
    // on beside the sync, and what it adds is shown when it ends.
    const HYDRATION_TIMEOUT = 10000;
    let isLate = false;
    let timer: ReturnType<typeof setTimeout> | undefined;

    try {
      setIsHydrating(true);

      const hydrationPromise = (async () => {
        const needs = await needsHydration(userId);
        if (signal.aborted || !needs) return;
        await hydrateFromServer(userId, signal);
        if (isLate && !signal.aborted) setLateDownloads((count) => count + 1);
      })();

      const timeoutPromise = new Promise<void>((_, reject) => {
        timer = setTimeout(() => {
          isLate = true;
          reject(new Error('Hydration timeout'));
        }, HYDRATION_TIMEOUT);
      });

      await Promise.race([hydrationPromise, timeoutPromise]);
    } catch (error) {
      // Non-fatal - app continues to work with local data or online
      if (!signal.aborted) {
        console.warn('Hydration failed or timed out, continuing with local data:', error);
      }
    } finally {
      clearTimeout(timer);
      // Only update state if we're still hydrating for the same sign-in
      if (!signal.aborted) setIsHydrating(false);
    }
  }, [userId]);

  useEffect(() => {
    // Keep auth loading until we receive an auth state change.
    // Fallback after 5s to avoid hanging on Android WebView edge cases.
    const authInitTimeout = setTimeout(() => {
      console.warn('Auth init timed out after 5s');
      setLoading(false);
    }, 5000);

    supabase.auth.getSession().then(({ data: { session } }) => {
      if (!dropIfForgotten(session, sessionRef.current)) applySession(session);
    }).catch((error) => {
      console.error('getSession failed:', error);
    });

    // Listen for auth changes
    const { data: { subscription } } = supabase.auth.onAuthStateChange(
      (event, session) => {
        clearTimeout(authInitTimeout);
        // A session already signed out of, stored again by a refresh that was running
        if (dropIfForgotten(session, sessionRef.current)) return;
        applySession(session);
        setLoading(false);

        // Detect password recovery flow
        if (event === 'PASSWORD_RECOVERY') {
          setIsPasswordRecovery(true);
        }
      }
    );

    // A sign-out in another tab sends no auth event, only this one
    const handleStorage = (event: StorageEvent) => {
      if (!isSessionRemoval(event)) return;
      forgetSession(sessionRef.current);
      applySession(null);
    };
    window.addEventListener('storage', handleStorage);

    return () => {
      clearTimeout(authInitTimeout);
      subscription.unsubscribe();
      window.removeEventListener('storage', handleStorage);
    };
  }, [applySession]);

  // Hydrate offline DB when user is available, or clear hydrating state if no user
  useEffect(() => {
    if (loading) return; // Wait for auth to initialize

    if (userId) {
      if (hydrationUserIdRef.current !== userId) {
        hydrateOfflineDb();
      }
    } else {
      // No user (logged out or landing page) - no hydration needed
      hydrationUserIdRef.current = null;
      hydrationAbortRef.current?.abort();
      setIsHydrating(false);
    }
  }, [userId, loading, hydrateOfflineDb]);

  const clearPasswordRecovery = useCallback(() => {
    setIsPasswordRecovery(false);
  }, []);

  const signOut = useCallback(async (options?: SignOutOptions) => {
    setShowUnsentSignOutModal(false);
    pendingSignOutBeforeRef.current = undefined;
    // Clear hydration state to prevent race conditions
    hydrationUserIdRef.current = null;
    hydrationAbortRef.current?.abort();
    // Clear re-auth grace window (security: prevent new user from inheriting)
    setLastReauthAt(null);
    setAccountDeletionRequest(null);
    // Clear sync state to prevent memory leaks
    clearSyncState();
    // Clear offline database on voluntary logout (security: prevent data leakage),
    // or close the handle without deleting when preserving unsent encrypted edits
    // across an automatic session timeout.
    try {
      if (options?.preserveOfflineData) {
        closeOfflineData();
      } else {
        await clearOfflineData();
      }
    } catch (error) {
      // Still sign out: staying signed in is worse than encrypted rows left behind
      reportReliabilityIssue({ category: 'auth', message: 'Offline data not cleared at sign-out' }, error);
    }
    await endSession(sessionRef.current);
    applySession(null);
  }, [applySession]);

  const requestSignOut = useCallback(async (onBeforeSignOut?: () => void | Promise<void>) => {
    const activeUserId = sessionRef.current?.user.id ?? userId;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const saved = await Promise.race([
      heldSaves.flushOpenEditors().then((ok) => (ok ? heldSaves.drainSaves(3000) : false)).catch(() => false),
      new Promise<boolean>((resolve) => { timer = setTimeout(() => resolve(false), 3000); }),
    ]).finally(() => clearTimeout(timer));
    const hasInMemoryDrafts = !saved || heldSaves.getSnapshot().length > 0;
    const hasUnsent = hasInMemoryDrafts || (activeUserId
      ? await hasUnsentOfflineWork(activeUserId).catch(() => false)
      : false);
    if (hasUnsent) {
      pendingSignOutBeforeRef.current = onBeforeSignOut;
      setShowUnsentSignOutModal(true);
      return;
    }
    await onBeforeSignOut?.();
    await signOut();
  }, [signOut, userId]);

  const handleConfirmUnsentSignOut = useCallback(() => {
    const before = pendingSignOutBeforeRef.current;
    pendingSignOutBeforeRef.current = undefined;
    setShowUnsentSignOutModal(false);
    void (async () => {
      await before?.();
      await signOut();
    })();
  }, [signOut]);

  const handleCancelUnsentSignOut = useCallback(() => {
    pendingSignOutBeforeRef.current = undefined;
    setShowUnsentSignOutModal(false);
  }, []);

  const updateProfile = useCallback(async (fullName: string) => {
    const { data, error } = await supabase.auth.updateUser({
      data: { full_name: fullName },
    });
    // Not after a sign-out that happened while this was saving
    if (!error && data.user && data.user.id === sessionRef.current?.user.id) {
      setUser(data.user);
    }
    return { error };
  }, []);

  // Verify current password for step-up authentication (sensitive actions)
  // NOTE: signInWithPassword may fire onAuthStateChange and refresh tokens.
  // This is acceptable - it validates credentials without creating a new session.
  const verifyPassword = useCallback(async (password: string): Promise<{ success: boolean; error?: string }> => {
    if (!user?.email) {
      return { success: false, error: 'No user logged in' };
    }

    const { error } = await supabase.auth.signInWithPassword({
      email: user.email,
      password,
    });

    if (error) {
      return { success: false, error: 'Incorrect password' };
    }

    // Track successful re-auth for grace window
    setLastReauthAt(Date.now());
    return { success: true };
  }, [user?.email]);

  const confirmAccountDeletion = useCallback(async (
    password: string
  ): Promise<{ success: boolean; confirmationToken?: string; error?: string }> => {
    const result = await confirmAccountDeletionWithPassword(password);

    if (result.error || !result.confirmationToken) {
      return {
        success: false,
        error: result.error?.message ?? 'Could not confirm account deletion',
      };
    }

    setLastReauthAt(Date.now());
    return {
      success: true,
      confirmationToken: result.confirmationToken,
    };
  }, []);

  const startAccountDeletionOtp = useCallback(async (): Promise<{ success: boolean; error?: string }> => {
    const result = await startAccountDeletionEmailOtp();

    if (result.error || !result.success) {
      return {
        success: false,
        error: result.error?.message ?? 'Could not send verification code',
      };
    }

    return { success: true };
  }, []);

  const confirmAccountDeletionOtp = useCallback(async (
    otp: string
  ): Promise<{ success: boolean; confirmationToken?: string; error?: string }> => {
    const result = await confirmAccountDeletionWithEmailOtp(otp);

    if (result.error || !result.confirmationToken) {
      return {
        success: false,
        error: result.error?.message ?? 'Could not verify code',
      };
    }

    setLastReauthAt(Date.now());
    return {
      success: true,
      confirmationToken: result.confirmationToken,
    };
  }, []);

  // Mark re-auth timestamp (for OAuth users who verify via email confirmation)
  const markReauth = useCallback(() => {
    setLastReauthAt(Date.now());
  }, []);

  // Check if user recently re-authenticated (within grace window)
  const isRecentlyReauthed = useCallback(() => {
    if (!lastReauthAt) return false;
    return Date.now() - lastReauthAt < REAUTH_GRACE_WINDOW_MS;
  }, [lastReauthAt]);

  // Offboarding ("Letting Go") - initiate account departure with 14-day grace period
  const initiateOffboarding = useCallback(async (confirmationToken: string) => {
    const { request, error } = await requestAccountDeletion(confirmationToken);
    if (!error) {
      setAccountDeletionRequest(request);
    }
    return { error };
  }, []);

  // Cancel offboarding - user decided to stay
  const cancelOffboarding = useCallback(async () => {
    const { request, error } = await cancelAccountDeletion();
    if (!error) {
      setAccountDeletionRequest(request);
    }
    return { error };
  }, []);

  // Computed: is the user in departure grace period?
  const activeAccountDeletionRequest = isActiveAccountDeletionRequest(accountDeletionRequest)
    ? accountDeletionRequest
    : null;
  const isDeparting = Boolean(activeAccountDeletionRequest);

  // Computed: days until account release (null if not departing)
  function calculateDaysUntilRelease(): number | null {
    if (!activeAccountDeletionRequest) return null;
    const releaseDate = new Date(activeAccountDeletionRequest.release_at);
    const msRemaining = releaseDate.getTime() - Date.now();
    const daysRemaining = Math.ceil(msRemaining / (24 * 60 * 60 * 1000));
    return Math.max(0, daysRemaining);
  }
  const daysUntilRelease = calculateDaysUntilRelease();
  const contextValue = useMemo<AuthContextType>(() => ({
    user,
    session,
    loading,
    isPasswordRecovery,
    clearPasswordRecovery,
    signIn,
    signInWithGoogle,
    signInWithGitHub,
    signUp,
    signOut,
    requestSignOut,
    resetPassword,
    updatePassword,
    updateProfile,
    initiateOffboarding,
    cancelOffboarding,
    accountDeletionRequest,
    isDeparting,
    daysUntilRelease,
    isHydrating,
    lateDownloads,
    hydrateOfflineDb,
    verifyPassword,
    confirmAccountDeletion,
    startAccountDeletionOtp,
    confirmAccountDeletionOtp,
    markReauth,
    lastReauthAt,
    isRecentlyReauthed,
  }), [
    user,
    session,
    loading,
    isPasswordRecovery,
    clearPasswordRecovery,
    signOut,
    requestSignOut,
    updateProfile,
    initiateOffboarding,
    cancelOffboarding,
    accountDeletionRequest,
    isDeparting,
    daysUntilRelease,
    isHydrating,
    lateDownloads,
    hydrateOfflineDb,
    verifyPassword,
    confirmAccountDeletion,
    startAccountDeletionOtp,
    confirmAccountDeletionOtp,
    markReauth,
    lastReauthAt,
    isRecentlyReauthed,
  ]);

  return (
    <AuthContext.Provider value={contextValue}>
      {children}
      {showUnsentSignOutModal && (
        <SafeNoticeBoundary
          fallback={
            <div
              role="alertdialog"
              aria-modal="true"
              className="fixed bottom-6 left-4 right-4 z-50 mx-auto flex max-w-md flex-wrap items-center justify-between gap-3 px-4 py-3 text-sm"
              style={{
                background: 'var(--color-bg-primary)',
                borderRadius: 'var(--radius-plain)',
                border: '1px solid var(--glass-border)',
                color: 'var(--color-text-primary)',
              }}
            >
              <span className="basis-full">
                You have unsaved or unsent changes. Signing out removes local notes from this device.
              </span>
              <div className="flex gap-2">
                <button
                  type="button"
                  onClick={handleCancelUnsentSignOut}
                  className="focus-ring px-3 py-1.5 rounded-[var(--radius-button)] text-xs font-medium"
                  style={{ background: 'var(--color-cta-bg)', color: 'var(--color-cta-text)' }}
                >
                  Cancel
                </button>
                <button
                  type="button"
                  onClick={handleConfirmUnsentSignOut}
                  className="focus-ring px-3 py-1.5 rounded-[var(--radius-button)] text-xs font-medium"
                  style={{
                    background: 'transparent',
                    color: 'var(--color-destructive)',
                    border: '1px solid var(--glass-border)',
                  }}
                >
                  Sign out anyway
                </button>
              </div>
            </div>
          }
        >
          <Suspense fallback={null}>
            <UnsentSignOutModal
              isOpen={showUnsentSignOutModal}
              onCancel={handleCancelUnsentSignOut}
              onConfirmSignOut={handleConfirmUnsentSignOut}
            />
          </Suspense>
        </SafeNoticeBoundary>
      )}
    </AuthContext.Provider>
  );
}

// Re-exported so callers keep one import. Code on the landing path imports
// './authState' instead: this module imports Supabase (item 61, step 5).
// eslint-disable-next-line react-refresh/only-export-components
export { useAuth } from './authState';
