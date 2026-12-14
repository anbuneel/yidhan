import type { RealtimeChannel } from '@supabase/supabase-js';
import { supabase } from '../lib/supabase';

const FAILED_MESSAGE = 'Live updates are off. Sync carries on without them.';

// Remove a channel without letting a throw or a rejection escape.
function removeQuietly(channel: RealtimeChannel): void {
  try {
    void Promise.resolve(supabase.removeChannel(channel)).catch(() => {});
  } catch {
    // Nothing to do: the channel is gone or was never live.
  }
}

/**
 * Open a realtime channel and subscribe it. A failure never escapes.
 *
 * Safari throws from `new WebSocket()` when the socket is refused (a content
 * policy, a blocker, a strict network). `channel.subscribe()` opens the socket
 * at once, so that throw used to reach the error boundary and take the app
 * down. Here it is caught: the half-built channel is removed, so a later
 * subscribe with the same name starts clean, and `onFailed` runs. The app
 * carries on with pull sync.
 *
 * `setup` adds the listeners and calls `subscribe()`. The returned function
 * removes the channel and never throws.
 */
export function subscribeRealtime(
  name: string,
  setup: (channel: RealtimeChannel) => void,
  onFailed?: () => void
): () => void {
  let channel: RealtimeChannel | null = null;
  try {
    channel = supabase.channel(name);
    setup(channel);
  } catch (error) {
    console.warn(FAILED_MESSAGE, error);
    if (channel) removeQuietly(channel);
    channel = null;
    onFailed?.();
  }
  return () => {
    if (!channel) return;
    const current = channel;
    channel = null;
    removeQuietly(current);
  };
}
