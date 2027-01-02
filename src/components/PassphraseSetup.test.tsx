/**
 * The two-step setup screen — passphrase, then its check or a recovery key — with
 * the vault context faked. The real crypto and the fake server are in
 * `contexts/EncryptionContext.setup.test.tsx`.
 */

import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor, fireEvent, act } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { PassphraseSetup } from './PassphraseSetup';
import { PASSPHRASE_WORDS } from '../data/passphraseWords';
import { validatePassphrasePolicy } from '../utils/passphrasePolicy';

const KEY = 'ABCD-EFGH-IJKL-MNOP-QRST-UVWX-YZ23-4567-ABCD-EFGH-IJKL-MNOP-QRSA';
const OTHER_KEY = 'ZZZZ-EFGH-IJKL-MNOP-QRST-UVWX-YZ23-4567-ABCD-EFGH-IJKL-MNOP-QRSA';
const KEYS = { encryptionKey: 'enc', hashKey: 'hash' };

const encryptionState = { setupDone: false };

const {
  mockBeginAccountSetup,
  mockFinishAccountSetup,
  mockCreateEncryptedNote,
  mockCreateTagOffline,
  mockAddTagToNoteOffline,
} = vi.hoisted(() => ({
  mockBeginAccountSetup: vi.fn(),
  mockFinishAccountSetup: vi.fn(),
  mockCreateEncryptedNote: vi.fn(),
  mockCreateTagOffline: vi.fn(),
  mockAddTagToNoteOffline: vi.fn(),
}));

vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({ user: { id: 'user-setup-1', email: 'writer@example.com' } }),
}));

vi.mock('../contexts/EncryptionContext', () => ({
  useEncryption: () => ({
    beginAccountSetup: mockBeginAccountSetup,
    finishAccountSetup: mockFinishAccountSetup,
    setupDone: encryptionState.setupDone,
  }),
}));

vi.mock('../services/encryptedNotes', () => ({
  createEncryptedNote: (...args: unknown[]) => mockCreateEncryptedNote(...args),
}));
vi.mock('../services/offlineTags', () => ({
  createTagOffline: (...args: unknown[]) => mockCreateTagOffline(...args),
}));
vi.mock('../services/offlineNotes', () => ({
  addTagToNoteOffline: (...args: unknown[]) => mockAddTagToNoteOffline(...args),
}));

interface FakeSetup {
  committed: boolean;
  kits: Array<{ displayKey: string; commit: ReturnType<typeof vi.fn>; discard: ReturnType<typeof vi.fn> }>;
  prepareRecoveryKit: ReturnType<typeof vi.fn>;
  commitWithoutRecoveryKey: ReturnType<typeof vi.fn>;
  committedKeys: () => unknown;
  writeSent: boolean;
  writeAttempted: () => boolean;
  discard: ReturnType<typeof vi.fn>;
}

let setups: FakeSetup[];
let nextKeys: string[];
let commitImpl: () => Promise<void>;

function makeSetup(): FakeSetup {
  const write = async () => {
    setup.writeSent = true;
    await commitImpl();
    setup.committed = true;
    encryptionState.setupDone = true;
  };
  const setup: FakeSetup = {
    committed: false,
    kits: [],
    prepareRecoveryKit: vi.fn(),
    commitWithoutRecoveryKey: vi.fn(write),
    committedKeys: () => (setup.committed ? KEYS : null),
    writeSent: false,
    writeAttempted: () => setup.writeSent,
    discard: vi.fn(),
  };
  setup.prepareRecoveryKit.mockImplementation(() => {
    const kit = {
      displayKey: nextKeys.shift() ?? KEY,
      commit: vi.fn(write),
      discard: vi.fn(),
    };
    setup.kits.push(kit);
    return kit;
  });
  setups.push(setup);
  return setup;
}

beforeEach(() => {
  vi.clearAllMocks();
  encryptionState.setupDone = false;
  setups = [];
  nextKeys = [KEY, OTHER_KEY];
  commitImpl = async () => {};
  mockBeginAccountSetup.mockImplementation(async () => makeSetup());
  mockCreateTagOffline.mockResolvedValue({ id: 'tag-recipes' });
  let n = 0;
  mockCreateEncryptedNote.mockImplementation(async () => ({ id: `note-${++n}` }));
  mockAddTagToNoteOffline.mockResolvedValue(undefined);
});

const OWN = 'a quiet harbour 42';

/** The writer's own passphrase, which leads to the recovery key. */
async function continueToKey() {
  const own = screen.queryByRole('button', { name: 'Type my own instead' });
  if (own) fireEvent.click(own);
  fireEvent.change(screen.getByLabelText('Passphrase'), { target: { value: OWN } });
  fireEvent.change(screen.getByLabelText('Confirm passphrase'), { target: { value: OWN } });
  fireEvent.click(screen.getByRole('button', { name: 'Continue' }));
  return screen.findByTestId('recovery-key');
}

const suggestedWords = () => screen.getByTestId('suggested-passphrase').textContent!.split('-');

/** The suggested passphrase, which leads to the two-word check. Returns its words. */
async function continueToCheck(): Promise<string[]> {
  const words = suggestedWords();
  fireEvent.click(screen.getByRole('button', { name: 'Continue' }));
  await screen.findByRole('heading', { name: 'Check your copy' });
  return words;
}

const wordFields = () => screen.getAllByLabelText(/^Word [1-6]$/) as HTMLInputElement[];
const askedFor = () => screen.getAllByText(/^Word [1-6]$/).map((label) => Number(label.textContent!.slice(5)) - 1);

function typeWords(words: string[]) {
  const asked = askedFor();
  wordFields().forEach((field, i) => fireEvent.change(field, { target: { value: words[asked[i]] } }));
}
const openNotes = () => screen.getByRole('button', { name: 'Open my notes' });

async function confirmAndSave(key = KEY) {
  fireEvent.click(screen.getByRole('button', { name: /saved it/ }));
  fireEvent.change(screen.getByLabelText('Recovery key'), { target: { value: key } });
  fireEvent.click(screen.getByRole('button', { name: 'Save recovery key' }));
}

describe('PassphraseSetup — step 1, passphrase', () => {
  it('offers a generated passphrase by default, and it passes the policy', () => {
    render(<PassphraseSetup />);
    expect(screen.getByText('Step 1 of 2')).toBeInTheDocument();
    expect(screen.getByRole('heading', { name: 'Save your passphrase' })).toBeInTheDocument();
    const suggested = screen.getByTestId('suggested-passphrase').textContent!;
    const words = suggested.split('-');
    expect(words).toHaveLength(6);
    for (const word of words) expect(PASSPHRASE_WORDS).toContain(word);
    expect(validatePassphrasePolicy(suggested)).toBeNull();
    expect(screen.queryByText(/entropy/)).toBeNull();
    expect(screen.getByRole('button', { name: 'Continue' })).toBeEnabled();
  });

  it('copies the suggestion in one tap', async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true });
    render(<PassphraseSetup />);
    const suggested = screen.getByTestId('suggested-passphrase').textContent!;
    await act(async () => { fireEvent.click(screen.getByRole('button', { name: 'Copy' })); });
    expect(writeText).toHaveBeenCalledWith(suggested);
    expect(screen.getByRole('button', { name: 'Copied' })).toBeInTheDocument();
  });

  it('makes another suggestion on request', () => {
    render(<PassphraseSetup />);
    const first = screen.getByTestId('suggested-passphrase').textContent;
    fireEvent.click(screen.getByRole('button', { name: 'Another one' }));
    expect(screen.getByTestId('suggested-passphrase').textContent).not.toBe(first);
  });

  it('sets up with the suggestion when the writer continues', async () => {
    render(<PassphraseSetup />);
    const suggested = screen.getByTestId('suggested-passphrase').textContent;
    await continueToCheck();
    expect(mockBeginAccountSetup).toHaveBeenCalledWith(suggested, { suggested: true });
  });

  it('shows nothing and stays on step 1 when a lock cancelled the derivation', async () => {
    const { KdfCancelledError } = await import('../lib/argon2');
    mockBeginAccountSetup.mockRejectedValueOnce(new KdfCancelledError());
    render(<PassphraseSetup />);
    fireEvent.click(screen.getByRole('button', { name: 'Continue' }));
    await waitFor(() => expect(mockBeginAccountSetup).toHaveBeenCalled());
    await waitFor(() => expect(screen.getByRole('button', { name: 'Continue' })).not.toBeDisabled());
    expect(screen.queryByRole('alert')).toBeNull();
    expect(screen.queryByTestId('recovery-key')).toBeNull();
  });

  it('lets the writer type their own, and checks it against the policy', async () => {
    const user = userEvent.setup({ delay: null });
    render(<PassphraseSetup />);
    fireEvent.click(screen.getByRole('button', { name: 'Type my own instead' }));
    expect(screen.queryByTestId('suggested-passphrase')).toBeNull();
    const continueButton = screen.getByRole('button', { name: 'Continue' });
    expect(continueButton).toBeDisabled();

    await user.type(screen.getByLabelText('Passphrase'), 'short');
    expect(screen.getByText('Strength: Too short')).toBeInTheDocument();
    expect(continueButton).toBeDisabled();

    await user.clear(screen.getByLabelText('Passphrase'));
    await user.type(screen.getByLabelText('Passphrase'), 'a quiet harbour 42');
    await user.type(screen.getByLabelText('Confirm passphrase'), 'a quiet harbour 4');
    expect(screen.getByText('These don’t match yet.')).toBeInTheDocument();
    expect(continueButton).toBeDisabled();
    fireEvent.submit(continueButton.closest('form')!);
    expect(mockBeginAccountSetup).not.toHaveBeenCalled();

    await user.type(screen.getByLabelText('Confirm passphrase'), '2');
    expect(continueButton).toBeEnabled();
    fireEvent.click(continueButton);
    expect(await screen.findByTestId('recovery-key')).toBeInTheDocument();
    expect(mockBeginAccountSetup).toHaveBeenCalledWith(OWN, { suggested: false });
  });

  it('can go back to a suggestion from typing its own', () => {
    render(<PassphraseSetup />);
    fireEvent.click(screen.getByRole('button', { name: 'Type my own instead' }));
    fireEvent.click(screen.getByRole('button', { name: 'Use a passphrase made for me' }));
    expect(screen.getByTestId('suggested-passphrase')).toBeInTheDocument();
  });

  it('says plainly that Yidhan cannot bring the words back, and asks for no tick', () => {
    render(<PassphraseSetup />);
    expect(screen.queryByRole('checkbox')).toBeNull();
    expect(screen.getByText(/Yidhan never sees them, so we can’t get them back for you/)).toBeInTheDocument();
  });

  it('tells a writer who types their own that a recovery key comes next', () => {
    render(<PassphraseSetup />);
    expect(screen.queryByText(/recovery key/)).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Type my own instead' }));
    expect(screen.getByText(/Next, you’ll save a recovery key/)).toBeInTheDocument();
  });

  it('prints only the words, and cleans up when the screen goes', () => {
    const print = vi.spyOn(window, 'print').mockImplementation(() => {});
    const { unmount } = render(<PassphraseSetup />);
    const words = suggestedWords().join('-');
    fireEvent.click(screen.getByRole('button', { name: 'Print' }));
    expect(print).toHaveBeenCalledTimes(1);
    expect(document.body).toHaveClass('printing-recovery-key');
    expect(document.querySelector('.recovery-kit-sheet-key')).toHaveTextContent(words);
    unmount();
    expect(document.body).not.toHaveClass('printing-recovery-key');
    expect(document.querySelector('.recovery-kit-sheet')).toBeNull();
    print.mockRestore();
  });

  it('shows the context’s refusal and stays on step 1', async () => {
    mockBeginAccountSetup.mockRejectedValueOnce(new Error('Encryption is already set up for this account.'));
    render(<PassphraseSetup />);
    fireEvent.click(screen.getByRole('button', { name: 'Continue' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('already set up');
    expect(screen.getByText('Step 1 of 2')).toBeInTheDocument();
  });
});

describe('PassphraseSetup — step 2, two words of the suggested passphrase', () => {
  it('writes nothing for wrong words, or for one right word of two', async () => {
    render(<PassphraseSetup />);
    const words = await continueToCheck();
    expect(screen.getByText('Step 2 of 2')).toBeInTheDocument();
    expect(openNotes()).toBeDisabled();
    fireEvent.submit(openNotes().closest('form')!);

    typeWords(words);
    fireEvent.change(wordFields()[1], { target: { value: 'notaword' } });
    fireEvent.click(openNotes());
    expect(await screen.findByRole('alert')).toHaveTextContent('Those words don’t match');

    fireEvent.change(wordFields()[1], { target: { value: '  ' } });
    expect(openNotes()).toBeDisabled();
    expect(setups[0].commitWithoutRecoveryKey).not.toHaveBeenCalled();
    expect(mockFinishAccountSetup).not.toHaveBeenCalled();
  });

  it('asks for two different words in order, and never shows the passphrase', async () => {
    render(<PassphraseSetup />);
    const words = await continueToCheck();
    const [first, second] = askedFor();
    expect(first).toBeLessThan(second);
    expect(document.body.textContent).not.toContain(words.join('-'));
  });

  it('accepts the words in any case with spaces around them, and makes no recovery key', async () => {
    render(<PassphraseSetup />);
    const words = await continueToCheck();
    typeWords(words.map((word) => ` ${word.toUpperCase()} `));
    fireEvent.click(openNotes());
    await waitFor(() => expect(mockFinishAccountSetup).toHaveBeenCalledTimes(1));
    expect(setups[0].commitWithoutRecoveryKey).toHaveBeenCalledTimes(1);
    expect(setups[0].prepareRecoveryKit).not.toHaveBeenCalled();
  });

  it('Show the words again keeps them; Another one makes the old words useless', async () => {
    render(<PassphraseSetup />);
    const old = await continueToCheck();
    fireEvent.click(screen.getByRole('button', { name: 'Show the words again' }));
    expect(suggestedWords()).toEqual(old);
    expect(setups[0].discard).toHaveBeenCalled();

    fireEvent.click(screen.getByRole('button', { name: 'Another one' }));
    await continueToCheck();
    typeWords(old);
    fireEvent.click(openNotes());
    expect(await screen.findByRole('alert')).toHaveTextContent('Those words don’t match');
    expect(setups[1].commitWithoutRecoveryKey).not.toHaveBeenCalled();
  });

  it('after a save that sent its write, offers only a retry of the same setup', async () => {
    commitImpl = async () => {
      throw Object.assign(new Error('x'), { code: 'failed' });
    };
    render(<PassphraseSetup />);
    typeWords(await continueToCheck());
    fireEvent.click(openNotes());
    expect(await screen.findByRole('alert')).toHaveTextContent('Setup didn’t finish');
    expect(screen.getByRole('button', { name: 'Show the words again' })).toBeDisabled();
    expect(mockCreateEncryptedNote).not.toHaveBeenCalled();
    commitImpl = async () => {};
    fireEvent.click(openNotes());
    await waitFor(() => expect(mockFinishAccountSetup).toHaveBeenCalledTimes(1));
    expect(setups).toHaveLength(1);
  });

  it('a second press while it saves does not save twice', async () => {
    let release!: () => void;
    commitImpl = () => new Promise<void>((resolve) => { release = resolve; });
    render(<PassphraseSetup />);
    typeWords(await continueToCheck());
    const form = openNotes().closest('form')!;
    fireEvent.submit(form);
    fireEvent.submit(form);
    expect(setups[0].commitWithoutRecoveryKey).toHaveBeenCalledTimes(1);
    await act(async () => { release(); });
  });
});

describe('PassphraseSetup — step 2, recovery key for the writer’s own passphrase', () => {
  it('shows the key with no way to skip it', async () => {
    render(<PassphraseSetup />);
    expect(await continueToKey()).toHaveTextContent(KEY);
    expect(screen.getByText('Step 2 of 2')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /not now|skip|later/i })).toBeNull();
  });

  it('cannot finish without the key typed back', async () => {
    render(<PassphraseSetup />);
    await continueToKey();
    fireEvent.click(screen.getByRole('button', { name: /saved it/ }));
    const save = screen.getByRole('button', { name: 'Save recovery key' });
    expect(save).toBeDisabled();
    fireEvent.change(screen.getByLabelText('Recovery key'), { target: { value: OTHER_KEY } });
    expect(save).toBeDisabled();
    fireEvent.submit(save.closest('form')!);
    expect(setups[0].kits[0].commit).not.toHaveBeenCalled();
    expect(mockFinishAccountSetup).not.toHaveBeenCalled();
  });

  it('Back returns to step 1, puts the key away, and Continue makes a new one', async () => {
    render(<PassphraseSetup />);
    await continueToKey();
    fireEvent.click(screen.getByRole('button', { name: 'Back' }));

    expect(screen.getByText('Step 1 of 2')).toBeInTheDocument();
    expect(screen.getByLabelText('Passphrase')).toHaveValue(OWN);
    expect(setups[0].discard).toHaveBeenCalled();
    expect(setups[0].kits[0].discard).toHaveBeenCalled();

    expect(await continueToKey()).toHaveTextContent(OTHER_KEY);
    expect(mockBeginAccountSetup).toHaveBeenCalledTimes(2);
    // The first key cannot be saved now: it belongs to a setup that is gone.
    await confirmAndSave(KEY);
    expect(screen.getByRole('button', { name: 'Save recovery key' })).toBeDisabled();
    expect(setups[1].kits[0].commit).not.toHaveBeenCalled();
  });

  it('Back from the confirm step also goes to step 1, never forward', async () => {
    render(<PassphraseSetup />);
    await continueToKey();
    fireEvent.click(screen.getByRole('button', { name: /saved it/ }));
    fireEvent.click(screen.getByRole('button', { name: 'Back' }));
    expect(screen.getByText('Step 1 of 2')).toBeInTheDocument();
    expect(mockFinishAccountSetup).not.toHaveBeenCalled();
    expect(mockFinishAccountSetup).not.toHaveBeenCalled();
  });

  it('cannot go Back while the key is saving', async () => {
    let release!: () => void;
    commitImpl = () => new Promise<void>((resolve) => { release = resolve; });
    render(<PassphraseSetup />);
    await continueToKey();
    await confirmAndSave();
    await waitFor(() => expect(screen.getByRole('button', { name: 'Back' })).toBeDisabled());
    await act(async () => { release(); });
    await waitFor(() => expect(mockFinishAccountSetup).toHaveBeenCalledTimes(1));
  });

  it('says plainly when the account was set up elsewhere, and stays on the key', async () => {
    commitImpl = async () => {
      throw Object.assign(new Error('x'), { code: 'changed' });
    };
    render(<PassphraseSetup />);
    await continueToKey();
    await confirmAndSave();
    expect(await screen.findByRole('alert')).toHaveTextContent('set up in another tab or on another device');
    expect(mockFinishAccountSetup).not.toHaveBeenCalled();
  });

  it('cannot go Back after a save that sent its write, even when it reported a failure', async () => {
    // The write may have landed with only its answer lost. Going back would
    // start a second setup the server would refuse, and abandon the first.
    commitImpl = async () => {
      throw Object.assign(new Error('x'), { code: 'failed' });
    };
    render(<PassphraseSetup />);
    await continueToKey();
    await confirmAndSave();
    expect(await screen.findByRole('alert')).toHaveTextContent('Setup didn’t finish');
    expect(screen.getByRole('button', { name: 'Back' })).toBeDisabled();
    // Retrying the same key stays possible.
    commitImpl = async () => {};
    fireEvent.click(screen.getByRole('button', { name: 'Save recovery key' }));
    await waitFor(() => expect(mockFinishAccountSetup).toHaveBeenCalledTimes(1));
    expect(setups).toHaveLength(1);
  });

  it('says plainly when offline', async () => {
    commitImpl = async () => {
      throw Object.assign(new Error('x'), { code: 'offline' });
    };
    render(<PassphraseSetup />);
    await continueToKey();
    await confirmAndSave();
    expect(await screen.findByRole('alert')).toHaveTextContent('You’re offline');
  });

  it('puts the setup away when the screen goes before the write', async () => {
    const { unmount } = render(<PassphraseSetup />);
    await continueToKey();
    unmount();
    expect(setups[0].discard).toHaveBeenCalled();
    expect(setups[0].kits[0].discard).toHaveBeenCalled();
  });
});

describe('PassphraseSetup — opening the library', () => {
  it('goes on to the library when remounted after the write landed', async () => {
    encryptionState.setupDone = true;
    render(<PassphraseSetup />);
    expect(screen.queryByTestId('suggested-passphrase')).toBeNull();
    await waitFor(() => expect(mockFinishAccountSetup).toHaveBeenCalledTimes(1));
    expect(mockCreateEncryptedNote).not.toHaveBeenCalled();
  });

  it('creates the starter notes with the new keys, then opens the library', async () => {
    const onNoteQueued = vi.fn();
    render(<PassphraseSetup onNoteQueued={onNoteQueued} />);
    await continueToKey();
    await confirmAndSave();
    await waitFor(() => expect(mockFinishAccountSetup).toHaveBeenCalledTimes(1));
    expect(mockCreateEncryptedNote).toHaveBeenCalledTimes(2);
    expect(mockCreateEncryptedNote).toHaveBeenCalledWith('user-setup-1', 'Welcome to Yidhan', expect.any(String), KEYS, true);
    expect(mockCreateEncryptedNote).toHaveBeenCalledWith('user-setup-1', 'Things you can type', expect.any(String), KEYS, false);
    // Each asks for a sync; the caller joins them into one.
    expect(onNoteQueued).toHaveBeenCalledTimes(2);
    // The starters carry no tag, so setup creates none.
    expect(mockCreateTagOffline).not.toHaveBeenCalled();
    expect(mockAddTagToNoteOffline).not.toHaveBeenCalled();
  });

  it('opens the library only after the starter notes are written', async () => {
    let release!: () => void;
    mockCreateEncryptedNote
      .mockImplementationOnce(async () => ({ id: 'note-1' }))
      .mockImplementationOnce(() => new Promise((resolve) => { release = () => resolve({ id: 'note-2' }); }));
    render(<PassphraseSetup />);
    typeWords(await continueToCheck());
    fireEvent.click(openNotes());
    await waitFor(() => expect(mockCreateEncryptedNote).toHaveBeenCalledTimes(2));
    expect(screen.getByRole('status')).toHaveTextContent('Opening your notes');
    expect(mockFinishAccountSetup).not.toHaveBeenCalled();
    await act(async () => { release(); });
    await waitFor(() => expect(mockFinishAccountSetup).toHaveBeenCalledTimes(1));
  });

  it('still opens when the starter notes fail', async () => {
    const consoleError = vi.spyOn(console, 'error').mockImplementation(() => {});
    mockCreateEncryptedNote.mockRejectedValue(new Error('IndexedDB unavailable'));
    const onNoteQueued = vi.fn();
    render(<PassphraseSetup onNoteQueued={onNoteQueued} />);
    await continueToKey();
    await confirmAndSave();
    await waitFor(() => expect(mockFinishAccountSetup).toHaveBeenCalledTimes(1));
    expect(consoleError).toHaveBeenCalledWith('Failed to create starter notes');
    expect(onNoteQueued).not.toHaveBeenCalled();
    consoleError.mockRestore();
  });

  it('creates no starter notes when the save fails', async () => {
    commitImpl = async () => {
      throw Object.assign(new Error('x'), { code: 'failed' });
    };
    render(<PassphraseSetup />);
    await continueToKey();
    await confirmAndSave();
    expect(await screen.findByRole('alert')).toHaveTextContent('Setup didn’t finish');
    expect(mockCreateEncryptedNote).not.toHaveBeenCalled();
    expect(mockFinishAccountSetup).not.toHaveBeenCalled();
  });
});
