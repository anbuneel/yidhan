import { describe, it, expect, vi, beforeEach } from 'vitest';
import {
  buildAlertEnvelope,
  buildCheckInEnvelope,
  createSentryReporter,
  parseSentryDsn,
} from '../../supabase/functions/process-account-deletions/sentry.ts';
import {
  processRequest,
  runWorker,
  type AccountDeletionHealthRow,
  type AccountDeletionRequest,
  type WorkerDbClient,
} from '../../supabase/functions/process-account-deletions/worker.ts';

const TEST_DSN = 'https://publickey123@o12345.ingest.sentry.io/987654';
const SENSITIVE_USER_ID = '11111111-2222-3333-4444-555555555555';
const SENSITIVE_EMAIL = 'private-reader@example.com';
const SENSITIVE_RAW_ERROR = `duplicate key violates constraint for ${SENSITIVE_EMAIL} (${SENSITIVE_USER_ID})`;

function makeRequest(overrides: Partial<AccountDeletionRequest> = {}): AccountDeletionRequest {
  return {
    user_id: SENSITIVE_USER_ID,
    requested_at: '2026-12-01T00:00:00.000Z',
    release_at: '2026-12-15T00:00:00.000Z',
    status: 'processing',
    cancelled_at: null,
    attempt_count: 1,
    processing_worker_id: 'worker-1',
    app_data_deleted_at: null,
    ...overrides,
  };
}

function makeFakeClient(options: {
  claimed?: AccountDeletionRequest[];
  claimError?: unknown;
  beforeDeleteRow?: AccountDeletionRequest | null;
  beforeDeleteError?: unknown;
  appDeleteError?: unknown;
  authDeleteError?: unknown;
  health?: AccountDeletionHealthRow | null;
  healthError?: unknown;
} = {}) {
  const audits: Record<string, unknown>[] = [];
  const rpcCalls: Array<{ fn: string; args?: unknown }> = [];
  const deleteUserCalls: string[] = [];

  const healthRow: AccountDeletionHealthRow = options.health ?? {
    overdue_count: 0,
    repeated_failure_count: 0,
    stale_processing_count: 0,
    oldest_overdue_hours: 0,
    max_attempt_count: 0,
  };

  const client: WorkerDbClient = {
    from(table: string) {
      if (table === 'account_deletion_audit') {
        return {
          insert: async (row: Record<string, unknown>) => {
            audits.push(row);
            return { error: null };
          },
        };
      }
      return {
        select: () => ({
          eq: () => ({
            maybeSingle: async () => ({
              data:
                'beforeDeleteRow' in options
                  ? (options.beforeDeleteRow ?? null)
                  : (options.claimed?.[0] ?? makeRequest()),
              error: options.beforeDeleteError ?? null,
            }),
          }),
        }),
      };
    },
    rpc: async (fn: string, args?: unknown) => {
      rpcCalls.push({ fn, args });
      if (fn === 'claim_due_account_deletions') {
        return {
          data: options.claimError ? null : (options.claimed ?? []),
          error: options.claimError ?? null,
        };
      }
      if (fn === 'delete_account_app_data') {
        return { error: options.appDeleteError ?? null };
      }
      if (fn === 'mark_account_deletion_failed') {
        return { error: null };
      }
      if (fn === 'mark_account_deletion_skipped_cancelled') {
        return { error: null };
      }
      if (fn === 'get_account_deletion_health') {
        return {
          data: options.healthError ? null : options.health === null ? [] : [healthRow],
          error: options.healthError ?? null,
        };
      }
      throw new Error(`Unexpected RPC: ${fn}`);
    },
    auth: {
      admin: {
        deleteUser: async (userId: string) => {
          deleteUserCalls.push(userId);
          return { error: options.authDeleteError ?? null };
        },
      },
    },
  } as WorkerDbClient;

  return { client, audits, rpcCalls, deleteUserCalls };
}

describe('Sentry envelope helper', () => {
  it('parses valid DSNs (including path prefixes) and rejects empty or invalid ones', () => {
    expect(parseSentryDsn(TEST_DSN)).toEqual({
      dsn: TEST_DSN,
      endpoint: 'https://o12345.ingest.sentry.io/api/987654/envelope/',
      publicKey: 'publickey123',
    });
    expect(parseSentryDsn('https://abc@sentry.example.com/subpath/42')).toEqual({
      dsn: 'https://abc@sentry.example.com/subpath/42',
      endpoint: 'https://sentry.example.com/subpath/api/42/envelope/',
      publicKey: 'abc',
    });
    expect(parseSentryDsn('')).toBeNull();
    expect(parseSentryDsn(undefined)).toBeNull();
    expect(parseSentryDsn('not-a-url')).toBeNull();
    expect(parseSentryDsn('https://no-key.sentry.io/123')).toBeNull();
    expect(parseSentryDsn('https://key@sentry.io/not-numeric')).toBeNull();
  });

  it('builds alert and check-in envelopes with accurate byte lengths and no PII', () => {
    const parsed = parseSentryDsn(TEST_DSN)!;
    const alert = buildAlertEnvelope(parsed, {
      code: 'account_deletion_overdue',
      level: 'error',
      counts: {
        overdue_count: 2,
        oldest_overdue_hours: 72,
        'unsafe-key': 99,
        nan_value: Number.NaN,
      },
      environment: 'production',
      eventId: 'a'.repeat(32),
      nowMs: Date.UTC(2026, 11, 28, 3, 30, 0),
    });

    const [envHeader, itemHeader, payload] = alert.trimEnd().split('\n');
    expect(JSON.parse(envHeader)).toMatchObject({ event_id: 'a'.repeat(32), dsn: TEST_DSN });
    expect(JSON.parse(itemHeader)).toEqual({
      type: 'event',
      content_type: 'application/json',
      length: new TextEncoder().encode(payload).byteLength,
    });
    const parsedPayload = JSON.parse(payload);
    expect(parsedPayload.tags).toEqual({
      component: 'process-account-deletions',
      alert_code: 'account_deletion_overdue',
    });
    expect(parsedPayload.extra).toEqual({
      overdue_count: 2,
      oldest_overdue_hours: 72,
    });
    expect(parsedPayload.user).toBeUndefined();

    const checkIn = buildCheckInEnvelope(parsed, {
      checkInId: 'b'.repeat(32),
      monitorSlug: 'process-account-deletions',
      status: 'ok',
      durationSeconds: 1.4567,
      schedule: '30 3 * * *',
      environment: 'production',
      nowMs: Date.UTC(2026, 11, 28, 3, 30, 2),
    });
    const [, checkHeader, checkPayload] = checkIn.trimEnd().split('\n');
    expect(JSON.parse(checkHeader)).toEqual({
      type: 'check_in',
      content_type: 'application/json',
      length: new TextEncoder().encode(checkPayload).byteLength,
    });
    expect(JSON.parse(checkPayload)).toEqual({
      check_in_id: 'b'.repeat(32),
      monitor_slug: 'process-account-deletions',
      status: 'ok',
      duration: 1.457,
      environment: 'production',
      monitor_config: {
        schedule: { type: 'crontab', value: '30 3 * * *' },
        checkin_margin: 15,
        max_runtime: 15,
        timezone: 'UTC',
      },
    });
  });
});

describe('process-account-deletions worker', () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });

  it('completes deletion cleanly, sends in_progress and ok check-ins, and sends no error alert when healthy', async () => {
    const fetchMock = vi.fn().mockResolvedValue(new Response('{}', { status: 200 }));
    const reporter = createSentryReporter({
      dsn: TEST_DSN,
      fetchFn: fetchMock,
      now: () => Date.UTC(2026, 11, 28, 3, 30, 0),
      randomHex32: () => 'c'.repeat(32),
    });
    const { client, rpcCalls, deleteUserCalls, audits } = makeFakeClient({
      claimed: [makeRequest()],
    });

    const result = await runWorker({
      client,
      reporter,
      workerId: 'w-1',
      now: () => Date.UTC(2026, 11, 28, 3, 30, 0),
      randomCheckInId: () => 'd'.repeat(32),
    });

    expect(result.status).toBe(200);
    expect(result.body).toEqual({
      workerId: 'w-1',
      claimed: 1,
      released: 1,
      failed: 0,
      skippedCancelled: 0,
    });
    expect(deleteUserCalls).toEqual([SENSITIVE_USER_ID]);
    expect(rpcCalls.map((c) => c.fn)).toEqual([
      'claim_due_account_deletions',
      'delete_account_app_data',
      'get_account_deletion_health',
    ]);
    expect(audits.map((a) => a.outcome)).toEqual(['processing_started', 'released']);

    // Two check-ins (in_progress, ok) and zero error events.
    expect(fetchMock).toHaveBeenCalledTimes(2);
    const firstBody = String(fetchMock.mock.calls[0][1]?.body);
    const secondBody = String(fetchMock.mock.calls[1][1]?.body);
    expect(firstBody).toContain('"status":"in_progress"');
    expect(firstBody).toContain(`"check_in_id":"${'d'.repeat(32)}"`);
    expect(secondBody).toContain('"status":"ok"');
    expect(secondBody).toContain(`"check_in_id":"${'d'.repeat(32)}"`);
  });

  it('never checks for cancel or takes skipped_cancelled after app data is deleted', async () => {
    const { client, rpcCalls, deleteUserCalls, audits } = makeFakeClient({
      claimed: [makeRequest({ app_data_deleted_at: null })],
      // First pre-delete read sees active processing; even if a second read existed it must not happen.
      beforeDeleteRow: makeRequest({ app_data_deleted_at: null }),
    });
    const fromSpy = vi.spyOn(client, 'from');

    const outcome = await processRequest(client, makeRequest(), 'w-1');

    expect(outcome).toEqual({ outcome: 'released' });
    expect(deleteUserCalls).toEqual([SENSITIVE_USER_ID]);
    expect(rpcCalls.map((c) => c.fn)).toEqual(['delete_account_app_data']);
    expect(rpcCalls.some((c) => c.fn === 'mark_account_deletion_skipped_cancelled')).toBe(false);
    // Only ONE read of account_deletion_requests (before delete), never after.
    expect(fromSpy.mock.calls.filter(([table]) => table === 'account_deletion_requests')).toHaveLength(1);
    expect(audits.map((a) => a.outcome)).toEqual(['processing_started', 'released']);
  });

  it('skips pre-delete cancel check and finishes auth deletion when retrying after app_data_deleted_at is already set', async () => {
    const requestAlreadyDeleted = makeRequest({
      attempt_count: 2,
      app_data_deleted_at: '2026-12-27T03:30:00.000Z',
    });
    const { client, rpcCalls, deleteUserCalls } = makeFakeClient({
      claimed: [requestAlreadyDeleted],
      // Even if a stale row looked weird, app_data_deleted_at is already set so we must not read/skip.
      beforeDeleteRow: null,
    });
    const fromSpy = vi.spyOn(client, 'from');

    const outcome = await processRequest(client, requestAlreadyDeleted, 'w-2');

    expect(outcome).toEqual({ outcome: 'released' });
    expect(deleteUserCalls).toEqual([SENSITIVE_USER_ID]);
    expect(rpcCalls.map((c) => c.fn)).toEqual(['delete_account_app_data']);
    expect(fromSpy.mock.calls.filter(([table]) => table === 'account_deletion_requests')).toHaveLength(0);
  });

  it('alerts on repeated failures and overdue deletions using counts and fixed codes only (zero PII)', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const fetchMock = vi.fn().mockResolvedValue(new Response('{}', { status: 200 }));
    const reporter = createSentryReporter({
      dsn: TEST_DSN,
      fetchFn: fetchMock,
      randomHex32: () => 'e'.repeat(32),
    });

    const failingRequest = makeRequest({
      attempt_count: 11,
      app_data_deleted_at: '2026-12-20T03:30:00.000Z',
    });
    const { client } = makeFakeClient({
      claimed: [failingRequest],
      authDeleteError: new Error(SENSITIVE_RAW_ERROR),
      health: {
        overdue_count: 2,
        repeated_failure_count: 1,
        stale_processing_count: 1,
        oldest_overdue_hours: 96,
        max_attempt_count: 11,
      },
    });

    const result = await runWorker({ client, reporter, workerId: 'w-11' });

    expect(result.status).toBe(200);
    expect(result.body).toMatchObject({ claimed: 1, released: 0, failed: 1 });

    // in_progress check-in + repeated_failure alert + overdue alert + ok check-in
    expect(fetchMock).toHaveBeenCalledTimes(4);
    const allOutboundPayloads = fetchMock.mock.calls.map((call) => String(call[1]?.body));
    const combinedOutbound = allOutboundPayloads.join('\n');

    // Privacy invariant: no user ID, email address, or raw error text ever leaves to Sentry.
    expect(combinedOutbound).not.toContain(SENSITIVE_USER_ID);
    expect(combinedOutbound).not.toContain(SENSITIVE_EMAIL);
    expect(combinedOutbound).not.toContain('duplicate key');
    expect(combinedOutbound).not.toContain(SENSITIVE_RAW_ERROR);

    expect(allOutboundPayloads[1]).toContain('"alert_code":"account_deletion_repeated_failure"');
    expect(allOutboundPayloads[1]).toContain('"code_auth_user_delete_failed":1');
    expect(allOutboundPayloads[1]).toContain('"max_attempt_count":11');
    expect(allOutboundPayloads[2]).toContain('"alert_code":"account_deletion_overdue"');
    expect(allOutboundPayloads[2]).toContain('"overdue_count":2');
    expect(allOutboundPayloads[2]).toContain('"oldest_overdue_hours":96');
  });

  it('never blocks deletions when SENTRY_DSN is missing or when Sentry requests fail', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});

    // Case 1: SENTRY_DSN missing.
    const unconfigured = createSentryReporter({ dsn: undefined });
    expect(unconfigured.isConfigured).toBe(false);
    const run1 = makeFakeClient({ claimed: [makeRequest()] });
    const res1 = await runWorker({ client: run1.client, reporter: unconfigured, workerId: 'w-none' });
    expect(res1.status).toBe(200);
    expect(res1.body).toMatchObject({ released: 1, failed: 0 });
    expect(run1.deleteUserCalls).toEqual([SENSITIVE_USER_ID]);

    // Case 2: Sentry throws network error.
    const throwingFetch = vi.fn().mockRejectedValue(new Error('Sentry unreachable'));
    const failingReporter = createSentryReporter({ dsn: TEST_DSN, fetchFn: throwingFetch });
    const run2 = makeFakeClient({
      claimed: [makeRequest()],
      health: {
        overdue_count: 1,
        repeated_failure_count: 1,
        stale_processing_count: 0,
        oldest_overdue_hours: 60,
        max_attempt_count: 5,
      },
    });
    const res2 = await runWorker({ client: run2.client, reporter: failingReporter, workerId: 'w-net' });
    expect(res2.status).toBe(200);
    expect(res2.body).toMatchObject({ released: 1, failed: 0 });
    expect(run2.deleteUserCalls).toEqual([SENSITIVE_USER_ID]);

    // Case 3: Sentry returns HTTP 503.
    const errorStatusFetch = vi.fn().mockResolvedValue(new Response('unavailable', { status: 503 }));
    const rejectedReporter = createSentryReporter({ dsn: TEST_DSN, fetchFn: errorStatusFetch });
    const run3 = makeFakeClient({ claimed: [makeRequest()] });
    const res3 = await runWorker({ client: run3.client, reporter: rejectedReporter, workerId: 'w-503' });
    expect(res3.status).toBe(200);
    expect(res3.body).toMatchObject({ released: 1, failed: 0 });
  });

  it('alerts and reports an error check-in when claiming due deletions fails', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const fetchMock = vi.fn().mockResolvedValue(new Response('{}', { status: 200 }));
    const reporter = createSentryReporter({ dsn: TEST_DSN, fetchFn: fetchMock });
    const { client } = makeFakeClient({ claimError: new Error(SENSITIVE_RAW_ERROR) });

    const result = await runWorker({ client, reporter, workerId: 'w-claim-err' });

    expect(result.status).toBe(500);
    expect(fetchMock).toHaveBeenCalledTimes(3);
    const payloads = fetchMock.mock.calls.map((c) => String(c[1]?.body));
    expect(payloads[0]).toContain('"status":"in_progress"');
    expect(payloads[1]).toContain('"alert_code":"account_deletion_claim_failed"');
    expect(payloads[2]).toContain('"status":"error"');
    expect(payloads.join('\n')).not.toContain(SENSITIVE_RAW_ERROR);
  });

  it('supports testAlert mode without claiming or deleting any accounts', async () => {
    const fetchMock = vi.fn().mockResolvedValue(new Response('{}', { status: 200 }));
    const reporter = createSentryReporter({ dsn: TEST_DSN, fetchFn: fetchMock });
    const { client, rpcCalls, deleteUserCalls } = makeFakeClient({
      claimed: [makeRequest()],
    });

    const result = await runWorker({ client, reporter, workerId: 'w-test' }, { testAlert: true });

    expect(result.status).toBe(200);
    expect(result.body).toEqual({
      workerId: 'w-test',
      mode: 'test_alert',
      sentryConfigured: true,
      alertSent: true,
    });
    expect(rpcCalls).toHaveLength(0);
    expect(deleteUserCalls).toHaveLength(0);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const body = String(fetchMock.mock.calls[0][1]?.body);
    expect(body).toContain('"alert_code":"account_deletion_test_alert"');
    expect(body).toContain('"level":"error"');
  });

  it('does not alert as repeated failure on a first-attempt transient failure when health is clean', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const fetchMock = vi.fn().mockResolvedValue(new Response('{}', { status: 200 }));
    const reporter = createSentryReporter({ dsn: TEST_DSN, fetchFn: fetchMock });
    const { client } = makeFakeClient({
      claimed: [makeRequest({ attempt_count: 1 })],
      authDeleteError: new Error('temporary 502'),
      health: {
        overdue_count: 0,
        repeated_failure_count: 0,
        stale_processing_count: 0,
        oldest_overdue_hours: 0,
        max_attempt_count: 0,
      },
    });

    const result = await runWorker({ client, reporter, workerId: 'w-first' });

    expect(result.status).toBe(200);
    expect(result.body).toMatchObject({ claimed: 1, released: 0, failed: 1 });
    // Only in_progress + ok check-ins, no repeated_failure or overdue alerts.
    expect(fetchMock).toHaveBeenCalledTimes(2);
  });

  it('alerts on stale processing rows and on health check RPC failures', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    const fetchMock = vi.fn().mockResolvedValue(new Response('{}', { status: 200 }));
    const reporter = createSentryReporter({ dsn: TEST_DSN, fetchFn: fetchMock });

    const staleClient = makeFakeClient({
      claimed: [],
      health: {
        overdue_count: 0,
        repeated_failure_count: 0,
        stale_processing_count: 2,
        oldest_overdue_hours: 0,
        max_attempt_count: 0,
      },
    });
    await runWorker({ client: staleClient.client, reporter, workerId: 'w-stale' });
    expect(fetchMock).toHaveBeenCalledTimes(3);
    expect(String(fetchMock.mock.calls[1][1]?.body)).toContain(
      '"alert_code":"account_deletion_stale_processing"'
    );

    fetchMock.mockClear();
    const healthErrClient = makeFakeClient({
      claimed: [],
      healthError: new Error('db timeout'),
    });
    await runWorker({ client: healthErrClient.client, reporter, workerId: 'w-health-err' });
    expect(fetchMock).toHaveBeenCalledTimes(3);
    expect(String(fetchMock.mock.calls[1][1]?.body)).toContain(
      '"alert_code":"account_deletion_health_check_failed"'
    );
  });
});
