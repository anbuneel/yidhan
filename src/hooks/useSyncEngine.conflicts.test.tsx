/**
 * The conflict screen's state, from a normal page load to sign-out.
 *
 * AuthProvider, the sync engine, the encryption and IndexedDB are the real ones. Only
 * `fetch` is fake. AuthProvider always starts with no user and finds the stored session
 * afterwards, and that order is what these tests are about, so it is not mocked.
 */
import 'fake-indexeddb/auto';
import { StrictMode, useLayoutEffect } from 'react';
import { act, cleanup, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { AuthProvider } from '../contexts/AuthContext';
import { useAuth } from '../contexts/authState';
import { useSyncEngine } from './useSyncEngine';
import { useSyncActions } from './useSyncActions';
import { reportConflict, type ConflictInfo } from '../services/syncEngine';
import { updateEncryptedNote } from '../services/encryptedNotes';
import { decryptNote, encryptNote, importAesKey, importHmacKey, type DerivedKeys } from '../lib/encryption';
import { getOfflineDb } from '../lib/offlineDb';
import { supabase } from '../lib/supabase';

const NOTE = '11111111-1111-4111-8111-111111111111';
const THEIRS = '<p>paragraph written on the other device</p>';

type Row = Record<string, unknown>;
let rows: Row[] = [];
let userCount = 0;
let userId = '';
let keys: DerivedKeys;

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
const base64 = (value: unknown) => btoa(JSON.stringify(value)).replace(/=+$/, '');

function session() {
  const exp = Math.floor(Date.now() / 1000) + 3600;
  return {
    access_token: `${base64({ alg: 'HS256' })}.${base64({ session_id: `s-${userId}`, sub: userId, exp })}.c2ln`,
    refresh_token: `r-${userId}`, token_type: 'bearer', expires_in: 3600, expires_at: exp,
    user: { id: userId, email: 'a@example.test', app_metadata: {}, user_metadata: {}, aud: 'authenticated', created_at: '' },
  };
}

/** Just enough of the server: auth, and `eq`/`gt` reads and updates on notes. */
async function server(input: RequestInfo | URL, init?: RequestInit) {
  const url = new URL(String(input));
  if (url.pathname.includes('/auth/')) {
    return url.pathname.endsWith('/token') ? json(session()) : new Response(null, { status: 204 });
  }
  if (url.pathname.split('/').pop() !== 'notes') return json([]);

  let hit = rows;
  for (const [column, filter] of url.searchParams) {
    if (filter.startsWith('eq.')) hit = hit.filter((row) => String(row[column]) === filter.slice(3));
    if (filter.startsWith('gt.')) hit = hit.filter((row) => Date.parse(String(row[column])) > Date.parse(filter.slice(3)));
  }
  if (init?.method === 'PATCH') {
    for (const row of hit) Object.assign(row, JSON.parse(String(init.body)), { updated_at: new Date().toISOString() });
  }
  if (!(new Headers(init?.headers).get('Accept') ?? '').includes('pgrst.object')) return json(hit);
  return hit.length === 1
    ? json(hit[0])
    : json({ code: 'PGRST116', details: 'The result contains 0 rows', message: 'x' }, 406);
}

async function rowFor(text: string, at: number): Promise<Row> {
  const e = await encryptNote(NOTE, userId, 'T', text, keys);
  const time = new Date(at).toISOString();
  return {
    id: NOTE, user_id: userId, title: '', content: '', pinned: false, deleted_at: null,
    created_at: '2026-12-01T00:00:00Z', updated_at: time, display_updated_at: time,
    encrypted_payload: e.ciphertext, encryption_iv: e.iv, encryption_version: e.version, content_hash: e.contentHash,
  };
}

const latest = {} as {
  auth: ReturnType<typeof useAuth>;
  sync: ReturnType<typeof useSyncEngine>;
  actions: ReturnType<typeof useSyncActions>;
};
const openNoteIdRef = { current: null };

function Probe() {
  const auth = useAuth();
  const sync = useSyncEngine();
  const actions = useSyncActions({
    userId: auth.user?.id, keys, reloadFromStorage: async () => ({ status: 'ended' }),
    conflicts: sync.conflicts, removeConflict: sync.removeConflict, triggerSync: sync.triggerSync,
    openNoteIdRef, onOpenNoteClosed: () => {},
  });
  useLayoutEffect(() => { Object.assign(latest, { auth, sync, actions }); });
  return <p>{auth.user && !auth.isHydrating ? 'ready' : 'waiting'}</p>;
}

async function openApp(strict = false) {
  localStorage.setItem('sb-test-auth-token', JSON.stringify(session()));
  const app = <AuthProvider><Probe /></AuthProvider>;
  render(strict ? <StrictMode>{app}</StrictMode> : app);
  await screen.findByText('ready');
}

async function signInAs(id: string) {
  userId = id;
  await act(async () => {
    await supabase.auth.signInWithPassword({ email: 'a@example.test', password: 'a-password' });
  });
  await screen.findByText('ready');
}

const conflictFor = (owner: string, entityId = NOTE, words = 'local') => ({
  entityType: 'note', entityId,
  localVersion: { id: entityId, userId: owner, contentHash: words },
  serverVersion: { id: entityId },
}) as unknown as ConflictInfo;

beforeEach(async () => {
  localStorage.clear();
  userId = `conflict-user-${++userCount}`;
  rows = [];
  vi.stubGlobal('fetch', server);
  vi.spyOn(console, 'log').mockImplementation(() => {});
  const raw = new Uint8Array(32).fill(7);
  keys = {
    encryptionKey: await importAesKey(raw), hashKey: await importHmacKey(raw),
    salt: new Uint8Array(16), rawEncryptionKey: raw, rawHashKey: raw,
  };
});

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

describe('the conflict screen after a normal page load', () => {
  it.each([['', false], [' in StrictMode', true]])(
    'opens when the note was edited on two devices, and nothing is written over%s',
    async (_name, strict) => {
      await openApp(strict);
      rows = [await rowFor('<p>base</p>', Date.now() - 60_000)];
      await act(async () => { await latest.sync.triggerSync(); });
      await updateEncryptedNote(userId, NOTE, 'T', '<p>words typed here</p>', keys);
      rows = [await rowFor(THEIRS, Date.now() - 1000)];

      await act(async () => { await latest.sync.triggerSync(); });

      await waitFor(() => expect(latest.actions.activeConflict?.entityId).toBe(NOTE));
      const onServer = { ciphertext: String(rows[0].encrypted_payload), iv: String(rows[0].encryption_iv) };
      expect((await decryptNote(NOTE, userId, onServer, keys.encryptionKey)).content).toBe(THEIRS);
      expect((await getOfflineDb(userId).notes.get(NOTE))?.syncStatus).toBe('conflict');
    }
  );

  it('opens again for the next account signed in on the same page', async () => {
    await openApp();
    await act(async () => { await latest.auth.signOut(); });
    await signInAs(`${userId}-next`);

    act(() => reportConflict(conflictFor(userId)));

    expect(latest.actions.activeConflict?.entityId).toBe(NOTE);
  });
});

describe('conflicts waiting on the screen', () => {
  it('go away at sign-out and do not reach the next account', async () => {
    await openApp();
    act(() => reportConflict(conflictFor(userId)));
    expect(latest.actions.activeConflict).not.toBeNull();

    await act(async () => { await latest.auth.signOut(); });
    await screen.findByText('waiting');
    expect(latest.sync.conflicts).toHaveLength(0);
    expect(latest.actions.activeConflict).toBeNull();

    await signInAs(`${userId}-next`);
    expect(latest.actions.activeConflict).toBeNull();
  });

  it('ignore one that a sync of the last account reports late', async () => {
    await openApp();
    const first = userId;
    await act(async () => { await latest.auth.signOut(); });
    act(() => reportConflict(conflictFor(first)));
    expect(latest.sync.conflicts).toHaveLength(0);

    await signInAs(`${first}-next`);
    act(() => reportConflict(conflictFor(first)));
    expect(latest.sync.conflicts).toHaveLength(0);
  });

  it('stay when the same account only refreshes its session', async () => {
    await openApp();
    act(() => reportConflict(conflictFor(userId)));
    await act(async () => { await supabase.auth.refreshSession(); });
    expect(latest.sync.conflicts).toHaveLength(1);
  });

  it('hold each note once, with its latest versions, in the order they came', async () => {
    await openApp();
    act(() => {
      reportConflict(conflictFor(userId, NOTE, 'first'));
      reportConflict(conflictFor(userId, 'another-note'));
      reportConflict(conflictFor(userId, NOTE, 'second'));
    });

    expect(latest.sync.conflicts.map((conflict) => conflict.entityId)).toEqual([NOTE, 'another-note']);
    expect(latest.actions.activeConflict?.localVersion).toMatchObject({ contentHash: 'second' });

    act(() => latest.actions.handleConflictDismiss());
    expect(latest.actions.activeConflict?.entityId).toBe('another-note');
    act(() => latest.actions.handleConflictDismiss());
    expect(latest.actions.activeConflict).toBeNull();
  });
});
