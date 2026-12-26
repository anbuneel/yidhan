import { HeaderShell } from './HeaderShell';
import { Footer } from './Footer';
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
                  there is no support team and no guaranteed response time. If you lose both
                  your passphrase and your recovery key, no one can restore your notes for
                  you. The code is public, so
                  anyone can read how Yidhan works.
                </p>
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
                    a: 'Use your recovery key (created during setup or in Settings) — it opens your notes and lets you set a new passphrase. Your passphrase never leaves your device, so if you lose both your passphrase and your recovery key, no one (including Yidhan) can restore your notes.',
                  },
                  {
                    q: 'How do I export my notes?',
                    a: 'Open the profile menu and choose Export (JSON) or Export (Markdown). JSON keeps everything and can be imported again. Markdown is easy to read anywhere. Both include your note titles, content, and tags. An encrypted .yidhan backup is offered only when you delete your account, and import cannot read it.',
                  },
                  {
                    q: 'How do I delete my account?',
                    a: 'Open Settings, go to the Profile tab, and select "Let go of Yidhan". You can export your notes first, then confirm with your password (or a one-time email code if you sign in with Google or GitHub). Your account is scheduled for permanent deletion after a 14-day grace period; sign back in and choose "Stay" before then to cancel.',
                  },
                  {
                    q: 'Does Yidhan work offline?',
                    a: 'Yes. Your notes are stored locally on your device and sync with the server when you\'re back online. You can create, edit, and read notes without an internet connection.',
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
                    <h3
                      className="mb-2"
                      style={{
                        fontFamily: 'var(--font-note)',
                        fontSize: '0.95rem',
                        fontWeight: 500,
                        color: 'var(--color-text-primary)',
                      }}
                    >
                      {q}
                    </h3>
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
