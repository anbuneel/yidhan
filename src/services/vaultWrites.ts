/**
 * Writing the account's row in `account_vaults` (item 136).
 *
 * Every update names the revision it read. If another device wrote first, no row
 * matches and nothing changes: the caller reads again and says so. **Never an
 * upsert, and never a blind retry:** either would write over the other device.
 *
 * Imported by the lazy vault modules only, so it stays out of the app shell.
 */

import { supabase } from '../lib/supabase';
import type { VaultData, VaultRow, VaultStore } from './vaultStore';

/** Replace the row `base` was read from. Null when another write came first. Throws if it failed. */
export async function updateVaultRow(
  store: VaultStore,
  userId: string,
  base: VaultRow,
  data: VaultData
): Promise<VaultRow | null> {
  const { data: row, error } = await supabase
    .from('account_vaults')
    .update({ data, revision: base.revision + 1 })
    .eq('user_id', userId)
    .eq('revision', base.revision)
    .select('data, revision')
    .maybeSingle();
  if (error) throw new Error(error.message);
  if (row) store.remember(userId, row);
  return row;
}

/**
 * Postgres codes for "this account already has a key": a row is there (23505), or
 * the insert trigger found one in `user_metadata` (23514).
 */
const ALREADY_SET_UP = new Set(['23505', '23514']);

/** Create the row that sets the account up. Null when that did not happen: read again to see why. */
export async function insertVaultRow(
  store: VaultStore,
  userId: string,
  data: VaultData
): Promise<VaultRow | null> {
  // `user_id` is the column's default, `auth.uid()`: a client may not send it.
  const { data: created, error } = await supabase
    .from('account_vaults')
    .insert({ data })
    .select('user_id, data, revision')
    .single();
  if (error) {
    if (ALREADY_SET_UP.has(error.code)) return null;
    throw new Error(error.message);
  }
  // Another tab switched the session just before the write, so it went to that account.
  if (created.user_id !== userId) return null;
  const row = { data: created.data, revision: created.revision };
  store.remember(userId, row);
  return row;
}

/**
 * Leave the marker migration B uses in `user_metadata`, where an old client looks. Without
 * it, a tab or app from before the table sees a new account and makes it a second key.
 * Only after the insert: the database refuses to set up an account that has a salt there.
 */
export async function markMetadataMoved(): Promise<void> {
  const { error } = await supabase.auth.updateUser({ data: { encryption_salt: 'moved', vault: { version: 2 } } });
  if (error) throw new Error(error.message);
}
