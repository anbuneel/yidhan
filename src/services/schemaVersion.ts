/**
 * The deployment guard (item 36).
 *
 * Migrations are applied by hand. A client shipped ahead of its migration fails
 * **only on writes**, silently, while reads keep working — so it presents as a sync
 * bug, not a missing migration. That is how `default_user_id_to_auth_uid.sql` shipped
 * to production unapplied: every new note failed RLS and blocked in the sync queue,
 * and nothing said why.
 *
 * So the client carries the migration level it needs and reads the level the database
 * is actually at. When the database is behind, the app says "database update pending"
 * and stops writing, instead of filling the queue with writes that cannot land.
 */

import { ownTable, supabase } from '../lib/supabase';

/**
 * The migration level this build requires.
 *
 * Bump it in the same PR as a migration the client depends on, and advance
 * `schema_version.version` in the SQL editor when that migration is applied. A build
 * that requires more than the database has is what the guard exists to catch.
 */
export const REQUIRED_SCHEMA_VERSION = 2;

/**
 * Integer version of this web client build, compared against `schema_version.min_web_version`.
 *
 * Bump only when an older web build must stop sending writes, and raise
 * `min_web_version` in the database only after the newer build is live.
 */
export const CLIENT_VERSION = 1;

export type SchemaCompatibility =
  /** The database is at or ahead of what this build needs. Write freely. */
  | { status: 'ok'; appliedVersion: number }
  /** The database is behind. Writes would block in the queue; refuse them instead. */
  | { status: 'database-behind'; appliedVersion: number; requiredVersion: number }
  /**
   * We could not find out — offline, a network failure, or a database that predates
   * the `schema_version` table.
   *
   * **This fails open, deliberately.** Yidhan is offline-first: a reader on a train
   * cannot reach the database at all, and treating "no answer" as "database behind"
   * would lock them out of their own notes for the length of the journey. The guard
   * exists to catch a *known* mismatch, and only a definite answer is one.
   */
  | { status: 'unknown'; reason: SchemaUnknownReason };

type SchemaUnknownReason =
  | 'offline'
  | 'unreachable'
  /** The table is not there. A database that predates this migration is version 0. */
  | 'not-provisioned';

/** Decide, from an applied version, whether this build may write. Pure. */
export function evaluateSchemaCompatibility(
  appliedVersion: number,
  requiredVersion: number = REQUIRED_SCHEMA_VERSION
): SchemaCompatibility {
  if (appliedVersion >= requiredVersion) {
    return { status: 'ok', appliedVersion };
  }
  return { status: 'database-behind', appliedVersion, requiredVersion };
}

/** Postgres codes that mean "the table or column is not there", not "query failed". */
const MISSING_RELATION_CODES = new Set([
  '42P01', // undefined_table
  '42703', // undefined_column
  'PGRST205', // PostgREST: table not found in schema cache
]);

interface SupabaseErrorLike {
  code?: string;
  message?: string;
}

function isMissingRelation(error: SupabaseErrorLike): boolean {
  if (error.code && MISSING_RELATION_CODES.has(error.code)) return true;
  // PostgREST reports a missing table through the message when the schema cache is
  // stale; the code alone is not always enough.
  return /schema_version/i.test(error.message ?? '') && /does not exist|not find/i.test(error.message ?? '');
}

/**
 * Read the level the database is at, and say what this build may do.
 *
 * Never throws. Every failure path lands on `unknown`, which fails open.
 */
export async function checkSchemaCompatibility(
  requiredVersion: number = REQUIRED_SCHEMA_VERSION
): Promise<SchemaCompatibility> {
  if (typeof navigator !== 'undefined' && navigator.onLine === false) {
    return { status: 'unknown', reason: 'offline' };
  }

  try {
    const { data, error } = await supabase
      .from('schema_version')
      .select('version')
      .maybeSingle();

    if (error) {
      if (isMissingRelation(error)) {
        // The table itself is the migration. A database without it has not had this
        // one applied, so it is behind by definition — but say so as version 0 rather
        // than as an unreachable database, because it is a real answer.
        return requiredVersion > 0
          ? { status: 'database-behind', appliedVersion: 0, requiredVersion }
          : { status: 'ok', appliedVersion: 0 };
      }
      console.warn('[schema] Could not read schema_version:', error.message);
      return { status: 'unknown', reason: 'unreachable' };
    }

    if (!data || typeof data.version !== 'number') {
      // The table exists but carries no row. Somebody created it without seeding it;
      // that is a provisioning gap, not a version we can compare against.
      return { status: 'unknown', reason: 'not-provisioned' };
    }

    return evaluateSchemaCompatibility(data.version, requiredVersion);
  } catch (error) {
    console.warn('[schema] Schema version check failed:', error);
    return { status: 'unknown', reason: 'unreachable' };
  }
}

/** True when this build must not write. Only a definite mismatch counts. */
export function blocksWrites(compatibility: SchemaCompatibility): boolean {
  return compatibility.status === 'database-behind';
}

// ============================================================================
// Minimum client version gate (advisory safeguard, separate from schema_version)
// ============================================================================

export type ClientVersionStatus =
  /** This client meets the server's minimum web version. Sending is allowed. */
  | { status: 'ok'; clientVersion: number; minVersion: number }
  /**
   * This client is older than `schema_version.min_web_version`.
   * Local reads, search, local saves, pulls, export, Stop sharing, account deletion,
   * and recovery-key passphrase reset remain allowed; outgoing sync writes and new
   * shares/recovery-key writes pause until the user reloads onto a newer build.
   */
  | { status: 'client-outdated'; clientVersion: number; minVersion: number }
  /**
   * Could not confirm the minimum client version (offline, network error, or the
   * `min_web_version` column does not exist yet). Fails open unless a previous
   * check already confirmed this build is outdated.
   */
  | { status: 'unknown'; reason: ClientVersionUnknownReason };

type ClientVersionUnknownReason = 'offline' | 'unreachable' | 'not-provisioned';

const OUTDATED_FLOOR_KEY = 'yidhan_client_outdated_floor';
const DEFAULT_OUTDATED_MSG =
  'A newer version of Yidhan is required before sending changes. Reload to update.';

export class ClientOutdatedError extends Error {
  readonly code = 'client-outdated' as const;
  readonly clientVersion: number;
  readonly minVersion: number;

  constructor(clientVersion: number, minVersion: number, message = DEFAULT_OUTDATED_MSG) {
    super(message);
    this.name = 'ClientOutdatedError';
    this.clientVersion = clientVersion;
    this.minVersion = minVersion;
  }
}

/** Decide, from a minimum version floor, whether this client may send writes. Pure. */
export function evaluateClientVersion(
  minVersion: number,
  clientVersion: number = CLIENT_VERSION
): ClientVersionStatus {
  return clientVersion >= minVersion
    ? { status: 'ok', clientVersion, minVersion }
    : { status: 'client-outdated', clientVersion, minVersion };
}

/** True when this build is confirmed older than the server's minimum web version. */
export function isClientOutdated(status?: ClientVersionStatus): boolean {
  return (status ?? getClientVersionStatus()).status === 'client-outdated';
}

function setPersistedFloor(minVersion: number | null): void {
  try {
    if (minVersion === null) localStorage.removeItem(OUTDATED_FLOOR_KEY);
    else localStorage.setItem(OUTDATED_FLOOR_KEY, JSON.stringify({ minVersion }));
  } catch {
    // Ignore storage failures — in-memory state still guards this session.
  }
}

function readPersistedFloor(clientVersion: number): ClientVersionStatus | null {
  try {
    const raw = localStorage.getItem(OUTDATED_FLOOR_KEY);
    if (!raw) return null;
    const minVersion = (JSON.parse(raw) as { minVersion?: unknown }).minVersion;
    if (typeof minVersion !== 'number' || !Number.isInteger(minVersion) || clientVersion >= minVersion) {
      localStorage.removeItem(OUTDATED_FLOOR_KEY);
      return null;
    }
    return { status: 'client-outdated', clientVersion, minVersion };
  } catch {
    return null;
  }
}

type ClientVersionListener = (status: ClientVersionStatus) => void;

const UNKNOWN_UNREACHABLE: ClientVersionStatus = { status: 'unknown', reason: 'unreachable' };
let initialized = false;
let currentClientVersion: ClientVersionStatus = UNKNOWN_UNREACHABLE;
const clientVersionListeners = new Set<ClientVersionListener>();
let inFlightCheck: { key: string; promise: Promise<ClientVersionStatus> } | null = null;

function ensureInitialized(clientVersion: number = CLIENT_VERSION): void {
  if (initialized) return;
  initialized = true;
  const persisted = readPersistedFloor(clientVersion);
  if (persisted) currentClientVersion = persisted;
}

function applyClientVersionResult(
  result: ClientVersionStatus,
  clientVersion: number = CLIENT_VERSION
): ClientVersionStatus {
  ensureInitialized(clientVersion);

  let next = result;
  if (result.status === 'client-outdated') {
    setPersistedFloor(result.minVersion);
  } else if (result.status === 'ok') {
    setPersistedFloor(null);
  } else if (
    currentClientVersion.status === 'client-outdated' &&
    clientVersion < currentClientVersion.minVersion
  ) {
    // Retain a confirmed restriction while offline or unreachable.
    next = currentClientVersion;
  }

  if (JSON.stringify(currentClientVersion) !== JSON.stringify(next)) {
    currentClientVersion = next;
    clientVersionListeners.forEach((listener) => listener(currentClientVersion));
  }
  return currentClientVersion;
}

/** Current client-version state, restoring any persisted outdated floor on first read. */
export function getClientVersionStatus(
  clientVersion: number = CLIENT_VERSION
): ClientVersionStatus {
  ensureInitialized(clientVersion);
  if (
    currentClientVersion.status === 'client-outdated' &&
    clientVersion >= currentClientVersion.minVersion
  ) {
    setPersistedFloor(null);
    currentClientVersion = UNKNOWN_UNREACHABLE;
  }
  return currentClientVersion;
}

/** Subscribe to client-version state changes. Returns an unsubscribe callback. */
export function subscribeClientVersion(listener: ClientVersionListener): () => void {
  ensureInitialized();
  clientVersionListeners.add(listener);
  return () => {
    clientVersionListeners.delete(listener);
  };
}

/**
 * Read `schema_version.min_web_version` in a request separate from `schema_version.version`.
 *
 * Never throws and never returns `database-behind`. Any error — including Postgres `42703`
 * when the column has not been added yet — resolves to `unknown` so the app carries on.
 */
export async function checkClientVersion(
  userId?: string,
  clientVersion: number = CLIENT_VERSION
): Promise<ClientVersionStatus> {
  if (typeof navigator !== 'undefined' && navigator.onLine === false) {
    return { status: 'unknown', reason: 'offline' };
  }

  try {
    const query =
      userId && typeof ownTable === 'function'
        ? ownTable(userId, 'schema_version')
        : supabase.from('schema_version');
    const { data, error } = await query.select('min_web_version').maybeSingle();

    if (error) {
      console.warn('[schema] Could not read min_web_version:', error.message);
      return UNKNOWN_UNREACHABLE;
    }

    const minVersion = (data as { min_web_version?: unknown } | null)?.min_web_version;
    if (typeof minVersion !== 'number' || !Number.isInteger(minVersion)) {
      return { status: 'unknown', reason: 'not-provisioned' };
    }

    return evaluateClientVersion(minVersion, clientVersion);
  } catch (error) {
    console.warn('[schema] Client version check failed:', error);
    return UNKNOWN_UNREACHABLE;
  }
}

/**
 * Re-check `min_web_version` against the server and update shared state.
 *
 * Does not cache `ok` across calls; deduplicates only overlapping in-flight checks.
 */
export function refreshClientVersion(
  userId?: string,
  clientVersion: number = CLIENT_VERSION
): Promise<ClientVersionStatus> {
  ensureInitialized(clientVersion);
  const key = `${userId ?? ''}:${clientVersion}`;
  if (inFlightCheck?.key === key) return inFlightCheck.promise;

  const promise = checkClientVersion(userId, clientVersion)
    .then((result) => applyClientVersionResult(result, clientVersion))
    .finally(() => {
      if (inFlightCheck?.promise === promise) inFlightCheck = null;
    });

  inFlightCheck = { key, promise };
  return promise;
}

/**
 * Gate for direct server writes (new letters, recovery-key writes, first-time setup).
 * Rechecks `min_web_version` and throws `ClientOutdatedError` if this build is outdated.
 */
export async function assertClientCanSendWrite(
  userId?: string,
  clientVersion: number = CLIENT_VERSION
): Promise<void> {
  const status = await refreshClientVersion(userId, clientVersion);
  if (status.status === 'client-outdated') {
    throw new ClientOutdatedError(status.clientVersion, status.minVersion);
  }
}

/** Test-only reset for shared client-version state and persisted floor. */
export function resetClientVersionForTests(options?: { clearStorage?: boolean }): void {
  initialized = false;
  currentClientVersion = UNKNOWN_UNREACHABLE;
  clientVersionListeners.clear();
  inFlightCheck = null;
  if (options?.clearStorage !== false) setPersistedFloor(null);
}
