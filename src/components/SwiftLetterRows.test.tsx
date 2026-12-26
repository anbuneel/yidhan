/**
 * Letters the iPhone and Android apps made, opened with the web code (172-3, K7-3).
 *
 * `swift-letter-rows.json` and `kotlin-letter-rows.json` in `tests/contract-fixtures/` hold
 * letters as a fake `note_shares` table held them after the app's sheet and its Supabase
 * requests made them, with the link the sheet showed. Each one is opened here the way a reader's browser
 * opens it: the web's route parser reads the link, the letter page fetches the row (the
 * RPC is stubbed to return the stored columns) and decrypts it with the key from the
 * fragment. Real Web Crypto. Every value in the files is fake.
 */

import { render, screen, cleanup } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { SharedNoteView } from './SharedNoteView';
import { decryptSharePayload } from '../lib/encryption';
import { parseShareRoute } from '../utils/shareRoute';
import { sanitizeHtml } from '../utils/sanitize';
import { fetchSharedNote } from '../services/notes';

vi.mock('../services/notes', () => ({ fetchSharedNote: vi.fn() }));
afterEach(() => { cleanup(); vi.clearAllMocks(); sessionStorage.clear(); });

interface NativeLetter {
  name: string;
  link: string;
  oldToken?: string;
  row: {
    share_token: string;
    encrypted_payload: string;
    iv: string;
    encryption_version: number;
    expires_at: string;
    revoked_at: string | null;
  };
  note: { title: string; content: string; tags: Array<{ name: string; color: string }> };
}

const read = (name: string) => JSON.parse(
  readFileSync(resolve(process.cwd(), 'tests/contract-fixtures', name), 'utf8')
) as { letters: NativeLetter[] };

const sealed = (letter: NativeLetter) => ({
  ciphertext: letter.row.encrypted_payload,
  iv: letter.row.iv,
  version: letter.row.encryption_version,
});

describe.each([
  ['the iPhone', read('swift-letter-rows.json')],
  ['Android', read('kotlin-letter-rows.json')],
])('letters made on %s', (_app, file) => {
  it('has the letters the app\'s test wrote', () => {
    expect(file.letters.map((letter) => letter.name)).toEqual(['tags-and-blocks', 'slug-quote-code-reshared']);
  });

  it.each(file.letters.map((letter) => [letter.name, letter] as const))('%s: the link parses and the row decrypts to the note', async (_name, letter) => {
    const url = new URL(letter.link);
    const route = parseShareRoute(url.pathname, url.hash);
    expect(route).not.toBeNull();
    expect(route!.token).toBe(letter.row.share_token);
    expect(route!.shareKey).toHaveLength(32);
    expect(letter.row.revoked_at).toBeNull();
    expect(letter.row.encryption_version).toBe(1);

    const payload = await decryptSharePayload(route!.token, route!.shareKey, sealed(letter));
    expect(payload.version).toBe(1);
    expect(payload.title).toBe(letter.note.title);
    expect(payload.content).toBe(letter.note.content);
    expect(payload.tags).toEqual(letter.note.tags);
    expect(new Date(payload.sharedAt).toISOString()).toBe(payload.sharedAt);
    // Nothing in the content is something the web's sanitizer would strip.
    expect(sanitizeHtml(payload.content)).toBe(payload.content);
  });

  it('does not open under a re-shared letter\'s old token', async () => {
    const letter = file.letters.find((item) => item.oldToken)!;
    const url = new URL(letter.link);
    const route = parseShareRoute(url.pathname, url.hash)!;
    await expect(decryptSharePayload(letter.oldToken!, route.shareKey, sealed(letter))).rejects.toThrow();
  });

  it.each(file.letters.map((letter) => [letter.name, letter] as const))('%s: the letter page shows it', async (_name, letter) => {
    vi.mocked(fetchSharedNote).mockImplementation(async (token: string) => (token === letter.row.share_token ? sealed(letter) : null));
    const url = new URL(letter.link);
    const route = parseShareRoute(url.pathname, url.hash)!;
    render(
      <SharedNoteView token={route.token} shareKey={route.shareKey} theme="light" onThemeToggle={vi.fn()}
        onInvalidToken={vi.fn()} onChangelogClick={vi.fn()} onRoadmapClick={vi.fn()} />
    );
    expect(await screen.findByText(letter.note.title)).toBeVisible();
    for (const tag of letter.note.tags) expect(screen.getByText(tag.name)).toBeVisible();
    expect(fetchSharedNote).toHaveBeenCalledWith(letter.row.share_token);
  });

  it('shows the first letter\'s blocks', async () => {
    const letter = file.letters[0];
    vi.mocked(fetchSharedNote).mockResolvedValue(sealed(letter));
    const url = new URL(letter.link);
    const route = parseShareRoute(url.pathname, url.hash)!;
    render(
      <SharedNoteView token={route.token} shareKey={route.shareKey} theme="light" onThemeToggle={vi.fn()}
        onInvalidToken={vi.fn()} onChangelogClick={vi.fn()} onRoadmapClick={vi.fn()} />
    );
    expect(await screen.findByRole('heading', { name: 'Fake heading' })).toBeVisible();
    expect(screen.getByText('Fake item')).toBeVisible();
  });
});
