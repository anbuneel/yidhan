import { useRef, useCallback, type ReactNode, type RefObject } from 'react';
import { useGestureRuntime, type GestureRuntime } from '../utils/gestureRuntime';

interface PullToRefreshProps {
  children: ReactNode;
  onRefresh: () => Promise<void>;
  disabled?: boolean;
}

// Pull thresholds
const PULL_THRESHOLD = 80; // Distance to trigger refresh
const MAX_PULL = 120; // Maximum pull distance
const INDICATOR_SIZE = 40;

interface PullToRefreshGestureLayerProps {
  runtime: GestureRuntime;
  containerRef: RefObject<HTMLDivElement | null>;
  onRefresh: () => Promise<void>;
  disabled: boolean;
}

function PullToRefreshGestureLayer({
  runtime,
  containerRef,
  onRefresh,
  disabled,
}: PullToRefreshGestureLayerProps) {
  const { useDrag, useSpring, animated, config, useSpringReducedMotion } = runtime;
  const isRefreshingRef = useRef(false);
  const canPullRef = useRef(false);
  // Cache scrollable element to avoid DOM traversal on every touch
  const scrollableElementRef = useRef<Element | null>(null);
  const reducedMotion = useSpringReducedMotion();

  // Spring animation for pull indicator
  const [{ y, opacity, rotate }, api] = useSpring(() => ({
    y: -INDICATOR_SIZE,
    opacity: 0,
    rotate: 0,
    config: config.stiff,
  }));

  // Haptic feedback helper
  const triggerHaptic = useCallback((intensity: 'light' | 'medium' | 'heavy' = 'medium') => {
    if ('vibrate' in navigator) {
      const duration = intensity === 'light' ? 5 : intensity === 'medium' ? 10 : 20;
      navigator.vibrate(duration);
    }
  }, []);

  // Handle refresh action
  const handleRefresh = useCallback(async () => {
    if (isRefreshingRef.current) return;

    isRefreshingRef.current = true;
    triggerHaptic('medium');

    // Show refreshing state (no spin loop when reduced motion is enabled)
    api.start(
      reducedMotion
        ? {
            y: PULL_THRESHOLD / 2,
            opacity: 1,
            rotate: 0,
            loop: false,
            immediate: true,
          }
        : {
            y: PULL_THRESHOLD / 2,
            opacity: 1,
            rotate: 360,
            config: { duration: 1000 },
            loop: true,
          }
    );

    try {
      await onRefresh();
    } finally {
      // Hide indicator
      api.start({
        y: -INDICATOR_SIZE,
        opacity: 0,
        rotate: 0,
        loop: false,
        immediate: reducedMotion,
        config: config.stiff,
        onRest: () => {
          isRefreshingRef.current = false;
        },
      });
      if (reducedMotion) {
        isRefreshingRef.current = false;
      }
    }
  }, [api, config.stiff, onRefresh, reducedMotion, triggerHaptic]);

  // Helper to check if element is truly scrollable (not just overflow-hidden)
  const isScrollable = useCallback((el: Element): boolean => {
    // Must have overflow content
    if (el.scrollHeight <= el.clientHeight) return false;

    // Check computed overflow-y style (must be 'auto' or 'scroll', not 'hidden')
    const style = window.getComputedStyle(el);
    const overflowY = style.overflowY;
    return overflowY === 'auto' || overflowY === 'scroll';
  }, []);

  // Find the first actually scrollable child (depth-first, limited depth)
  const findScrollableChild = useCallback((element: Element, depth = 0): Element | null => {
    if (depth > 5) return null; // Limit recursion depth for performance

    for (const child of Array.from(element.children)) {
      if (isScrollable(child)) {
        return child;
      }
      const nested = findScrollableChild(child, depth + 1);
      if (nested) return nested;
    }
    return null;
  }, [isScrollable]);

  // Get scroll position, caching the scrollable element for performance
  const getScrollTop = useCallback(() => {
    if (!containerRef.current) return 0;

    // Check if the container itself is scrolling
    if (containerRef.current.scrollTop > 0) {
      return containerRef.current.scrollTop;
    }

    // Use cached scrollable element if available and still valid
    if (scrollableElementRef.current && containerRef.current.contains(scrollableElementRef.current)) {
      return scrollableElementRef.current.scrollTop;
    }

    // Find and cache the scrollable element
    const scrollableChild = findScrollableChild(containerRef.current);
    if (scrollableChild) {
      scrollableElementRef.current = scrollableChild;
      return scrollableChild.scrollTop;
    }

    // Fallback to document scroll
    return document.documentElement.scrollTop || document.body.scrollTop;
  }, [containerRef, findScrollableChild]);

  // Gesture binding attached directly to containerRef so children never remount
  // when the deferred gesture runtime activates after first paint.
  useDrag(
    ({ movement: [, my], down, first, memo = { hapticTriggered: false } }) => {
      if (disabled || isRefreshingRef.current) return memo;

      // Check if at top of scroll on first touch
      if (first) {
        const scrollTop = getScrollTop();
        canPullRef.current = scrollTop <= 0;
      }

      // Only allow pull when at top
      if (!canPullRef.current) return memo;

      // Only respond to downward pull
      if (my < 0) {
        api.start({ y: -INDICATOR_SIZE, opacity: 0, rotate: 0, immediate: true });
        return memo;
      }

      // Apply resistance
      const resistance = 0.4;
      const pullDistance = Math.min(my * resistance, MAX_PULL);

      // Haptic feedback at threshold
      if (!memo.hapticTriggered && pullDistance >= PULL_THRESHOLD) {
        triggerHaptic('light');
        memo.hapticTriggered = true;
      }

      // Calculate indicator state
      const progress = Math.min(pullDistance / PULL_THRESHOLD, 1);

      if (down) {
        api.start({
          y: pullDistance - INDICATOR_SIZE / 2,
          opacity: progress,
          rotate: progress * 180,
          immediate: true,
        });
      } else {
        // On release
        if (pullDistance >= PULL_THRESHOLD) {
          handleRefresh();
        } else {
          // Snap back
          api.start({
            y: -INDICATOR_SIZE,
            opacity: 0,
            rotate: 0,
            immediate: reducedMotion,
            config: config.stiff,
          });
        }
      }

      return memo;
    },
    {
      target: containerRef,
      axis: 'y',
      // No `filterTaps` here. That filter stops every click whose gesture it did not
      // see as a tap, and this gesture listens to touch events only: it never sees a
      // mouse, trackpad or pen press, so it stopped every such click inside the
      // library. On a touchscreen laptop no card could be opened, pinned or deleted
      // once the gesture chunk loaded.
      //
      // What stops a click after a pull now: browsers send no click after a touch
      // pan. That is the only protection for controls outside a card (the arrange
      // bar, chapter toggles, a locked card's Retry). Inside a card there is a second
      // one, but only sometimes: the card's own drag (SwipeableNoteCard) filters the
      // click if more than 3px of pointermove reaches it before the browser cancels
      // the pointer for the pan. If the browser cancels sooner, the card does not
      // filter it either.
      // 3px is the start distance `filterTaps` used to set, so the pull starts where
      // it did.
      threshold: 3,
      pointer: { touch: true },
    }
  );

  return (
    <animated.div
      className="absolute left-1/2 -translate-x-1/2 z-50 pointer-events-none"
      style={{
        y,
        opacity,
        width: INDICATOR_SIZE,
        height: INDICATOR_SIZE,
      }}
    >
      <animated.div
        className="size-full rounded-full flex items-center justify-center shadow-[var(--shadow-lg)]"
        style={{
          transform: rotate.to((r) => `rotate(${r}deg)`),
          background: 'var(--color-bg-secondary)',
          border: '2px solid var(--color-accent)',
        }}
      >
        {/* Yidhan refresh icon */}
        <svg
          className="size-5"
          style={{ color: 'var(--color-accent)' }}
          fill="none"
          stroke="currentColor"
          viewBox="0 0 24 24"
        >
          <path
            strokeLinecap="round"
            strokeLinejoin="round"
            strokeWidth={1.5}
            d="M4 4v5h.582m15.356 2A8.001 8.001 0 004.582 9m0 0H9m11 11v-5h-.581m0 0a8.003 8.003 0 01-15.357-2m15.357 2H15"
          />
        </svg>
      </animated.div>
    </animated.div>
  );
}

/**
 * Pull-to-refresh wrapper component with iOS-like behavior.
 *
 * - Pull down from top to trigger refresh
 * - Shows Yidhan-branded refresh indicator
 * - Spring physics loaded after first paint (A1c); list renders and scrolls normally before
 * - Haptic feedback at threshold
 */
export function PullToRefresh({
  children,
  onRefresh,
  disabled = false,
}: PullToRefreshProps) {
  const containerRef = useRef<HTMLDivElement>(null);
  const runtime = useGestureRuntime('after-paint');

  return (
    <div
      ref={containerRef}
      className="relative h-full overflow-auto"
      style={{ touchAction: 'pan-y' }}
    >
      {/* Pull indicator and drag listener activate once the gesture chunk loads. */}
      {runtime && (
        <PullToRefreshGestureLayer
          runtime={runtime}
          containerRef={containerRef}
          onRefresh={onRefresh}
          disabled={disabled}
        />
      )}

      {/* Content */}
      {children}
    </div>
  );
}
