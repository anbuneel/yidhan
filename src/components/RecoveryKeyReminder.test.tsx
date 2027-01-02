import { beforeEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen } from '@testing-library/react';
import { RecoveryKeyReminder } from './RecoveryKeyReminder';

const state: { userId: string | null; vault: unknown } = { userId: 'user-a', vault: undefined };
const openRecoveryKeyOffer = vi.fn();

vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({ user: state.userId ? { id: state.userId } : null }),
}));
vi.mock('../contexts/EncryptionContext', () => ({
  useEncryption: () => ({ storedVault: state.vault, openRecoveryKeyOffer }),
}));

const bytes = (length: number) => btoa('x'.repeat(length));
const VAULT = {
  version: 1, wrapVersion: 1, kekSalt: bytes(16), wrappedKey: bytes(80), wrapIv: bytes(12),
  keyCheck: bytes(20), keyCheckIv: bytes(12), keyCheckVersion: 1, migratedAt: '2027-01-01T00:00:00Z',
};
const WRAP = { version: 1, recoveryVersion: 1, wrappedKey: bytes(80), wrapIv: bytes(12), createdAt: '2027-01-01T00:00:00Z' };
const reminder = () => screen.queryByTestId('recovery-key-reminder');

beforeEach(() => {
  localStorage.clear();
  openRecoveryKeyOffer.mockReset();
  state.userId = 'user-a';
  state.vault = VAULT;
});

describe('RecoveryKeyReminder', () => {
  it.each([
    ['a recovery key exists', { ...VAULT, recoveryWrap: WRAP }],
    ['the recovery wrap is damaged', { ...VAULT, recoveryWrap: { version: 1 } }],
    ['the recovery wrap is from a newer app', { ...VAULT, recoveryWrap: { ...WRAP, version: 99 } }],
    ['the vault is from a newer app', { ...VAULT, version: 99 }],
    ['the account has not migrated', undefined],
  ])('stays away when %s', (_, vault) => {
    state.vault = vault;
    render(<RecoveryKeyReminder />);
    expect(reminder()).toBeNull();
  });

  it('opens the recovery-key screen, and stays until a key is saved', () => {
    const { rerender } = render(<RecoveryKeyReminder />);
    fireEvent.click(screen.getByRole('button', { name: 'Make a recovery key' }));
    expect(openRecoveryKeyOffer).toHaveBeenCalledTimes(1);
    expect(reminder()).not.toBeNull();
    state.vault = { ...VAULT, recoveryWrap: WRAP };
    rerender(<RecoveryKeyReminder />);
    expect(reminder()).toBeNull();
  });

  it('"Not now" ends it for this account only, also after a remount', () => {
    const { rerender, unmount } = render(<RecoveryKeyReminder />);
    fireEvent.click(screen.getByRole('button', { name: 'Not now' }));
    expect(reminder()).toBeNull();
    state.userId = 'user-b';
    rerender(<RecoveryKeyReminder />);
    expect(reminder()).not.toBeNull();
    unmount();
    state.userId = 'user-a';
    render(<RecoveryKeyReminder />);
    expect(reminder()).toBeNull();
  });

  it('stays away when storage is blocked, where "Not now" could not be kept', () => {
    const blocked = vi.spyOn(window.localStorage, 'getItem').mockImplementation(() => { throw new Error('blocked'); });
    render(<RecoveryKeyReminder />);
    expect(reminder()).toBeNull();
    blocked.mockRestore();
  });
});
