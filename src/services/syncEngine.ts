/**
 * Sync Engine
 *
 * Processes the offline sync queue when online.
 * Handles conflict detection and self-ignore for realtime events.
 */

import { clearPullMarks, movePullMark, readPullMark } from './pullMarks';
import { dbNoteToLocal, dbTagToLocal } from './serverRows';
import { markNoteTagSynced, reconcileNoteTags } from './noteTagSync';
import { ownTable, fetchAllPaginated } from '../lib/supabase';
import {
  getOfflineDb,
  type SyncQueueEntry,
  type LocalNote,
  type LocalTag,
} from '../lib/offlineDb';
import {
  getPendingSyncQueue,
  removeSyncQueueEntry,
  markNoteSynced,
  clearQueuedNoteCreates,
  markSyncQueueEntryBlocked,
  queueSyncOperation,
  updateSyncQueueEntry,
} from './offlineNotes';
import { markTagSynced } from './offlineTags';
import {
  deletedServerVersion,
  hasUnsentWords,
  markNoteInConflict,
  queuedNoteWrites,
  storedConflict,
  updateStoredConflict,
} from './noteConflicts';
import {
  addReliabilityBreadcrumb,
  reportReliabilityIssue,
} from '../utils/reliabilityTelemetry';
import type { Database } from '../types/database';
import {
  hasEmptyPlaintextColumns,
  hasRequiredCamelEncryptionFields,
  isLaunchEncryptedDbNote,
  requireEncryptedQueuePayload,
} from '../utils/noteEncryptionInvariant';
import { withCrossTabSyncLock } from './syncLock';
import { isClientOutdated, refreshClientVersion } from './schemaVersion';

// Track pending mutations to self-ignore realtime events
const pendingMutations = new Set<string>();

// Track timeout IDs to prevent memory leaks
const pendingTimeouts = new Set<ReturnType<typeof setTimeout>>();

const MAX_SYNC_RETRIES = 5;
const STALE_SYNC_ENTRY_MAX_AGE_MS = 24 * 60 * 60 * 1000;
const STALE_SYNC_ENTRY_MIN_RETRIES = 3;
export const SYNC_BATCH_CONCURRENCY_LIMIT = 6;

// Sync activity is tokenized so one operation finishing cannot report idle
// while another public pull/full-sync/queue run is still waiting or active.
const activeSyncOperations = new Set<symbol>();
const queueSyncPromises = new Map<string, Promise<SyncResult>>();

// Users whose IndexedDB store has already been verified free of legacy synced
// notes lacking confirmedContentHash. Bumping syncStateEpoch on reset stops an
// in-flight pull from repopulating the set after clearSyncState() or cursor invalidation.
let syncStateEpoch = 0;
const confirmedLegacyHashCheckedUsers = new Set<string>();

// Pause/resume state for E2EE (gate sync during migration or key rotation)
// Uses a shared Promise so all concurrent waiters resolve when resumed
// (previous single-resolver pattern caused deadlocks when multiple sync
// functions called waitForUnpause concurrently).
let isPaused = false;
let pausePromise: Promise<void> | null = null;
let pauseResolve: (() => void) | null = null;

/**
 * Pause sync operations. Any in-flight sync will complete,
 * but new fullSync/pullRemoteChanges/processQueue calls will wait.
 */
export function pauseSync(): void {
  if (!isPaused) {
    isPaused = true;
    pausePromise = new Promise<void>((resolve) => {
      pauseResolve = resolve;
    });
  }
}

/**
 * Resume sync operations. All waiting calls will proceed.
 */
export function resumeSync(): void {
  isPaused = false;
  if (pauseResolve) {
    pauseResolve();
    pauseResolve = null;
  }
  pausePromise = null;
}

/** Wait for sync to be unpaused (returns immediately if not paused) */
async function waitForUnpause(): Promise<void> {
  if (!isPaused || !pausePromise) return;
  return pausePromise;
}

async function trackSyncOperation<T>(operation: () => Promise<T>): Promise<T> {
  const token = Symbol('sync-operation');
  activeSyncOperations.add(token);

  try {
    return await operation();
  } finally {
    activeSyncOperations.delete(token);
  }
}

export interface SyncResult {
  processed: number;
  failed: number;
  blocked: number;
  conflicts: number;
  errors: Error[];
}

export interface ServerNoteVersion {
  id: string;
  user_id?: string;
  title: string;
  content: string;
  pinned: boolean;
  deleted_at: string | null;
  created_at: string;
  display_updated_at?: string | null;
  updated_at: string;
  encrypted_payload: string | null;
  encryption_iv: string | null;
  encryption_version: number | null;
  content_hash: string | null;
}

export interface HardDeletedServerNoteVersion extends ServerNoteVersion {
  user_id: string;
  deleted_at: string;
  hard_deleted: true;
}

export type NoteConflictServerVersion =
  | (ServerNoteVersion & { hard_deleted?: false })
  | HardDeletedServerNoteVersion;

function isEncryptedServerNote(note: ServerNoteVersion): boolean {
  return isLaunchEncryptedDbNote(note);
}

function createPlaintextServerNoteError(noteId: string): Error {
  return new Error(`Refusing to store plaintext server note ${noteId}`);
}

function createPlaintextLocalNoteError(noteId: string): Error {
  return new Error(`Refusing to sync plaintext local note ${noteId}`);
}

function isEncryptedLocalNote(note: LocalNote): boolean {
  return hasEmptyPlaintextColumns(note) && hasRequiredCamelEncryptionFields(note);
}

export function getDisplayUpdatedAt(
  note: Pick<ServerNoteVersion, 'updated_at' | 'display_updated_at'>
): string {
  return note.display_updated_at ?? note.updated_at;
}

export interface NoteConflictInfo {
  entityType: 'note';
  entityId: string;
  localVersion: LocalNote;
  serverVersion: NoteConflictServerVersion;
}

export interface TagConflictInfo {
  entityType: 'tag';
  entityId: string;
  localVersion: LocalTag;
  serverVersion: LocalTag;
}

export type ConflictInfo = NoteConflictInfo | TagConflictInfo;

export interface PullError {
  entity: 'notes' | 'tags';
  operation: 'data' | 'membership';
  error: Error;
}

export interface PullResult {
  pulledNotes: number;
  pulledTags: number;
  deletedNotes: number;
  deletedTags: number;
  errors: PullError[];
}

export interface FullSyncResult extends SyncResult {
  pulled: { notes: number; tags: number };
  deleted: { notes: number; tags: number };
  pullErrors: PullError[];
}

// Set by useSyncEngine for as long as the app is open. Only the hook takes it away: a sync
// that ends after sign-out must still find a handler, because without one the update below
// writes over the other device's words.
let onConflictDetected: ((conflict: ConflictInfo) => void) | null = null;

type QueueEntryOutcome = 'processed' | 'retry' | 'blocked' | 'conflict';

interface QueueEntryResult {
  outcome: QueueEntryOutcome;
  error?: Error;
}

class SyncConflictError extends Error {
  constructor(entityId: string) {
    super(`Sync conflict detected for ${entityId}`);
    this.name = 'SyncConflictError';
  }
}

/**
 * A failure worth retrying that still needs to explain itself.
 *
 * Signalling retry by returning `false` loses the reason: the queue records
 * `getErrorMessage(undefined)` — "Unknown sync failure" — which is the opacity
 * this module is meant to avoid.
 */
class RetryableSyncError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'RetryableSyncError';
  }
}

/**
 * A failed request as a real `Error` with its code and HTTP status.
 *
 * postgrest-js never rejects. It resolves with a plain-object error and leaves the status
 * on the response, so throwing `error` as it comes loses the status that says whether a
 * retry can help, and `String(error)` records "[object Object]". Every query in this file
 * throws through here.
 */
function toRequestError(
  error: { message?: string; code?: string },
  status: number | undefined
): Error {
  if (error instanceof Error) return error;
  return Object.assign(
    new Error(error.message || `The server answered with status ${status}`, { cause: error }),
    { code: error.code, status }
  );
}

/**
 * True when the request got no answer at all. postgrest-js reports that as status 0.
 * Only 0 counts: a missing status is an unknown failure, not a dropped connection.
 */
function isDroppedConnection(error: unknown): boolean {
  return (error as { status?: number } | undefined)?.status === 0;
}

/**
 * Register a conflict handler
 */
export function setConflictHandler(
  handler: ((conflict: ConflictInfo) => void) | null
): void {
  onConflictDetected = handler;
}

export function reportConflict(conflict: ConflictInfo): void {
  onConflictDetected?.(conflict);
}

/**
 * Check if a mutation ID is pending (for self-ignore)
 */
export function isPendingMutation(clientMutationId: string): boolean {
  return pendingMutations.has(clientMutationId);
}

/**
 * Add a mutation ID to pending set
 */
export function addPendingMutation(clientMutationId: string): void {
  pendingMutations.add(clientMutationId);
}

/**
 * Remove a mutation ID from pending set (after server confirms)
 */
export function removePendingMutation(clientMutationId: string): void {
  pendingMutations.delete(clientMutationId);
}

/**
 * Process a single sync queue entry.
 */
async function processQueueEntry(
  userId: string,
  entry: SyncQueueEntry
): Promise<QueueEntryResult> {
  const { operation, entityType, entityId, payload, clientMutationId } = entry;

  // Add to pending mutations for self-ignore
  addPendingMutation(clientMutationId);

  try {
    switch (entityType) {
      case 'note':
        return {
          outcome: await processNoteOperation(userId, operation, entityId, payload, clientMutationId)
            ? 'processed'
            : 'retry',
        };
      case 'tag':
        return {
          outcome: await processTagOperation(userId, operation, entityId, payload)
            ? 'processed'
            : 'retry',
        };
      case 'noteTag':
        return {
          outcome: await processNoteTagOperation(userId, operation, payload)
            ? 'processed'
            : 'retry',
        };
      default:
        console.warn(`Unknown entity type: ${entityType}`);
        return { outcome: 'processed' };
    }
  } catch (error) {
    if (error instanceof SyncConflictError) {
      return {
        outcome: 'conflict',
        error,
      };
    }

    console.error(`Sync error for ${entityType}/${entityId}:`, error);

    if (isRetryableError(error)) {
      return {
        outcome: 'retry',
        error: error instanceof Error ? error : new Error(String(error)),
      };
    }

    return {
      outcome: 'blocked',
      error: error instanceof Error ? error : new Error(String(error)),
    };
  } finally {
    // Remove from pending after a delay to allow realtime to process
    const timeoutId = setTimeout(() => {
      removePendingMutation(clientMutationId);
      pendingTimeouts.delete(timeoutId);
    }, 2000);
    pendingTimeouts.add(timeoutId);
  }
}

/**
 * Re-queue a rebuilt note's tag links.
 *
 * note_tags.note_id is ON DELETE CASCADE, so whenever the server row was lost
 * to a real delete the tag links went with it. Rebuilding only the note leaves
 * it tagless server-side, and hydrateFromServer is authoritative: it drops
 * local noteTags rows that are marked `synced` but absent from the server. The
 * next hydration on any device would silently strip those tags for good.
 *
 * Marking the links pending both protects them from that prune and lets the
 * normal add_tag path restore them, which already tolerates a duplicate (23505)
 * and retries when the tag itself has not synced yet (23503).
 */
async function requeueNoteTagLinks(userId: string, noteId: string): Promise<number> {
  const db = getOfflineDb(userId);
  const links = await db.noteTags.where('noteId').equals(noteId).toArray();

  for (const link of links) {
    await db.noteTags.update([link.noteId, link.tagId], {
      syncStatus: 'pending',
      lastSyncedAt: null,
    });
    await queueSyncOperation(userId, 'add_tag', 'noteTag', `${link.noteId}:${link.tagId}`, {
      noteId: link.noteId,
      tagId: link.tagId,
    });
  }

  return links.length;
}

/**
 * Re-insert a note row on the server from its local encrypted record.
 *
 * A queued update/pin/restore targets a row the server may not have — usually
 * because that note's own `create` entry failed earlier. PostgREST reports the
 * resulting zero-row write as PGRST116, which `isRetryableError` classifies as
 * non-retryable, so the entry blocks permanently and "Retry blocked changes"
 * can never clear it. Re-creating the row from the local record is what breaks
 * that loop.
 *
 * A note hard-deleted on another device is resurrected by this. That is the
 * deliberate trade: the note is still present in this device's IndexedDB, so
 * the alternative is a note the user can see but can never sync.
 *
 * Returns the server `updated_at`, or null when there is no usable local
 * record to rebuild from.
 */
/**
 * Finish a rebuild: record it, restore its tag links, and retire the dead
 * `create` entry the rebuild has just made moot.
 *
 * Shared by both success paths so neither can drift — the insert returning a
 * row, and the insert returning none but a confirming read finding it.
 */
async function settleRebuiltNote(userId: string, noteId: string): Promise<void> {
  const tagLinks = await requeueNoteTagLinks(userId, noteId);

  addReliabilityBreadcrumb({
    category: 'sync',
    message: 'Rebuilt a note the server had lost',
    data: { noteId, tagLinks },
  });

  const clearedCreates = await clearQueuedNoteCreates(userId, noteId);
  if (clearedCreates > 0) {
    addReliabilityBreadcrumb({
      category: 'sync',
      message: 'Cleared a queued create the rebuild satisfied',
      data: { noteId, clearedCreates },
    });
  }
}

async function reinsertNoteFromLocalRecord(
  userId: string,
  noteId: string,
  overrides: Readonly<Record<string, unknown>> = {}
): Promise<Date | null> {
  // A null RETURNING row means either the row is genuinely gone or the write
  // landed and RLS filtered what came back. Inserting on the second reading
  // collides on the primary key (23505, non-retryable) and blocks the entry
  // permanently — the failure this whole path exists to prevent. Confirm first.
  const serverUpdatedAt = await fetchServerNoteUpdatedAt(userId, noteId);
  if (serverUpdatedAt) {
    // The row is there but the write did not report back. Do not assume the
    // change applied — marking it synced on a guess would silently drop it.
    throw new RetryableSyncError(
      `Note ${noteId} exists on the server but the write returned no row`
    );
  }

  const db = getOfflineDb(userId);
  const localNote = await db.notes.get(noteId);

  // No local record: the queued operation has nothing left to act on. The
  // caller drops the entry rather than retrying something that cannot succeed.
  if (!localNote) return null;

  if (!isEncryptedLocalNote(localNote)) {
    throw createPlaintextLocalNoteError(noteId);
  }

  // Deleted for good on another device while its conflict waits: the reader decides whether
  // it comes back.
  if (localNote.syncStatus === 'conflict') {
    await raiseNoteConflict(userId, noteId, deletedServerVersion(localNote));
  }

  const insertPayload: Record<string, unknown> = {
    id: noteId,
    title: '',
    content: '',
    pinned: localNote.pinned,
    encrypted_payload: localNote.encryptedPayload,
    encryption_iv: localNote.encryptionIv,
    encryption_version: localNote.encryptionVersion,
    content_hash: localNote.contentHash,
    created_at: new Date(localNote.createdAt).toISOString(),
    display_updated_at: new Date(localNote.updatedAt).toISOString(),
    deleted_at: localNote.deletedAt === null ? null : new Date(localNote.deletedAt).toISOString(),
    ...overrides,
  };

  const { data: created, error, status } = await ownTable(userId, 'notes')
    .insert(insertPayload)
    .select('updated_at')
    .maybeSingle();

  if (error) throw toRequestError(error, status);

  if (created) {
    await settleRebuiltNote(userId, noteId);
    return new Date(created.updated_at);
  }

  // The insert reported success but returned no row. Re-read before giving up,
  // and fail loudly if the row still is not there — a silent `false` here would
  // reach the user as "Unknown sync failure".
  const confirmed = await fetchServerNoteUpdatedAt(userId, noteId);
  if (confirmed) {
    await settleRebuiltNote(userId, noteId);
    return confirmed;
  }

  throw new RetryableSyncError(`Rebuilt note ${noteId} did not appear on the server`);
}

/**
 * Read back a note's server timestamp.
 *
 * A write can succeed while its RETURNING row is filtered out by RLS, which
 * leaves `.maybeSingle()` null with no error. Re-reading separates that case
 * from a genuinely absent row.
 */
async function fetchServerNoteUpdatedAt(userId: string, noteId: string): Promise<Date | null> {
  const { data, error, status } = await ownTable(userId, 'notes')
    .select('updated_at')
    .eq('id', noteId)
    .maybeSingle();

  // A failed read is not a missing row: callers insert when this returns null.
  if (error) throw toRequestError(error, status);
  return data ? new Date(data.updated_at) : null;
}

/**
 * Read the full server row for a note, failing closed on plaintext.
 */
async function fetchServerNoteForWrite(
  userId: string,
  noteId: string
): Promise<Database['public']['Tables']['notes']['Row'] | null> {
  const { data, error, status } = await ownTable(userId, 'notes')
    .select('*')
    .eq('id', noteId)
    .maybeSingle();

  if (error) throw toRequestError(error, status);
  if (data && !isEncryptedServerNote(data)) {
    throw createPlaintextServerNoteError(noteId);
  }
  return data;
}

/**
 * Store a conflict, then open the screen for it unless the reader pressed "Not now" on this
 * note already. Stored first, so it is kept even if nothing is listening.
 */
async function openNoteConflict(
  userId: string,
  noteId: string,
  serverVersion: NoteConflictServerVersion
): Promise<void> {
  const marked = await markNoteInConflict(userId, noteId, serverVersion);
  if (!marked || marked.quiet) return;
  reportConflict({ entityType: 'note', entityId: noteId, localVersion: marked.localNote, serverVersion });
}

/**
 * Open a conflict and stop this queue entry. The entry can go: this device's words stay in
 * the note, and the reader's choice queues what is to be sent.
 */
async function raiseNoteConflict(
  userId: string,
  noteId: string,
  serverVersion: NoteConflictServerVersion
): Promise<never> {
  await openNoteConflict(userId, noteId, serverVersion);
  throw new SyncConflictError(noteId);
}

/**
 * Whether a server row newer than this device's last sync holds something it has not seen:
 * other words, or a fade under the words written here.
 *
 * The words are known when they are the ones on this device, the ones the server last
 * confirmed (only the time or a pin moved), or the ones last sent (the write landed and its
 * answer was lost). Writing over those loses nothing.
 */
function holdsOtherWork(
  serverNote: Database['public']['Tables']['notes']['Row'],
  localNote: LocalNote
): boolean {
  if (serverNote.content_hash === localNote.contentHash) return false;
  const knownWords = serverNote.content_hash === localNote.confirmedContentHash ||
    serverNote.content_hash === localNote.sentContentHash;
  return !knownWords || (serverNote.deleted_at !== null && localNote.deletedAt === null);
}

/**
 * Whether the note holds only words the server has confirmed, such as another device's
 * version the reader chose to keep. Then there is nothing here to ask about.
 */
function hasNoOwnWords(note: LocalNote): boolean {
  return note.contentHash === note.confirmedContentHash;
}

const NOTE_METADATA_FIELDS = ['pinned', 'deleted_at', 'display_updated_at'] as const;
type NoteMetadataField = (typeof NOTE_METADATA_FIELDS)[number];
const NOTE_UPDATE_RETURN_COLUMNS =
  'updated_at, content_hash, pinned, deleted_at, display_updated_at' as const;
type NoteUpdateReturnRow = Pick<
  Database['public']['Tables']['notes']['Row'],
  'updated_at' | 'content_hash' | NoteMetadataField
>;

/**
 * Copy metadata another device changed into the local note.
 *
 * Without this the local note keeps the old value (a trashed note stays
 * visible) until realtime or a pull corrects it, and an incremental pull can
 * pass that version by for good. Skipped when this device has another write
 * queued for the note: that write is newer intent and will reach the server.
 */
async function adoptServerMetadata(
  userId: string,
  noteId: string,
  clientMutationId: string,
  row: Pick<Database['public']['Tables']['notes']['Row'], NoteMetadataField | 'updated_at'>,
  fields: ReadonlySet<NoteMetadataField>
): Promise<void> {
  const db = getOfflineDb(userId);
  await db.transaction('rw', db.notes, db.syncQueue, async () => {
    const newerLocalWrites = await db.syncQueue
      .where('entityId')
      .equals(noteId)
      .filter((entry) => entry.entityType === 'note' && entry.clientMutationId !== clientMutationId)
      .count();
    if (newerLocalWrites > 0) return;

    const changes: Partial<LocalNote> = {};
    if (fields.has('pinned')) changes.pinned = row.pinned;
    if (fields.has('deleted_at')) {
      changes.deletedAt = row.deleted_at === null ? null : new Date(row.deleted_at).getTime();
    }
    if (fields.has('display_updated_at')) {
      changes.updatedAt = new Date(getDisplayUpdatedAt(row)).getTime();
    }
    await db.notes.update(noteId, changes);
  });
}

/**
 * Record a pin, fade or restore the server has taken.
 *
 * The write moves the row's time forward, and the row it returns can hold words another
 * device wrote. Storing only the time would hide those words: the pull asks for rows newer
 * than that, and the next edit here would replace them with no conflict. So the whole row is
 * stored, unless this device has unsent words. Then the time stays, and the push of those
 * words finds the conflict.
 */
async function settleMetadataWrite(
  userId: string,
  noteId: string,
  clientMutationId: string,
  row: Database['public']['Tables']['notes']['Row'] | null,
  written: Readonly<Record<string, unknown>>
): Promise<void> {
  if (!row) {
    const rebuiltAt = await reinsertNoteFromLocalRecord(userId, noteId, written);
    // Null when the note is gone from this device too: nothing is left to sync.
    if (rebuiltAt) await markNoteSynced(userId, noteId, rebuiltAt);
    return;
  }
  if (!isEncryptedServerNote(row)) throw createPlaintextServerNoteError(noteId);
  await takeServerRow(userId, noteId, clientMutationId, row);
}

/** Store a server row over a note. Unsent words, and a pin or fade still waiting, are kept. */
async function takeServerRow(
  userId: string,
  noteId: string,
  clientMutationId: string,
  row: Database['public']['Tables']['notes']['Row']
): Promise<void> {
  const db = getOfflineDb(userId);
  await db.transaction('rw', [db.notes, db.syncQueue, db.conflicts], async () => {
    const note = await db.notes.get(noteId);
    if (!note) return;

    if (note.syncStatus === 'conflict') {
      await updateStoredConflict(userId, row);
      return;
    }

    const waiting = (await queuedNoteWrites(userId, noteId))
      .filter((entry) => entry.clientMutationId !== clientMutationId);

    // Their push compares with this row itself.
    if (hasUnsentWords(note, waiting)) return;

    await db.notes.put({
      ...note,
      ...dbNoteToLocal(row, userId),
      localUpdatedAt: note.localUpdatedAt,
      // Another pin, fade or restore made here is newer than the row's.
      ...(waiting.length > 0 && {
        syncStatus: 'pending', pinned: note.pinned, deletedAt: note.deletedAt, updatedAt: note.updatedAt,
      }),
    });
  });
}

/**
 * Process note operations
 */
async function processNoteOperation(
  userId: string,
  operation: string,
  noteId: string,
  payload: unknown,
  clientMutationId: string
): Promise<boolean> {
  const db = getOfflineDb(userId);
  const data = payload as Record<string, unknown>;

  switch (operation) {
    case 'create': {
      const encryptedPayload = requireEncryptedQueuePayload(data, noteId, 'create');

      // Check if note already exists on server (idempotency)
      const { data: existing, error: existingError, status: existingStatus } = await ownTable(userId, 'notes')
        .select('id, updated_at, content_hash')
        .eq('id', noteId)
        .maybeSingle();

      if (existingError) throw toRequestError(existingError, existingStatus);

      if (existing) {
        // Created before, and its answer was lost. If another device has written since, its
        // words are new here.
        if (existing.content_hash && existing.content_hash !== encryptedPayload.content_hash) {
          const localNote = await db.notes.get(noteId);
          const serverNote = await fetchServerNoteForWrite(userId, noteId);
          if (localNote && serverNote && holdsOtherWork(serverNote, localNote)) {
            await raiseNoteConflict(userId, noteId, serverNote);
          }
        }
        // Already created, mark as synced using server timestamp
        await markNoteSynced(userId, noteId, new Date(existing.updated_at), existing.content_hash);
        return true;
      }

      // Deleted for good on another device while its conflict waits.
      const waiting = await db.notes.get(noteId);
      if (waiting?.syncStatus === 'conflict') {
        await raiseNoteConflict(userId, noteId, deletedServerVersion(waiting));
      }

      const insertPayload: Database['public']['Tables']['notes']['Insert'] = {
        id: noteId,
        title: '',
        content: '',
        pinned: (data.pinned as boolean) ?? false,
        ...encryptedPayload,
      };

      if (typeof data.createdAt === 'string') {
        insertPayload.created_at = data.createdAt;
      }
      if (typeof data.updatedAt === 'string') {
        insertPayload.display_updated_at = data.updatedAt;
      }

      const { data: created, error, status } = await ownTable(userId, 'notes')
        .insert(insertPayload)
        .select('updated_at')
        .maybeSingle();

      if (error) throw toRequestError(error, status);

      // The insert can succeed while RLS filters the returned row. Read the
      // timestamp back rather than treating a null row as a hard failure.
      const createdAt = created
        ? new Date(created.updated_at)
        : await fetchServerNoteUpdatedAt(userId, noteId);

      if (!createdAt) {
        throw new RetryableSyncError(
          `Created note ${noteId} did not appear on the server`
        );
      }

      await markNoteSynced(userId, noteId, createdAt, encryptedPayload.content_hash);
      return true;
    }

    case 'update': {
      // Check for conflicts before updating
      const localNote = await db.notes.get(noteId);
      if (!localNote) return true; // Note deleted locally
      if (!isEncryptedLocalNote(localNote)) {
        throw createPlaintextLocalNoteError(noteId);
      }

      const encryptedPayload = requireEncryptedQueuePayload(data, noteId, 'update');

      // A failed read must not fall through to an unconditional write, so
      // this throws on error and fails closed on a plaintext row.
      const serverNote = await fetchServerNoteForWrite(userId, noteId);
      // Metadata another device changed. The write leaves it alone on the server, so the
      // local note must take it too once the write lands.
      const serverOwned = new Set<NoteMetadataField>();

      // A note in conflict is always compared. Its sync time can be missing (a create whose
      // answer was lost).
      const inConflict = localNote.syncStatus === 'conflict';
      const compares = inConflict || Boolean(localNote.lastSyncedAt);

      if (serverNote && compares) {
        const serverUpdatedAt = new Date(serverNote.updated_at).getTime();
        // Conflict: server was updated after our last sync
        if (inConflict || serverUpdatedAt > (localNote.lastSyncedAt ?? 0)) {
          // Compare encrypted content hashes only. Plaintext notes are blocked
          // before this branch.
          if (!holdsOtherWork(serverNote, localNote)) {
            // No actual conflict - update lastSyncedAt to server time and continue
            await db.notes.update(noteId, {
              lastSyncedAt: serverUpdatedAt,
              serverUpdatedAt: serverUpdatedAt,
            });
            if (serverNote.pinned !== localNote.pinned && typeof data.pinned !== 'boolean') {
              serverOwned.add('pinned');
            }
          } else if (hasNoOwnWords(localNote)) {
            await takeServerRow(userId, noteId, clientMutationId, serverNote);
            return true;
          } else {
            // Real conflict: the server holds words or a fade this device has not seen
            await raiseNoteConflict(userId, noteId, serverNote);
          }
        }
      }

      // Build the update payload with encrypted fields only.
      const updatePayload: Record<string, unknown> = {
        title: '',
        content: '',
        ...encryptedPayload,
        // updated_at is set by server-side trigger (notes_updated_at_trigger)
      };
      if (typeof data.pinned === 'boolean') {
        updatePayload.pinned = data.pinned;
      }
      if (data.deleted_at === null || typeof data.deleted_at === 'string') {
        updatePayload.deleted_at = data.deleted_at;
      }
      if (typeof data.display_updated_at === 'string') {
        updatePayload.display_updated_at = data.display_updated_at;
      }

      // Write only over the version the check above looked at. Filtering on
      // id alone lets a write from another device that lands between the read
      // and this update be overwritten with no conflict shown. The filter uses
      // the exact string the server sent: a round trip through Date drops
      // Postgres microseconds and would never match. A first-ever sync (no
      // lastSyncedAt) skips the conflict check, so it skips the filter too.
      let base = compares ? serverNote : null;
      let writePayload = updatePayload;
      let updated: NoteUpdateReturnRow | null = null;

      // Recorded before the request: its answer can be lost after the write has landed.
      await db.notes.update(noteId, { sentContentHash: encryptedPayload.content_hash });

      for (let attempt = 0; ; attempt++) {
        let query = ownTable(userId, 'notes')
          .update(writePayload)
          .eq('id', noteId);
        if (base) {
          query = query.eq('updated_at', base.updated_at);
        }
        const { data, error, status } = await query
          .select(NOTE_UPDATE_RETURN_COLUMNS)
          .maybeSingle();

        if (error) throw toRequestError(error, status);
        updated = data;
        if (updated || !base) break;

        // Zero rows under the version filter: stale, missing, or a write that
        // landed with its RETURNING row filtered. Re-read to tell them apart.
        // Never reinsert while the row exists — that would turn a stale write
        // into an overwrite.
        const current = await fetchServerNoteForWrite(userId, noteId);
        if (!current) break; // Genuinely missing: rebuild below.

        if (current.updated_at === base.updated_at) {
          throw new RetryableSyncError(
            `Note ${noteId} was unchanged on the server but the write matched no row`
          );
        }

        // The newer row holds words this write would replace: words that are
        // neither ours nor the version we based the write on. A retry would
        // base itself on the newer row and overwrite it.
        const contentUnaffected =
          current.content_hash === encryptedPayload.content_hash ||
          current.content_hash === base.content_hash;
        if (!contentUnaffected) {
          await raiseNoteConflict(userId, noteId, current);
        }

        // Only metadata moved (our own write landed with its row filtered, or
        // another device pinned, trashed or wrote the same words). Write once
        // more over the newer version, keeping any metadata it changed.
        if (attempt > 0) {
          throw new RetryableSyncError(
            `Note ${noteId} kept changing on the server during the write`
          );
        }
        writePayload = { ...writePayload };
        for (const field of NOTE_METADATA_FIELDS) {
          if (current[field] !== base[field]) {
            delete writePayload[field];
            serverOwned.add(field);
          }
        }
        base = current;
      }

      if (updated && serverOwned.size > 0) {
        await adoptServerMetadata(userId, noteId, clientMutationId, updated, serverOwned);
      }

      const updatedAt = updated
        ? new Date(updated.updated_at)
        : await reinsertNoteFromLocalRecord(userId, noteId, { ...encryptedPayload });

      // Note no longer exists locally — nothing left to sync.
      if (!updatedAt) return true;

      // The reinsert path writes encryptedPayload.content_hash verbatim, so the
      // confirmed hash is already in scope — no second round trip needed.
      const confirmedHash = updated ? updated.content_hash : encryptedPayload.content_hash;
      await markNoteSynced(userId, noteId, updatedAt, confirmedHash);
      return true;
    }

    case 'soft_delete': {
      const deletedAt = data.deletedAt as string;
      const { data: softDeleted, error, status } = await ownTable(userId, 'notes')
        .update({ deleted_at: deletedAt })
        .eq('id', noteId)
        .select()
        .maybeSingle();

      if (error) throw toRequestError(error, status);

      await settleMetadataWrite(userId, noteId, clientMutationId, softDeleted, { deleted_at: deletedAt });
      return true;
    }

    case 'restore': {
      const { data: restored, error, status } = await ownTable(userId, 'notes')
        .update({ deleted_at: null })
        .eq('id', noteId)
        .select()
        .maybeSingle();

      if (error) throw toRequestError(error, status);

      await settleMetadataWrite(userId, noteId, clientMutationId, restored, { deleted_at: null });
      return true;
    }

    case 'delete': {
      const { error, status } = await ownTable(userId, 'notes')
        .delete()
        .eq('id', noteId);

      // PostgREST DELETE is idempotent: a missing row is a successful response
      // with zero affected rows. Any returned error is therefore real and must
      // retain its code instead of being suppressed because of message text.
      if (error) throw toRequestError(error, status);
      return true;
    }

    case 'pin': {
      const isPinned = data.pinned as boolean;
      const { data: pinned, error, status } = await ownTable(userId, 'notes')
        .update({ pinned: isPinned })
        .eq('id', noteId)
        .select()
        .maybeSingle();

      if (error) throw toRequestError(error, status);

      await settleMetadataWrite(userId, noteId, clientMutationId, pinned, { pinned: isPinned });
      return true;
    }

    default:
      console.warn(`Unknown note operation: ${operation}`);
      return true;
  }
}

/**
 * Process tag operations
 */
async function processTagOperation(
  userId: string,
  operation: string,
  tagId: string,
  payload: unknown
): Promise<boolean> {
  const data = payload as Record<string, unknown>;

  switch (operation) {
    case 'create': {
      // Check if tag already exists (idempotency)
      const { data: existing, error: existingError, status: existingStatus } = await ownTable(userId, 'tags')
        .select('id, created_at, updated_at')
        .eq('id', tagId)
        .maybeSingle();

      if (existingError) throw toRequestError(existingError, existingStatus);

      if (existing) {
        // Use server timestamp for cursor consistency (updated_at when available)
        const existingRecord = existing as Record<string, unknown>;
        const serverTime = existingRecord.updated_at
          ? new Date(existingRecord.updated_at as string)
          : new Date(existing.created_at);
        await markTagSynced(userId, tagId, serverTime);
        return true;
      }

      const { data: created, error, status } = await ownTable(userId, 'tags').insert({
        id: tagId,
        name: data.name as string,
        color: data.color as string,
      }).select().maybeSingle();

      if (error) throw toRequestError(error, status);
      if (!created) {
        // Insert returned no row — unexpected but not retryable.
        // Delete local tag to prevent stuck-pending state.
        const db = getOfflineDb(userId);
        await db.tags.delete(tagId);
        return true;
      }
      // Use server-generated created_at (or updated_at when available)
      const createdRecord = created as Record<string, unknown>;
      const serverTime = createdRecord.updated_at
        ? new Date(createdRecord.updated_at as string)
        : new Date(created.created_at);
      await markTagSynced(userId, tagId, serverTime);
      return true;
    }

    case 'update': {
      const { data: updated, error, status } = await ownTable(userId, 'tags')
        .update({
          name: data.name as string,
          color: data.color as string,
        })
        .eq('id', tagId)
        .select()
        .maybeSingle();

      if (error) throw toRequestError(error, status);
      if (!updated) {
        // Tag was deleted on server — remove local copy to prevent
        // stuck-pending state. Membership cleanup only removes 'synced'
        // tags, so we must handle 'pending' orphans here.
        const db = getOfflineDb(userId);
        await db.tags.delete(tagId);
        return true;
      }
      // Use server timestamp — updated_at when available, else created_at
      const updatedRecord = updated as Record<string, unknown>;
      const serverTime = updatedRecord.updated_at
        ? new Date(updatedRecord.updated_at as string)
        : new Date(updated.created_at);
      await markTagSynced(userId, tagId, serverTime);
      return true;
    }

    case 'delete': {
      const { error, status } = await ownTable(userId, 'tags').delete().eq('id', tagId);

      if (error) throw toRequestError(error, status);
      return true;
    }

    default:
      console.warn(`Unknown tag operation: ${operation}`);
      return true;
  }
}

/**
 * Process note-tag operations
 */
async function processNoteTagOperation(
  userId: string,
  operation: string,
  payload: unknown
): Promise<boolean> {
  const data = payload as { noteId: string; tagId: string };

  switch (operation) {
    case 'add_tag': {
      const { error, status } = await ownTable(userId, 'note_tags').insert({
        note_id: data.noteId,
        tag_id: data.tagId,
      });

      // Ignore duplicate key errors (23505)
      if (!error || error.code === '23505') return true;

      // A foreign-key violation means the note or tag has not reached the
      // server yet. That is ordering, not corruption — throwing keeps the real
      // message and code on the entry while isRetryableError lets it settle
      // once the parent syncs, instead of blocking permanently.
      throw toRequestError(error, status);
    }

    case 'remove_tag': {
      const { error, status } = await ownTable(userId, 'note_tags')
        .delete()
        .eq('note_id', data.noteId)
        .eq('tag_id', data.tagId);

      if (error) throw toRequestError(error, status);
      return true;
    }

    default:
      console.warn(`Unknown noteTag operation: ${operation}`);
      return true;
  }
}

const TRANSIENT_ERROR_CODES = new Set([
  // PostgreSQL serialization/deadlock/lock availability.
  '40001',
  '40P01',
  '55P03',
  // A noteTag can race the note/tag create that it depends on.
  '23503',
  // PostgREST JWT refresh race.
  'PGRST301',
  // Browser/Node transport codes surfaced by fetch implementations.
  'ECONNRESET',
  'ECONNREFUSED',
  'EHOSTUNREACH',
  'ENETDOWN',
  'ENETUNREACH',
  'ETIMEDOUT',
  'UND_ERR_CONNECT_TIMEOUT',
]);

/**
 * Check if an error is retryable using structured transport/server signals.
 * Error prose is diagnostic only: matching words such as "network" can turn a
 * deterministic authorization or validation failure into an endless retry.
 */
function isRetryableError(error: unknown): boolean {
  if (error instanceof RetryableSyncError) {
    return true;
  }

  // The Fetch standard rejects transport failures with TypeError. DOM-backed
  // fetch implementations can instead surface a named NetworkError/TimeoutError.
  if (error instanceof TypeError) {
    return true;
  }
  if (
    typeof DOMException !== 'undefined' &&
    error instanceof DOMException &&
    (error.name === 'NetworkError' || error.name === 'TimeoutError')
  ) {
    return true;
  }

  // Check explicit HTTP/Postgres/PostgREST/transport codes.
  const err = error as { status?: number; code?: string };
  if (
    isDroppedConnection(error) ||
    err.status === 408 ||
    err.status === 425 ||
    err.status === 429 ||
    (typeof err.status === 'number' && err.status >= 500)
  ) {
    return true;
  }

  return typeof err.code === 'string' && TRANSIENT_ERROR_CODES.has(err.code);
}

function getErrorMessage(error: unknown): string {
  if (error instanceof Error && error.message.trim()) {
    // Keep the PostgREST/Postgres code alongside the message. The code is what
    // distinguishes an RLS rejection from a missing column default, and it is
    // the only part of a blocked entry that is actionable after the fact.
    const code = (error as { code?: unknown }).code;
    const message = error.message.trim();

    return typeof code === 'string' && code ? `[${code}] ${message}` : message;
  }

  return 'Unknown sync failure';
}

async function updateRetryMetadata(
  userId: string,
  entry: SyncQueueEntry,
  retryCount: number,
  lastError: string | null
): Promise<void> {
  await updateSyncQueueEntry(userId, entry, {
    status: 'pending',
    retryCount,
    lastError,
    lastAttemptAt: Date.now(),
    blockedAt: null,
  });
}

async function blockQueueEntry(
  userId: string,
  entry: SyncQueueEntry,
  retryCount: number,
  reason: 'stale_cleanup' | 'retry_exhausted' | 'exception_exhausted' | 'non_retryable',
  lastError: string
): Promise<void> {
  await markSyncQueueEntryBlocked(userId, entry, retryCount, lastError);
  reportReliabilityIssue({
    category: 'sync',
    message: 'Sync queue entry blocked',
    level: 'warning',
    data: {
      reason,
      operation: entry.operation,
      entityType: entry.entityType,
      entityId: entry.entityId,
      retryCount,
    },
  });
}

function createEmptySyncResult(): SyncResult {
  return {
    processed: 0,
    failed: 0,
    blocked: 0,
    conflicts: 0,
    errors: [],
  };
}

function mergeSyncResult(target: SyncResult, delta: SyncResult): void {
  target.processed += delta.processed;
  target.failed += delta.failed;
  target.blocked += delta.blocked;
  target.conflicts += delta.conflicts;
  target.errors.push(...delta.errors);
}

export function buildQueueBatches(queue: SyncQueueEntry[]): SyncQueueEntry[][] {
  const batches: SyncQueueEntry[][] = [];
  let currentBatch: SyncQueueEntry[] = [];
  let currentBatchKind: 'entity' | 'noteTag' | null = null;
  const currentBatchKeys = new Set<string>();

  for (const entry of queue) {
    const batchKind = entry.entityType === 'noteTag' ? 'noteTag' : 'entity';
    const entityKey = `${entry.entityType}:${entry.entityId}`;
    // noteTag operations depend on their note/tag already existing on the server,
    // so they always start a new batch when crossing the entity <-> noteTag boundary.
    const shouldStartNewBatch =
      currentBatch.length > 0
      && (currentBatchKind !== batchKind || currentBatchKeys.has(entityKey));

    if (shouldStartNewBatch) {
      batches.push(currentBatch);
      currentBatch = [];
      currentBatchKeys.clear();
    }

    currentBatch.push(entry);
    currentBatchKind = batchKind;
    currentBatchKeys.add(entityKey);
  }

  if (currentBatch.length > 0) {
    batches.push(currentBatch);
  }

  return batches;
}

async function processBatchWithLimit(
  userId: string,
  batch: SyncQueueEntry[],
  concurrencyLimit: number = SYNC_BATCH_CONCURRENCY_LIMIT
): Promise<SyncResult[]> {
  const results: SyncResult[] = new Array(batch.length);
  let nextIndex = 0;

  // Independent queue entries can run in parallel, but keep concurrency bounded
  // and convert any unexpected throw into a per-entry SyncResult.
  const worker = async () => {
    while (nextIndex < batch.length) {
      const currentIndex = nextIndex++;
      try {
        results[currentIndex] = await processQueuedEntryAndPersist(userId, batch[currentIndex]);
      } catch (unexpectedError) {
        results[currentIndex] = {
          processed: 0,
          failed: 1,
          blocked: 0,
          conflicts: 0,
          errors: [unexpectedError instanceof Error ? unexpectedError : new Error(String(unexpectedError))],
        };
      }
    }
  };

  await Promise.all(
    Array.from({ length: Math.min(concurrencyLimit, batch.length) }, () => worker())
  );

  return results;
}

/** Make the next pull read everything again, after a live change could not be stored. */
export function invalidateSyncPullCursors(userId: string): Promise<void> {
  syncStateEpoch++;
  confirmedLegacyHashCheckedUsers.delete(userId);
  return clearPullMarks(userId);
}

async function processQueuedEntryAndPersist(
  userId: string,
  entry: SyncQueueEntry
): Promise<SyncResult> {
  const result = createEmptySyncResult();

  try {
    const queueResult = await processQueueEntry(userId, entry);

    if (queueResult.outcome === 'processed') {
      await removeSyncQueueEntry(userId, entry.clientMutationId, entry.id);
      if (entry.operation === 'add_tag') {
        const { noteId, tagId } = entry.payload as { noteId: string; tagId: string };
        await markNoteTagSynced(userId, noteId, tagId);
      }
      result.processed++;
    } else if (queueResult.outcome === 'retry') {
      // A dropped connection says nothing about the change, so it does not use up a try.
      const newRetryCount = entry.retryCount + (isDroppedConnection(queueResult.error) ? 0 : 1);
      const lastError = getErrorMessage(queueResult.error);
      const retryError = queueResult.error ?? new Error(lastError);
      result.errors.push(retryError);

      if (newRetryCount >= MAX_SYNC_RETRIES) {
        await blockQueueEntry(
          userId,
          entry,
          newRetryCount,
          'retry_exhausted',
          lastError
        );
        result.blocked++;
      } else {
        await updateRetryMetadata(userId, entry, newRetryCount, lastError);
        result.failed++;
      }
    } else if (queueResult.outcome === 'conflict') {
      await removeSyncQueueEntry(userId, entry.clientMutationId, entry.id);
      result.conflicts++;
    } else {
      const blockedError = queueResult.error ?? new Error('Non-retryable sync failure');
      const blockedRetryCount = entry.retryCount + 1;
      await blockQueueEntry(
        userId,
        entry,
        blockedRetryCount,
        'non_retryable',
        getErrorMessage(blockedError)
      );
      result.blocked++;
      result.errors.push(blockedError);
    }
  } catch (error) {
    const syncError = error instanceof Error ? error : new Error(String(error));
    result.errors.push(syncError);

    try {
      const newRetryCount = entry.retryCount + 1;
      const lastError = getErrorMessage(syncError);

      if (newRetryCount >= MAX_SYNC_RETRIES) {
        await blockQueueEntry(
          userId,
          entry,
          newRetryCount,
          'exception_exhausted',
          lastError
        );
        result.blocked++;
        console.warn(
          `Blocking failed sync entry after ${newRetryCount} retries: ${entry.entityType}/${entry.entityId}`
        );
      } else {
        await updateRetryMetadata(userId, entry, newRetryCount, lastError);
        result.failed++;
      }
    } catch (dbError) {
      console.error('Failed to update retry count:', dbError);
      result.failed++;
    }
  }

  return result;
}

/**
 * Process the entire sync queue
 * Called when coming back online or periodically
 */
export function processQueue(userId: string): Promise<SyncResult> {
  const existing = queueSyncPromises.get(userId);
  if (existing) {
    return existing;
  }

  const run = trackSyncOperation(async () => {
    // Wait if sync is paused (E2EE migration, key rotation)
    await waitForUnpause();
    return withCrossTabSyncLock(userId, () => doProcessQueue(userId));
  });
  queueSyncPromises.set(userId, run);

  const clearIfCurrent = () => {
    if (queueSyncPromises.get(userId) === run) {
      queueSyncPromises.delete(userId);
    }
  };
  void run.then(clearIfCurrent, clearIfCurrent);

  return run;
}

async function doProcessQueue(userId: string): Promise<SyncResult> {
  const result = createEmptySyncResult();

  if (!navigator.onLine) {
    return result;
  }

  let checkedClientVersion = false;
  if (isClientOutdated()) {
    checkedClientVersion = true;
    const status = await refreshClientVersion(userId);
    if (isClientOutdated(status)) {
      return result;
    }
  }

  // Cleanup stale sync entries to prevent permanent "pending" state
  // Only removes non-create operations (creates could lose user data if removed)
  // Entries older than 24 hours with 3+ retries are considered abandoned.
  // Mobile devices can legitimately sleep through long offline windows.
  try {
    const db = getOfflineDb(userId);
    const staleCutoff = Date.now() - STALE_SYNC_ENTRY_MAX_AGE_MS;
    const staleEntries = await db.syncQueue
      .where('createdAt')
      .below(staleCutoff)
      .filter(
        (entry) =>
          (entry.status ?? 'pending') === 'pending' &&
          entry.retryCount >= STALE_SYNC_ENTRY_MIN_RETRIES &&
          entry.operation !== 'create'
      )
      .toArray();

    if (staleEntries.length > 0) {
      console.warn(
        `Blocking ${staleEntries.length} stale sync entries (age > 24hr, retries >= 3)`
      );
      for (const entry of staleEntries) {
        await blockQueueEntry(
          userId,
          entry,
          entry.retryCount,
          'stale_cleanup',
          'Change has been pending for over 24 hours and now needs manual retry.'
        );
        result.blocked++;
        result.errors.push(
          new Error(`Blocked stale sync entry for ${entry.entityType}/${entry.entityId}`)
        );
      }
      addReliabilityBreadcrumb({
        category: 'sync',
        message: 'Stale sync entries blocked',
        level: 'warning',
        data: { count: staleEntries.length },
      });
    }
  } catch (cleanupError) {
    // Non-fatal: if cleanup fails, continue with normal sync
    console.warn('Stale entry cleanup failed:', cleanupError);
  }

  const queue = await getPendingSyncQueue(userId);

  if (queue.length === 0) {
    return result;
  }

  if (!checkedClientVersion) {
    const status = await refreshClientVersion(userId);
    if (isClientOutdated(status)) {
      return result;
    }
  }

  for (const batch of buildQueueBatches(queue)) {
    const batchResults = await processBatchWithLimit(userId, batch);

    for (const batchResult of batchResults) {
      mergeSyncResult(result, batchResult);
    }
  }

  console.log(
    `Sync complete: ${result.processed} processed, ${result.failed} failed, ${result.blocked} blocked, ${result.conflicts} conflicts`
  );

  return result;
}

/**
 * Pull remote changes and apply to IndexedDB
 * Called before processing queue to get latest server state.
 *
 * Returns PullResult with counts of pulled entities and any errors.
 * Both entity pulls (notes, tags) run independently — a notes error
 * does not prevent the tag pull from executing.
 */
export function pullRemoteChanges(userId: string): Promise<PullResult> {
  return trackSyncOperation(async () => {
    // Wait if sync is paused (E2EE migration, key rotation)
    await waitForUnpause();
    return withCrossTabSyncLock(userId, () => doPullRemoteChanges(userId));
  });
}

/**
 * App versions before 2026-12-25 did not store conflicts. A note one left in conflict has
 * nothing in the queue and nothing to show, so read the server's row and open it again.
 */
async function openUnstoredConflicts(userId: string): Promise<PullError[]> {
  const db = getOfflineDb(userId);
  const errors: PullError[] = [];
  for (const note of await db.notes.where('syncStatus').equals('conflict').toArray()) {
    if (await storedConflict(userId, note.id)) continue;
    try {
      const serverNote = await fetchServerNoteForWrite(userId, note.id);
      if (!serverNote || holdsOtherWork(serverNote, note)) {
        await openNoteConflict(userId, note.id, serverNote ?? deletedServerVersion(note));
        continue;
      }
      // The server has nothing new, so only these words are left to send.
      await db.transaction('rw', [db.notes, db.syncQueue], async () => {
        // Read again: an edit can have been saved during the request.
        const current = await db.notes.get(note.id);
        if (!current) return;
        await db.notes.update(note.id, { syncStatus: 'pending' });
        await queueSyncOperation(userId, 'update', 'note', note.id, {
          title: '',
          content: '',
          encrypted_payload: current.encryptedPayload,
          encryption_iv: current.encryptionIv,
          encryption_version: current.encryptionVersion,
          content_hash: current.contentHash,
        });
      });
    } catch (error) {
      errors.push({
        entity: 'notes',
        operation: 'data',
        error: error instanceof Error ? error : new Error(String(error)),
      });
    }
  }
  return errors;
}

/** Every field a pull stores is as the server has it. `localUpdatedAt` is this device's own. */
function isSameNote(local: LocalNote, incoming: LocalNote): boolean {
  return (Object.keys(incoming) as (keyof LocalNote)[])
    .every((field) => field === 'localUpdatedAt' || local[field] === incoming[field]);
}

/**
 * Store one pulled note. What waits here is kept, and so is a row that came live during the
 * pull and is newer. `left` means the row must be read again: a pin, fade or restore waits over
 * it, and that can be dropped without being sent. Unsent words need no second read, because
 * their push compares with the server's row itself.
 */
async function takePulledNote(
  userId: string,
  serverNote: Database['public']['Tables']['notes']['Row'],
  incoming: LocalNote
): Promise<'stored' | 'kept' | 'left'> {
  const db = getOfflineDb(userId);
  // One transaction, so a save cannot land between the read and the write.
  return db.transaction('rw', [db.notes, db.syncQueue, db.conflicts], async () => {
    const local = await db.notes.get(serverNote.id);
    const queued = await queuedNoteWrites(userId, serverNote.id);

    if (!local) {
      // Deleted here for good, and the delete has not been sent.
      if (queued.some((entry) => entry.operation === 'delete')) return 'kept';
    } else {
      // The mark can move past this row, so a waiting conflict takes it now.
      if (local.syncStatus === 'conflict') await updateStoredConflict(userId, serverNote);
      if (hasUnsentWords(local, queued)) return 'kept';
      if (queued.length > 0) return 'left';
      if (incoming.lastSyncedAt! < (local.lastSyncedAt ?? 0) || isSameNote(local, incoming)) return 'kept';
    }

    await db.notes.put(incoming);
    return 'stored';
  });
}

/**
 * Whether the server has rows this device lacks and did not delete itself. A row created
 * during the pull counts too, which costs one full read. `localIds` must be read before this
 * looks at the queue, or a delete made in between would look like a missing row.
 */
async function lacksServerRows(
  userId: string,
  entityType: 'note' | 'tag',
  serverIds: ReadonlySet<string>,
  localIds: readonly string[]
): Promise<boolean> {
  const known = new Set(localIds);
  const missing = [...serverIds].filter((id) => !known.has(id));
  if (missing.length === 0) return false;
  const deletedHere = new Set((await getOfflineDb(userId).syncQueue.toArray())
    .filter((entry) => entry.entityType === entityType && entry.operation === 'delete')
    .map((entry) => entry.entityId));
  return missing.some((id) => !deletedHere.has(id));
}

/** Pull implementation for callers that already own the per-user sync lock. */
async function doPullRemoteChanges(userId: string): Promise<PullResult> {

  const db = getOfflineDb(userId);
  const epoch = syncStateEpoch;
  const errors: PullError[] = [];
  let pulledNotes = 0;
  let pulledTags = 0;
  let deletedNotes = 0;
  let deletedTags = 0;

  // Older local records have no hash acknowledgement. Read the server again
  // before claiming they are synced; a local status alone is not confirmation.
  // Once a user's store is verified free of legacy records, skip re-scanning
  // synced note payloads on later pulls in this session.
  let needsConfirmation = false;
  if (!confirmedLegacyHashCheckedUsers.has(userId)) {
    needsConfirmation = (await db.notes.where('syncStatus').equals('synced').toArray())
      .some(note => note.confirmedContentHash === undefined);
    if (!needsConfirmation && syncStateEpoch === epoch) {
      confirmedLegacyHashCheckedUsers.add(userId);
    }
  }
  const lastSync = needsConfirmation ? 0 : await readPullMark(userId, 'notes');

  // --- Note data pull (always runs, no early return) ---
  // Full pull when `since` is 0 (no finished pull yet, the marks were cleared, or notes are
  // missing here); incremental pull otherwise. False when the whole pull must stop.
  const pullNotes = async (since: number): Promise<boolean> => {
    const { data: updatedNotes, error: notesError } = await fetchAllPaginated(() => {
      const q = ownTable(userId, 'notes').select('*');
      return since > 0
        ? q.gt('updated_at', new Date(since).toISOString())
        : q;
    });

    // Fail closed: one unencrypted row is a data incident, and nothing of this pull is stored
    // or deleted. A row whose ciphertext will not open is not one; it is stored and shows locked.
    const plaintext = updatedNotes.find((note) => !isEncryptedServerNote(note));
    if (plaintext) {
      const error = createPlaintextServerNoteError(plaintext.id);
      errors.push({ entity: 'notes', operation: 'data', error });
      console.error('Pull stopped:', error);
      return false;
    }

    if (notesError) {
      console.error('Error pulling remote notes:', notesError);
      errors.push({ entity: 'notes', operation: 'data', error: notesError });
    }

    // Always process whatever data was fetched (even partial on mid-pagination error)
    const times: number[] = [];
    let oldestLeft = Infinity;
    for (const serverNote of updatedNotes) {
      const incoming = dbNoteToLocal(serverNote, userId);
      const time = incoming.serverUpdatedAt!;
      times.push(time);
      const outcome = await takePulledNote(userId, serverNote, incoming);
      if (outcome === 'stored') pulledNotes++;
      if (outcome === 'left') oldestLeft = Math.min(oldestLeft, time);
    }
    // A read that failed part way moves nothing: rows are paged by id, so any could be missing.
    if (!notesError) {
      await movePullMark(userId, 'notes', times, oldestLeft);
      if (since === 0) readAllNotes = true;
    }
    return true;
  };
  let readAllNotes = false;
  if (!await pullNotes(lastSync)) return { pulledNotes, pulledTags, deletedNotes, deletedTags, errors };

  errors.push(...await openUnstoredConflicts(userId));

  // --- Note membership query (deletion reconciliation for hard-deleted notes) ---
  const { data: allNoteIds, error: noteMembershipError } = await fetchAllPaginated<{ id: string }>(() =>
    ownTable(userId, 'notes').select('id')
  );

  if (noteMembershipError) {
    errors.push({ entity: 'notes', operation: 'membership', error: noteMembershipError });
    // Do NOT run deletion reconciliation — incomplete ID set would cause false deletes
  } else {
    const serverNoteIds = new Set(allNoteIds.map(n => n.id));
    // Read note IDs from indexes only (zero encrypted payload deserialization).
    // One read transaction keeps both key snapshots consistent and guarantees
    // localNoteIds is read before lacksServerRows inspects the sync queue.
    const [localNoteIds, syncedNoteIds] = await db.transaction('r', db.notes, async () => {
      const allIds = await db.notes.toCollection().primaryKeys();
      const syncedIds = await db.notes.where('syncStatus').equals('synced').primaryKeys();
      return [allIds, syncedIds] as const;
    });
    for (const id of syncedNoteIds) {
      if (!serverNoteIds.has(id)) {
        await db.notes.delete(id);
        deletedNotes++;
      }
    }
    // The mark is past any note missing here, so a newer-than read never returns it.
    if (await lacksServerRows(userId, 'note', serverNoteIds, localNoteIds) && !await pullNotes(0)) {
      return { pulledNotes, pulledTags, deletedNotes, deletedTags, errors };
    }
  }

  // A full pull that completed cleanly is the confirmation pass for legacy
  // records. Any synced note still lacking an acknowledgement was not returned
  // by it, so record that honestly — the note reads "Saved here" rather than
  // "Synced" — instead of letting one stray record force a full-table scan on
  // every sync from here on.
  if (readAllNotes && !confirmedLegacyHashCheckedUsers.has(userId)) {
    const unconfirmed = (await db.notes.where('syncStatus').equals('synced').toArray())
      .filter(n => n.confirmedContentHash === undefined);
    for (const note of unconfirmed) {
      await db.notes.update(note.id, { confirmedContentHash: null });
    }
    if (syncStateEpoch === epoch) {
      confirmedLegacyHashCheckedUsers.add(userId);
    }
  }

  // --- Tag data pull (always runs regardless of notes outcome) ---
  // Tags currently lack updated_at, so fetch all (full pull).
  // When tags.updated_at migration lands, this will become incremental.
  const pullTags = async (since: number): Promise<void> => {
    // Try incremental tag pull first; fall back to full pull if column doesn't exist
    let tagResult = since > 0
      ? await fetchAllPaginated(() =>
          ownTable(userId, 'tags').select('*').gt('updated_at', new Date(since).toISOString())
        )
      : await fetchAllPaginated(() => ownTable(userId, 'tags').select('*'));

    // Fall back to full pull if updated_at column doesn't exist (42703 error)
    const errCode = (tagResult.error as Error & { code?: string })?.code;
    if (tagResult.error && (errCode === '42703' || tagResult.error.message.includes('updated_at'))) {
      tagResult = await fetchAllPaginated(() => ownTable(userId, 'tags').select('*'));
    }

    const tagPullData = tagResult.data;
    const tagPullError = tagResult.error;

    if (tagPullError) {
      console.error('Error pulling remote tags:', tagPullError);
      errors.push({ entity: 'tags', operation: 'data', error: tagPullError });
    }

    // Process fetched tags — only count actually-changed tags
    const pulledTagRows = (tagPullData || []).map((serverTag) => dbTagToLocal(serverTag, userId));
    for (const incoming of pulledTagRows) {
      // One transaction, so a rename cannot land between the read and the write.
      await db.transaction('rw', [db.tags, db.syncQueue], async () => {
        const localTag = await db.tags.get(incoming.id);

        // Skip if local has pending changes, or was deleted here and the delete waits
        if (localTag ? localTag.syncStatus === 'pending' : await db.syncQueue.where('entityId').equals(incoming.id)
          .and((entry) => entry.entityType === 'tag' && entry.operation === 'delete').count() > 0) return;

        // Only count as "pulled" if data actually differs
        if (localTag?.name === incoming.name && localTag.color === incoming.color) return;
        await db.tags.put(incoming);
        pulledTags++;
      });
    }
    if (!tagPullError) await movePullMark(userId, 'tags', pulledTagRows.map((tag) => tag.serverUpdatedAt!));
  };
  await pullTags(await readPullMark(userId, 'tags'));

  // --- Tag membership query (deletion detection) ---
  const { data: allTagIds, error: tagMembershipError } = await fetchAllPaginated<{ id: string }>(() =>
    ownTable(userId, 'tags').select('id')
  );

  if (tagMembershipError) {
    errors.push({ entity: 'tags', operation: 'membership', error: tagMembershipError });
    // Do NOT run deletion — incomplete ID set would cause false deletes
  } else {
    const serverTagIds = new Set(allTagIds.map(t => t.id));
    const currentLocalTags = await db.tags.toArray();
    for (const localTag of currentLocalTags) {
      if (!serverTagIds.has(localTag.id) && localTag.syncStatus === 'synced') {
        await db.tags.delete(localTag.id);
        deletedTags++;
      }
    }
    if (await lacksServerRows(userId, 'tag', serverTagIds, currentLocalTags.map((tag) => tag.id))) await pullTags(0);
  }

  // Deliberately every pull, not only on reconnect. note_tags has no
  // updated_at, so there is no incremental query to run: the realtime channel
  // is the only steady-state signal, and a dropped event would otherwise go
  // uncorrected until the next reconnect. Paying a paginated membership scan
  // per cycle is the price of tags that cannot silently diverge. Revisit when
  // note_tags gains a timestamp column and this can become incremental.
  try { pulledTags += await reconcileNoteTags(userId); }
  catch (error) { errors.push({ entity: 'tags', operation: 'membership', error: error instanceof Error ? error : new Error('Could not refresh tag links') }); }
  return { pulledNotes, pulledTags, deletedNotes, deletedTags, errors };
}

/**
 * Full sync: pull remote changes then push local queue.
 * Returns FullSyncResult with both pull and push outcomes.
 */
export function fullSync(userId: string): Promise<FullSyncResult> {
  return trackSyncOperation(async () => {
    // Wait if sync is paused (E2EE migration, key rotation)
    await waitForUnpause();

    // Hold one ownership boundary across both phases. Calling the public pull
    // or queue functions here would try to reacquire the same non-reentrant
    // Web Lock and deadlock. It would also leave a gap where another tab could
    // push a stale payload after our pull but before our own queue processing.
    return withCrossTabSyncLock(userId, async () => {
      const pullResult = await doPullRemoteChanges(userId);
      const pushResult = await doProcessQueue(userId);

      return {
        ...pushResult,
        pulled: { notes: pullResult.pulledNotes, tags: pullResult.pulledTags },
        deleted: { notes: pullResult.deletedNotes, tags: pullResult.deletedTags },
        pullErrors: pullResult.errors,
      };
    });
  });
}

/**
 * Get sync status
 */
export function isSyncInProgress(): boolean {
  return activeSyncOperations.size > 0;
}

/**
 * Clear all sync state (call on logout)
 * Cleans up pending timeouts and mutations to prevent memory leaks
 */
export function clearSyncState(): void {
  // Clear all pending timeouts
  pendingTimeouts.forEach((timeoutId) => clearTimeout(timeoutId));
  pendingTimeouts.clear();

  // Clear pending mutations
  pendingMutations.clear();

  // Reset sync state. In-flight finally handlers delete only their own tokens,
  // so they cannot clear activity registered after logout/reset.
  activeSyncOperations.clear();
  queueSyncPromises.clear();
  syncStateEpoch++;
  confirmedLegacyHashCheckedUsers.clear();
}
