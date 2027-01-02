import { useEffect, useRef, useState, type ClipboardEvent, type FormEvent, type MouseEvent, type ReactNode } from 'react';
import { useInstallPrompt } from '../hooks/useInstallPrompt';
import { HeaderShell } from './HeaderShell';
import type { LandingStage } from './landingStage';
import { loadOnDemand } from '../utils/loadOnDemand';
import { isOwnDraft, readLandingDraft, SAMPLE_TEXT, saveLandingDraft, writeLandingDraft } from '../services/landingDraft';
import type { Theme } from '../types';

interface LandingPageProps {
  /** Opens sign-up. Anything typed on the page is saved first, so it moves into the account. */
  onStartWriting: () => void;
  onSignIn: () => void;
  theme: Theme;
  onThemeToggle: () => void;
  /** The Practice Space opened straight into an empty note with the caret in it (item 45). */
  onDemoDraftClick: () => void;
  /** Opens the visitor's own draft in the Practice Space editor. */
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
const LICENSE_URL = `${GITHUB_URL}/blob/main/LICENSE`;
const TITLE = 'Start with a sentence.';
const MAX_LENGTH = 5000;

/** Only a plain left-click is routed in-app; modified clicks keep the link's own behaviour. */
const routed = (go: () => void) => (event: MouseEvent<HTMLAnchorElement>) => {
  if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.altKey || event.ctrlKey || event.shiftKey) return;
  event.preventDefault();
  go();
};

/** The library around the visitor's card: title, first lines, and days from today. */
const OTHER_NOTES: [string, string, number][] = [
  ['Revision notes', 'The opening takes too long. Start at the station.', 94],
  ['Lemon rice for the train', 'Cool the rice on a wide plate. Pack the pickle separately.', 88],
  ['Biology, chapter 4', 'Osmosis is water moving. Diffusion is everything else moving.', 71],
  ['Questions for the landlord', 'Who fixes the boiler? Can I paint the small room?', 52],
  ['Why I still buy used books', 'Start with the cookbook with handwritten substitutions.', -4],
  ['Toast for Anita', 'Keep it under two minutes. The ferry story, then sit down.', -9],
  ['Tuesday', 'Finished the opening section. Still stuck on the ending.', -15],
  ['Garden', 'Tomatoes by the south wall. Move the mint before it spreads.', -22],
];

const dayFromToday = (days: number) => {
  const date = new Date();
  date.setDate(date.getDate() + days);
  return date.toLocaleDateString('en-US', { month: 'short', day: 'numeric' });
};

/** The word the library searches for: the longest one the visitor wrote. */
function searchWord(draft: string) {
  if (!isOwnDraft(draft)) return { text: 'letter', at: SAMPLE_TEXT.indexOf('letter') };
  let best = { text: '', at: 0 };
  for (const match of draft.matchAll(/[\p{L}\p{M}]{2,14}/gu)) {
    if (match[0].length > best.text.length) best = { text: match[0], at: match.index };
  }
  return best;
}

/** jsdom has no innerText; a browser's keeps the line breaks. */
const textOf = (note: HTMLElement) => (note.innerText ?? note.textContent ?? '').replace(/\n$/, '');

const ICON = { fill: 'none', stroke: 'currentColor', strokeWidth: 1.5, strokeLinecap: 'round', viewBox: '0 0 24 24' } as const;

export function LandingPage({
  onStartWriting,
  onSignIn,
  theme,
  onThemeToggle,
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
  // What React puts in the note, once. After that the browser owns its text.
  const [firstText] = useState(() => (isOwnDraft(draft) ? draft : SAMPLE_TEXT));
  const [saveFailed, setSaveFailed] = useState(false);
  const [isWriting, setIsWriting] = useState(false);
  const [isFlipped, setIsFlipped] = useState(false);
  const [isStill, setIsStill] = useState(false);
  const rootRef = useRef<HTMLDivElement>(null);
  const noteRef = useRef<HTMLDivElement>(null);
  const stageRef = useRef<LandingStage | null>(null);

  const isOwn = isOwnDraft(draft);
  // The scene is in the other theme while the note is on a device.
  const scene: Theme = isFlipped ? (theme === 'light' ? 'dark' : 'light') : theme;

  useEffect(() => {
    const note = noteRef.current!;
    // Browsers without plaintext-only ignore the attribute. Pasting is plain text either way.
    if (note.isContentEditable === false) note.contentEditable = 'true';
    let left = false;
    // Loaded after the first screen, which needs none of it, and kept out of the weight a
    // signed-in reader's app carries.
    loadOnDemand(() => import('./landingStage')).then(
      ({ startLandingStage }) => {
        if (left) return;
        stageRef.current = startLandingStage(rootRef.current!, {
          onFlip: setIsFlipped,
          getWord: () => searchWord(readLandingDraft()),
        });
      },
      // No reload, which would lose the visitor's words. The note stays put and the facts follow it.
      () => !left && setIsStill(true)
    );
    return () => {
      left = true;
      stageRef.current?.stop();
      stageRef.current = null;
    };
  }, []);

  useEffect(() => stageRef.current?.refresh(), [draft, scene]);

  // The header and the offer fade while someone writes, and come back when they stop.
  useEffect(() => {
    if (!isWriting) return;
    const rest = () => setIsWriting(false);
    const timer = setTimeout(rest, 1600);
    window.addEventListener('scroll', rest, { passive: true });
    window.addEventListener('pointermove', rest);
    return () => {
      clearTimeout(timer);
      window.removeEventListener('scroll', rest);
      window.removeEventListener('pointermove', rest);
    };
  }, [isWriting, draft]);

  // On the first screen, a letter key starts the note without a click. Only there, only
  // when nothing else has the keyboard, and never from behind the sign-in dialog.
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.metaKey || event.ctrlKey || event.altKey) return;
      if (!/^[\p{L}\p{N}]$/u.test(event.key)) return;
      if (document.activeElement && document.activeElement !== document.body) return;
      if (window.scrollY > 40 || document.querySelector('[role="dialog"], [role="alertdialog"], dialog[open]')) return;
      focusNote();
    };
    document.addEventListener('keydown', onKeyDown);
    return () => document.removeEventListener('keydown', onKeyDown);
  }, []);

  /** Put the caret at the end of the note. Focusing clears the example first. */
  function focusNote() {
    const note = noteRef.current!;
    note.focus({ preventScroll: true });
    const selection = window.getSelection();
    selection?.selectAllChildren(note);
    selection?.collapseToEnd();
  }

  function onInput(event: FormEvent<HTMLDivElement>) {
    const next = textOf(event.currentTarget);
    writeLandingDraft(next);
    setDraft(next);
    setSaveFailed(false);
    setIsWriting(true);
  }

  /** How many more characters fit, counting the selection as about to be replaced. */
  const room = () => MAX_LENGTH - readLandingDraft().length + (window.getSelection()?.toString().length ?? 0);

  function onPaste(event: ClipboardEvent<HTMLDivElement>) {
    event.preventDefault();
    const pasted = event.clipboardData.getData('text/plain').replace(/\r\n?/g, '\n');
    document.execCommand('insertText', false, pasted.slice(0, Math.max(0, room())));
  }

  function onBlur() {
    const note = noteRef.current!;
    setIsWriting(false);
    // Typing can split the text into several nodes. The search needs it in one.
    const text = readLandingDraft();
    const shown = isOwnDraft(text) ? text : SAMPLE_TEXT;
    if (note.childNodes.length !== 1 || note.textContent !== shown) note.textContent = shown;
  }

  // When the browser refuses to store the visitor's words, stop once and say so: signing
  // in clears the only copy. A second press tries again, then goes on either way.
  const saveThen = (go: (noteId: string | null) => void) => () => {
    const noteId = saveLandingDraft();
    if (!noteId && isOwn && !saveFailed) {
      setSaveFailed(true);
      window.scrollTo(0, 0);
      noteRef.current!.focus({ preventScroll: true });
      window.getSelection()?.selectAllChildren(noteRef.current!);
      return;
    }
    go(noteId);
  };
  const tryWriting = saveThen((noteId) => (noteId ? onDemoNoteClick(noteId) : onDemoDraftClick()));
  const createAccount = saveThen(() => onStartWriting());
  const signUpButton = (
    <button type="button" onClick={createAccount} className="landing-cta focus-ring">Create an account</button>
  );
  const editorLink = (label: string) => (
    <a href="/demo/new" onClick={routed(tryWriting)} className="landing-inline-link focus-ring">{label}</a>
  );

  const facts: [string, ReactNode][] = [
    ['focus', <>Focus mode keeps the paragraph you’re writing and fades the rest.<span className="landing-with-motion"> It’s doing that here.</span></>],
    ['setup', 'There’s nothing to organise first. No workspace, no templates, no folders. Open it and write.'],
    ['offline', 'It works on a plane. Notes save on your device first, and sync when you’re back online.'],
    ['encryption', <>Your notes are <a href="/security" onClick={routed(onSecurityClick)} className="landing-inline-link focus-ring">encrypted on your device</a> before they sync, so we can’t read them. Your passphrase opens them. If you lose it, we can’t get them back.</>],
    ['export', 'You can leave whenever you like, and take every note with you as Markdown or JSON.'],
    ['cost', <>It’s <a href={LICENSE_URL} target="_blank" rel="noopener noreferrer" className="landing-inline-link focus-ring">free and open source</a>, with no ads. One person makes it.</>],
  ];
  const today = dayFromToday(0);

  return (
    <div ref={rootRef} className={`landing-canvas${isWriting ? ' landing-writing' : ''}`}>
      <main>
        {/* ─── One note, followed down the page. landingStage.ts moves it. `index.html`
            paints a static copy of the first screen before this arrives. ─── */}
        <section className={`landing-track${isStill ? ' landing-still' : ''}`} aria-labelledby="landing-title">
          <div className="landing-stage" data-theme={scene}>
            <div className="landing-top">
              <HeaderShell theme={scene} onThemeToggle={onThemeToggle} onSignIn={onSignIn} trailingAction={signUpButton} />
            </div>
            <div className="landing-sun" aria-hidden="true" />
            <div className="landing-base" aria-hidden="true" />

            {/* The blank part of the sheet is the page too, so a click there starts the
                note. Keyboard and screen reader users reach the note itself. */}
            <div
              className="landing-sheet"
              onClick={(event) => {
                if (window.scrollY <= 40 && !(event.target as HTMLElement).closest('.landing-note, .landing-offer')) focusNote();
              }}
            >
              <div className="landing-glow" aria-hidden="true" />
              <div className="landing-island" aria-hidden="true" />
              <div className="landing-chrome" aria-hidden="true"><span>← Notes</span><span>Synced</span></div>
              <h1 id="landing-title" className="landing-headline">{TITLE}</h1>
              <div
                ref={noteRef}
                className="landing-note"
                contentEditable="plaintext-only"
                suppressContentEditableWarning
                role="textbox"
                aria-multiline="true"
                tabIndex={0}
                aria-label="Your note"
                spellCheck={false}
                onFocus={(event) => {
                  if (!isOwnDraft(readLandingDraft())) event.currentTarget.textContent = '';
                }}
                onInput={onInput}
                onBeforeInput={(event) => {
                  if (room() <= 0) event.preventDefault();
                }}
                onPaste={onPaste}
                onDrop={(event) => event.preventDefault()}
                onBlur={onBlur}
              >
                {firstText}
              </div>
              <div className="landing-offer">
                <p className="landing-sub">
                  Yidhan is a writing app for notes, drafts and letters. It works offline, and your notes are the same on
                  every device.
                </p>
                <div className="landing-actions">
                  {saveFailed ? (
                    <p className="landing-micro" role="alert">
                      This browser can’t save your note. Copy it first, then press the button again.
                    </p>
                  ) : isOwn ? (
                    <p className="landing-micro">Scroll down to follow it, or {editorLink('keep writing in the editor')}.</p>
                  ) : (
                    <p className="landing-micro">
                      <span className="landing-with-keys">Type anything to begin</span>
                      <span className="landing-with-touch">Tap the page and write</span>, or {editorLink('open the editor')}.
                    </p>
                  )}
                  {signUpButton}
                </div>
              </div>
              <div className="landing-chrome landing-tools" aria-hidden="true">
                <b>B</b><em>I</em><span>H1</span>
                <svg {...ICON}><path d="M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01" /></svg>
                <svg {...ICON}><path d="M10 14a4 4 0 0 0 6 .4l3-3a4 4 0 0 0-5.7-5.7l-1.5 1.5M14 10a4 4 0 0 0-6-.4l-3 3a4 4 0 0 0 5.7 5.7l1.5-1.5" /></svg>
                <span>⋯</span>
              </div>
              <div className="landing-date" aria-hidden="true">{today}</div>
            </div>

            <div className="landing-caption">
              <h2 className="landing-h2">
                <span className="landing-if-wide">Finish it on your phone.</span>
                <span className="landing-if-small">Finish it on your laptop.</span>
              </h2>
              <p className="landing-sub">
                Sign in, and it’s already there. Write on whichever device is closest. Your notes are the same on all of them.
              </p>
            </div>
            <div className="landing-caption">
              <h2 className="landing-h2">Find it months later.</h2>
              <p className="landing-sub">
                Notes sort themselves by date, so there are no folders to keep tidy. Search for any word you remember.
              </p>
            </div>

            {/* A picture of the library. The notes in it are made up. */}
            <div aria-hidden="true">
              <div className="landing-find">
                <svg {...ICON}><circle cx="10.5" cy="10.5" r="6.5" /><path d="m20 20-4.8-4.8" /></svg>
                <span className="landing-typed" /><i /><span className="landing-find-hint">Search notes…</span>
              </div>
              {OTHER_NOTES.map(([title, text, days]) => (
                <div key={title} className="landing-other">
                  <b>{title}</b>
                  <p>{text}</p>
                  <small>{dayFromToday(days)}</small>
                </div>
              ))}
            </div>
          </div>
        </section>

        {/* ─── The same sheet, carrying on, in Focus mode. Plain facts, no pitch. ─── */}
        <section className="landing-facts" aria-label="About Yidhan">
          {facts.map(([key, fact]) => <p key={key} className="landing-fact">{fact}</p>)}
        </section>

        {/* ─── Below the horizon the page is the logo's deep green in both themes, so it
            takes the dark theme's tokens. ─── */}
        <section className="landing-ground" data-theme="dark" aria-labelledby="landing-close-title">
          <div className="landing-horizon" aria-hidden="true" />
          <div className="landing-close">
            <div>
              <h2 id="landing-close-title" className="landing-h2">{isOwn ? 'Keep this one.' : 'Write the next one.'}</h2>
              <p className="landing-sub">
                {isOwn
                  ? 'What you write here stays in this browser, unencrypted, until you make an account. Then it comes with you, to every device you sign in on.'
                  : 'Make a free account, and your notes are on every device you sign in on. You can try it first without one.'}
              </p>
              <div className="landing-actions">
                {signUpButton}
                <button type="button" onClick={tryWriting} className="landing-text-action focus-ring">
                  {isOwn ? 'Keep writing' : 'Try writing'}
                </button>
              </div>
            </div>
            <div className="landing-kept" aria-hidden="true">
              <b>{TITLE}</b>
              <p>{isOwn ? draft.trim() : SAMPLE_TEXT}</p>
              <small>{today}</small>
            </div>
          </div>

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
        </section>
      </main>
    </div>
  );
}
