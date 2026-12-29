/**
 * Minimal Sentry Envelope client for the account deletion Edge Function.
 *
 * Uses Sentry's Envelope HTTP protocol directly instead of a full SDK so that
 * every outbound payload is constructed from fixed alert codes and integer
 * counts only — never user IDs, email addresses, or raw error messages.
 *
 * Missing configuration or network/HTTP failures never throw and never block
 * account deletions.
 */

export type AlertCode =
  | 'account_deletion_claim_failed'
  | 'account_deletion_repeated_failure'
  | 'account_deletion_overdue'
  | 'account_deletion_stale_processing'
  | 'account_deletion_health_check_failed'
  | 'account_deletion_worker_error'
  | 'account_deletion_test_alert';

export type AlertLevel = 'error' | 'warning' | 'info';
export type CheckInStatus = 'in_progress' | 'ok' | 'error';

export interface ParsedSentryDsn {
  dsn: string;
  endpoint: string;
  publicKey: string;
}

export interface SentryReporter {
  readonly isConfigured: boolean;
  sendAlert(code: AlertCode, level: AlertLevel, counts: Record<string, number>): Promise<boolean>;
  sendCheckIn(status: CheckInStatus, checkInId: string, durationSeconds?: number): Promise<boolean>;
}

export interface SentryReporterOptions {
  dsn?: string | null;
  environment?: string;
  monitorSlug?: string;
  schedule?: string;
  fetchFn?: typeof fetch;
  timeoutMs?: number;
  now?: () => number;
  randomHex32?: () => string;
}

const DEFAULT_MONITOR_SLUG = 'process-account-deletions';
const DEFAULT_SCHEDULE = '30 3 * * *';
const DEFAULT_ENVIRONMENT = 'production';
const DEFAULT_TIMEOUT_MS = 5000;
const SAFE_KEY_PATTERN = /^[a-z0-9_]+$/;

export function defaultRandomHex32(): string {
  return crypto.randomUUID().replaceAll('-', '');
}

export function parseSentryDsn(rawDsn: string | null | undefined): ParsedSentryDsn | null {
  if (!rawDsn) return null;
  const trimmed = rawDsn.trim();
  if (!trimmed) return null;

  let url: URL;
  try {
    url = new URL(trimmed);
  } catch {
    return null;
  }

  if (url.protocol !== 'https:' && url.protocol !== 'http:') return null;
  const publicKey = url.username;
  if (!publicKey) return null;

  const segments = url.pathname.split('/').filter(Boolean);
  if (segments.length === 0) return null;

  const projectId = segments[segments.length - 1];
  if (!/^\d+$/.test(projectId)) return null;

  const pathPrefix = segments.length > 1 ? `/${segments.slice(0, -1).join('/')}` : '';
  return {
    dsn: trimmed,
    endpoint: `${url.origin}${pathPrefix}/api/${projectId}/envelope/`,
    publicKey,
  };
}

function sanitizeCounts(counts: Record<string, number>): Record<string, number> {
  const safe: Record<string, number> = {};
  for (const [key, value] of Object.entries(counts)) {
    if (SAFE_KEY_PATTERN.test(key) && typeof value === 'number' && Number.isFinite(value)) {
      safe[key] = value;
    }
  }
  return safe;
}

function byteLength(text: string): number {
  return new TextEncoder().encode(text).byteLength;
}

export function buildAlertEnvelope(
  parsed: ParsedSentryDsn,
  params: {
    code: AlertCode;
    level: AlertLevel;
    counts: Record<string, number>;
    environment: string;
    eventId: string;
    nowMs: number;
  }
): string {
  const sentAt = new Date(params.nowMs).toISOString();
  const safeCounts = sanitizeCounts(params.counts);

  const envelopeHeader = JSON.stringify({
    event_id: params.eventId,
    sent_at: sentAt,
    dsn: parsed.dsn,
  });

  const payload = JSON.stringify({
    event_id: params.eventId,
    timestamp: Math.floor(params.nowMs / 1000),
    platform: 'javascript',
    level: params.level,
    logger: 'process-account-deletions',
    environment: params.environment,
    message: {
      formatted: `Account deletion worker alert: ${params.code}`,
    },
    fingerprint: ['process-account-deletions', params.code],
    tags: {
      component: 'process-account-deletions',
      alert_code: params.code,
    },
    extra: safeCounts,
  });

  const itemHeader = JSON.stringify({
    type: 'event',
    content_type: 'application/json',
    length: byteLength(payload),
  });

  return `${envelopeHeader}\n${itemHeader}\n${payload}\n`;
}

export function buildCheckInEnvelope(
  parsed: ParsedSentryDsn,
  params: {
    checkInId: string;
    monitorSlug: string;
    status: CheckInStatus;
    durationSeconds?: number;
    schedule: string;
    environment: string;
    nowMs: number;
  }
): string {
  const sentAt = new Date(params.nowMs).toISOString();
  const envelopeHeader = JSON.stringify({
    sent_at: sentAt,
    dsn: parsed.dsn,
  });

  const checkInBody: Record<string, unknown> = {
    check_in_id: params.checkInId,
    monitor_slug: params.monitorSlug,
    status: params.status,
    environment: params.environment,
    monitor_config: {
      schedule: {
        type: 'crontab',
        value: params.schedule,
      },
      checkin_margin: 15,
      max_runtime: 15,
      timezone: 'UTC',
    },
  };

  if (
    params.status !== 'in_progress' &&
    typeof params.durationSeconds === 'number' &&
    Number.isFinite(params.durationSeconds)
  ) {
    checkInBody.duration = Math.max(0, Number(params.durationSeconds.toFixed(3)));
  }

  const payload = JSON.stringify(checkInBody);
  const itemHeader = JSON.stringify({
    type: 'check_in',
    content_type: 'application/json',
    length: byteLength(payload),
  });

  return `${envelopeHeader}\n${itemHeader}\n${payload}\n`;
}

export function createSentryReporter(options: SentryReporterOptions): SentryReporter {
  const parsed = parseSentryDsn(options.dsn);
  const environment = options.environment?.trim() || DEFAULT_ENVIRONMENT;
  const monitorSlug = options.monitorSlug?.trim() || DEFAULT_MONITOR_SLUG;
  const schedule = options.schedule?.trim() || DEFAULT_SCHEDULE;
  const fetchFn = options.fetchFn ?? fetch;
  const timeoutMs = options.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  const now = options.now ?? (() => Date.now());
  const randomHex32 = options.randomHex32 ?? defaultRandomHex32;

  async function postEnvelope(envelope: string, label: string): Promise<boolean> {
    if (!parsed) return false;

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const response = await fetchFn(parsed.endpoint, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/x-sentry-envelope',
          'X-Sentry-Auth': `Sentry sentry_version=7, sentry_client=yidhan-deletion-worker/1.0, sentry_key=${parsed.publicKey}`,
        },
        body: envelope,
        signal: controller.signal,
      });

      if (!response.ok) {
        console.error('Sentry rejected envelope', { label, status: response.status });
        return false;
      }

      return true;
    } catch {
      console.error('Failed to deliver Sentry envelope', { label });
      return false;
    } finally {
      clearTimeout(timer);
    }
  }

  return {
    isConfigured: parsed !== null,

    async sendAlert(code, level, counts) {
      if (!parsed) return false;
      const envelope = buildAlertEnvelope(parsed, {
        code,
        level,
        counts,
        environment,
        eventId: randomHex32(),
        nowMs: now(),
      });
      return await postEnvelope(envelope, code);
    },

    async sendCheckIn(status, checkInId, durationSeconds) {
      if (!parsed) return false;
      const envelope = buildCheckInEnvelope(parsed, {
        checkInId,
        monitorSlug,
        status,
        durationSeconds,
        schedule,
        environment,
        nowMs: now(),
      });
      return await postEnvelope(envelope, `check_in:${status}`);
    },
  };
}
