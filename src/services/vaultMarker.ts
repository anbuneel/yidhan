/**
 * The marker migration B uses in `user_metadata`, where an old client looks (item 136).
 * Without it, a tab or app from before the table sees a new account and makes it a
 * second key.
 *
 * Imported by the lazy vault modules only, so it stays out of the app shell.
 */

import { supabase } from '../lib/supabase';
import { reportReliabilityIssue } from '../utils/reliabilityTelemetry';

type Fields = Record<string, unknown> | undefined;
const holdsKeyFields = (metadata: Fields) => metadata?.encryption_salt != null || metadata?.vault != null;

/**
 * Leave the marker if `user_metadata` holds no key field. Call it only once the account's
 * row is stored: the database refuses to set up an account that has a salt there. Never
 * throws. An unlock calls it too, for a setup whose answer or marker was lost.
 *
 * `auth.updateUser` writes to whichever account the browser is signed in to by then, and
 * would erase another account's only key. So this sends the token it checked.
 */
export async function markMetadataMoved(userId: string): Promise<void> {
  try {
    if (navigator.onLine === false) return;
    const { data: { session } } = await supabase.auth.getSession();
    if (!session || session.user.id !== userId || holdsKeyFields(session.user.user_metadata)) return;
    const token = session.access_token;

    // The session's copy can be old. An old client may have written a key since.
    const { data: { user }, error } = await supabase.auth.getUser(token);
    if (error) throw error;
    if (user?.id !== userId || holdsKeyFields(user.user_metadata)) return;

    const response = await fetch(`${import.meta.env.VITE_SUPABASE_URL}/auth/v1/user`, {
      method: 'PUT',
      headers: {
        apikey: import.meta.env.VITE_SUPABASE_ANON_KEY,
        Authorization: `Bearer ${token}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ data: { encryption_salt: 'moved', vault: { version: 2 } } }),
      // The writer may close the tab straight after a setup.
      keepalive: true,
    });
    if (!response.ok) throw new Error(`user_metadata answered ${response.status}`);
  } catch (err) {
    reportReliabilityIssue({
      category: 'vault',
      message: 'Could not mark user_metadata as moved',
      level: 'warning',
      data: { source: 'vault_marker' },
    }, err);
  }
}
