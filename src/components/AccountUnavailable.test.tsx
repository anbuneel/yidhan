import { beforeEach, describe, expect, it, vi } from 'vitest';
import { act, fireEvent, render, screen } from '@testing-library/react';
import { AccountUnavailable } from './AccountUnavailable';

const calls = vi.hoisted(() => ({ retryVault: vi.fn(), lockVault: vi.fn(), signOut: vi.fn() }));
vi.mock('../contexts/AuthContext', () => ({ useAuth: () => ({ signOut: calls.signOut }) }));
vi.mock('../contexts/EncryptionContext', () => ({
  useEncryption: () => ({ retryVault: calls.retryVault, lockVault: calls.lockVault }),
}));

beforeEach(() => vi.clearAllMocks());

describe('AccountUnavailable', () => {
  it('tries again, once per press, and says it is checking', async () => {
    let answer!: () => void;
    calls.retryVault.mockImplementation(() => new Promise<void>((resolve) => { answer = resolve; }));
    render(<AccountUnavailable />);
    fireEvent.click(screen.getByRole('button', { name: 'Try again' }));
    const checking = screen.getByRole('button', { name: 'Checking…' });
    expect(checking).toBeDisabled();
    fireEvent.click(checking);
    expect(calls.retryVault).toHaveBeenCalledTimes(1);
    await act(async () => { answer(); });
    expect(screen.getByRole('button', { name: 'Try again' })).toBeEnabled();
  });

  it('offers no way to set the account up, and warns before signing out', () => {
    render(<AccountUnavailable />);
    expect(screen.getAllByRole('button').map((button) => button.textContent)).toEqual(['Try again', 'Sign out']);
    expect(screen.getByText(/including any that have not synced/)).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Sign out' }));
    expect(calls.lockVault).toHaveBeenCalledWith('sign-out');
    expect(calls.signOut).toHaveBeenCalled();
  });
});
