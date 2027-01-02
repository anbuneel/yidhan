import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor, fireEvent } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { Auth } from './Auth';
import { useAuth } from '../contexts/AuthContext';

// Mock the auth context
vi.mock('../contexts/AuthContext', () => ({
  useAuth: vi.fn(),
}));

describe('Auth', () => {
  const defaultProps = {
    theme: 'dark' as const,
    onThemeToggle: vi.fn(),
  };

  const mockAuthContext = {
    user: null,
    signIn: vi.fn().mockResolvedValue({ error: null }),
    signUp: vi.fn().mockResolvedValue({ error: null }),
    signInWithGoogle: vi.fn().mockResolvedValue({ error: null }),
    signInWithGitHub: vi.fn().mockResolvedValue({ error: null }),
    resetPassword: vi.fn().mockResolvedValue({ error: null }),
    updatePassword: vi.fn().mockResolvedValue({ error: null }),
    signOut: vi.fn(),
    updateProfile: vi.fn(),
    clearPasswordRecovery: vi.fn(),
    initiateOffboarding: vi.fn(),
    cancelOffboarding: vi.fn(),
    isPasswordRecovery: false,
    isDeparting: false,
    daysUntilRelease: null,
    loading: false,
  };

  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(useAuth).mockReturnValue(mockAuthContext);
  });

  describe('rendering', () => {
    it('renders login mode by default', () => {
      render(<Auth {...defaultProps} />);

      expect(screen.getByText('Welcome back')).toBeInTheDocument();
      expect(screen.getByText('Sign in')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Sign in' })).toBeInTheDocument();
    });

    it('renders signup mode when specified', () => {
      render(<Auth {...defaultProps} initialMode="signup" />);

      expect(screen.getByText('Create your account')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Create an account' })).toBeInTheDocument();
    });

    it('renders forgot password mode', () => {
      render(<Auth {...defaultProps} initialMode="forgot" />);

      expect(screen.getByText('Reset your password')).toBeInTheDocument();
      expect(screen.getByText('Send reset link')).toBeInTheDocument();
    });

    it('says a new password does not open encrypted notes, only where a reset is requested', () => {
      const { unmount } = render(<Auth {...defaultProps} initialMode="forgot" />);
      expect(screen.getByText(/doesn’t open your encrypted notes; your passphrase or recovery key does that/)).toBeInTheDocument();
      unmount();
      for (const mode of ['login', 'signup'] as const) {
        const view = render(<Auth {...defaultProps} initialMode={mode} />);
        expect(screen.queryByText(/doesn’t open your encrypted notes/)).toBeNull();
        view.unmount();
      }
    });

    it('renders reset mode', () => {
      render(<Auth {...defaultProps} initialMode="reset" />);

      expect(screen.getByText('Set new password')).toBeInTheDocument();
      expect(screen.getByText('New password')).toBeInTheDocument();
      expect(screen.getByText('Confirm password')).toBeInTheDocument();
    });

    it('renders theme toggle button', () => {
      render(<Auth {...defaultProps} />);
      expect(screen.getByLabelText('Toggle theme')).toBeInTheDocument();
    });

    it('shows email field for login/signup/forgot modes', () => {
      render(<Auth {...defaultProps} />);
      expect(screen.getByText('Email')).toBeInTheDocument();
    });

    it('shows password field for login/signup modes', () => {
      render(<Auth {...defaultProps} />);
      expect(screen.getByText('Password')).toBeInTheDocument();
    });
  });

  describe('mode switching', () => {
    it('switches from login to signup', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} />);

      await user.click(screen.getByText('Sign up'));

      expect(screen.getByText('Create your account')).toBeInTheDocument();
    });

    it('switches from signup to login', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="signup" />);

      await user.click(screen.getByText('Sign in'));

      expect(screen.getByText('Welcome back')).toBeInTheDocument();
    });

    it('switches from login to forgot password', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} />);

      await user.click(screen.getByText('Forgot password?'));

      expect(screen.getByText('Reset your password')).toBeInTheDocument();
    });

    it('switches from forgot to login', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="forgot" />);

      await user.click(screen.getByText('Sign in'));

      expect(screen.getByText('Welcome back')).toBeInTheDocument();
    });

    it('clears form when switching modes', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} />);

      const emailInput = screen.getByRole('textbox');
      await user.type(emailInput, 'test@example.com');

      await user.click(screen.getByText('Sign up'));
      await user.click(screen.getByText('Sign in'));

      // Email should still be there, but password should be cleared
      expect(emailInput).toHaveValue('test@example.com');
    });
  });

  // Helper to get password input (since labels aren't associated with inputs via htmlFor)
  const getPasswordInput = () => {
    const passwordInputs = document.querySelectorAll('input[type="password"]');
    return passwordInputs[0] as HTMLInputElement;
  };

  describe('login flow', () => {
    it('submits login form', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Sign in' }));

      await waitFor(() => {
        expect(mockAuthContext.signIn).toHaveBeenCalledWith(
          'test@example.com',
          'password123'
        );
      });
    });

    it('shows loading state during login', async () => {
      const user = userEvent.setup({ delay: null });
      mockAuthContext.signIn.mockImplementation(() => new Promise(() => {})); // Never resolves

      render(<Auth {...defaultProps} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Sign in' }));

      expect(screen.getByText('Loading…')).toBeInTheDocument();
    });

    it('shows error on login failure', async () => {
      const user = userEvent.setup({ delay: null });
      mockAuthContext.signIn.mockResolvedValue({
        error: { message: 'Invalid login credentials' }
      });

      render(<Auth {...defaultProps} />);
      // No alert before anything has gone wrong.
      expect(screen.queryByRole('alert')).not.toBeInTheDocument();

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Sign in' }));

      await waitFor(() => {
        expect(screen.getByRole('alert')).toHaveTextContent('Invalid email or password');
      });
    });
  });

  describe('signup flow', () => {
    it('submits signup form', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="signup" />);

      await user.type(screen.getByLabelText(/email/i), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Create an account' }));

      await waitFor(() => {
        expect(mockAuthContext.signUp).toHaveBeenCalledWith(
          'test@example.com',
          'password123'
        );
      });
    });

    it('shows confirmation state after signup', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="signup" />);

      await user.type(screen.getByLabelText(/email/i), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Create an account' }));

      await waitFor(() => {
        expect(screen.getByText('Check your inbox')).toBeInTheDocument();
        expect(screen.getByText('test@example.com')).toBeInTheDocument();
        expect(screen.getByText('Resend email')).toBeInTheDocument();
      });
    });

    it('sends the confirmation again, not a password reset', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="signup" />);

      await user.type(screen.getByLabelText(/email/i), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Create an account' }));
      await user.click(await screen.findByRole('button', { name: 'Resend email' }));

      expect(await screen.findByText('Confirmation email sent!')).toBeInTheDocument();
      expect(mockAuthContext.signUp).toHaveBeenCalledTimes(2);
      expect(mockAuthContext.resetPassword).not.toHaveBeenCalled();
    });

    it('shows option to change email in confirmation state', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="signup" />);

      await user.type(screen.getByLabelText(/email/i), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Create an account' }));

      await waitFor(() => {
        expect(screen.getByText('Use a different email')).toBeInTheDocument();
      });

      await user.click(screen.getByText('Use a different email'));

      expect(screen.queryByText('Check your inbox')).not.toBeInTheDocument();
    });
  });

  describe('forgot password flow', () => {
    it('submits forgot password form', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="forgot" />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByRole('button', { name: 'Send reset link' }));

      await waitFor(() => {
        expect(mockAuthContext.resetPassword).toHaveBeenCalledWith('test@example.com');
      });
    });

    const sendResetLink = async (user: ReturnType<typeof userEvent.setup>) => {
      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByRole('button', { name: 'Send reset link' }));
    };

    it('replaces the form with the address once the link is sent', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="forgot" />);

      await sendResetLink(user);

      expect(await screen.findByRole('heading', { name: 'Check your inbox' })).toBeInTheDocument();
      expect(screen.getByText('If an account uses this email, we sent a password reset link to')).toBeInTheDocument();
      expect(screen.getByText('test@example.com')).toBeInTheDocument();
      expect(screen.queryByRole('button', { name: 'Send reset link' })).not.toBeInTheDocument();
      expect(screen.queryByRole('textbox')).not.toBeInTheDocument();
    });

    it('keeps the form and the address when the link could not be sent', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      vi.mocked(useAuth).mockReturnValue({
        ...mockAuthContext,
        resetPassword: vi.fn().mockResolvedValue({ error: { message: 'rate limit exceeded' } }),
      });
      render(<Auth {...defaultProps} initialMode="forgot" isModal onClose={onClose} />);

      await sendResetLink(user);

      expect(await screen.findByRole('alert')).toBeInTheDocument();
      expect(screen.getByRole('textbox')).toHaveValue('test@example.com');
      expect(screen.queryByText('Check your inbox')).not.toBeInTheDocument();
      await user.click(screen.getByLabelText('Close'));
      expect(screen.getByText('Discard changes?')).toBeInTheDocument();
      expect(onClose).not.toHaveBeenCalled();
    });

    it('closes without asking once the link is sent', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      render(<Auth {...defaultProps} initialMode="forgot" isModal onClose={onClose} />);

      await sendResetLink(user);
      await screen.findByText('Check your inbox');
      await user.click(screen.getByLabelText('Close'));

      expect(screen.queryByText('Discard changes?')).not.toBeInTheDocument();
      expect(onClose).toHaveBeenCalledTimes(1);
    });

    it('asks again once the reader goes back to change the address', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      render(<Auth {...defaultProps} initialMode="forgot" isModal onClose={onClose} />);

      await sendResetLink(user);
      await user.click(await screen.findByRole('button', { name: 'Use a different email' }));

      expect(screen.getByRole('heading', { name: 'Reset your password' })).toBeInTheDocument();
      expect(screen.getByRole('textbox')).toHaveValue('test@example.com');
      await user.click(screen.getByLabelText('Close'));
      expect(screen.getByText('Discard changes?')).toBeInTheDocument();
      expect(onClose).not.toHaveBeenCalled();
    });

    it('sends the reset link again, not a sign-up', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="forgot" />);

      await sendResetLink(user);
      await user.click(await screen.findByRole('button', { name: 'Resend email' }));

      expect(await screen.findByText('Reset email sent again.')).toBeInTheDocument();
      expect(mockAuthContext.resetPassword).toHaveBeenCalledTimes(2);
      expect(mockAuthContext.resetPassword).toHaveBeenLastCalledWith('test@example.com');
      expect(mockAuthContext.signUp).not.toHaveBeenCalled();
      expect(screen.getByRole('button', { name: /^Resend in/ })).toBeDisabled();
    });

    it('goes back to sign in from the sent screen', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="forgot" />);

      await sendResetLink(user);
      await user.click(await screen.findByRole('button', { name: 'Back to sign in' }));

      expect(screen.getByText('Welcome back')).toBeInTheDocument();
      expect(screen.getByRole('button', { name: 'Sign in' })).toBeInTheDocument();
    });
  });

  // Helper to get password inputs in reset mode (new password is first, confirm is second)
  const getPasswordInputs = () => {
    const passwordInputs = document.querySelectorAll('input[type="password"]');
    return {
      newPassword: passwordInputs[0] as HTMLInputElement,
      confirmPassword: passwordInputs[1] as HTMLInputElement,
    };
  };

  describe('password reset flow', () => {
    it('validates password length', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="reset" />);

      const { newPassword, confirmPassword } = getPasswordInputs();
      await user.type(newPassword, 'short');
      await user.type(confirmPassword, 'short');
      await user.click(screen.getByRole('button', { name: 'Update password' }));

      await waitFor(() => {
        expect(screen.getByText('Password must be at least 8 characters')).toBeInTheDocument();
      });
      expect(mockAuthContext.updatePassword).not.toHaveBeenCalled();
    });

    it('validates password match', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="reset" />);

      const { newPassword, confirmPassword } = getPasswordInputs();
      await user.type(newPassword, 'password123');
      await user.type(confirmPassword, 'password456');
      await user.click(screen.getByRole('button', { name: 'Update password' }));

      await waitFor(() => {
        expect(screen.getByRole('alert')).toHaveTextContent('Passwords do not match');
      });
      expect(mockAuthContext.updatePassword).not.toHaveBeenCalled();
    });

    it('submits password reset form when valid', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="reset" />);

      const { newPassword, confirmPassword } = getPasswordInputs();
      await user.type(newPassword, 'newpassword123');
      await user.type(confirmPassword, 'newpassword123');
      await user.click(screen.getByRole('button', { name: 'Update password' }));

      await waitFor(() => {
        expect(mockAuthContext.updatePassword).toHaveBeenCalledWith('newpassword123');
      });
    });

    // The reset link has already signed the reader in, so the app shows this form until
    // it hears that the reset is over.
    async function signInFromReset(onPasswordResetComplete: () => void) {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} initialMode="reset" onPasswordResetComplete={onPasswordResetComplete} />);
      await user.click(screen.getByRole('button', { name: 'Back to sign in' }));
      // Leaving the form alone must not open the app: no password has been given yet.
      expect(onPasswordResetComplete).not.toHaveBeenCalled();
      await user.type(screen.getByLabelText('Email'), 'test@example.com');
      await user.type(screen.getByLabelText('Password'), 'password123');
      await user.click(document.querySelector('button[type="submit"]')!);
      await waitFor(() => expect(mockAuthContext.signIn).toHaveBeenCalled());
    }

    it('ends the reset when the reader goes back and signs in', async () => {
      mockAuthContext.signIn.mockResolvedValue({ error: null });
      const onPasswordResetComplete = vi.fn();
      await signInFromReset(onPasswordResetComplete);
      await waitFor(() => expect(onPasswordResetComplete).toHaveBeenCalledTimes(1));
    });

    it('does not end the reset when that sign-in fails', async () => {
      mockAuthContext.signIn.mockResolvedValue({ error: { message: 'Invalid login credentials' } });
      const onPasswordResetComplete = vi.fn();
      await signInFromReset(onPasswordResetComplete);
      expect(await screen.findByRole('alert')).toBeInTheDocument();
      expect(onPasswordResetComplete).not.toHaveBeenCalled();
    });

    it('calls onPasswordResetComplete callback on success', async () => {
      const user = userEvent.setup({ delay: null });
      const onPasswordResetComplete = vi.fn();
      render(
        <Auth
          {...defaultProps}
          initialMode="reset"
          onPasswordResetComplete={onPasswordResetComplete}
        />
      );

      const { newPassword, confirmPassword } = getPasswordInputs();
      await user.type(newPassword, 'newpassword123');
      await user.type(confirmPassword, 'newpassword123');
      await user.click(screen.getByRole('button', { name: 'Update password' }));

      await waitFor(() => {
        expect(onPasswordResetComplete).toHaveBeenCalled();
      });
    });
  });

  describe('OAuth buttons', () => {
    it('shows Google and GitHub buttons on login', () => {
      render(<Auth {...defaultProps} />);

      expect(screen.getByText('Google')).toBeInTheDocument();
      expect(screen.getByText('GitHub')).toBeInTheDocument();
    });

    it('shows OAuth buttons on signup', () => {
      render(<Auth {...defaultProps} initialMode="signup" />);

      expect(screen.getByText('Google')).toBeInTheDocument();
      expect(screen.getByText('GitHub')).toBeInTheDocument();
    });

    it('does not show OAuth buttons on forgot/reset', () => {
      const { rerender } = render(<Auth {...defaultProps} initialMode="forgot" />);

      expect(screen.queryByText('Google')).not.toBeInTheDocument();
      expect(screen.queryByText('GitHub')).not.toBeInTheDocument();

      rerender(<Auth {...defaultProps} initialMode="reset" />);

      expect(screen.queryByText('Google')).not.toBeInTheDocument();
      expect(screen.queryByText('GitHub')).not.toBeInTheDocument();
    });

    it('calls signInWithGoogle when Google button clicked', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} />);

      await user.click(screen.getByText('Google'));

      expect(mockAuthContext.signInWithGoogle).toHaveBeenCalled();
    });

    it('calls signInWithGitHub when GitHub button clicked', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} />);

      await user.click(screen.getByText('GitHub'));

      expect(mockAuthContext.signInWithGitHub).toHaveBeenCalled();
    });

    it('shows redirecting state for OAuth', async () => {
      const user = userEvent.setup({ delay: null });
      mockAuthContext.signInWithGoogle.mockImplementation(() => new Promise(() => {}));

      render(<Auth {...defaultProps} />);

      await user.click(screen.getByText('Google'));

      expect(screen.getByText('Redirecting...')).toBeInTheDocument();
    });

    it('shows OAuth buttons before email form (OAuth-first layout)', () => {
      const { container } = render(<Auth {...defaultProps} />);

      const googleButton = screen.getByText('Google').closest('button');
      const form = container.querySelector('form');
      const dividerText = screen.getByText('or continue with email');

      // All elements should exist
      expect(googleButton).toBeInTheDocument();
      expect(form).toBeInTheDocument();
      expect(dividerText).toBeInTheDocument();

      // OAuth buttons and divider should come before the form in DOM order
      // compareDocumentPosition returns a bitmask; DOCUMENT_POSITION_FOLLOWING (4) means the argument comes after
      expect(googleButton!.compareDocumentPosition(form!)).toBe(Node.DOCUMENT_POSITION_FOLLOWING);
      expect(dividerText.compareDocumentPosition(form!)).toBe(Node.DOCUMENT_POSITION_FOLLOWING);
    });
  });

  describe('theme toggle', () => {
    it('calls onThemeToggle when clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onThemeToggle = vi.fn();
      render(<Auth {...defaultProps} onThemeToggle={onThemeToggle} />);

      await user.click(screen.getByLabelText('Toggle theme'));

      expect(onThemeToggle).toHaveBeenCalled();
    });
  });

  describe('modal mode', () => {
    it('renders as modal when isModal is true', () => {
      const { container } = render(<Auth {...defaultProps} isModal />);

      expect(container.querySelector('.auth-modal-overlay')).toBeInTheDocument();
    });

    it('renders close button in modal mode', () => {
      render(<Auth {...defaultProps} isModal />);

      expect(screen.getByLabelText('Close')).toBeInTheDocument();
    });

    it('calls onClose when close button clicked (no dirty form)', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      render(<Auth {...defaultProps} isModal onClose={onClose} />);

      await user.click(screen.getByLabelText('Close'));

      expect(onClose).toHaveBeenCalled();
    });

    it('shows confirmation when closing with dirty form', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      render(<Auth {...defaultProps} isModal onClose={onClose} />);

      // Type something to make form dirty
      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByLabelText('Close'));

      expect(screen.getByText('Discard changes?')).toBeInTheDocument();
      expect(onClose).not.toHaveBeenCalled();
    });

    it('leaves exactly one aria-modal container live while the confirmation is up', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} isModal onClose={vi.fn()} />);

      const authDialog = document.querySelector('.auth-modal-content')!;
      expect(authDialog).toHaveAttribute('aria-modal', 'true');

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByLabelText('Close'));

      // Two simultaneous aria-modal dialogs are what some AT handle
      // inconsistently, announcing both as the active modal container.
      expect(authDialog).not.toHaveAttribute('aria-modal');
      expect(screen.getByText('Discard changes?').closest('dialog')).toHaveAttribute('aria-modal', 'true');
    });

    it('makes the auth dialog inert behind the confirmation, not merely unlabelled', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} isModal onClose={vi.fn()} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByLabelText('Close'));

      // Dropping aria-modal alone would fix the announcement and still leave
      // the form reachable behind the confirmation.
      expect(document.querySelector('.auth-modal-content')).toHaveAttribute('inert');
    });

    it('moves focus to the non-destructive choice when the confirmation opens', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} isModal onClose={vi.fn()} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByLabelText('Close'));

      expect(screen.getByText('Keep editing')).toHaveFocus();
    });

    it('treats Escape in the confirmation as Keep Editing, and does not close the form behind it', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      render(<Auth {...defaultProps} isModal onClose={onClose} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByLabelText('Close'));
      await user.keyboard('{Escape}');

      expect(screen.queryByText('Discard changes?')).not.toBeInTheDocument();
      // Escape must not fall through and discard the form the confirmation
      // was asking about.
      expect(onClose).not.toHaveBeenCalled();
      expect(screen.getByRole('textbox')).toHaveValue('test@example.com');
      expect(document.querySelector('.auth-modal-content')).not.toHaveAttribute('inert');
    });

    it('returns focus to whatever opened the confirmation when it is dismissed', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} isModal onClose={vi.fn()} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      const closeButton = screen.getByLabelText('Close');
      await user.click(closeButton);
      expect(screen.getByText('Keep editing')).toHaveFocus();

      await user.click(screen.getByText('Keep editing'));

      // Moving focus in obliges us to put it back. The button that held focus
      // has unmounted; without a restore, focus lands on document.body and a
      // keyboard user loses their place in the form.
      expect(closeButton).toHaveFocus();
      expect(document.body).not.toHaveFocus();
    });

    it('returns focus to the opener when the confirmation is dismissed with Escape', async () => {
      const user = userEvent.setup({ delay: null });
      render(<Auth {...defaultProps} isModal onClose={vi.fn()} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      const closeButton = screen.getByLabelText('Close');
      await user.click(closeButton);
      await user.keyboard('{Escape}');

      expect(closeButton).toHaveFocus();
    });

    it('dismisses the confirmation on Escape even when focus has left the dialog', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      render(<Auth {...defaultProps} isModal onClose={onClose} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByLabelText('Close'));
      expect(screen.getByText('Discard changes?')).toBeInTheDocument();

      // The confirmation is `open` but not modal, so nothing traps focus in it:
      // tabbing past Discard can land outside. Escape from there reaches the
      // document listener, which must not re-open an already-open confirmation
      // and leave no keyboard way out of it.
      (document.activeElement as HTMLElement | null)?.blur();
      fireEvent.keyDown(document, { key: 'Escape' });

      expect(screen.queryByText('Discard changes?')).not.toBeInTheDocument();
      expect(onClose).not.toHaveBeenCalled();
      expect(screen.getByRole('textbox')).toHaveValue('test@example.com');
    });

    it('closes modal when Discard clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      render(<Auth {...defaultProps} isModal onClose={onClose} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByLabelText('Close'));
      await user.click(screen.getByText('Discard'));

      expect(onClose).toHaveBeenCalled();
    });

    it('keeps editing when Keep Editing clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      render(<Auth {...defaultProps} isModal onClose={onClose} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.click(screen.getByLabelText('Close'));
      await user.click(screen.getByText('Keep editing'));

      expect(screen.queryByText('Discard changes?')).not.toBeInTheDocument();
      expect(onClose).not.toHaveBeenCalled();
    });

    it('closes when clicking backdrop without dirty form', async () => {
      const onClose = vi.fn();
      render(<Auth {...defaultProps} isModal onClose={onClose} />);

      fireEvent.click(screen.getByLabelText('Close sign in dialog'));

      expect(onClose).toHaveBeenCalled();
    });
  });

  describe('error sanitization', () => {
    it('sanitizes rate limit errors', async () => {
      const user = userEvent.setup({ delay: null });
      mockAuthContext.signIn.mockResolvedValue({
        error: { message: 'Rate limit exceeded for this endpoint' }
      });

      render(<Auth {...defaultProps} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Sign in' }));

      await waitFor(() => {
        expect(screen.getByText('Too many attempts. Please try again later')).toBeInTheDocument();
      });
    });

    it('sanitizes network errors', async () => {
      const user = userEvent.setup({ delay: null });
      mockAuthContext.signIn.mockResolvedValue({
        error: { message: 'Network request failed' }
      });

      render(<Auth {...defaultProps} />);

      await user.type(screen.getByRole('textbox'), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Sign in' }));

      await waitFor(() => {
        expect(screen.getByText('Network error. Please check your connection')).toBeInTheDocument();
      });
    });

    it('sanitizes user exists errors', async () => {
      const user = userEvent.setup({ delay: null });
      mockAuthContext.signUp.mockResolvedValue({
        error: { message: 'User already registered' }
      });

      render(<Auth {...defaultProps} initialMode="signup" />);

      await user.type(screen.getByLabelText(/email/i), 'test@example.com');
      await user.type(getPasswordInput(), 'password123');
      await user.click(screen.getByRole('button', { name: 'Create an account' }));

      await waitFor(() => {
        expect(screen.getByText('An account with this email already exists')).toBeInTheDocument();
      });
    });
  });
});
