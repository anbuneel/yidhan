import { beforeEach, describe, expect, it, vi } from 'vitest';

const { server } = await vi.hoisted(async () => {
  const { createVaultServer } = await import('../test/accountVaultServer');
  return { server: createVaultServer() };
});
const report = vi.hoisted(() => vi.fn());
vi.mock('../lib/supabase', () => ({ supabase: server.client }));
vi.mock('../utils/reliabilityTelemetry', () => ({ reportReliabilityIssue: report }));

import { markMetadataMoved } from './vaultMarker';
import { MOVED_METADATA } from '../test/accountVaultServer';

beforeEach(() => {
  vi.restoreAllMocks();
  report.mockReset();
  server.reset('user-1');
});

describe('markMetadataMoved', () => {
  it('leaves the marker when user_metadata holds no key, and keeps the other fields', async () => {
    server.account.user_metadata = { full_name: 'Writer' };
    await markMetadataMoved('user-1');
    expect(server.account.user_metadata).toEqual({ full_name: 'Writer', ...MOVED_METADATA });
    expect(report).not.toHaveBeenCalled();
  });

  it.each([
    ['a salt', { encryption_salt: 'c2FsdA==' }],
    ['a vault', { vault: { version: 1 } }],
    ['the marker', MOVED_METADATA],
  ])('writes nothing over %s', async (_name, metadata) => {
    server.account.user_metadata = structuredClone(metadata);
    await markMetadataMoved('user-1');
    expect(server.updateUser).not.toHaveBeenCalled();
    expect(server.getUser).not.toHaveBeenCalled();
  });

  it('writes nothing over a key the session does not know of yet', async () => {
    server.getUser.mockResolvedValue({
      data: { user: { id: 'user-1', user_metadata: { encryption_salt: 'c2FsdA==' } } }, error: null,
    });
    await markMetadataMoved('user-1');
    expect(server.updateUser).not.toHaveBeenCalled();
  });

  it('writes nothing when the browser is signed in to another account', async () => {
    await markMetadataMoved('user-2');
    expect(server.updateUser).not.toHaveBeenCalled();
  });

  it('an account switch after the check cannot send the marker to the other account', async () => {
    server.getUser.mockImplementation(async (token: string) => {
      const user = { id: token, user_metadata: {} };
      server.account.id = 'user-2';
      return { data: { user }, error: null };
    });
    await markMetadataMoved('user-1');
    expect(server.updateUser).toHaveBeenCalledWith('user-1', MOVED_METADATA);
    expect(server.account.user_metadata).toEqual({});
  });

  it('reports a refused write and does not throw', async () => {
    server.updateUser.mockResolvedValue(new Response('{}', { status: 500 }));
    await markMetadataMoved('user-1');
    expect(report).toHaveBeenCalledTimes(1);
  });

  it('does not try, or report, while offline', async () => {
    vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(false);
    await markMetadataMoved('user-1');
    expect(server.updateUser).not.toHaveBeenCalled();
    expect(report).not.toHaveBeenCalled();
  });
});
