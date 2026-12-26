/**
 * The pull marks: the newest `updated_at` a finished pull has read, one for notes and one for
 * tags. The next pull asks for rows newer than that.
 *
 * Only a pull or a hydration moves a mark. A send and a live change must not: their rows can be
 * newer than another device's change that no pull has read yet, and that change would then never
 * be asked for. So this device's own changes come back in the next pull, which leaves alone what
 * is already here.
 */
import { getOfflineDb } from '../lib/offlineDb';

type PulledTable = 'notes' | 'tags';

/** Kept in `meta`, beside the hydration record. */
interface PullMark {
  key: `pull:${PulledTable}`;
  time: number;
}

const marks = (userId: string) => getOfflineDb(userId).table<PullMark, string>('meta');

/** 0 when no pull has finished on this device: read everything. */
export async function readPullMark(userId: string, table: PulledTable): Promise<number> {
  return (await marks(userId).get(`pull:${table}`))?.time ?? 0;
}

/**
 * Move a mark to the newest of the rows read, but not past the oldest one left alone. The server
 * may never change that row again, so it is read again until it is taken.
 */
export async function movePullMark(
  userId: string,
  table: PulledTable,
  read: readonly number[],
  oldestLeft = Infinity
): Promise<void> {
  if (read.length === 0) return;
  // Reduced, not spread: a large library would overflow the call stack.
  const newest = read.reduce((a, b) => Math.max(a, b), await readPullMark(userId, table));
  await marks(userId).put({ key: `pull:${table}`, time: Math.min(newest, oldestLeft - 1) });
}

export async function clearPullMarks(userId: string): Promise<void> {
  await marks(userId).bulkDelete(['pull:notes', 'pull:tags']);
}
