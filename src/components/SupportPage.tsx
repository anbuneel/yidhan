import { HeaderShell } from './HeaderShell';
import { Footer } from './Footer';
import type { ReactNode } from 'react';
import type { Theme } from '../types';

interface SupportPageProps {
  theme: Theme;
  onThemeToggle: () => void;
  onSignIn: () => void;
  onLogoClick?: () => void;
  onChangelogClick?: () => void;
  onRoadmapClick?: () => void;
  onCompareClick?: () => void;
  onPrivacyClick?: () => void;
  onTermsClick?: () => void;
  onSupportClick?: () => void;
  onSettingsClick?: () => void;
}

const CONFIRM_STEP =
  'Confirm with your account password, not your passphrase. If you sign in with Google or GitHub, confirm with a one-time code sent to your account\'s email address.';

/** The steps for each app. The labels are the ones in the apps' own Settings. */
const DELETION_STEPS = [
  {
    where: 'On the web, or in Yidhan installed from a browser',
    steps: [
      'Open your notes, then open Settings from the profile menu.',
      'On the Profile tab, choose "Let go of Yidhan", then "Let go".',
      CONFIRM_STEP,
    ],
  },
  {
    where: 'In the Android app and the iPhone app',
    steps: [
      'Open your notes, then open Settings from the menu.',
      'Under Account, choose "Let go of Yidhan", then "Let go".',
      CONFIRM_STEP,
    ],
  },
];

function SubHeading({ children }: { children: ReactNode }) {
  return (
    <h3 className="mb-2" style={{ fontSize: '0.95rem', fontWeight: 500, color: 'var(--color-text-primary)' }}>
      {children}
    </h3>
  );
}

export function SupportPage({
  theme,
  onThemeToggle,
  onSignIn,
  onLogoClick,
  onChangelogClick,
  onRoadmapClick,
  onPrivacyClick,
  onCompareClick,
  onTermsClick,
  onSupportClick,
  onSettingsClick,
}: SupportPageProps) {
  return (
    <div
      className="min-h-screen flex flex-col"
      style={{ background: 'var(--page-background)' }}
    >
      <HeaderShell
        theme={theme}
        onThemeToggle={onThemeToggle}
        onLogoClick={onLogoClick}
        onSignIn={onSignIn}
        onSettingsClick={onSettingsClick}
      />

      <main className="flex-1">
        <div className="max-w-[calc(45ch+5rem)] mx-auto px-6 sm:px-10 pb-20" data-measure="public-page">
          {/* Title */}
          <h1
            className="font-semibold mb-3"
            style={{
              fontFamily: 'var(--font-display)',
              fontSize: '2.75rem',
              color: 'var(--color-text-primary)',
              letterSpacing: '-0.02em',
            }}
          >
            Support
          </h1>
          <p
            className="text-base mb-12"
            style={{
              fontFamily: 'var(--font-note)',
              color: 'var(--color-text-secondary)',
              fontWeight: 400,
              fontStyle: 'italic',
            }}
          >
            Questions, issues, or just want to say hello.
          </p>

          <div className="space-y-10" style={{ fontFamily: 'var(--font-note)' }}>
            {/* Get help */}
            <section>
              <h2
                className="mb-4"
                style={{
                  fontFamily: 'var(--font-display)',
                  fontSize: '1.25rem',
                  fontWeight: 600,
                  color: 'var(--color-text-primary)',
                }}
              >
                Get help
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p>
                  The best way to report bugs or request features is through{' '}
                  <a
                    href="https://github.com/anbuneel/yidhan/issues"
                    target="_blank"
                    rel="noopener noreferrer"
                    style={{ color: 'var(--color-accent-text)', textDecoration: 'underline', textUnderlineOffset: '3px' }}
                  >
                    GitHub Issues
                  </a>
                  . It's public, searchable, and lets us track everything in one place.
                </p>
                <p>
                  Yidhan is free and open source, maintained by one person, with no company
                  behind it. Write through GitHub Issues, or to{' '}
                  <a
                    href="mailto:anbs.dev@gmail.com"
                    style={{ color: 'var(--color-accent-text)', textDecoration: 'underline', textUnderlineOffset: '3px' }}
                  >
                    anbs.dev@gmail.com
                  </a>
                  {' '}for anything private. Most messages get a reply within a few days, but
                  there is no support team and no guaranteed response time. Without
                  your passphrase or a recovery key, no one can restore your notes for
                  you. The code is public, so
                  anyone can read how Yidhan works.
                </p>
              </div>
            </section>

            {/* Google Play and the App Store link here for account deletion. It must name
                Yidhan, give the steps for each app, and say what is deleted and kept. */}
            <section>
              <h2
                className="mb-4"
                style={{
                  fontFamily: 'var(--font-display)',
                  fontSize: '1.25rem',
                  fontWeight: 600,
                  color: 'var(--color-text-primary)',
                }}
              >
                Delete your Yidhan account
              </h2>
              <div className="space-y-6" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p>
                  You can delete your Yidhan account from Settings. Export your notes first if you want to keep them.
                </p>
                {DELETION_STEPS.map(({ where, steps }) => (
                  <div key={where}>
                    <SubHeading>{where}</SubHeading>
                    <ol className="pl-5" style={{ listStyle: 'decimal' }}>
                      {steps.map((step) => <li key={step}>{step}</li>)}
                    </ol>
                  </div>
                ))}
                <div>
                  <SubHeading>What happens next</SubHeading>
                  <p>
                    You are signed out, and the account is set to be deleted 14 days later. To keep it, sign back in before then and choose "Stay".
                  </p>
                </div>
                <div>
                  <SubHeading>What is deleted</SubHeading>
                  <p>
                    All your notes, faded ones included, your tags, your letters and their links, and the account itself, with its email address, name, sign-in details and encryption key data.
                  </p>
                </div>
                <div>
                  <SubHeading>What is kept</SubHeading>
                  <ul className="pl-5" style={{ listStyle: 'disc' }}>
                    <li>A record of the deletion, with no end date: the account's id, the dates, the number of tries, the result, and any error message. It does not hold your email address, name, notes or tags.</li>
                    <li>Error reports the web app sent to Sentry before the deletion. Some can hold the account's id.</li>
                    <li>Backups and server logs that Supabase, our database provider, may have.</li>
                    <li>Copies on your other devices, until you remove the app or clear the browser's data for Yidhan.</li>
                  </ul>
                </div>
                <div>
                  <SubHeading>If you cannot sign in</SubHeading>
                  <p>
                    If you forgot your account password, reset it from the sign-in screen on the web. If you still cannot reach Settings, write to the email address under "Get help" on this page. Write from your account's email address, and ask for your Yidhan account to be deleted. Do not use GitHub Issues, which are public.
                  </p>
                </div>
              </div>
            </section>

            {/* Common questions */}
            <section>
              <h2
                className="mb-4"
                style={{
                  fontFamily: 'var(--font-display)',
                  fontSize: '1.25rem',
                  fontWeight: 600,
                  color: 'var(--color-text-primary)',
                }}
              >
                Common questions
              </h2>
              <div className="space-y-6">
                {/* FAQ items */}
                {[
                  {
                    q: 'I forgot my passphrase. Can you recover my notes?',
                    a: 'Use your recovery key (made in Settings or during setup) — it opens your notes and lets you set a new passphrase. If you never made one and a browser still opens your notes, make one there now. Your passphrase never leaves your device, so if you lose both your passphrase and your recovery key, or never made one, no one (including Yidhan) can restore your notes.',
                  },
                  {
                    q: 'How do I export my notes?',
                    a: 'On the web, choose Export (JSON) or Export (Markdown) in the profile menu. On Android and iPhone, the exports are in Settings. They include your note titles, content, and tags, and are not encrypted. An encrypted .yidhan backup is offered on the web when you delete your account, and in Settings on Android and iPhone. On the web, Import notes in the profile menu reads JSON files and, with their passphrase, .yidhan backups.',
                  },
                  {
                    q: 'Does Yidhan work offline?',
                    a: 'Yes, once your notes are open. They are stored on your device and sync with the server when you\'re back online. Signing in needs a connection, and unlocking your notes can need one.',
                  },
                  {
                    q: 'Is Yidhan free?',
                    a: 'Yes. Yidhan is free and open source, with no ads. If paid storage for attachments is ever added, everything that is free today stays free.',
                  },
                  {
                    q: 'Can I install Yidhan as an app?',
                    a: 'Yes. Yidhan is a Progressive Web App (PWA). On most browsers, you\'ll see an install prompt after using it for a bit. On iOS Safari, use Share \u2192 Add to Home Screen.',
                  },
                ].map(({ q, a }) => (
                  <div key={q}>
                    <SubHeading>{q}</SubHeading>
                    <p style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                      {a}
                    </p>
                  </div>
                ))}
              </div>
            </section>

            {/* Open source */}
            <section>
              <h2
                className="mb-4"
                style={{
                  fontFamily: 'var(--font-display)',
                  fontSize: '1.25rem',
                  fontWeight: 600,
                  color: 'var(--color-text-primary)',
                }}
              >
                Contribute
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p>
                  Yidhan is open source. If you'd like to contribute, the code is on{' '}
                  <a
                    href="https://github.com/anbuneel/yidhan"
                    target="_blank"
                    rel="noopener noreferrer"
                    style={{ color: 'var(--color-accent-text)', textDecoration: 'underline', textUnderlineOffset: '3px' }}
                  >
                    GitHub
                  </a>
                  . Pull requests, bug reports, and design feedback are all welcome.
                </p>
              </div>
            </section>
          </div>
        </div>
      </main>

      <Footer
        onChangelogClick={onChangelogClick}
        onRoadmapClick={onRoadmapClick}
        onCompareClick={onCompareClick}
        onPrivacyClick={onPrivacyClick}
        onTermsClick={onTermsClick}
        onSupportClick={onSupportClick}
      />
    </div>
  );
}
