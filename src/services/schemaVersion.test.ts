import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';

const mockMaybeSingle = vi.fn();
const mockSelect = vi.fn(() => ({ maybeSingle: mockMaybeSingle }));
const mockFrom = vi.fn(() => ({ select: mockSelect }));
const mockOwnTable = vi.fn((_userId: string, table: string) => mockFrom(table));

vi.mock('../lib/supabase', () => ({
  supabase: { from: (...args: unknown[]) => mockFrom(...(args as [])) },
  ownTable: (userId: string, table: string) => mockOwnTable(userId, table),
}));

import {
  CLIENT_VERSION,
  ClientOutdatedError,
  REQUIRED_SCHEMA_VERSION,
  assertClientCanSendWrite,
  blocksWrites,
  checkClientVersion,
  checkSchemaCompatibility,
  evaluateClientVersion,
  evaluateSchemaCompatibility,
  getClientVersionStatus,
  isClientOutdated,
  refreshClientVersion,
  resetClientVersionForTests,
  subscribeClientVersion,
} from './schemaVersion';

function setOnline(online: boolean) {
  Object.defineProperty(navigator, 'onLine', { configurable: true, value: online });
}

beforeEach(() => {
  vi.clearAllMocks();
  resetClientVersionForTests();
  vi.spyOn(console, 'warn').mockImplementation(() => undefined);
  setOnline(true);
});

afterEach(() => {
  vi.restoreAllMocks();
});

describe('evaluateSchemaCompatibility', () => {
  it('allows writes when the database is at the required level', () => {
    expect(evaluateSchemaCompatibility(3, 3)).toEqual({ status: 'ok', appliedVersion: 3 });
  });

  it('allows writes when the database is ahead of the client', () => {
    // A database migrated before the client rolls out is the normal deploy order.
    expect(evaluateSchemaCompatibility(4, 3)).toEqual({ status: 'ok', appliedVersion: 4 });
  });

  it('refuses writes when the client is ahead of the database', () => {
    expect(evaluateSchemaCompatibility(2, 3)).toEqual({
      status: 'database-behind',
      appliedVersion: 2,
      requiredVersion: 3,
    });
  });

  it('defaults to the version this build requires', () => {
    expect(evaluateSchemaCompatibility(REQUIRED_SCHEMA_VERSION).status).toBe('ok');
    expect(evaluateSchemaCompatibility(REQUIRED_SCHEMA_VERSION - 1).status).toBe(
      'database-behind'
    );
  });
});

describe('blocksWrites', () => {
  it('blocks only on a definite mismatch', () => {
    expect(blocksWrites({ status: 'database-behind', appliedVersion: 1, requiredVersion: 2 })).toBe(
      true
    );
    expect(blocksWrites({ status: 'ok', appliedVersion: 2 })).toBe(false);
    expect(blocksWrites({ status: 'unknown', reason: 'offline' })).toBe(false);
    expect(blocksWrites({ status: 'unknown', reason: 'unreachable' })).toBe(false);
    expect(blocksWrites({ status: 'unknown', reason: 'not-provisioned' })).toBe(false);
  });
});

describe('checkSchemaCompatibility', () => {
  it('reads the applied version and compares it', async () => {
    mockMaybeSingle.mockResolvedValue({ data: { version: 5 }, error: null });

    await expect(checkSchemaCompatibility(5)).resolves.toEqual({
      status: 'ok',
      appliedVersion: 5,
    });
    expect(mockFrom).toHaveBeenCalledWith('schema_version');
  });

  it('reports a database behind the client', async () => {
    mockMaybeSingle.mockResolvedValue({ data: { version: 1 }, error: null });

    await expect(checkSchemaCompatibility(2)).resolves.toEqual({
      status: 'database-behind',
      appliedVersion: 1,
      requiredVersion: 2,
    });
  });

  it('does not even ask when the device is offline', async () => {
    setOnline(false);

    await expect(checkSchemaCompatibility(2)).resolves.toEqual({
      status: 'unknown',
      reason: 'offline',
    });
    expect(mockFrom).not.toHaveBeenCalled();
  });

  it('fails open when the query errors', async () => {
    // A reader on a bad connection must not be locked out of their own notes.
    mockMaybeSingle.mockResolvedValue({
      data: null,
      error: { code: '08006', message: 'connection failure' },
    });

    await expect(checkSchemaCompatibility(2)).resolves.toEqual({
      status: 'unknown',
      reason: 'unreachable',
    });
  });

  it('fails open when the call throws', async () => {
    mockMaybeSingle.mockRejectedValue(new Error('network down'));

    await expect(checkSchemaCompatibility(2)).resolves.toEqual({
      status: 'unknown',
      reason: 'unreachable',
    });
  });

  it('treats a missing table as version 0, which is a real answer', async () => {
    // The table is itself a migration: a database without it has not had this one
    // applied, and that is a mismatch rather than an unreachable server.
    mockMaybeSingle.mockResolvedValue({
      data: null,
      error: { code: '42P01', message: 'relation "schema_version" does not exist' },
    });

    await expect(checkSchemaCompatibility(1)).resolves.toEqual({
      status: 'database-behind',
      appliedVersion: 0,
      requiredVersion: 1,
    });
  });

  it('recognises PostgREST reporting the table through its message', async () => {
    mockMaybeSingle.mockResolvedValue({
      data: null,
      error: { message: "Could not find the table 'public.schema_version' in the schema cache" },
    });

    await expect(checkSchemaCompatibility(1)).resolves.toMatchObject({
      status: 'database-behind',
      appliedVersion: 0,
    });
  });

  it('does not block a build that requires nothing, even with no table', async () => {
    mockMaybeSingle.mockResolvedValue({
      data: null,
      error: { code: '42P01', message: 'relation "schema_version" does not exist' },
    });

    await expect(checkSchemaCompatibility(0)).resolves.toEqual({
      status: 'ok',
      appliedVersion: 0,
    });
  });

  it('fails open when the table exists but was never seeded', async () => {
    mockMaybeSingle.mockResolvedValue({ data: null, error: null });

    await expect(checkSchemaCompatibility(2)).resolves.toEqual({
      status: 'unknown',
      reason: 'not-provisioned',
    });
  });

  it('fails open when the row carries a non-numeric version', async () => {
    mockMaybeSingle.mockResolvedValue({ data: { version: 'one' }, error: null });

    await expect(checkSchemaCompatibility(2)).resolves.toEqual({
      status: 'unknown',
      reason: 'not-provisioned',
    });
  });
});

describe('evaluateClientVersion', () => {
  it('allows sending when the client meets or exceeds min_web_version', () => {
    expect(evaluateClientVersion(1, 1)).toEqual({ status: 'ok', clientVersion: 1, minVersion: 1 });
    expect(evaluateClientVersion(1, 2)).toEqual({ status: 'ok', clientVersion: 2, minVersion: 1 });
  });

  it('marks the client outdated when below min_web_version', () => {
    expect(evaluateClientVersion(2, 1)).toEqual({
      status: 'client-outdated',
      clientVersion: 1,
      minVersion: 2,
    });
  });

  it('defaults to CLIENT_VERSION', () => {
    expect(CLIENT_VERSION).toBe(1);
    expect(evaluateClientVersion(CLIENT_VERSION).status).toBe('ok');
    expect(evaluateClientVersion(CLIENT_VERSION + 1).status).toBe('client-outdated');
  });
});

describe('checkClientVersion', () => {
  it('reads min_web_version in its own request via ownTable when userId is provided', async () => {
    mockMaybeSingle.mockResolvedValue({ data: { min_web_version: 1 }, error: null });

    await expect(checkClientVersion('user-1', 1)).resolves.toEqual({
      status: 'ok',
      clientVersion: 1,
      minVersion: 1,
    });
    expect(mockOwnTable).toHaveBeenCalledWith('user-1', 'schema_version');
    expect(mockSelect).toHaveBeenCalledWith('min_web_version');
  });

  it('fails open on missing column 42703 and never returns database-behind', async () => {
    mockMaybeSingle.mockResolvedValue({
      data: null,
      error: { code: '42703', message: 'column schema_version.min_web_version does not exist' },
    });

    const result = await checkClientVersion('user-1', 1);
    expect(result).toEqual({ status: 'unknown', reason: 'unreachable' });
    expect(isClientOutdated(result)).toBe(false);
  });

  it('fails open on missing table 42P01 and thrown network errors', async () => {
    mockMaybeSingle.mockResolvedValueOnce({
      data: null,
      error: { code: '42P01', message: 'relation "schema_version" does not exist' },
    });
    await expect(checkClientVersion('user-1', 1)).resolves.toEqual({
      status: 'unknown',
      reason: 'unreachable',
    });

    mockMaybeSingle.mockRejectedValueOnce(new Error('network down'));
    await expect(checkClientVersion('user-1', 1)).resolves.toEqual({
      status: 'unknown',
      reason: 'unreachable',
    });
  });

  it('fails open when offline without calling supabase', async () => {
    setOnline(false);
    await expect(checkClientVersion('user-1', 1)).resolves.toEqual({
      status: 'unknown',
      reason: 'offline',
    });
    expect(mockFrom).not.toHaveBeenCalled();
  });

  it('fails open when row is empty or non-integer', async () => {
    mockMaybeSingle.mockResolvedValueOnce({ data: null, error: null });
    await expect(checkClientVersion('user-1', 1)).resolves.toEqual({
      status: 'unknown',
      reason: 'not-provisioned',
    });

    mockMaybeSingle.mockResolvedValueOnce({ data: { min_web_version: 1.5 }, error: null });
    await expect(checkClientVersion('user-1', 1)).resolves.toEqual({
      status: 'unknown',
      reason: 'not-provisioned',
    });
  });
});

describe('refreshClientVersion and persistence', () => {
  it('retains a confirmed outdated state across offline drops and offline restarts', async () => {
    const listener = vi.fn();
    const unsubscribe = subscribeClientVersion(listener);

    mockMaybeSingle.mockResolvedValueOnce({ data: { min_web_version: 2 }, error: null });
    await expect(refreshClientVersion('user-1', 1)).resolves.toEqual({
      status: 'client-outdated',
      clientVersion: 1,
      minVersion: 2,
    });
    expect(isClientOutdated()).toBe(true);
    expect(listener).toHaveBeenCalledWith({
      status: 'client-outdated',
      clientVersion: 1,
      minVersion: 2,
    });

    // Losing connectivity does not clear a confirmed restriction.
    setOnline(false);
    await expect(refreshClientVersion('user-1', 1)).resolves.toEqual({
      status: 'client-outdated',
      clientVersion: 1,
      minVersion: 2,
    });
    expect(isClientOutdated()).toBe(true);

    // Simulating an offline restart (in-memory reset, localStorage preserved).
    resetClientVersionForTests({ clearStorage: false });
    expect(getClientVersionStatus(1)).toEqual({
      status: 'client-outdated',
      clientVersion: 1,
      minVersion: 2,
    });
    expect(isClientOutdated()).toBe(true);

    // Upgrading to a build that meets the stored floor clears the persisted block.
    resetClientVersionForTests({ clearStorage: false });
    expect(getClientVersionStatus(2)).toEqual({
      status: 'unknown',
      reason: 'unreachable',
    });
    expect(isClientOutdated()).toBe(false);

    unsubscribe();
  });

  it('rechecks on subsequent calls (does not cache ok) and unblocks when floor is lowered', async () => {
    mockMaybeSingle.mockResolvedValueOnce({ data: { min_web_version: 1 }, error: null });
    await expect(refreshClientVersion('user-1', 1)).resolves.toEqual({
      status: 'ok',
      clientVersion: 1,
      minVersion: 1,
    });

    // Server raises floor while app is open -> next refresh catches it.
    mockMaybeSingle.mockResolvedValueOnce({ data: { min_web_version: 3 }, error: null });
    await expect(refreshClientVersion('user-1', 1)).resolves.toEqual({
      status: 'client-outdated',
      clientVersion: 1,
      minVersion: 3,
    });

    // Server lowers floor again -> next refresh unblocks it.
    mockMaybeSingle.mockResolvedValueOnce({ data: { min_web_version: 1 }, error: null });
    await expect(refreshClientVersion('user-1', 1)).resolves.toEqual({
      status: 'ok',
      clientVersion: 1,
      minVersion: 1,
    });
    expect(isClientOutdated()).toBe(false);
  });

  it('assertClientCanSendWrite throws ClientOutdatedError when outdated and allows ok/unknown', async () => {
    mockMaybeSingle.mockResolvedValueOnce({ data: { min_web_version: 2 }, error: null });
    await expect(assertClientCanSendWrite('user-1', 1)).rejects.toBeInstanceOf(ClientOutdatedError);

    mockMaybeSingle.mockResolvedValueOnce({ data: { min_web_version: 1 }, error: null });
    await expect(assertClientCanSendWrite('user-1', 1)).resolves.toBeUndefined();

    // Missing column fails open.
    mockMaybeSingle.mockResolvedValueOnce({
      data: null,
      error: { code: '42703', message: 'missing column' },
    });
    await expect(assertClientCanSendWrite('user-1', 1)).resolves.toBeUndefined();
  });
});
