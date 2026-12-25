import { useEffect, useEffectEvent, useRef } from 'react';

export interface UseIdleTimerOptions {
  /** Minutes of inactivity before onIdle fires (0 = disabled) */
  minutes: number;
  /** Callback when idle timeout is reached */
  onIdle: () => void;
  /** Whether the timer is active */
  enabled: boolean;
}

/**
 * Simple idle timer that fires onIdle after N minutes of inactivity.
 * Tracks mousedown, keydown, touchstart, and scroll events.
 *
 * Timers stall while a device sleeps, so the clock decides too: the first activity after
 * the limit, or the window coming back, fires onIdle instead of starting a new period.
 *
 * Separate from useSessionTimeout to avoid regression risk on the
 * existing session warning/sign-out flow.
 */
export function useIdleTimer({ minutes, onIdle, enabled }: UseIdleTimerOptions): void {
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const lastActivityRef = useRef(0);
  const onIdleRef = useRef(onIdle);

  useEffect(() => {
    onIdleRef.current = onIdle;
  }, [onIdle]);

  const clearTimer = () => {
    if (timerRef.current) clearTimeout(timerRef.current);
    timerRef.current = null;
  };

  const goIdle = useEffectEvent(() => {
    clearTimer();
    lastActivityRef.current = Date.now(); // fire once, not again on the next event
    onIdleRef.current();
  });

  const startPeriod = useEffectEvent(() => {
    clearTimer();
    lastActivityRef.current = Date.now();
    timerRef.current = setTimeout(goIdle, minutes * 60 * 1000);
  });

  /** Returns true when the limit had passed. */
  const goIdleIfDue = useEffectEvent(() => {
    if (Date.now() - lastActivityRef.current < minutes * 60 * 1000) return false;
    goIdle();
    return true;
  });

  const handleActivity = useEffectEvent(() => {
    if (!goIdleIfDue()) startPeriod();
  });

  const handleReturn = useEffectEvent(() => {
    if (document.visibilityState === 'visible') goIdleIfDue();
  });

  useEffect(() => {
    if (!enabled || minutes <= 0) {
      if (timerRef.current) {
        clearTimeout(timerRef.current);
        timerRef.current = null;
      }
      return;
    }

    const ACTIVITY_EVENTS = ['mousedown', 'keydown', 'touchstart'] as const;

    ACTIVITY_EVENTS.forEach((event) => {
      window.addEventListener(event, handleActivity, { passive: true });
    });
    window.addEventListener('scroll', handleActivity, { passive: true, capture: true });
    window.addEventListener('focus', handleReturn);
    document.addEventListener('visibilitychange', handleReturn);

    // Start the initial timer
    startPeriod();

    return () => {
      ACTIVITY_EVENTS.forEach((event) => {
        window.removeEventListener(event, handleActivity);
      });
      window.removeEventListener('scroll', handleActivity, { capture: true });
      window.removeEventListener('focus', handleReturn);
      document.removeEventListener('visibilitychange', handleReturn);
      if (timerRef.current) {
        clearTimeout(timerRef.current);
      }
    };
  }, [enabled, minutes]);
}
