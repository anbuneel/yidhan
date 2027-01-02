import { describe, it, expect, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { SecurityPage } from './SecurityPage';
import { PrivacyPage } from './PrivacyPage';
import { TermsPage } from './TermsPage';
import { GENERATED_PASSPHRASE_BITS, GENERATED_PASSPHRASE_WORDS } from '../lib/passphraseGenerator';
import { PASSPHRASE_WORDS } from '../data/passphraseWords';

const nav = {
  theme: 'dark' as const,
  onThemeToggle: () => undefined,
  onSignIn: () => undefined,
  onLogoClick: () => undefined,
  onChangelogClick: () => undefined,
  onRoadmapClick: () => undefined,
  onPrivacyClick: () => undefined,
  onTermsClick: () => undefined,
  onSupportClick: () => undefined,
};

describe('SecurityPage', () => {
  /**
   * These assert the page keeps making its uncomfortable admissions. A security page
   * that quietly loses the "what is visible even so" section becomes marketing, and
   * nothing else in the test suite would notice.
   */
  // The page hardcodes these so the public shell does not load the word list.
  it('states the generated passphrase strength the generator really has', () => {
    render(<SecurityPage {...nav} />);
    const count = PASSPHRASE_WORDS.length.toLocaleString('en-US');
    expect(
      screen.getByText(
        new RegExp(`${GENERATED_PASSPHRASE_WORDS} words picked at\\s+random on your device from a list of ${count}, which is about ${GENERATED_PASSPHRASE_BITS} bits`)
      )
    ).toBeInTheDocument();
  });

  it('says there is no session recording or tracing anywhere, not only on shared letters', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/no\s+session recording and no performance tracing on any page/i)).toBeInTheDocument();
    expect(screen.queryByText(/switched off entirely on a shared-letter page/i)).not.toBeInTheDocument();
  });

  it('names the metadata that stays visible', () => {
    render(<SecurityPage {...nav} />);

    expect(screen.getByText(/Timestamps\./)).toBeInTheDocument();
    expect(screen.getByText(/Sizes\./)).toBeInTheDocument();
    expect(screen.getByText(/Tag names\./)).toBeInTheDocument();
  });

  // useDemoMigration moves practice notes into any account that signs in there.
  it('says practice drafts are sent at sign-up or sign-in, and a stolen database holds more than dates', () => {
    render(<SecurityPage {...nav} />);
    expect(document.body).toHaveTextContent(/sent only when you sign up or sign in there, and it is encrypted first/);
    expect(document.body).not.toHaveTextContent(/never sent anywhere/);
    expect(document.body).toHaveTextContent(/ciphertext in place of your notes, and the details in the next section/);
  });

  it('says tag names are plaintext today, without softening it', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/stored in plaintext today/i)).toBeInTheDocument();
  });

  it('admits an unlocked vault does not survive a compromised browser', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/compromised browser/i)).toBeInTheDocument();
    expect(screen.getByText(/cannot protect a device that is already/i)).toBeInTheDocument();
  });

  it('states the cost of "Remember this browser"', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/anyone with access to that browser profile/i)).toBeInTheDocument();
  });

  it('says the recovery key opens notes after a forgotten passphrase, and nothing else does', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/If you made a recovery key, it opens your\s+notes, and you then choose a new passphrase/)).toBeInTheDocument();
    expect(screen.getByText(/without both the passphrase and the recovery key, no one can\s+open them, Yidhan included/)).toBeInTheDocument();
    expect(document.body.textContent).not.toMatch(/no recovery|recovery kit you keep yourself is planned|so are the notes/i);
  });

  it('the terms say notes are lost only when both the passphrase and the recovery key are', () => {
    render(<TermsPage {...nav} />);
    expect(screen.getByText(/a recovery key you made can restore access to your encrypted notes\. Without your passphrase or a recovery key, your encrypted notes cannot be recovered by anyone, including Yidhan\./)).toBeInTheDocument();
    expect(document.body.textContent).not.toMatch(/permanently inaccessible/i);
  });

  it('the privacy page says the same about a forgotten passphrase', () => {
    render(<PrivacyPage {...nav} />);
    expect(screen.getByText(/If you lose your passphrase, a recovery key opens your notes, if you made one\. Without both, no one can open them, Yidhan included/)).toBeInTheDocument();
    expect(document.body.textContent).not.toMatch(/cannot be recovered/i);
  });

  it('says practice drafts are not encrypted', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/without encryption/i)).toBeInTheDocument();
  });

  it('admits there has been no independent review', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/has not had one yet/i)).toBeInTheDocument();
  });

  it('says the share link is the key', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/anyone they forward it to, can read that note/i)).toBeInTheDocument();
  });

  it('points at security.txt and a contact address', () => {
    render(<SecurityPage {...nav} />);

    expect(screen.getByRole('link', { name: /anbs\.dev@gmail\.com/i })).toHaveAttribute(
      'href',
      'mailto:anbs.dev@gmail.com'
    );
    expect(screen.getByRole('link', { name: /security\.txt/i })).toHaveAttribute(
      'href',
      '/.well-known/security.txt'
    );
  });

  it('promises not to threaten a good-faith reporter', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/will not threaten you/i)).toBeInTheDocument();
  });

  it('points at the outbound data inventory rather than summarising it', () => {
    render(<SecurityPage {...nav} />);
    expect(screen.getByText(/docs\/reference\/outbound-data\.md/)).toBeInTheDocument();
  });
});

describe('PrivacyPage links to the threat model', () => {
  it('offers a way through to the security page', async () => {
    const onSecurityClick = vi.fn();
    const user = userEvent.setup({ delay: null });
    render(<PrivacyPage {...nav} onSecurityClick={onSecurityClick} />);

    await user.click(screen.getByRole('button', { name: /security page/i }));
    expect(onSecurityClick).toHaveBeenCalledTimes(1);
  });

  it('describes the live self-serve account deletion flow and updates its revision date', () => {
    render(<PrivacyPage {...nav} />);

    expect(screen.getByText(/delete your account from Settings \("Let go of Yidhan"\)/i)).toBeInTheDocument();
    expect(screen.getByText(/set to be deleted 14 days later/i)).toBeInTheDocument();
    expect(document.body.textContent).not.toMatch(/paused for public launch/i);
    expect(screen.getByText('Last updated December 2026')).toBeInTheDocument();
  });

  it('does not promise on /terms that everything goes at once', () => {
    render(<TermsPage {...nav} />);
    expect(document.body).toHaveTextContent(/you can delete your account at any time/);
    expect(document.body).not.toHaveTextContent(/delete everything/);
    expect(screen.getByText('Last updated December 2026')).toBeInTheDocument();
  });
});
