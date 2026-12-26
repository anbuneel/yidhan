/**
 * Signing out has to work with no connection.
 *
 * `supabase.auth.signOut()` asks the server first, whatever its scope, and keeps the
 * stored session when that request fails. By then sign-out has already deleted the
 * offline notes, so the reader was left signed in to an empty library. It also waits for
 * the auth client's lock and then ends whichever session is stored, so one given up on
 * can end a sign-in made since.
 *
 * So this asks the server to end one named session's account, waits a short time, and
 * then removes the session here whatever the answer was.
 */
import type { Session } from '@supabase/supabase-js';
import { isSupabaseSessionKey } from '../appGate';
import { supabase } from '../lib/supabase';

/** The longest a sign-out waits for the server. */
export const SERVER_SIGN_OUT_MS = 5000;

/** Sessions signed out of in this tab, or in another one while this was open. */
const forgotten = new Set<string>();

/** The `session_id` claim: the same after every refresh, different after every sign-in. */
function sessionIdOf(session: Session | null): string | null {
  try {
    const payload = session!.access_token.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
    return JSON.parse(atob(payload)).session_id ?? null;
  } catch {
    return null;
  }
}

/** This session comes back only by mistake from now on; see `dropIfForgotten`. */
export function forgetSession(session: Session | null): void {
  const id = sessionIdOf(session);
  if (id) forgotten.add(id);
}

/** Empty where localStorage is blocked. */
function sessionKeys(): string[] {
  try {
    return Array.from({ length: localStorage.length }, (_, i) => localStorage.key(i))
      .filter((key): key is string => isSupabaseSessionKey(key));
  } catch {
    return [];
  }
}

async function serverSignOut(session: Session): Promise<void> {
  let timedOut = false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<void>((resolve) => {
    timer = setTimeout(() => { timedOut = true; resolve(); }, SERVER_SIGN_OUT_MS);
  });
  const request = (async () => {
    let current: Session | null = session;
    // The server refuses an expired token, so refresh it first.
    if ((session.expires_at ?? 0) * 1000 <= Date.now()) {
      current = (await supabase.auth.getSession()).data.session;
      if (timedOut || !current || sessionIdOf(current) !== sessionIdOf(session)) return;
    }
    await supabase.auth.admin.signOut(current.access_token, 'global');
  })().catch(() => {});
  await Promise.race([request, timeout]);
  clearTimeout(timer);
}

/** Ends the session on the server if it can, and on this device always. Never throws. */
export async function endSession(session: Session | null, reload = () => location.reload()): Promise<void> {
  const stored = sessionKeys().length > 0;
  if (session && navigator.onLine) await serverSignOut(session);
  forgetSession(session);
  sessionKeys().forEach((key) => localStorage.removeItem(key));
  // Where localStorage is blocked the auth client keeps the session in memory, out of
  // reach from here. Only a reload clears it.
  if (session && !stored) reload();
}

/**
 * A refresh already running at sign-out can finish later and store the old session again,
 * even over a new sign-in. True when `session` is an old one: storage is put back to
 * `live`, the session this tab is on, and the server is asked to end only the old one.
 */
export function dropIfForgotten(session: Session | null, live: Session | null): boolean {
  if (!session || !forgotten.has(sessionIdOf(session) ?? '')) return false;
  for (const key of sessionKeys()) {
    // Another tab may have stored a newer sign-in already.
    if (!localStorage.getItem(key)?.includes(session.access_token)) continue;
    if (live) localStorage.setItem(key, JSON.stringify(live));
    else localStorage.removeItem(key);
  }
  void supabase.auth.admin.signOut(session.access_token, 'local').catch(() => {});
  return true;
}

/** True when a storage event says another tab removed the session. */
export function isSessionRemoval(event: StorageEvent): boolean {
  const { key, newValue } = event;
  if (key === null || newValue !== null) return false;
  // The code verifier's key only starts the same way, and goes after every OAuth sign-in.
  if (!isSupabaseSessionKey(key) || !key.endsWith('-auth-token')) return false;
  // Signed in again before this event arrived.
  return localStorage.getItem(key) === null;
}
