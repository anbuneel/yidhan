/**
 * The four downloads in "Letting go", with the real export and backup code. Only the
 * browser's download and the slow key derivation are faked.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { LettingGoModal } from './LettingGoModal';
import { parseImportedJSON } from '../utils/exportImport';
import { openEncryptedBackup } from '../utils/encryptedBackup';
import type { Note } from '../types';

const toast = vi.hoisted(() => Object.assign(vi.fn(), { success: vi.fn(), error: vi.fn() }));
vi.mock('react-hot-toast', () => ({ default: toast }));
vi.mock('../config/featureFlags', () => ({ REAUTH_FOR_SENSITIVE_ACTIONS: false }));
vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({
    user: { id: 'user-1', email: 'reader@example.test', app_metadata: {}, user_metadata: {} },
    isRecentlyReauthed: () => true,
  }),
}));
vi.mock('../services/notes', () => ({ fetchAllNoteShares: async () => [] }));
vi.mock('../lib/argon2', () => ({
  KdfCancelledError: class extends Error {},
  deriveArgon2id: async () => new Uint8Array(32).fill(7),
}));

const PASSPHRASE = 'seven quiet lanterns drift';
const date = new Date('2026-01-01T00:00:00Z');
const note = (id: string, extra: Partial<Note> = {}): Note => ({
  id, title: `Note ${id}`, content: '<p>Words</p>', createdAt: date, updatedAt: date,
  tags: [], pinned: false, deletedAt: null, ...extra,
});
const locked = (id: string) => note(id, { title: '', content: '', decryptionFailed: true });
const manyNotes = Array.from({ length: 1001 }, (_, i) => note(String(i)));

let saved: { name: string; blob: Blob }[];
const read = (blob: Blob) => new Promise<string>((resolve) => {
  const reader = new FileReader();
  reader.onload = () => resolve(reader.result as string);
  reader.readAsText(blob);
});

beforeEach(() => {
  vi.clearAllMocks();
  saved = [];
  let latest: Blob;
  URL.createObjectURL = vi.fn((blob: Blob) => { latest = blob; return 'blob:x'; }) as typeof URL.createObjectURL;
  URL.revokeObjectURL = vi.fn();
  vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
    saved.push({ name: this.download, blob: latest });
  });
});
afterEach(() => { vi.restoreAllMocks(); });

const downloads = ['JSON', 'Markdown', 'Full backup', 'Encrypted Backup (.yidhan)'];

async function download(name: string, notes: Note[]) {
  const user = userEvent.setup({ delay: null });
  render(<LettingGoModal isOpen onClose={vi.fn()} notes={notes} tags={[]} />);
  await user.click(screen.getByRole('button', { name }));
  if (name.startsWith('Encrypted')) {
    await user.type(screen.getByLabelText('Backup passphrase'), PASSPHRASE);
    await user.type(screen.getByLabelText('Type it again'), PASSPHRASE);
    await user.click(screen.getByRole('button', { name: 'Create backup' }));
  }
  await waitFor(() => expect(toast.success).toHaveBeenCalledOnce(), { timeout: 5000 });
}

describe('LettingGoModal downloads', () => {
  it.each(downloads)('%s says how many locked notes were left out', async (name) => {
    await download(name, [note('1'), locked('2'), locked('3')]);
    expect(saved).toHaveLength(1);
    expect(toast).toHaveBeenCalledOnce();
    expect(toast.mock.calls[0][0]).toMatch(/^2 notes could not be included/);
  });

  it.each(downloads)('%s says nothing extra when every note is in one file', async (name) => {
    await download(name, [note('1')]);
    expect(saved).toHaveLength(1);
    expect(saved[0].name).not.toContain('part');
    expect(toast).not.toHaveBeenCalled();
  });

  it.each(['JSON', 'Full backup', 'Encrypted Backup (.yidhan)'])(
    '%s of 1,001 notes is two files, and the importer takes both',
    async (name) => {
      await download(name, manyNotes);

      expect(saved.map((file) => file.name.match(/-part-\d-of-\d\.\w+$/)?.[0])).toEqual(
        name.startsWith('Encrypted')
          ? ['-part-1-of-2.yidhan', '-part-2-of-2.yidhan']
          : ['-part-1-of-2.json', '-part-2-of-2.json']
      );
      const titles: string[] = [];
      for (const file of saved) {
        const text = await read(file.blob);
        const json = name.startsWith('Encrypted') ? await openEncryptedBackup(text, PASSPHRASE) : text;
        titles.push(...parseImportedJSON(json).notes.map((n) => n.title));
      }
      expect(titles).toEqual(manyNotes.map((n) => n.title));
      expect(toast.mock.calls[0][0]).toMatch(/2 files/);
    }
  );

  it('an encrypted backup is split by its sealed size, which is a third larger', async () => {
    const nineMegabytes = Array.from({ length: 18 }, (_, i) => note(String(i), { content: 'x'.repeat(500_000) }));
    await download('Encrypted Backup (.yidhan)', nineMegabytes);
    expect(saved).toHaveLength(2);
    for (const file of saved) expect(file.blob.size).toBeLessThanOrEqual(10 * 1024 * 1024);
  });

  it('a failed Markdown download says so', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {});
    URL.createObjectURL = () => { throw new Error('no blob'); };
    const user = userEvent.setup({ delay: null });
    render(<LettingGoModal isOpen onClose={vi.fn()} notes={[note('1')]} tags={[]} />);
    await user.click(screen.getByRole('button', { name: 'Markdown' }));
    await waitFor(() => expect(toast.error).toHaveBeenCalledWith('Could not save the Markdown export'));
    expect(toast.success).not.toHaveBeenCalled();
  });
});
