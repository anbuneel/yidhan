import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import { RecoveryKeySettings } from './RecoveryKeySettings';
import { resetClientVersionForTests } from '../services/schemaVersion';

const b64 = (length: number) => btoa('x'.repeat(length));
const vault = {
  version: 1, wrapVersion: 1, kekSalt: b64(16), wrappedKey: b64(80), wrapIv: b64(12),
  keyCheck: b64(36), keyCheckIv: b64(12), keyCheckVersion: 1, migratedAt: '2026-12-01T00:00:00.000Z',
};
const validWrap = { version: 1, recoveryVersion: 1, wrappedKey: b64(80), wrapIv: b64(12), createdAt: '2026-12-01T00:00:00.000Z' };

let storedVault: unknown;
vi.mock('../contexts/AuthContext', () => ({ useAuth: () => ({ user: { email: 'writer@example.test' } }) }));
vi.mock('../contexts/EncryptionContext', () => ({
  useEncryption: () => ({ storedVault, prepareRecoveryKit: vi.fn() }),
}));

beforeEach(() => {
  resetClientVersionForTests();
  storedVault = vault;
});

const cannotRead = () => screen.queryByText(/can’t read the recovery key record/);

describe('RecoveryKeySettings', () => {
  it.each([
    ['damaged', { version: 1, recoveryVersion: 4 }],
    ['newer', { ...validWrap, version: 2 }],
  ])('says why there is no button over a %s recovery wrap (#429)', (_name, recoveryWrap) => {
    storedVault = { ...vault, recoveryWrap };
    render(<RecoveryKeySettings />);
    expect(cannotRead()).toBeInTheDocument();
    expect(cannotRead()).toHaveTextContent('Your passphrase still opens your notes');
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
  });

  it('offers a first key when there is none, and a new one over a readable wrap', () => {
    const { rerender } = render(<RecoveryKeySettings />);
    expect(screen.getByRole('button', { name: 'Make a recovery key' })).toBeInTheDocument();
    expect(cannotRead()).not.toBeInTheDocument();
    storedVault = { ...vault, recoveryWrap: validWrap };
    rerender(<RecoveryKeySettings />);
    expect(screen.getByRole('button', { name: 'Make a new recovery key' })).toBeInTheDocument();
    expect(cannotRead()).not.toBeInTheDocument();
  });

  it('hides the button and asks to reload when the client is outdated', () => {
    localStorage.setItem('yidhan_client_outdated_floor', JSON.stringify({ minVersion: 2 }));
    resetClientVersionForTests({ clearStorage: false });
    render(<RecoveryKeySettings />);
    expect(screen.getByText(/Reload Yidhan to update before making or replacing a recovery key/)).toBeInTheDocument();
    expect(screen.queryByRole('button')).not.toBeInTheDocument();
  });
});
