import { describe, it, expect, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { PrivacyPage } from './PrivacyPage';

vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({ user: null, signOut: vi.fn() }),
}));

const nav = { theme: 'dark' as const, onThemeToggle: () => undefined, onSignIn: () => undefined };

describe('PrivacyPage', () => {
  it('covers the phone apps, and says both the web app and deletion worker can use Sentry without sending account data from the worker', () => {
    render(<PrivacyPage {...nav} />);
    expect(document.body).toHaveTextContent(/on the web and Yidhan's own apps for Android and iPhone/);
    expect(document.body).toHaveTextContent(/The Android and iPhone apps do not use Sentry/);
    expect(document.body).toHaveTextContent(/account deletion worker can also send failure alerts and scheduled check-ins to Sentry/);
    expect(document.body).toHaveTextContent(/counts and fixed error codes/);
    expect(document.body).not.toHaveTextContent(/from the web app only/i);
  });

  // useDemoMigration runs for any signed-in user, not only a new one.
  it('says that notes written without an account move at sign-in too, not only at sign-up', () => {
    render(<PrivacyPage {...nav} />);
    expect(document.body).toHaveTextContent(/When you sign up or sign in there, they are encrypted and moved into your account/);
  });

  it('says that one record stays after a deletion', () => {
    render(<PrivacyPage {...nav} />);
    expect(document.body).toHaveTextContent(/One record of the deletion stays, with no end date/);
    expect(document.body).not.toHaveTextContent(/stored data are permanently removed/);
  });

  it('sends readers to the support page, with or without JavaScript, and shows the contact address', async () => {
    const onSupportClick = vi.fn();
    const { rerender } = render(<PrivacyPage {...nav} onSupportClick={onSupportClick} />);
    await userEvent.click(screen.getByRole('button', { name: 'support page' }));
    expect(onSupportClick).toHaveBeenCalledOnce();
    rerender(<PrivacyPage {...nav} />);
    expect(screen.getByRole('link', { name: 'support page' })).toHaveAttribute('href', '/support');
    expect(screen.getByRole('link', { name: 'anbs.dev@gmail.com' })).toHaveAttribute('href', 'mailto:anbs.dev@gmail.com');
  });
});
