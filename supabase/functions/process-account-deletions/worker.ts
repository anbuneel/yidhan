import { defaultRandomHex32, type SentryReporter } from './sentry.ts';

export type AccountDeletionRequest = {
  user_id: string;
  requested_at: string;
  release_at: string;
  status: string;
  cancelled_at: string | null;
  attempt_count: number;
  processing_worker_id: string | null;
  app_data_deleted_at: string | null;
};

export type AccountDeletionHealthRow = {
  overdue_count: number | string;
  repeated_failure_count: number | string;
  stale_processing_count: number | string;
  oldest_overdue_hours: number | string;
  max_attempt_count: number | string;
};

export type WorkerErrorCode =
  | 'app_data_delete_failed'
  | 'auth_user_delete_failed'
  | 'request_check_failed'
  | 'unexpected_processing_error';

export type ProcessOutcome =
  | { outcome: 'released' }
  | { outcome: 'skipped_cancelled' }
  | { outcome: 'failed'; errorCode: WorkerErrorCode; attemptCount: number };

export interface WorkerDbClient {
  from(table: 'account_deletion_audit'): {
    insert(row: Record<string, unknown>): Promise<{ error: unknown | null }>;
  };
  from(table: 'account_deletion_requests'): {
    select(columns: '*'): {
      eq(column: 'user_id', value: string): {
        maybeSingle(): Promise<{ data: AccountDeletionRequest | null; error: unknown | null }>;
      };
    };
  };
  rpc(
    fn: 'claim_due_account_deletions',
    args: { batch_limit: number; worker_id: string }
  ): Promise<{ data: AccountDeletionRequest[] | null; error: unknown | null }>;
  rpc(
    fn: 'delete_account_app_data',
    args: { target_user_id: string }
  ): Promise<{ error: unknown | null }>;
  rpc(
    fn: 'mark_account_deletion_failed',
    args: { target_user_id: string; failure_detail: string }
  ): Promise<{ error: unknown | null }>;
  rpc(
    fn: 'mark_account_deletion_skipped_cancelled',
    args: { target_user_id: string }
  ): Promise<{ error: unknown | null }>;
  rpc(
    fn: 'get_account_deletion_health'
  ): Promise<{ data: AccountDeletionHealthRow[] | AccountDeletionHealthRow | null; error: unknown | null }>;
  auth: {
    admin: {
      deleteUser(userId: string): Promise<{ error: unknown | null }>;
    };
  };
}

export interface RunWorkerDeps {
  client: WorkerDbClient;
  reporter: SentryReporter;
  workerId: string;
  now?: () => number;
  randomCheckInId?: () => string;
}

export interface RunWorkerOptions {
  testAlert?: boolean;
  batchLimit?: number;
}

export interface RunWorkerResult {
  status: number;
  body: Record<string, unknown>;
}

const REPEATED_FAILURE_THRESHOLD = 3;

class ClassifiedWorkerError extends Error {
  readonly errorCode: WorkerErrorCode;

  constructor(errorCode: WorkerErrorCode, cause: unknown) {
    super(errorMessage(cause));
    this.name = 'ClassifiedWorkerError';
    this.errorCode = errorCode;
  }
}

function errorMessage(error: unknown): string {
  if (error instanceof Error) return error.message;
  if (error && typeof error === 'object' && 'message' in error) {
    return String((error as { message: unknown }).message);
  }
  return String(error);
}

async function audit(
  client: WorkerDbClient,
  request: AccountDeletionRequest,
  outcome: string,
  detail: string | null,
  workerId: string
) {
  const { error } = await client.from('account_deletion_audit').insert({
    user_id: request.user_id,
    requested_at: request.requested_at,
    release_at: request.release_at,
    attempt_count: request.attempt_count,
    outcome,
    detail,
    worker_id: workerId,
  });

  if (error) {
    console.error('Failed to write account deletion audit row', { outcome });
  }
}

async function markFailed(
  client: WorkerDbClient,
  request: AccountDeletionRequest,
  detail: string,
  workerId: string
) {
  const sanitized = detail.slice(0, 1000);
  const { error } = await client.rpc('mark_account_deletion_failed', {
    target_user_id: request.user_id,
    failure_detail: sanitized,
  });

  if (error) {
    console.error('Failed to mark account deletion failed');
  }

  await audit(client, request, 'failed', sanitized, workerId);
}

async function fetchRequest(client: WorkerDbClient, userId: string) {
  return await client
    .from('account_deletion_requests')
    .select('*')
    .eq('user_id', userId)
    .maybeSingle();
}

export async function processRequest(
  client: WorkerDbClient,
  request: AccountDeletionRequest,
  workerId: string
): Promise<ProcessOutcome> {
  await audit(client, request, 'processing_started', null, workerId);

  try {
    // Only check for cancellation before app data has been deleted.
    // Once app_data_deleted_at is set, the deletion is irreversible and must finish.
    if (request.app_data_deleted_at === null) {
      const { data: beforeDelete, error: beforeDeleteError } = await fetchRequest(
        client,
        request.user_id
      );
      if (beforeDeleteError) {
        throw new ClassifiedWorkerError('request_check_failed', beforeDeleteError);
      }

      if (
        !beforeDelete ||
        ((beforeDelete.cancelled_at || beforeDelete.status === 'cancelled') &&
          !beforeDelete.app_data_deleted_at)
      ) {
        await client.rpc('mark_account_deletion_skipped_cancelled', {
          target_user_id: request.user_id,
        });
        await audit(
          client,
          request,
          'skipped_cancelled',
          'Request was cancelled before deletion.',
          workerId
        );
        return { outcome: 'skipped_cancelled' };
      }
    }

    // delete_account_app_data() verifies processing status under a row lock,
    // deletes app rows, and records app_data_deleted_at in the same transaction.
    const { error: appDeleteError } = await client.rpc('delete_account_app_data', {
      target_user_id: request.user_id,
    });
    if (appDeleteError) {
      throw new ClassifiedWorkerError('app_data_delete_failed', appDeleteError);
    }

    // Never check for cancellation or take skipped_cancelled after app data is deleted.
    const { error: authDeleteError } = await client.auth.admin.deleteUser(request.user_id);
    if (authDeleteError) {
      throw new ClassifiedWorkerError('auth_user_delete_failed', authDeleteError);
    }

    await audit(client, request, 'released', 'App data and auth user deleted.', workerId);
    return { outcome: 'released' };
  } catch (error) {
    const errorCode: WorkerErrorCode =
      error instanceof ClassifiedWorkerError ? error.errorCode : 'unexpected_processing_error';
    const detail = errorMessage(error);
    await markFailed(client, request, detail, workerId);
    return {
      outcome: 'failed',
      errorCode,
      attemptCount: request.attempt_count,
    };
  }
}

function normalizeHealthRow(
  data: AccountDeletionHealthRow[] | AccountDeletionHealthRow | null
): AccountDeletionHealthRow | null {
  if (!data) return null;
  return Array.isArray(data) ? (data[0] ?? null) : data;
}

export async function runWorker(
  deps: RunWorkerDeps,
  options: RunWorkerOptions = {}
): Promise<RunWorkerResult> {
  const now = deps.now ?? (() => Date.now());
  const randomCheckInId = deps.randomCheckInId ?? defaultRandomHex32;

  if (options.testAlert) {
    const alertSent = await deps.reporter.sendAlert('account_deletion_test_alert', 'error', {
      test_alert: 1,
    });
    return {
      status: 200,
      body: {
        workerId: deps.workerId,
        mode: 'test_alert',
        sentryConfigured: deps.reporter.isConfigured,
        alertSent,
      },
    };
  }

  const checkInId = randomCheckInId();
  const startedMs = now();
  const elapsedSeconds = () => Math.max(0, (now() - startedMs) / 1000);

  await deps.reporter.sendCheckIn('in_progress', checkInId);

  try {
    const { data: claimed, error: claimError } = await deps.client.rpc(
      'claim_due_account_deletions',
      {
        batch_limit: options.batchLimit ?? 10,
        worker_id: deps.workerId,
      }
    );

    if (claimError) {
      console.error('Failed to claim due account deletions', {
        code: 'account_deletion_claim_failed',
      });
      await deps.reporter.sendAlert('account_deletion_claim_failed', 'error', {
        failed_claims: 1,
      });
      await deps.reporter.sendCheckIn('error', checkInId, elapsedSeconds());
      return {
        status: 500,
        body: { error: 'Could not claim due deletions' },
      };
    }

    const claimedRows = claimed ?? [];
    let released = 0;
    let failed = 0;
    let skippedCancelled = 0;
    let repeatedFailuresInRun = 0;
    const errorCodeCounts: Record<string, number> = {};

    for (const request of claimedRows) {
      const outcome = await processRequest(deps.client, request, deps.workerId);
      if (outcome.outcome === 'released') {
        released += 1;
      } else if (outcome.outcome === 'skipped_cancelled') {
        skippedCancelled += 1;
      } else {
        failed += 1;
        if (outcome.attemptCount >= REPEATED_FAILURE_THRESHOLD) {
          repeatedFailuresInRun += 1;
        }
        const key = `code_${outcome.errorCode}`;
        errorCodeCounts[key] = (errorCodeCounts[key] ?? 0) + 1;
      }
    }

    const { data: rawHealth, error: healthError } = await deps.client.rpc(
      'get_account_deletion_health'
    );
    const health = normalizeHealthRow(rawHealth);

    if (healthError || !health) {
      console.error('Failed to read account deletion health', {
        code: 'account_deletion_health_check_failed',
      });
      await deps.reporter.sendAlert('account_deletion_health_check_failed', 'error', {
        health_check_failures: 1,
      });
      if (repeatedFailuresInRun > 0) {
        await deps.reporter.sendAlert('account_deletion_repeated_failure', 'error', {
          failed_in_run: failed,
          repeated_failures_in_run: repeatedFailuresInRun,
          ...errorCodeCounts,
        });
      }
    } else {
      const overdueCount = Number(health.overdue_count ?? 0);
      const repeatedFailureCount = Number(health.repeated_failure_count ?? 0);
      const staleProcessingCount = Number(health.stale_processing_count ?? 0);
      const oldestOverdueHours = Number(health.oldest_overdue_hours ?? 0);
      const maxAttemptCount = Number(health.max_attempt_count ?? 0);

      if (repeatedFailuresInRun > 0 || repeatedFailureCount > 0) {
        await deps.reporter.sendAlert('account_deletion_repeated_failure', 'error', {
          failed_in_run: failed,
          repeated_failures_in_run: repeatedFailuresInRun,
          repeated_failure_count: repeatedFailureCount,
          max_attempt_count: maxAttemptCount,
          ...errorCodeCounts,
        });
      }

      if (overdueCount > 0) {
        await deps.reporter.sendAlert('account_deletion_overdue', 'error', {
          overdue_count: overdueCount,
          oldest_overdue_hours: oldestOverdueHours,
          stale_processing_count: staleProcessingCount,
        });
      } else if (staleProcessingCount > 0) {
        await deps.reporter.sendAlert('account_deletion_stale_processing', 'warning', {
          stale_processing_count: staleProcessingCount,
        });
      }
    }

    await deps.reporter.sendCheckIn('ok', checkInId, elapsedSeconds());

    return {
      status: 200,
      body: {
        workerId: deps.workerId,
        claimed: claimedRows.length,
        released,
        failed,
        skippedCancelled,
      },
    };
  } catch {
    console.error('process-account-deletions failed', {
      code: 'account_deletion_worker_error',
    });
    await deps.reporter.sendAlert('account_deletion_worker_error', 'error', {
      worker_errors: 1,
    });
    await deps.reporter.sendCheckIn('error', checkInId, elapsedSeconds());
    return {
      status: 500,
      body: { error: 'Unexpected account deletion worker failure' },
    };
  }
}
