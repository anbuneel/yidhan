import { describe, it, expect, vi } from 'vitest';
import { render, screen, within } from '@testing-library/react';
import { SupportPage } from './SupportPage';

vi.mock('../contexts/AuthContext', () => ({
  useAuth: () => ({ user: null, signOut: vi.fn() }),
}));

const nav = {
  theme: 'dark' as const,
  onThemeToggle: () => undefined,
  onSignIn: () => undefined,
  onLogoClick: () => undefined,
  onChangelogClick: () => undefined,
  onRoadmapClick: () => undefined,
};

describe('SupportPage', () => {
  it('says plainly who runs Yidhan and what support to expect', () => {
    render(<SupportPage {...nav} />);

    const paragraph = screen.getByText(/maintained by one person, with no company/i);
    expect(paragraph).toHaveTextContent(/free and open source/i);
    expect(paragraph).toHaveTextContent(/reply within a few days/i);
    expect(paragraph).toHaveTextContent(/no support team and no guaranteed response time/i);
    expect(paragraph).toHaveTextContent(/the code is public/i);
    expect(paragraph).toHaveTextContent(/without your passphrase or a recovery key/i);
    // No absolute claim about who can open notes: tags, dates and sizes stay visible.
    expect(paragraph).not.toHaveTextContent(/no one can open/i);
    expect(screen.getByRole('link', { name: 'anbs.dev@gmail.com' })).toHaveAttribute(
      'href',
      'mailto:anbs.dev@gmail.com'
    );
  });

  it('asks for nothing: no donation or funding appeal', () => {
    render(<SupportPage {...nav} />);
    expect(document.body).not.toHaveTextContent(/donat|sponsor|patreon|fund|tip jar|buy me/i);
  });

  it('explains that the recovery key opens notes and lets you set a new passphrase', () => {
    render(<SupportPage {...nav} />);
    const heading = screen.getByRole('heading', { name: /I forgot my passphrase/i });
    const answer = heading.nextElementSibling;
    expect(answer).toHaveTextContent(/recovery key \(made in Settings or during setup\)/i);
    expect(answer).toHaveTextContent(/opens your notes and lets you set a new passphrase/i);
    expect(answer).toHaveTextContent(/lose both your passphrase and your recovery key, or never made one/i);
    expect(answer).not.toHaveTextContent(/Without it, your encrypted notes cannot be decrypted/i);
  });

  // Google Play and the App Store link to this section.
  it('has a heading for account deletion that names Yidhan, with the steps for each app', () => {
    render(<SupportPage {...nav} />);
    const section = screen.getByRole('heading', { level: 2, name: 'Delete your Yidhan account' }).closest('section')!;
    for (const app of [/on the web/i, /android app/i, /iphone app/i]) {
      const steps = within(section).getByRole('heading', { level: 3, name: app }).nextElementSibling;
      expect(steps).toHaveTextContent(/open Settings/);
      expect(steps).toHaveTextContent(/"Let go of Yidhan", then "Let go"/);
      expect(steps).toHaveTextContent(/account password, not your passphrase/);
      expect(steps).toHaveTextContent(/one-time code/);
    }
    expect(section).toHaveTextContent(/14 days later/);
    expect(section).toHaveTextContent(/sign back in before then and choose "Stay"/);
    expect(screen.queryByRole('heading', { name: /How do I delete my account/i })).not.toBeInTheDocument();
  });

  it('says what a deletion keeps, and that the record has no end date', () => {
    render(<SupportPage {...nav} />);
    const kept = screen.getByRole('heading', { name: 'What is kept' }).nextElementSibling;
    expect(kept).toHaveTextContent(/record of the deletion, with no end date/i);
    expect(kept).toHaveTextContent(/Sentry/);
    expect(kept).toHaveTextContent(/Supabase/);
  });

  it('says how to ask for a deletion without signing in, and shows the address once', () => {
    render(<SupportPage {...nav} />);
    const answer = screen.getByRole('heading', { name: 'If you cannot sign in' }).nextElementSibling;
    expect(answer).toHaveTextContent(/write to the email address under "Get help"/);
    expect(document.body.textContent!.match(/anbs\.dev@gmail\.com/g)).toHaveLength(1);
  });
});
