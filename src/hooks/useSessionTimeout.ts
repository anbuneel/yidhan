import { useEffect, useRef, useCallback, useState } from 'react';

export interface UseSessionTimeoutOptions {
  /** Minutes before session times out (null = never timeout, default: 30) */
  timeoutMinutes?: number | null;
  /** Minutes before timeout to show warning (default: 5) */
  warningMinutes?: number;
  /** Callback when warning period begins */
  onWarning?: () => void;
  /** Callback when session times out */
  onTimeout?: () => void;
  /** Whether timeout monitoring is active (default: true) */
  enabled?: boolean;
}

export interface UseSessionTimeoutResult {
  /** Start a new period when the user clicks "Stay". False if the limit had already
   *  passed: the session ends instead. */
  extendSession: () => boolean;
  /** End the session now if the limit has passed. Returns true if it did. */
  expireIfDue: () => boolean;
  /** Minutes remaining until timeout (null if not in warning period) */
  minutesRemaining: number | null;
  /** Whether currently in warning period */
  isWarning: boolean;
}

/**
 * Hook that monitors user inactivity and triggers session timeout.
 *
 * Tracks activity events (mousedown, keydown, scroll, touchstart) and
 * resets the timeout timer on any activity. When the warning period begins,
 * it calls onWarning and starts a countdown. If no activity occurs, it
 * calls onTimeout when the full timeout period elapses.
 *
 * Timers stall while a device sleeps, so the clock decides too: the first activity after
 * the limit, or the window coming back, calls onTimeout instead of starting a new period.
 *
 * Uses Zen-inspired approach: session "fades" rather than "expires".
 *
 * @example
 * ```tsx
 * const { extendSession, minutesRemaining } = useSessionTimeout({
 *   timeoutMinutes: 30,
 *   warningMinutes: 5,
 *   onWarning: () => setShowModal(true),
 *   onTimeout: () => signOut(),
 *   enabled: Boolean(user),
 * });
 * ```
 */
export function useSessionTimeout({
  timeoutMinutes = 30,
  warningMinutes = 5,
  onWarning,
  onTimeout,
  enabled = true,
}: UseSessionTimeoutOptions = {}): UseSessionTimeoutResult {
  const timeoutRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const warningRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const countdownRef = useRef<ReturnType<typeof setInterval> | null>(null);
  // Initialize with 0, will be set properly when timeout is reset
  const lastActivityRef = useRef(0);

  const [minutesRemaining, setMinutesRemaining] = useState<number | null>(null);
  const [isWarning, setIsWarning] = useState(false);

  // Stable refs for callbacks to avoid effect re-runs
  const onWarningRef = useRef(onWarning);
  const onTimeoutRef = useRef(onTimeout);
  // Track isWarning in a ref so event handlers see current value without re-registering
  const isWarningRef = useRef(isWarning);

  useEffect(() => {
    onWarningRef.current = onWarning;
    onTimeoutRef.current = onTimeout;
  }, [onWarning, onTimeout]);

  // Keep isWarningRef in sync with isWarning state
  useEffect(() => {
    isWarningRef.current = isWarning;
  }, [isWarning]);

  const clearAllTimers = useCallback(() => {
    if (timeoutRef.current) {
      clearTimeout(timeoutRef.current);
      timeoutRef.current = null;
    }
    if (warningRef.current) {
      clearTimeout(warningRef.current);
      warningRef.current = null;
    }
    if (countdownRef.current) {
      clearInterval(countdownRef.current);
      countdownRef.current = null;
    }
  }, []);

  const expire = useCallback(() => {
    clearAllTimers();
    setIsWarning(false);
    setMinutesRemaining(null);
    lastActivityRef.current = Date.now(); // end it once, not again on the next event
    onTimeoutRef.current?.();
  }, [clearAllTimers]);

  const resetTimeout = useCallback(() => {
    clearAllTimers();
    setMinutesRemaining(null);
    setIsWarning(false);
    lastActivityRef.current = Date.now();

    // Skip timer setup if disabled or timeout is null ("never")
    if (!enabled || timeoutMinutes === null) return;

    const warningMs = (timeoutMinutes - warningMinutes) * 60 * 1000;
    const timeoutMs = timeoutMinutes * 60 * 1000;

    // Set warning timer
    warningRef.current = setTimeout(() => {
      setIsWarning(true);
      setMinutesRemaining(warningMinutes);
      onWarningRef.current?.();

      // Start countdown interval (update every minute)
      countdownRef.current = setInterval(() => {
        const elapsed = Date.now() - lastActivityRef.current;
        const remaining = Math.max(0, Math.ceil((timeoutMs - elapsed) / 60000));
        setMinutesRemaining(remaining);

        if (remaining <= 0) {
          clearInterval(countdownRef.current!);
          countdownRef.current = null;
        }
      }, 60000); // Update every minute
    }, warningMs);

    // Set actual timeout
    timeoutRef.current = setTimeout(expire, timeoutMs);
  }, [enabled, timeoutMinutes, warningMinutes, clearAllTimers, expire]);

  const expireIfDue = useCallback(() => {
    if (!enabled || timeoutMinutes === null || lastActivityRef.current === 0) return false;
    if (Date.now() - lastActivityRef.current < timeoutMinutes * 60 * 1000) return false;
    expire();
    return true;
  }, [enabled, timeoutMinutes, expire]);

  const extendSession = useCallback(() => {
    if (expireIfDue()) return false;
    resetTimeout();
    return true;
  }, [expireIfDue, resetTimeout]);

  // Clear state when hook becomes disabled
  // This is a separate effect to reset state, triggered by the enabled flag
  useEffect(() => {
    if (!enabled) {
      // Use a microtask to avoid synchronous setState warning
      // This is valid because we're responding to a prop change
      queueMicrotask(() => {
        setMinutesRemaining(null);
        setIsWarning(false);
      });
    }
  }, [enabled]);

  // Attach event listeners for user activity
  useEffect(() => {
    if (!enabled) {
      clearAllTimers();
      return;
    }

    const events = ['mousedown', 'keydown', 'touchstart'] as const;

    const handleActivity = () => {
      if (expireIfDue()) return;
      // Only reset if not already in warning state
      // (let the modal handle the reset via extendSession)
      // Use ref to avoid re-registering effect when isWarning changes
      if (!isWarningRef.current) {
        resetTimeout();
      }
    };

    // Coming back is not activity; it only checks the clock
    const handleReturn = () => {
      if (document.visibilityState === 'visible') expireIfDue();
    };

    // Add listeners
    events.forEach((event) => {
      window.addEventListener(event, handleActivity, { passive: true });
    });
    // Scroll needs capture phase: scroll events from nested containers don't bubble
    window.addEventListener('scroll', handleActivity, { passive: true, capture: true });
    window.addEventListener('focus', handleReturn);
    document.addEventListener('visibilitychange', handleReturn);

    // Initialize timeout on mount
    // Use queueMicrotask to avoid synchronous setState warning in effects
    queueMicrotask(resetTimeout);

    return () => {
      events.forEach((event) => {
        window.removeEventListener(event, handleActivity);
      });
      window.removeEventListener('scroll', handleActivity, { capture: true });
      window.removeEventListener('focus', handleReturn);
      document.removeEventListener('visibilitychange', handleReturn);
      clearAllTimers();
    };
  }, [enabled, resetTimeout, expireIfDue, clearAllTimers]);

  return { extendSession, expireIfDue, minutesRemaining, isWarning };
}
