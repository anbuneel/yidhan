import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { ReAuthModal } from './ReAuthModal';

const {
  mockUserState,
  mockVerifyPassword,
  mockConfirmAccountDeletion,
  mockStartAccountDeletionOtp,
  mockConfirmAccountDeletionOtp,
} = vi.hoisted(() => ({
  mockUserState: {
    value: {
      id: 'user-123',
      email: 'user@example.com',
      app_metadata: { provider: 'email' },
      identities: [{ provider: 'email' }],
    },
  },
  mockVerifyPassword: vi.fn(),
  mockConfirmAccountDeletion: vi.fn(),
  mockStartAccountDeletionOtp: vi.fn(),
  mockConfirmAccountDeletionOtp: vi.fn(),
}));

vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({
    user: mockUserState.value,
    verifyPassword: mockVerifyPassword,
    confirmAccountDeletion: mockConfirmAccountDeletion,
    startAccountDeletionOtp: mockStartAccountDeletionOtp,
    confirmAccountDeletionOtp: mockConfirmAccountDeletionOtp,
  }),
}));

describe('ReAuthModal', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockUserState.value = {
      id: 'user-123',
      email: 'user@example.com',
      app_metadata: { provider: 'email' },
      identities: [{ provider: 'email' }],
    };
    mockVerifyPassword.mockResolvedValue({ success: true });
    mockConfirmAccountDeletion.mockResolvedValue({
      success: true,
      confirmationToken: 'confirmation-token',
    });
    mockStartAccountDeletionOtp.mockResolvedValue({ success: true });
    mockConfirmAccountDeletionOtp.mockResolvedValue({
      success: true,
      confirmationToken: 'otp-confirmation-token',
    });
  });

  it('mints an account deletion confirmation token for password users', async () => {
    const user = userEvent.setup({ delay: null });
    const onSuccess = vi.fn();

    render(
      <ReAuthModal
        isOpen
        onSuccess={onSuccess}
        onCancel={vi.fn()}
        actionDescription="begin your departure"
        sensitiveAction="account_deletion"
      />
    );

    expect(screen.getByRole('button', { name: 'Show password' })).toHaveAttribute('aria-pressed', 'false');
    await user.type(screen.getByLabelText('Your password'), 'current-password');
    await user.click(screen.getByRole('button', { name: 'Confirm' }));

    await waitFor(() => {
      expect(mockConfirmAccountDeletion).toHaveBeenCalledWith('current-password');
    });

    expect(onSuccess).toHaveBeenCalledWith('confirmation-token');
    expect(mockVerifyPassword).not.toHaveBeenCalled();
  });

  it('announces a wrong password as an alert, and shows none before submitting', async () => {
    const user = userEvent.setup({ delay: null });
    mockConfirmAccountDeletion.mockResolvedValue({ success: false });

    render(
      <ReAuthModal
        isOpen
        onSuccess={vi.fn()}
        onCancel={vi.fn()}
        actionDescription="begin your departure"
        sensitiveAction="account_deletion"
      />
    );
    expect(screen.queryByRole('alert')).not.toBeInTheDocument();

    await user.type(screen.getByLabelText('Your password'), 'wrong-password');
    await user.click(screen.getByRole('button', { name: 'Confirm' }));

    await waitFor(() => {
      expect(screen.getByRole('alert')).toHaveTextContent("That doesn't seem right. Try again?");
    });
  });

  it('uses email OTP for OAuth account deletion instead of accepting typed email as proof', async () => {
    const user = userEvent.setup({ delay: null });
    const onSuccess = vi.fn();
    mockUserState.value = {
      id: 'user-123',
      email: 'user@example.com',
      app_metadata: { provider: 'google' },
      identities: [{ provider: 'google' }],
    };

    render(
      <ReAuthModal
        isOpen
        onSuccess={onSuccess}
        onCancel={vi.fn()}
        actionDescription="begin your departure"
        sensitiveAction="account_deletion"
      />
    );

    expect(screen.queryByLabelText('Your email')).not.toBeInTheDocument();
    expect(screen.queryByPlaceholderText('Enter your account email')).not.toBeInTheDocument();
    expect(screen.getByText(/one-time code/)).toBeInTheDocument();
    expect(screen.queryByLabelText('Verification code')).not.toBeInTheDocument();

    await user.click(screen.getByRole('button', { name: 'Send code' }));

    await waitFor(() => {
      expect(mockStartAccountDeletionOtp).toHaveBeenCalledOnce();
    });

    // A one-time code is not a secret to hide, so it gets no show/hide toggle.
    expect(screen.queryByRole('button', { name: 'Show password' })).toBeNull();
    expect(screen.getByLabelText('Verification code')).toHaveAttribute('type', 'text');
    await user.type(screen.getByLabelText('Verification code'), '123456');
    await user.click(screen.getByRole('button', { name: 'Confirm' }));

    await waitFor(() => {
      expect(mockConfirmAccountDeletionOtp).toHaveBeenCalledWith('123456');
    });

    expect(onSuccess).toHaveBeenCalledWith('otp-confirmation-token');
    expect(mockConfirmAccountDeletion).not.toHaveBeenCalled();
    expect(mockVerifyPassword).not.toHaveBeenCalled();
  });

  describe('while a check is running', () => {
    const controls: [string, () => HTMLElement | null][] = [
      ['Cancel', () => screen.getByText('Cancel')],
      ['the X', () => screen.getByLabelText('Cancel')],
      ['the backdrop', () => screen.queryByLabelText('Cancel verification')],
    ];

    it.each(controls)('%s does not look like a cancel, and works again after a refusal', async (_name, control) => {
      const user = userEvent.setup({ delay: null });
      let answer!: (result: { success: boolean }) => void;
      mockConfirmAccountDeletion.mockReturnValue(new Promise((resolve) => { answer = resolve; }));
      const onCancel = vi.fn();
      render(<ReAuthModal isOpen onSuccess={vi.fn()} onCancel={onCancel} sensitiveAction="account_deletion" />);

      await user.type(screen.getByLabelText('Your password'), 'current-password');
      await user.click(screen.getByRole('button', { name: 'Confirm' }));
      expect(screen.getByRole('button', { name: 'Verifying...' })).toBeDisabled();

      const busy = control();
      if (busy) await user.click(busy);
      expect(onCancel).not.toHaveBeenCalled();

      answer({ success: false });
      await screen.findByRole('alert');
      await user.click(control()!);
      expect(onCancel).toHaveBeenCalledOnce();
    });
  });
});
