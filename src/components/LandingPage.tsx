import { useEffect, useMemo, useRef, useState, type MouseEvent } from 'react';
import { useInstallPrompt } from '../hooks/useInstallPrompt';
import { HeaderShell } from './HeaderShell';
import { createDemoStarterPreviewState } from '../services/demoStarters';
import {
  encryptForDisplay,
  isOwnDraft,
  readLandingDraft,
  SAMPLE_CIPHERTEXT,
  SAMPLE_TEXT,
  saveLandingDraft,
  writeLandingDraft,
} from '../services/landingDraft';
import type { Theme } from '../types';

interface LandingPageProps {
  /** Opens sign-up. Anything typed on the page is saved first, so it moves into the account. */
  onStartWriting: () => void;
  onSignIn: () => void;
  theme: Theme;
  onThemeToggle: () => void;
  /** The Practice Space library, where the sample notes live. */
  onDemoClick: () => void;
  /** The Practice Space opened straight into an empty note with the caret in it (item 45). */
  onDemoDraftClick: () => void;
  /** Opens one note in the Practice Space editor: a sample, or the visitor's own draft. */
  onDemoNoteClick: (noteId: string) => void;
  onSecurityClick: () => void;
  onChangelogClick: () => void;
  onRoadmapClick: () => void;
  onCompareClick: () => void;
  onPrivacyClick: () => void;
  onTermsClick: () => void;
  onSupportClick: () => void;
}

const GITHUB_URL = 'https://github.com/anbuneel/yidhan';
// The licence itself, not the repository: "open source" is a claim the file backs.
// `index.html`'s shell carries the same address.
const LICENSE_URL = `${GITHUB_URL}/blob/main/LICENSE`;

/** Only a plain left-click is routed in-app; modified clicks keep the link's own behaviour. */
const isPlainClick = (event: MouseEvent<HTMLAnchorElement>) =>
  !event.defaultPrevented &&
  event.button === 0 &&
  !event.metaKey &&
  !event.altKey &&
  !event.ctrlKey &&
  !event.shiftKey;

const routed = (go: () => void) => (event: MouseEvent<HTMLAnchorElement>) => {
  if (!isPlainClick(event)) return;
  event.preventDefault();
  go();
};

/** A starter note's paragraphs as plain text. */
const paragraphs = (html: string) =>
  [...html.matchAll(/<p[^>]*>([\s\S]*?)<\/p>/g)].map((match) => match[1].replace(/<[^>]+>/g, ' ').trim());

/** Each line is a thing people ask about. Plain facts, no pitch. */
const FACTS = [
  ['It works offline.', 'Write on a plane. Your notes sync when you’re back online.'],
  ['There are no folders.', 'Notes are grouped by date. You can pin them, tag them and search them.'],
  ['It’s on your phone too.', 'Yidhan runs in the browser, and you can install it from there. On an iPhone, tap Share, then Add to Home Screen.'],
  ['You can share one note.', 'You get a read-only link. It expires within 30 days, and you can stop sharing sooner.'],
  ['You can leave with everything.', 'Export all your notes as Markdown or JSON at any time. You can import those files too.'],
  ['It’s free.', 'There are no ads, and no company behind it. One person makes Yidhan. If paid storage for attachments is ever added, what’s free today stays free.'],
];

export function LandingPage({
  onStartWriting,
  onSignIn,
  theme,
  onThemeToggle,
  onDemoClick,
  onDemoDraftClick,
  onDemoNoteClick,
  onSecurityClick,
  onChangelogClick,
  onRoadmapClick,
  onCompareClick,
  onPrivacyClick,
  onTermsClick,
  onSupportClick,
}: LandingPageProps) {
  const { isInstallable, isInstalled, triggerInstall } = useInstallPrompt();
  const [draft, setDraft] = useState(readLandingDraft);
  const [ciphertext, setCiphertext] = useState(SAMPLE_CIPHERTEXT);
  const [saveFailed, setSaveFailed] = useState(false);
  const noteRef = useRef<HTMLTextAreaElement>(null);
  const justFocused = useRef(false);

  // The samples are the practice space's own starters, so a card opens the note it shows.
  const samples = useMemo(() => createDemoStarterPreviewState().notes, []);

  useEffect(() => {
    if (draft === SAMPLE_TEXT) return;
    let isCurrent = true;
    encryptForDisplay(draft).then(
      (next) => isCurrent && setCiphertext(next),
      // No Web Crypto here. Show nothing, not another note's ciphertext.
      () => isCurrent && setCiphertext('')
    );
    return () => {
      isCurrent = false;
    };
  }, [draft]);

  // When the browser refuses to store the visitor's words, stop once and say so: signing
  // in clears the only copy. A second press tries again, then goes on either way.
  const saveThen = (go: (noteId: string | null) => void) => () => {
    const noteId = saveLandingDraft();
    if (!noteId && isOwnDraft(draft) && !saveFailed) {
      setSaveFailed(true);
      noteRef.current?.focus();
      noteRef.current?.select();
      return;
    }
    go(noteId);
  };
  const tryWriting = saveThen((noteId) => (noteId ? onDemoNoteClick(noteId) : onDemoDraftClick()));
  const createAccount = saveThen(() => onStartWriting());

  const tryLabel = isOwnDraft(draft) ? 'Keep writing' : 'Try writing';

  return (
    <div className="landing-canvas">
      <HeaderShell theme={theme} onThemeToggle={onThemeToggle} onSignIn={onSignIn} />

      <main>
      <div className="landing-main">
        {/* ─── The claim, and the proof under it. Each half of the headline names the half
            of the sheet below it. `index.html` paints a static copy of this first. ─── */}
        <section className="landing-hero">
          <h1 className="landing-headline">
            <span>Write anything.</span> <span>We can’t read it.</span>
          </h1>

          <div className="landing-leaf">
            {/* The logo at full size: a page with the sun behind its corner. */}
            <span className="landing-sun" aria-hidden="true" />
            <div className="landing-sheet">
              <div className="landing-half">
                <label className="landing-half-label" htmlFor="landing-note">
                  Your note <span>Type over it</span>
                </label>
                <textarea
                  id="landing-note"
                  ref={noteRef}
                  className="landing-note"
                  value={draft}
                  maxLength={5000}
                  onChange={(event) => {
                    writeLandingDraft(event.target.value);
                    setDraft(event.target.value);
                    setSaveFailed(false);
                  }}
                  // The sample is selected on arrival, so the first key replaces it.
                  onFocus={(event) => {
                    if (draft !== SAMPLE_TEXT) return;
                    event.target.select();
                    justFocused.current = true;
                  }}
                  onMouseUp={(event) => {
                    if (justFocused.current) event.preventDefault();
                    justFocused.current = false;
                  }}
                />
              </div>
              <div className="landing-half landing-ours">
                <p className="landing-half-label">
                  Our copy <span>Encrypted as you type</span>
                </p>
                {ciphertext && (
                  <p className="landing-cipher" role="img" aria-label="Your note, encrypted. It can’t be read.">
                    {ciphertext}
                  </p>
                )}
              </div>
            </div>
          </div>

          {/* The action sits under the visitor's half, the explanation under ours. */}
          <div className="landing-offer">
            <div className="landing-actions">
              <button type="button" onClick={tryWriting} className="landing-cta focus-ring">
                {tryLabel}
              </button>
              <button type="button" onClick={createAccount} className="landing-text-action focus-ring">
                Create an account
              </button>
              {saveFailed ? (
                <p className="landing-micro" role="alert">
                  This browser can’t save your note. Copy it first, then press the button again.
                </p>
              ) : (
                <p className="landing-micro">You don’t need an account to try it.</p>
              )}
            </div>
            <p className="landing-sub">
              Yidhan is a notes app that{' '}
              <a href="/security" onClick={routed(onSecurityClick)} className="landing-inline-link focus-ring">
                encrypts your notes on your device
              </a>{' '}
              before they sync. It works offline. It’s{' '}
              <a href={LICENSE_URL} target="_blank" rel="noopener noreferrer" className="landing-inline-link focus-ring">
                free and open source
              </a>
              .
            </p>
          </div>
        </section>

        {/* ─── The app: the library, with a note open on a phone. The cards are real links;
            the bar and the phone are a picture, so they are hidden from screen readers. ─── */}
        <section className="landing-part" aria-labelledby="landing-samples-title">
          <div className="landing-part-head">
            <h2 id="landing-samples-title" className="landing-h2">Open a note and change it.</h2>
            <a href="/demo" onClick={routed(onDemoClick)} className="landing-text-action focus-ring">
              See all the notes
            </a>
          </div>
          <div className="landing-app">
            <div className="landing-library">
              <div className="landing-library-bar" aria-hidden="true">
                <span className="landing-filter">All notes</span>
                <span>Journal</span>
                <span>Ideas</span>
                <span className="landing-search">Search notes…</span>
              </div>
              <ul className="landing-samples">
                {samples.map((note) => (
                  <li key={note.localId}>
                    <a
                      href={`/demo/n/${note.localId}`}
                      onClick={routed(() => onDemoNoteClick(note.localId))}
                      className="landing-sample focus-ring"
                    >
                      {/* No aria-label: the name is the text a reader sees, so a voice
                          command for the visible words finds it. */}
                      <span className="landing-sample-title">{note.title}</span>
                      {paragraphs(note.content).map((text) => (
                        <span key={text} className="landing-sample-text">{text}</span>
                      ))}
                    </a>
                  </li>
                ))}
              </ul>
            </div>
            <div className="landing-phone" data-theme="dark" aria-hidden="true">
              <span className="landing-phone-back">← Notes</span>
              <span className="landing-phone-title">{samples[0].title}</span>
              <span className="landing-phone-tag">+ Add tag</span>
              {paragraphs(samples[0].content).map((text) => (
                <span key={text} className="landing-phone-text">{text}</span>
              ))}
              <span className="landing-phone-bar"><b>B</b><span>H1</span><span>H2</span><span>Link</span><span>…</span></span>
            </div>
          </div>

          {/* Plain facts, one for each thing people ask about. */}
          <dl className="landing-facts">
            {FACTS.map(([fact, detail]) => (
              <div key={fact} className="landing-fact">
                <dt>{fact}</dt>
                <dd>{detail}</dd>
              </div>
            ))}
          </dl>
        </section>
      </div>

      {/* ─── The horizon. Below it the page is the logo's deep green in both themes, so it
          takes the dark theme's tokens. ─── */}
      <div className="landing-horizon" aria-hidden="true"><span /></div>
      <div className="landing-ground" data-theme="dark">
        {/* ─── The same split as the hero, as a list. Everything in the second column is
            on /security; keep the two in step. ─── */}
        <section aria-labelledby="landing-trust-title">
          <h2 id="landing-trust-title" className="landing-h2">What we can and can’t see.</h2>
          <div className="landing-ledger">
            <div>
              <h3>We can’t see</h3>
              <ul className="landing-ledger-list">
                <li>Your notes</li>
                <li>Their titles</li>
                <li>Your passphrase</li>
              </ul>
            </div>
            <div>
              <h3>We can see</h3>
              <ul className="landing-ledger-list">
                <li>Your email address</li>
                <li>When you write</li>
                <li>How many notes you have, and how long they are</li>
                <li>The names of your tags</li>
              </ul>
            </div>
          </div>
          <div className="landing-warning">
            <p>
              You save a passphrase when you sign up, and you can add a recovery key as a
              spare. Keep them somewhere safe. Without either, we can’t get your notes back.
            </p>
            <a href="/security" onClick={routed(onSecurityClick)} className="landing-text-action focus-ring">
              How encryption works
            </a>
          </div>
        </section>

        {/* ─── Closing: by now the ask is the account ─── */}
        <section className="landing-part landing-close">
          <div>
            <h2 className="landing-close-title"><span>Write first.</span> <span>Sign up later.</span></h2>
            <p className="landing-sub">
              What you write here stays in this browser, unencrypted, until you make an account.
              Then it comes with you.
            </p>
          </div>
          <div className="landing-actions">
            <button type="button" onClick={createAccount} className="landing-cta focus-ring">
              Create an account
            </button>
            <button type="button" onClick={tryWriting} className="landing-text-action focus-ring">
              {tryLabel}
            </button>
          </div>
        </section>

        <nav className="landing-footer" aria-label="Footer">
          <button type="button" onClick={onChangelogClick} className="landing-nav-link focus-ring">Changelog</button>
          <button type="button" onClick={onRoadmapClick} className="landing-nav-link focus-ring">Roadmap</button>
          <button type="button" onClick={onCompareClick} className="landing-nav-link focus-ring">Compare</button>
          <a href={GITHUB_URL} target="_blank" rel="noopener noreferrer" className="landing-nav-link focus-ring">GitHub</a>
          <button type="button" onClick={onPrivacyClick} className="landing-nav-link focus-ring">Privacy</button>
          <button type="button" onClick={onTermsClick} className="landing-nav-link focus-ring">Terms</button>
          <button type="button" onClick={onSupportClick} className="landing-nav-link focus-ring">Support</button>
          {isInstallable && !isInstalled && (
            <button type="button" onClick={triggerInstall} className="landing-nav-link focus-ring">Install</button>
          )}
        </nav>
      </div>
      </main>

      {/* The remaining landing styles live in src/index.css so they do not weigh on the
          JS entry and app-shell budgets. Rules checked by fonts.test.ts, themeCss.test.ts
          and buttonShape.test.ts stay here. */}
      <style>{`
.landing-canvas {
min-height: 100vh;
min-height: 100dvh;
display: flex;
flex-direction: column;
background: var(--page-background);
overflow-x: hidden;
}
.landing-headline {
font-family: var(--font-title);
font-weight: var(--title-weight);
font-size: clamp(2.5rem, 5.5vw, 4.375rem);
line-height: 1.02;
letter-spacing: -0.03em;
margin: 0;
color: var(--color-text-primary);
}
.landing-cta {
font-family: var(--font-ui);
font-size: 1.0625rem;
font-weight: 500;
background: var(--color-cta-bg);
color: var(--color-cta-text);
border: none;
border-radius: var(--radius-button);
padding: 0.8rem 2rem;
line-height: 1.5;
cursor: pointer;
transition: background-color 0.2s ease;
}
.landing-cta:hover { background: var(--color-cta-bg-hover); }
.landing-h2, .landing-close-title, .landing-fact dt, .landing-ledger-list, .landing-phone-title {
font-family: var(--font-title);
font-weight: var(--title-weight);
letter-spacing: -0.015em;
color: var(--color-text-primary);
}
      `}</style>
    </div>
  );
}
