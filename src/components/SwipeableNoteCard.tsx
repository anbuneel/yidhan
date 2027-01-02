import { useRef, useState, useCallback, useEffect, memo, type RefObject } from 'react';
import type { Note, NoteDeleteHandler } from '../types';
import { useGestureRuntime, type GestureRuntime } from '../utils/gestureRuntime';
import { NoteCard } from './NoteCard';

interface SwipeableNoteCardProps {
  note: Note;
  onClick: (id: string) => void;
  onDelete: NoteDeleteHandler;
  onTogglePin: (id: string, pinned: boolean) => void;
  disabled?: boolean;
  isCompact?: boolean;
  keepPin?: boolean;
  searchQuery?: string;
  searchMatchTerms?: readonly string[];
  isFocused?: boolean;
}

// Swipe thresholds (in pixels)
const ACTION_THRESHOLD = 80; // Distance to reveal action
const TRIGGER_THRESHOLD = 140; // Distance to auto-trigger action
const VELOCITY_TRIGGER = 1.2; // Velocity to auto-trigger

interface SwipeableNoteCardGestureLayerProps {
  runtime: GestureRuntime;
  containerRef: RefObject<HTMLDivElement | null>;
  cardWrapperRef: RefObject<HTMLDivElement | null>;
  noteId: string;
  pinned: boolean;
  disabled: boolean;
  onTogglePin: (id: string, pinned: boolean) => void;
}

function SwipeableNoteCardGestureLayer({
  runtime,
  containerRef,
  cardWrapperRef,
  noteId,
  pinned,
  disabled,
  onTogglePin,
}: SwipeableNoteCardGestureLayerProps) {
  const { useDrag, SpringValue, animated, config, useSpringReducedMotion } = runtime;
  const [isTriggering, setIsTriggering] = useState(false);
  const reducedMotion = useSpringReducedMotion();

  const applyCardTransform = useCallback(
    (nextX: number) => {
      const wrapper = cardWrapperRef.current;
      if (!wrapper) return;
      wrapper.style.transform = nextX === 0 ? '' : `translate3d(${nextX}px, 0, 0)`;
    },
    [cardWrapperRef]
  );

  // The card's position. A plain SpringValue, not useSpring, as in BottomSheet: useSpring
  // starts its initial props again after every render, and a sync can re-render a card at
  // any moment. That sent the card back to 0 under a resting finger and lost the pin.
  const [x] = useState(() => new SpringValue(0, {
    config: { ...config.stiff, clamp: true },
    onChange: (_result, spring) => applyCardTransform(spring.get()),
  }));

  // Clean up any in-flight inline styles if the gesture layer unmounts mid-drag.
  useEffect(() => {
    const container = containerRef.current;
    const wrapper = cardWrapperRef.current;
    return () => {
      x.stop();
      if (wrapper) wrapper.style.transform = '';
      if (container) container.style.pointerEvents = '';
    };
  }, [containerRef, cardWrapperRef, x]);

  // Haptic feedback helper
  const triggerHaptic = useCallback((intensity: 'light' | 'medium' | 'heavy' = 'medium') => {
    if ('vibrate' in navigator) {
      const duration = intensity === 'light' ? 5 : intensity === 'medium' ? 10 : 20;
      navigator.vibrate(duration);
    }
  }, []);

  // Handle pin action
  const handlePin = useCallback(() => {
    setIsTriggering(true);
    triggerHaptic('medium');

    if (reducedMotion) {
      void x.start({ to: 0, immediate: true });
      applyCardTransform(0);
      onTogglePin(noteId, !pinned);
      setIsTriggering(false);
      return;
    }

    // Bounce animation then toggle pin. Waits for the promise, not `onRest`: it also
    // settles when there is nothing to animate or the card leaves the screen, so a
    // finished swipe always pins.
    void x.start({ to: 0, config: config.wobbly }).then(() => {
      applyCardTransform(0);
      onTogglePin(noteId, !pinned);
      setIsTriggering(false);
    });
  }, [x, applyCardTransform, config.wobbly, noteId, pinned, onTogglePin, reducedMotion, triggerHaptic]);

  // Gesture binding attached directly to cardWrapperRef so NoteCard never remounts
  // when the deferred gesture runtime activates after first paint.
  useDrag(
    ({ movement: [mx], velocity: [vx], direction: [dx], down, cancel, memo = { hapticTriggered: false } }) => {
      if (disabled || isTriggering) {
        cancel?.();
        return;
      }

      // Block left swipe — only allow right
      const clampedMx = Math.max(0, mx);

      // Prevent card click during swipe
      if (clampedMx > 10 && containerRef.current) {
        containerRef.current.style.pointerEvents = 'none';
      }

      // Resistance when swiping beyond threshold
      const resistance = 0.5;
      let targetX = clampedMx;

      if (clampedMx > ACTION_THRESHOLD) {
        targetX = ACTION_THRESHOLD + (clampedMx - ACTION_THRESHOLD) * resistance;
      }

      // Haptic feedback at threshold
      if (!memo.hapticTriggered && clampedMx >= ACTION_THRESHOLD) {
        triggerHaptic('light');
        memo.hapticTriggered = true;
      }

      if (down) {
        // During drag - follow finger
        void x.start({ to: targetX, immediate: true });
      } else {
        // On release
        if (containerRef.current) {
          containerRef.current.style.pointerEvents = '';
        }

        // Check for pin trigger (right swipe)
        if (clampedMx > TRIGGER_THRESHOLD || (clampedMx > ACTION_THRESHOLD && vx > VELOCITY_TRIGGER && dx > 0)) {
          handlePin();
          return memo;
        }

        // Snap back to center
        void x.start({
          to: 0,
          immediate: reducedMotion,
          config: config.stiff,
          onRest: () => applyCardTransform(0),
        });
        if (reducedMotion) {
          applyCardTransform(0);
        }
      }

      return memo;
    },
    {
      target: cardWrapperRef,
      axis: 'x',
      filterTaps: true,
      // Each swipe starts at 0. Without this, `bounds` counts from where the last one ended,
      // and a full swipe after one that stopped just short cannot reach the trigger.
      from: [0, 0],
      bounds: { left: 0, right: 200 },
      rubberband: true,
    }
  );

  // Calculate action visibility
  const pinOpacity = x.to((val) => Math.min(1, Math.max(0, val) / ACTION_THRESHOLD));

  // Scale effect for action icon
  const pinScale = x.to((val) => {
    const progress = Math.max(0, val) / TRIGGER_THRESHOLD;
    return 0.8 + Math.min(progress, 1) * 0.4;
  });

  return (
    <animated.div
      data-testid="swipe-action"
      className="absolute inset-y-0 left-0 flex items-center justify-start pl-6 pointer-events-none"
      style={{
        opacity: pinOpacity,
        background: pinned
          ? 'linear-gradient(to right, var(--color-text-tertiary), var(--color-text-secondary))' // Gray for unpin
          : 'linear-gradient(to right, var(--color-accent), var(--color-accent-hover))', // Accent for pin
        borderRadius: 'var(--radius-card)',
        width: '100%',
      }}
    >
      <animated.div
        style={{ transform: pinScale.to((s) => `scale(${s})`), color: 'var(--color-on-accent)' }}
        className="flex flex-col items-center"
      >
        <svg
          className="size-7"
          fill={pinned ? 'none' : 'currentColor'}
          stroke="currentColor"
          viewBox="0 0 24 24"
        >
          <path
            strokeLinecap="round"
            strokeLinejoin="round"
            strokeWidth={1.5}
            d="M5 5a2 2 0 012-2h10a2 2 0 012 2v16l-7-3.5L5 21V5z"
          />
        </svg>
        <span className="text-xs font-medium mt-1">{pinned ? 'Unpin' : 'Pin'}</span>
      </animated.div>
    </animated.div>
  );
}

/**
 * Swipeable wrapper for NoteCard with iOS-like gesture actions.
 *
 * - Swipe right → Pin/Unpin action
 * - Spring physics loaded after first paint (A1c); card renders and works normally before
 * - Haptic feedback at thresholds
 */
export const SwipeableNoteCard = memo(function SwipeableNoteCard({
  note,
  onClick,
  onDelete,
  onTogglePin,
  disabled = false,
  isCompact = false,
  keepPin,
  searchQuery,
  searchMatchTerms,
  isFocused = false,
}: SwipeableNoteCardProps) {
  const containerRef = useRef<HTMLDivElement>(null);
  const cardWrapperRef = useRef<HTMLDivElement>(null);
  const runtime = useGestureRuntime('after-paint');

  return (
    <div
      ref={containerRef}
      data-testid="swipeable-note-card"
      className="relative overflow-hidden touch-pan-y"
      style={{ borderRadius: 'var(--radius-card)' }}
    >
      {/* Pin action backdrop and drag listener activate once the gesture chunk loads. */}
      {runtime && (
        <SwipeableNoteCardGestureLayer
          runtime={runtime}
          containerRef={containerRef}
          cardWrapperRef={cardWrapperRef}
          noteId={note.id}
          pinned={note.pinned}
          disabled={disabled}
          onTogglePin={onTogglePin}
        />
      )}

      {/* Card wrapper stays the same DOM element before and after gesture activation. */}
      <div
        ref={cardWrapperRef}
        className="relative"
        style={{
          touchAction: 'pan-y',
        }}
      >
        <NoteCard
          note={note}
          onClick={onClick}
          onDelete={onDelete}
          onTogglePin={onTogglePin}
          isFocused={isFocused}
          isCompact={isCompact}
          keepPin={keepPin}
          searchQuery={searchQuery}
          searchMatchTerms={searchMatchTerms}
        />
      </div>
    </div>
  );
}, (prev, next) => prev.note === next.note && prev.disabled === next.disabled && prev.isCompact === next.isCompact && prev.keepPin === next.keepPin && prev.searchQuery === next.searchQuery && prev.searchMatchTerms === next.searchMatchTerms && prev.isFocused === next.isFocused);
