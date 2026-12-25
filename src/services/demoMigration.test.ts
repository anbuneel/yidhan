/** Practice notes moving into an account: real browser storage, offline store and crypto. */
import 'fake-indexeddb/auto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

vi.mock('../lib/supabase', () => ({
  supabase: { from: () => { throw new Error('These tests are offline'); } },
  fetchAllPaginated: vi.fn(),
}));

const tagging = vi.hoisted(() => ({ fails: false }));
vi.mock('./offlineNotes', async (importOriginal) => {
  const real = await importOriginal<typeof import('./offlineNotes')>();
  return { ...real, addTagToNoteOffline: (...args: Parameters<typeof real.addTagToNoteOffline>) =>
    tagging.fails ? Promise.reject(new Error('disk')) : real.addTagToNoteOffline(...args) };
});

import { decryptNote, importAesKey, importHmacKey, type DerivedKeys } from '../lib/encryption';
import { getOfflineDb } from '../lib/offlineDb';
import { migrateDemoToAccount } from './demoMigration';
import {
  DEMO_STORAGE_KEY,
  getDemoState,
  hasDemoState,
  saveDemoState,
  type DemoNote,
} from './demoStorage';
import {
  createDemoNote,
  createDemoTag,
} from './demoEdits';
import { createTagOffline } from './offlineTags';

let user = '';
let count = 0;
let keys: DerivedKeys;
const db = () => getOfflineDb(user);

beforeEach(async () => {
  localStorage.clear();
  tagging.fails = false;
  user = `practice-user-${++count}`;
  const raw = new Uint8Array(32).fill(7);
  keys = {
    encryptionKey: await importAesKey(raw), hashKey: await importHmacKey(raw),
    salt: new Uint8Array(16), rawEncryptionKey: raw, rawHashKey: raw,
  };
  vi.spyOn(console, 'error').mockImplementation(() => {});
});
afterEach(() => { vi.restoreAllMocks(); });

function practice(title: string, content = `<p>${title}</p>`, more: Partial<DemoNote> = {}): DemoNote {
  const note = { ...createDemoNote({ title, content, pinned: false, tagIds: [] })!, ...more };
  const state = getDemoState();
  state.notes = state.notes.map((n) => (n.localId === note.localId ? note : n));
  saveDemoState(state);
  return note;
}

const practiceTitles = () => getDemoState().notes.filter((n) => !n.localId.startsWith('starter-')).map((n) => n.title);

/** What the account holds, opened with its key. */
async function account() {
  const notes = await db().notes.toArray();
  return Promise.all(notes.map(async (note) => ({
    ...note,
    ...await decryptNote(note.id, user, { ciphertext: note.encryptedPayload!, iv: note.encryptionIv! }, keys.encryptionKey),
  })));
}

describe('migrateDemoToAccount', () => {
  it('does nothing but clear the space when the visitor wrote nothing', async () => {
    getDemoState();
    expect(await migrateDemoToAccount(user, keys)).toEqual({ migratedNotes: [], newTags: [], failedCount: 0 });
    expect(await db().notes.count()).toBe(0);
    expect(localStorage.getItem(DEMO_STORAGE_KEY)).toBeNull();
  });

  it('moves every note once, encrypted, and clears the space', async () => {
    practice('One');
    practice('Two');
    const result = await migrateDemoToAccount(user, keys);
    expect(result.migratedNotes.map((n) => n.title)).toEqual(['Two', 'One']);
    expect(result.failedCount).toBe(0);
    expect((await db().notes.toArray()).every((n) => n.title === '' && n.content === '')).toBe(true);
    expect((await account()).map((n) => n.title).sort()).toEqual(['One', 'Two']);
    expect(await db().syncQueue.where('entityType').equals('note').count()).toBe(2);
    expect(localStorage.getItem(DEMO_STORAGE_KEY)).toBeNull();
  });

  it('strips unsafe HTML', async () => {
    practice('Note', '<script>alert(1)</script><p>Safe</p>');
    await migrateDemoToAccount(user, keys);
    expect((await account())[0].content).toBe('<p>Safe</p>');
  });

  it('keeps the pin and both dates, for a tagged note too', async () => {
    const tag = createDemoTag({ name: 'Mine', color: 'gold' });
    practice('Old', undefined, { pinned: true, createdAt: 1000, updatedAt: 2000, tagIds: [tag.localId] });
    practice('New', undefined, { createdAt: 3000, updatedAt: 4000 });
    const { migratedNotes } = await migrateDemoToAccount(user, keys);

    const expected = [
      { title: 'New', pinned: false, createdAt: 3000, updatedAt: 4000 },
      { title: 'Old', pinned: true, createdAt: 1000, updatedAt: 2000 },
    ];
    const byTitle = <T extends { title: string }>(notes: T[]) => [...notes].sort((a, b) => a.title.localeCompare(b.title));
    expect(byTitle(await account())).toMatchObject(expected);
    expect(byTitle(migratedNotes.map((n) => ({ ...n, createdAt: +n.createdAt, updatedAt: +n.updatedAt })))).toMatchObject(expected);
    const sent = (await db().syncQueue.toArray()).filter((e) => e.operation === 'create' && e.entityType === 'note');
    expect(sent.map((e) => e.payload)).toContainEqual(expect.objectContaining({
      pinned: true, createdAt: new Date(1000).toISOString(), updatedAt: new Date(2000).toISOString(),
    }));
  });

  it.each([
    ['201 characters', 'x'.repeat(201)],
    ['HTML characters', `a < b & c ${'x'.repeat(300)}`],
    ['an emoji where it is cut', `${'x'.repeat(198)}😀${'y'.repeat(20)}`],
  ])('shortens a title with %s and keeps it all in the body', async (_name, title) => {
    practice(title, '<p>Body</p>');
    expect(await migrateDemoToAccount(user, keys)).toMatchObject({ failedCount: 0 });
    const [note] = await account();
    expect(note.title.length).toBeLessThanOrEqual(200);
    expect(note.title.endsWith('…')).toBe(true);
    expect(title.startsWith(note.title.slice(0, -1))).toBe(true);
    expect(note.title).not.toMatch(/[\uD800-\uDBFF]…$/);
    const body = new DOMParser().parseFromString(note.content, 'text/html');
    expect([...body.querySelectorAll('p')].map((p) => p.textContent)).toEqual([title, 'Body']);
  });

  it('leaves a title of exactly 200 characters alone', async () => {
    practice('x'.repeat(200), '<p>Body</p>');
    await migrateDemoToAccount(user, keys);
    expect((await account())[0]).toMatchObject({ title: 'x'.repeat(200), content: '<p>Body</p>' });
  });

  it('one note that cannot be saved holds back no other, and a second run copies nothing twice', async () => {
    practice('First');
    practice('Too long', `<p>${'x'.repeat(500_001)}</p>`);
    practice('Last');
    const first = await migrateDemoToAccount(user, keys);
    expect(first.migratedNotes.map((n) => n.title)).toEqual(['Last', 'First']);
    expect(first.failedCount).toBe(1);
    expect(practiceTitles()).toEqual(['Too long']);
    expect(hasDemoState()).toBe(true);

    const second = await migrateDemoToAccount(user, keys);
    expect(second).toMatchObject({ migratedNotes: [], failedCount: 1 });
    expect((await account()).map((n) => n.title).sort()).toEqual(['First', 'Last']);
  });

  it('copies nothing while the browser refuses to change the space, then moves it once', async () => {
    practice('One');
    practice('Two');
    const setItem = vi.mocked(localStorage.setItem);
    const real = setItem.getMockImplementation()!;
    setItem.mockImplementation(() => { throw new DOMException('full', 'QuotaExceededError'); });
    try {
      expect(await migrateDemoToAccount(user, keys)).toMatchObject({ migratedNotes: [], failedCount: 2 });
      expect(await db().notes.count()).toBe(0);
    } finally {
      setItem.mockImplementation(real);
    }
    expect(await migrateDemoToAccount(user, keys)).toMatchObject({ failedCount: 0 });
    expect((await account()).map((n) => n.title).sort()).toEqual(['One', 'Two']);
    expect(hasDemoState()).toBe(false);
  });

  it('does not copy a note again when only its tag failed', async () => {
    const tag = createDemoTag({ name: 'Mine', color: 'gold' });
    practice('Tagged', undefined, { tagIds: [tag.localId] });
    tagging.fails = true;
    const result = await migrateDemoToAccount(user, keys);
    expect(result).toMatchObject({ migratedNotes: [{ title: 'Tagged' }], failedCount: 0 });
    expect(hasDemoState()).toBe(false);
  });

  it('keeps a note written in another tab while the move runs', async () => {
    practice('Here');
    const moving = migrateDemoToAccount(user, keys);
    practice('Other tab');
    await moving;
    expect(practiceTitles()).toEqual(['Other tab']);
  });

  it('uses the account’s tag of the same name, creates the rest, and skips a missing one', async () => {
    const existing = await createTagOffline(user, 'journal', 'gold');
    const journal = createDemoTag({ name: 'Journal', color: 'terracotta' });
    const ideas = createDemoTag({ name: 'My ideas', color: 'gold' });
    practice('Note', undefined, { tagIds: [journal.localId, ideas.localId, 'gone'] });
    const { migratedNotes, newTags } = await migrateDemoToAccount(user, keys);
    expect(newTags.map((t) => t.name)).toContain('My ideas');
    expect(newTags.map((t) => t.name)).not.toContain('Journal');
    expect(migratedNotes[0].tags.map((t) => t.name)).toEqual(['journal', 'My ideas']);
    const links = await db().noteTags.toArray();
    expect(links).toHaveLength(2);
    expect(links.map((l) => l.tagId)).toContain(existing.id);
  });
});
