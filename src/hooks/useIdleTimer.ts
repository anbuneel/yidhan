import { useEffect, useEffectEvent, useRef } from 'react';
import { onActivity, onForeground } from '../utils/userPresence';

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

  useEffect(() => {
    if (!enabled || minutes <= 0) {
      if (timerRef.current) {
        clearTimeout(timerRef.current);
        timerRef.current = null;
      }
      return;
    }

    const stopActivity = onActivity(handleActivity);
    // Coming back is not activity; it only checks the clock
    const stopForeground = onForeground(goIdleIfDue);

    // Start the initial timer
    startPeriod();

    return () => {
      stopActivity();
      stopForeground();
      if (timerRef.current) {
        clearTimeout(timerRef.current);
      }
    };
  }, [enabled, minutes]);
}
