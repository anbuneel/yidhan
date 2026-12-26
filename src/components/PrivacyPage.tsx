import { HeaderShell } from './HeaderShell';
import { Footer } from './Footer';
import type { Theme } from '../types';

interface PrivacyPageProps {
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
  /** The threat model — what is visible even so, and what is not solved yet. */
  onSecurityClick?: () => void;
}

export function PrivacyPage({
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
  onSecurityClick,
}: PrivacyPageProps) {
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
            Privacy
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
            How Yidhan handles your data, honestly and simply.
          </p>

          <div className="space-y-10" style={{ fontFamily: 'var(--font-note)' }}>
            {/* Encryption */}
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
                Your notes are encrypted
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p>
                  Yidhan uses end-to-end encryption (AES-256-GCM) to protect your notes. Your passphrase never leaves your device; it is used locally to derive encryption keys via Argon2id. Note titles and content are encrypted before they reach our servers.
                </p>
                <p>
                  We cannot read your notes. No one at Yidhan, Supabase, or anywhere else can decrypt them without your passphrase. If you forget your passphrase, your recovery key opens your notes. Without both, no one can open them, Yidhan included; this is the tradeoff of real encryption.
                </p>
              </div>
            </section>

            {/* What's stored */}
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
                What we store
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Encrypted:</strong> Note titles and content (stored as encrypted blobs, unreadable without your passphrase).</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Not encrypted:</strong> Tag names, timestamps (created/updated), and whether a note is pinned. These remain in plaintext to enable sorting and filtering.</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Account:</strong> Your email address, display name (optional), and authentication credentials managed by Supabase.</p>
              </div>
            </section>

            {/* Local storage */}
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
                What stays on your device
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p>
                  Yidhan stores data locally using IndexedDB (for offline access) and sessionStorage (for encryption keys during your session). Keys are cleared when you close the tab or sign out.
                </p>
                <p>
                  If you enable "Remember this browser," encryption keys are also stored in localStorage so you don't need to re-enter your passphrase on that device. This is opt-in and can be revoked at any time. We recommend only enabling it on personal devices you trust.
                </p>
              </div>
            </section>

            {/* Telemetry */}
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
                Error monitoring
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p>
                  Yidhan uses Sentry for error tracking to help us find and fix bugs. Sentry receives crash reports only. It does not receive your note content; encrypted fields are stripped before any data reaches Sentry.
                </p>
                <p>
                  Sentry does not record sessions. There is no session replay, so it never sees what is on your screen.
                </p>
              </div>
            </section>

            {/* Third parties */}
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
                Third-party services
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Supabase</strong>: Database, authentication, and real-time sync. Your encrypted data is stored on Supabase's infrastructure with row-level security.</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Sentry</strong>: Error monitoring (no note content). Optional; Yidhan works without it.</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Vercel</strong>: Hosting and deployment.</p>
              </div>
            </section>

            {/* What we don't do */}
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
                What we don't do
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p>We don't sell your data. We don't show ads. We don't use your notes to train AI models. We don't track you across websites. We don't send marketing emails. We don't use dark patterns to keep you engaged.</p>
              </div>
            </section>

            {/* Your rights */}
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
                Your data, your choice
              </h2>
              <div className="space-y-3" style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
                <p>
                  You can export all your notes at any time as JSON or Markdown, from the profile menu. When you delete your account, you can also save an encrypted .yidhan backup first; import cannot read it. You can also delete your account from Settings ("Let go of Yidhan") after confirming your identity with your password or a one-time email code. Deletion takes effect after a 14-day grace period, during which you can sign back in and choose "Stay" to cancel; after that, your account and stored data are permanently removed.
                </p>
              </div>
            </section>

            {/* The threat model. This page says what we do; that one says what an
                attacker would get, and what we have not solved. */}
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
                The longer answer
              </h2>
              <div
                className="space-y-3"
                style={{
                  color: 'var(--color-text-secondary)',
                  fontWeight: 400,
                  lineHeight: 1.7,
                  fontSize: '0.95rem',
                }}
              >
                <p>
                  If you want the specifics — what an attacker with our whole database
                  would actually get, what remains visible to us even with encryption, and
                  the parts we have not solved yet — that is written out on the{' '}
                  {onSecurityClick ? (
                    <button
                      type="button"
                      onClick={onSecurityClick}
                      className="focus-ring bg-transparent border-none p-0 cursor-pointer underline underline-offset-4"
                      style={{ color: 'var(--color-accent-text)', font: 'inherit' }}
                    >
                      security page
                    </button>
                  ) : (
                    // The static document for JavaScript-off visitors passes no handlers.
                    <a
                      href="/security"
                      className="focus-ring underline underline-offset-4"
                      style={{ color: 'var(--color-accent-text)' }}
                    >
                      security page
                    </a>
                  )}
                  .
                </p>
              </div>
            </section>

            {/* Last updated */}
            <p
              className="pt-6"
              style={{
                color: 'var(--color-text-tertiary)',
                fontSize: '0.8rem',
                fontWeight: 400,
                borderTop: '1px solid var(--glass-border)',
              }}
            >
              Last updated November 2026
            </p>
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
