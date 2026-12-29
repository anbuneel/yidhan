import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { WelcomeBackPrompt } from './WelcomeBackPrompt';
import { ACCOUNT_DELETION_ALREADY_PROCESSING_MESSAGE } from '../services/accountDeletion';

const mockToast = vi.hoisted(() => ({
  error: vi.fn(),
  success: vi.fn(),
}));

const mockAuth = vi.hoisted(() => ({
  cancelOffboarding: vi.fn(),
  signOut: vi.fn(),
}));

vi.mock('react-hot-toast', () => ({
  default: mockToast,
}));

vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => mockAuth,
}));

describe('WelcomeBackPrompt', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('shows a plain refusal message when cancel fails with Postgres 55000', async () => {
    const alreadyProcessingError = Object.assign(
      new Error('Account deletion is already being processed.'),
      { code: '55000' }
    );
    mockAuth.cancelOffboarding.mockResolvedValue({ error: alreadyProcessingError });
    const onStay = vi.fn();

    render(<WelcomeBackPrompt daysRemaining={0} onStay={onStay} onContinue={vi.fn()} />);
    await userEvent.click(screen.getByRole('button', { name: 'Stay' }));

    expect(mockToast.error).toHaveBeenCalledWith(ACCOUNT_DELETION_ALREADY_PROCESSING_MESSAGE);
    expect(mockToast.success).not.toHaveBeenCalled();
    expect(onStay).not.toHaveBeenCalled();
  });

  it('shows the generic retry message for unrelated cancel failures', async () => {
    mockAuth.cancelOffboarding.mockResolvedValue({ error: new Error('network down') });
    const onStay = vi.fn();

    render(<WelcomeBackPrompt daysRemaining={3} onStay={onStay} onContinue={vi.fn()} />);
    await userEvent.click(screen.getByRole('button', { name: 'Stay' }));

    expect(mockToast.error).toHaveBeenCalledWith('Something went wrong. Please try again.');
    expect(onStay).not.toHaveBeenCalled();
  });

  it('calls onStay and shows welcome toast when cancel succeeds', async () => {
    mockAuth.cancelOffboarding.mockResolvedValue({ error: null });
    const onStay = vi.fn();

    render(<WelcomeBackPrompt daysRemaining={5} onStay={onStay} onContinue={vi.fn()} />);
    await userEvent.click(screen.getByRole('button', { name: 'Stay' }));

    expect(mockToast.success).toHaveBeenCalledWith('Welcome home');
    expect(mockToast.error).not.toHaveBeenCalled();
    expect(onStay).toHaveBeenCalledOnce();
  });
});
