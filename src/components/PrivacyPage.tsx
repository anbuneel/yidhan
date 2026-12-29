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
            <p style={{ color: 'var(--color-text-secondary)', fontWeight: 400, lineHeight: 1.7, fontSize: '0.95rem' }}>
              This page covers Yidhan on the web and Yidhan's own apps for Android and iPhone.
            </p>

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
                  We cannot read your notes. No one at Yidhan, Supabase, or anywhere else can decrypt them without your passphrase or your recovery key. If you forget your passphrase, your recovery key opens your notes. Without both, no one can open them, Yidhan included; this is the tradeoff of real encryption.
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
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Encrypted:</strong> Note titles and content (unreadable without your passphrase or your recovery key).</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Not encrypted:</strong> Tag names and colors, which notes have which tag, when a note was created, changed or deleted, and whether it is pinned. The server can also see roughly how long a note is.</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Letters:</strong> When you share a note as a letter, we store an encrypted copy of it, which note it came from, and when the link expires, which is 30 days at most. The key is only in the link, so anyone who has the link can read the letter.</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Account:</strong> Your email address, your display name if you have one, and your sign-in details, managed by Supabase. If you sign in with Google or GitHub, they can also send your name and a link to your profile picture. Your account can hold a copy of your encryption key, locked with your passphrase or your recovery key.</p>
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
                  Each app keeps a copy of your notes on your device, encrypted. Your tag names, settings and sign-in are kept there too. Signing out deletes the notes and tags from that device.
                </p>
                <p>
                  <strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>On the web:</strong> While your notes are open, the encryption key is kept for that browser tab. It is cleared when your notes lock, when you sign out, or when you close the tab.
                </p>
                <p>
                  If you turn on "Remember this browser," the key also stays in the browser after you close it, until you press Lock now, sign out, or turn the setting off. We recommend it only on personal devices you trust.
                </p>
                <p>
                  Notes you write without an account are stored in your browser without encryption. When you sign up or sign in there, they are encrypted and moved into your account.
                </p>
                <p>
                  <strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>On Android and iPhone:</strong> The encryption key is in memory while your notes are open. If you turn on fingerprint or face unlock, the key is also stored on the phone, behind your fingerprint or face, until you turn that off or sign out. The apps leave your notes out of the phone's backups.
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
                  When something goes wrong, the web app can send an error report to Sentry. It holds the error, the page, your browser and operating system, and sometimes your account's id. Fields that can hold note titles, note content, passphrases or keys are removed before it is sent.
                </p>
                <p>
                  There is no session replay, so Sentry never sees what is on your screen.
                </p>
                <p>
                  The server's account deletion worker can also send failure alerts and scheduled check-ins to Sentry. Those carry only counts and fixed error codes — never a user id, email address, note, or raw error text.
                </p>
                <p>
                  The Android and iPhone apps do not use Sentry, and contain no analytics.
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
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Supabase</strong>: Database, authentication, and real-time sync, for every app. Everything under "What we store" is on Supabase's infrastructure, with row-level security.</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Google and GitHub</strong>: Sign-in, only if you choose one of them.</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Sentry</strong>: Error reports from the web app, and failure alerts and check-ins from the server's account deletion worker (counts and fixed codes only, no account data).</p>
                <p><strong style={{ fontWeight: 500, color: 'var(--color-text-primary)' }}>Vercel</strong>: Hosting for the website.</p>
                <p>These services can see your IP address when your device connects to them.</p>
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
                  You can export your notes at any time as JSON or Markdown: from the profile menu on the web, or in Settings on Android and iPhone. These files are not encrypted.
                </p>
                <p>
                  You can delete your account from Settings ("Let go of Yidhan"). The account is set to be deleted 14 days later. Until then, you can sign back in and choose "Stay" to cancel. After that, your notes, tags, letters and account are deleted.
                </p>
                <p>
                  One record of the deletion stays, with no end date. It holds the account's id, the dates and the result, not your email address, name, notes or tags. The{' '}
                  {onSupportClick ? (
                    <button
                      type="button"
                      onClick={onSupportClick}
                      className="focus-ring bg-transparent border-none p-0 cursor-pointer underline underline-offset-4"
                      style={{ color: 'var(--color-accent-text)', font: 'inherit' }}
                    >
                      support page
                    </button>
                  ) : (
                    // The static document for JavaScript-off visitors passes no handlers.
                    <a
                      href="/support"
                      className="focus-ring underline underline-offset-4"
                      style={{ color: 'var(--color-accent-text)' }}
                    >
                      support page
                    </a>
                  )}
                  {' '}has the steps and what else is kept.
                </p>
                <p>
                  For privacy questions, write to{' '}
                  <a href="mailto:anbs.dev@gmail.com" className="focus-ring underline underline-offset-4" style={{ color: 'var(--color-accent-text)' }}>
                    anbs.dev@gmail.com
                  </a>
                  .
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
              Last updated December 2026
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
