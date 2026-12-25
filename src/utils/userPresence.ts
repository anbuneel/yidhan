/** Calls `check` when the app comes back to the foreground. Returns the clean-up. */
export function onForeground(check: () => void): () => void {
  const onVisibilityChange = () => {
    if (document.visibilityState === 'visible') check();
  };
  window.addEventListener('focus', check);
  document.addEventListener('visibilitychange', onVisibilityChange);
  return () => {
    window.removeEventListener('focus', check);
    document.removeEventListener('visibilitychange', onVisibilityChange);
  };
}

/** Calls `handler` on a click, key, touch or scroll anywhere. Returns the clean-up. */
export function onActivity(handler: () => void): () => void {
  const events = ['mousedown', 'keydown', 'touchstart', 'scroll'];
  // Scroll needs the capture phase: scroll events from nested containers do not bubble.
  const optionsFor = (event: string) => ({ passive: true, capture: event === 'scroll' });
  events.forEach((event) => window.addEventListener(event, handler, optionsFor(event)));
  return () => events.forEach((event) => window.removeEventListener(event, handler, optionsFor(event)));
}
