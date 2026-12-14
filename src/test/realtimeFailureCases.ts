import { afterEach, beforeEach, describe, expect, it, vi, type Mock } from 'vitest';
import { createMockChannel } from './factories';

// Safari throws from `new WebSocket()` when the socket is refused, and the
// realtime client turns that into this error from channel.subscribe().
export const REFUSED_SOCKET = new Error('WebSocket not available: The operation is insecure.');

interface RealtimeClientMock {
  channel: Mock;
  removeChannel: Mock;
}

/**
 * Cases every realtime subscribe function must pass when the socket cannot
 * open. `subscribe` calls the function under test and returns its cleanup.
 * `defaultChannel` is what `client.channel` goes back to after each case.
 */
export function describeRefusedSocket(
  client: RealtimeClientMock,
  subscribe: () => () => void,
  defaultChannel: () => unknown = createMockChannel
): void {
  describe('when the realtime socket cannot open', () => {
    let warn: ReturnType<typeof vi.spyOn>;
    beforeEach(() => {
      warn = vi.spyOn(console, 'warn').mockImplementation(() => {});
    });
    afterEach(() => {
      warn.mockRestore();
      client.channel.mockImplementation(defaultChannel);
      client.removeChannel.mockReset().mockResolvedValue('ok');
    });

    it('does not throw when subscribe() throws, and its cleanup does not throw', () => {
      const channel = createMockChannel();
      channel.subscribe.mockImplementation(() => { throw REFUSED_SOCKET; });
      client.channel.mockReturnValueOnce(channel);

      let cleanup: (() => void) | undefined;
      expect(() => { cleanup = subscribe(); }).not.toThrow();
      expect(typeof cleanup).toBe('function');
      expect(() => cleanup!()).not.toThrow();
      expect(warn).toHaveBeenCalledTimes(1);
      expect(warn).toHaveBeenCalledWith(expect.any(String), REFUSED_SOCKET);
    });

    it('removes the half-built channel so a later subscribe starts clean', () => {
      const failed = createMockChannel();
      failed.subscribe.mockImplementation(() => { throw REFUSED_SOCKET; });
      client.channel.mockReturnValueOnce(failed);
      const cleanup = subscribe();
      expect(client.removeChannel).toHaveBeenCalledWith(failed);

      // Cleanup after a failure does not remove it a second time.
      cleanup();
      expect(client.removeChannel).toHaveBeenCalledTimes(1);
    });

    it('does not throw when removeChannel throws while removing a failed channel', () => {
      const failed = createMockChannel();
      failed.subscribe.mockImplementation(() => { throw REFUSED_SOCKET; });
      client.channel.mockReturnValueOnce(failed);
      client.removeChannel.mockImplementation(() => { throw REFUSED_SOCKET; });

      let cleanup: (() => void) | undefined;
      expect(() => { cleanup = subscribe(); }).not.toThrow();
      expect(client.removeChannel).toHaveBeenCalledWith(failed);
      expect(() => cleanup!()).not.toThrow();
    });

    // See the note on the cleanup rejection case below.
    it('handles the rejection when removeChannel rejects while removing a failed channel', () => {
      const failed = createMockChannel();
      failed.subscribe.mockImplementation(() => { throw REFUSED_SOCKET; });
      client.channel.mockReturnValueOnce(failed);
      const rejected = Promise.reject(REFUSED_SOCKET);
      const then = vi.spyOn(rejected, 'then');
      const original = client.removeChannel;
      const removed: unknown[] = [];
      (client as { removeChannel: unknown }).removeChannel = (channel: unknown) => { removed.push(channel); return rejected; };
      try {
        expect(() => subscribe()).not.toThrow();
        expect(removed).toEqual([failed]);
        expect(then.mock.calls.some(([, onRejected]) => typeof onRejected === 'function')).toBe(true);
      } finally {
        client.removeChannel = original;
        then.mockRestore();
        rejected.catch(() => {});
      }
    });

    it('does not throw when supabase.channel() itself throws', () => {
      client.channel.mockImplementationOnce(() => { throw REFUSED_SOCKET; });

      let cleanup: (() => void) | undefined;
      expect(() => { cleanup = subscribe(); }).not.toThrow();
      expect(() => cleanup!()).not.toThrow();
      expect(client.removeChannel).not.toHaveBeenCalled();
    });

    it('does not throw when removeChannel throws during cleanup', () => {
      const cleanup = subscribe();
      client.removeChannel.mockImplementation(() => { throw REFUSED_SOCKET; });
      expect(() => cleanup()).not.toThrow();
    });

    // The vmThreads pool does not surface unhandled rejections to the test, so
    // check the cause directly: cleanup must attach a rejection handler. A plain
    // function stands in for removeChannel here, because vi.fn() attaches its
    // own handler to every promise it returns.
    it('handles the rejection when removeChannel rejects during cleanup', () => {
      const cleanup = subscribe();
      const rejected = Promise.reject(REFUSED_SOCKET);
      const then = vi.spyOn(rejected, 'then');
      const original = client.removeChannel;
      (client as { removeChannel: unknown }).removeChannel = () => rejected;
      try {
        expect(() => cleanup()).not.toThrow();
        expect(then.mock.calls.some(([, onRejected]) => typeof onRejected === 'function')).toBe(true);
      } finally {
        client.removeChannel = original;
        then.mockRestore();
        rejected.catch(() => {});
      }
    });

    it('subscribes again after a failed attempt, and cleans that one up', () => {
      const failed = createMockChannel();
      failed.subscribe.mockImplementation(() => { throw REFUSED_SOCKET; });
      client.channel.mockReturnValueOnce(failed);
      subscribe()();

      const live = createMockChannel();
      client.channel.mockReturnValueOnce(live);
      const cleanup = subscribe();
      expect(live.subscribe).toHaveBeenCalledTimes(1);
      cleanup();
      expect(client.removeChannel).toHaveBeenLastCalledWith(live);
    });

    it('passes the channel itself to removeChannel on a normal cleanup', () => {
      const live = createMockChannel();
      client.channel.mockReturnValueOnce(live);
      subscribe()();
      expect(client.removeChannel).toHaveBeenCalledWith(live);
      expect(warn).not.toHaveBeenCalled();
    });
  });
}
