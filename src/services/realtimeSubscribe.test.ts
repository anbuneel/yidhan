import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { subscribeRealtime, type RealtimeClient } from './realtimeSubscribe';
import { REFUSED_SOCKET } from '../test/realtimeFailureCases';

// The client is passed in, so a plain fake does here; no module mock.
function refusingClient(removeChannel: (channel: unknown) => unknown) {
  const channel = { on() { return channel; }, subscribe() { throw REFUSED_SOCKET; } };
  const client = { channel: vi.fn(() => channel), removeChannel: vi.fn(removeChannel) };
  return { channel, client: client as unknown as RealtimeClient & typeof client };
}

const setup = (channel: { subscribe: () => unknown }) => { channel.subscribe(); };
const settle = () => new Promise((resolve) => setTimeout(resolve, 0));

describe('subscribeRealtime after a failed subscribe', () => {
  let warn: ReturnType<typeof vi.spyOn>;
  beforeEach(() => { warn = vi.spyOn(console, 'warn').mockImplementation(() => {}); });
  afterEach(() => warn.mockRestore());

  it('still runs onFailed once when removeChannel throws', async () => {
    const { channel, client } = refusingClient(() => { throw REFUSED_SOCKET; });
    const onFailed = vi.fn();
    expect(() => subscribeRealtime(client, 'name', setup as never, onFailed)).not.toThrow();
    expect(client.removeChannel).toHaveBeenCalledWith(channel);
    await settle();
    expect(onFailed).toHaveBeenCalledTimes(1);
  });

  it('still runs onFailed once when removeChannel rejects, and handles the rejection', async () => {
    const rejected = Promise.reject(REFUSED_SOCKET);
    const then = vi.spyOn(rejected, 'then');
    // A plain function: vi.fn() would attach its own handler to the promise.
    const removed: unknown[] = [];
    const { channel, client } = refusingClient(() => rejected);
    (client as { removeChannel: unknown }).removeChannel = (c: unknown) => { removed.push(c); return rejected; };
    const onFailed = vi.fn();
    try {
      expect(() => subscribeRealtime(client, 'name', setup as never, onFailed)).not.toThrow();
      expect(removed).toEqual([channel]);
      expect(then.mock.calls.some(([, onRejected]) => typeof onRejected === 'function')).toBe(true);
      await settle();
      expect(onFailed).toHaveBeenCalledTimes(1);
    } finally {
      then.mockRestore();
      rejected.catch(() => {});
    }
  });

  it('runs onFailed after the call returns, not inside it', async () => {
    const { client } = refusingClient(() => Promise.resolve('ok'));
    const onFailed = vi.fn();
    subscribeRealtime(client, 'name', setup as never, onFailed);
    expect(onFailed).not.toHaveBeenCalled();
    await Promise.resolve();
    expect(onFailed).toHaveBeenCalledTimes(1);
  });

  it('never runs onFailed when stopped first', async () => {
    const { client } = refusingClient(() => Promise.resolve('ok'));
    const onFailed = vi.fn();
    subscribeRealtime(client, 'name', setup as never, onFailed)();
    await settle();
    expect(onFailed).not.toHaveBeenCalled();
  });

  it('catches and warns when onFailed throws', async () => {
    const { client } = refusingClient(() => Promise.resolve('ok'));
    const broken = new Error('fallback broke');
    subscribeRealtime(client, 'name', setup as never, () => { throw broken; });
    await settle();
    expect(warn).toHaveBeenCalledWith(expect.any(String), broken);
  });

  it('does not run onFailed when the subscribe works', async () => {
    const channel = { on() { return channel; }, subscribe: vi.fn(() => channel) };
    const client = { channel: vi.fn(() => channel), removeChannel: vi.fn(() => Promise.resolve('ok')) };
    const onFailed = vi.fn();
    const stop = subscribeRealtime(client as unknown as RealtimeClient, 'name', setup as never, onFailed);
    await settle();
    expect(onFailed).not.toHaveBeenCalled();
    stop();
    expect(client.removeChannel).toHaveBeenCalledWith(channel);
  });
});
