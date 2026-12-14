import type { RealtimeChannel, SupabaseClient } from '@supabase/supabase-js';

const FAILED_MESSAGE = 'Live updates are off. Sync carries on without them.';
const CALLBACK_FAILED_MESSAGE = 'A live updates fallback failed.';

/**
 * The part of the Supabase client this helper uses. The caller passes its own
 * client. The helper does not import one: under the vmThreads test pool a
 * shared module keeps the first test file's mock, so each service hands over
 * the client it already holds.
 */
export type RealtimeClient = Pick<SupabaseClient, 'channel' | 'removeChannel'>;

// Remove a channel without letting a throw or a rejection escape.
function removeQuietly(client: RealtimeClient, channel: RealtimeChannel): void {
  try {
    void Promise.resolve(client.removeChannel(channel)).catch(() => {});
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
 * subscribe with the same name starts clean. The app carries on with pull sync.
 *
 * `setup` adds the listeners and calls `subscribe()`. After a failure,
 * `onFailed` runs once in a microtask, as a subscribe callback would run
 * later, and not at all if the returned function was called first. A throw
 * from `onFailed` is caught. The returned function removes the channel and
 * never throws.
 */
export function subscribeRealtime(
  client: RealtimeClient,
  name: string,
  setup: (channel: RealtimeChannel) => void,
  onFailed?: () => void
): () => void {
  let channel: RealtimeChannel | null = null;
  let stopped = false;
  try {
    channel = client.channel(name);
    setup(channel);
  } catch (error) {
    console.warn(FAILED_MESSAGE, error);
    if (channel) removeQuietly(client, channel);
    channel = null;
    if (onFailed) {
      queueMicrotask(() => {
        if (stopped) return;
        try {
          onFailed();
        } catch (callbackError) {
          console.warn(CALLBACK_FAILED_MESSAGE, callbackError);
        }
      });
    }
  }
  return () => {
    stopped = true;
    if (!channel) return;
    const current = channel;
    channel = null;
    removeQuietly(client, current);
  };
}
