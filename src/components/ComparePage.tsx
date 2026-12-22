import { COMPARISON_CHECKED, COMPARISON_FEATURES, YIDHAN, type Answer, type ComparisonApp } from '../data/comparison';
import { OTHER_APPS } from '../data/comparisonApps';
import type { Theme } from '../types';
import { Footer } from './Footer';
import { HeaderShell } from './HeaderShell';

/**
 * `/compare`: Yidhan and the popular note and writing apps, in one table of marks. Below
 * it, each app opens to the notes behind its answers and the page each was checked on.
 * The data and its rules are in src/data/comparison.ts.
 *
 * This chunk is left out of the service worker's precache (vite.config.ts), which is
 * full, and nobody needs it offline. PublicPage.tsx covers a visit without a connection.
 */

interface ComparePageProps {
  theme: Theme;
  onThemeToggle: () => void;
  onSignIn: () => void;
  onLogoClick?: () => void;
  onChangelogClick?: () => void;
  onRoadmapClick?: () => void;
  onPrivacyClick?: () => void;
  onTermsClick?: () => void;
  onSupportClick?: () => void;
  onSettingsClick?: () => void;
}

/** Yidhan first, because this is its page; the rest A to Z. */
const APPS: readonly ComparisonApp[] = [
  YIDHAN,
  ...[...OTHER_APPS].sort((a, b) => a.name.localeCompare(b.name, 'en')),
];

const ANSWER_WORDS: Record<Answer, string> = {
  yes: 'Yes',
  partly: 'Partly',
  no: 'No',
  unknown: 'Not confirmed',
};
const ANSWERS_USED = (Object.keys(ANSWER_WORDS) as Answer[]).filter((answer) =>
  APPS.some((app) => COMPARISON_FEATURES.some(({ id }) => app.cells[id].answer === answer))
);

const CHECKED_ON = new Intl.DateTimeFormat('en-GB', { dateStyle: 'long', timeZone: 'UTC' }).format(
  new Date(COMPARISON_CHECKED)
);

function AnswerMark({ answer }: { answer: Answer }) {
  return (
    <span className="compare-answer" data-answer={answer}>
      <span className="compare-mark" aria-hidden="true" />
      {ANSWER_WORDS[answer]}
    </span>
  );
}

function OutsideLink({ href, label, children }: { href: string; label: string; children: string }) {
  return (
    <a href={href} target="_blank" rel="noopener noreferrer" aria-label={label} className="compare-link focus-ring">
      {children}
    </a>
  );
}

function AppNotes({ app }: { app: ComparisonApp }) {
  return (
    <details>
      <summary className="focus-ring">{app.name}</summary>
      <p>
        {app.summary}. {app.cost}.{' '}
        <OutsideLink href={app.site} label={`${app.name} website`}>Website</OutsideLink>
        {app.pricing && <>{' '}<OutsideLink href={app.pricing} label={`${app.name} prices`}>Prices</OutsideLink></>}
      </p>
      <dl>
        {COMPARISON_FEATURES.map(({ id, label }) => {
          const { answer, note, source } = app.cells[id];
          return (
            <div key={id}>
              <dt>{label}</dt>
              <dd>
                <AnswerMark answer={answer} /> {note}{' '}
                {source && <OutsideLink href={source} label={`Source for ${app.name}, ${label}`}>Source</OutsideLink>}
              </dd>
            </div>
          );
        })}
      </dl>
    </details>
  );
}

export function ComparePage({
  theme,
  onThemeToggle,
  onSignIn,
  onLogoClick,
  onChangelogClick,
  onRoadmapClick,
  onPrivacyClick,
  onTermsClick,
  onSupportClick,
  onSettingsClick,
}: ComparePageProps) {
  return (
    <div className="min-h-screen flex flex-col" style={{ background: 'var(--page-background)' }}>
      <HeaderShell
        theme={theme}
        onThemeToggle={onThemeToggle}
        onLogoClick={onLogoClick}
        onSignIn={onSignIn}
        onSettingsClick={onSettingsClick}
      />

      <main className="compare flex-1">
        <header className="compare-prose">
          <h1>Compare note and writing apps</h1>
          <p>
            Yidhan beside {OTHER_APPS.length} popular apps. We make Yidhan, so check our work: each
            answer below links to the page we used. We last checked them on {CHECKED_ON}.
          </p>
        </header>

        <section>
          <p className="compare-key">
            {ANSWERS_USED.map((answer) => <AnswerMark key={answer} answer={answer} />)}
          </p>
          {/* It fits a phone, but larger text can make it scroll, so the keyboard must reach it. */}
          <div className="compare-scroll focus-ring" role="region" aria-label="Features and apps" tabIndex={0}>
            <table>
              <thead>
                <tr>
                  <th scope="col">Feature</th>
                  {APPS.map((app) => <th scope="col" key={app.id}><span>{app.name}</span></th>)}
                </tr>
              </thead>
              <tbody>
                {COMPARISON_FEATURES.map(({ id, label }) => (
                  <tr key={id}>
                    <th scope="row">{label}</th>
                    {APPS.map((app) => (
                      <td key={app.id} data-answer={app.cells[id].answer}>
                        <span className="compare-mark" aria-hidden="true" />
                        <span className="sr-only">{ANSWER_WORDS[app.cells[id].answer]}</span>
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </section>

        <section className="compare-notes">
          <h2>Notes and sources</h2>
          <p>
            “Partly” means it does, with a limit, such as a paid plan or something to turn on. Open
            an app to see the limit. Device rows mean an app you install; Yidhan runs in the
            browser on all of them.
          </p>
          {APPS.map((app) => <AppNotes key={app.id} app={app} />)}
          <p>
            If an answer is wrong or out of date,{' '}
            <a
              href="/support"
              className="compare-link focus-ring"
              onClick={onSupportClick && ((event) => {
                event.preventDefault();
                onSupportClick();
              })}
            >
              tell us
            </a>{' '}
            and we will fix it. The names belong to their owners, who have not reviewed this page.
          </p>
        </section>
      </main>

      <Footer
        onChangelogClick={onChangelogClick}
        onRoadmapClick={onRoadmapClick}
        onCompareClick={() => {}}
        onPrivacyClick={onPrivacyClick}
        onTermsClick={onTermsClick}
        onSupportClick={onSupportClick}
      />
      <style>{compareCss}</style>
    </div>
  );
}

const compareCss = `
.compare {
  width: 100%;
  max-width: 76rem;
  margin: 0 auto;
  padding: 0 1rem 5rem;
  display: flex;
  flex-direction: column;
  gap: 2.5rem;
  font-family: var(--font-ui);
  font-size: 0.875rem;
  line-height: 1.5;
  color: var(--color-text-secondary);
}
.compare > section { min-width: 0; }
.compare h1, .compare h2 { font-family: var(--font-display); font-weight: 600; color: var(--color-text-primary); text-wrap: balance; }
.compare h1 { font-size: clamp(2rem, 6vw, 2.75rem); line-height: 1.15; letter-spacing: -0.02em; margin-bottom: 1rem; }
.compare h2 { font-size: 1.25rem; margin-bottom: 0.5rem; }
.compare-prose { max-width: 45ch; font-family: var(--font-note); font-size: 1rem; line-height: 1.65; }
.compare-link { color: var(--color-accent-text); font-weight: 500; text-decoration: underline; text-underline-offset: 3px; }

.compare-key { display: flex; flex-wrap: wrap; gap: 0.25rem 1.25rem; margin-bottom: 0.75rem; }
.compare-answer { white-space: nowrap; font-weight: 600; color: var(--color-text-primary); }
.compare-answer[data-answer="no"], .compare-answer[data-answer="unknown"] { font-weight: 500; color: var(--color-text-tertiary); }
.compare-answer > .compare-mark { margin: -0.125rem 0.4375rem 0 0; }
.compare-mark { display: inline-block; vertical-align: middle; width: 0.75rem; height: 0.75rem; border-radius: 50%; border: 1.5px solid var(--color-accent); }
[data-answer="yes"] > .compare-mark { background: var(--color-accent); }
[data-answer="partly"] > .compare-mark { background: linear-gradient(90deg, var(--color-accent) 50%, transparent 50%); }
[data-answer="no"] > .compare-mark { height: 0; border-width: 1.5px 0 0; border-radius: 0; border-color: var(--color-text-tertiary); }
[data-answer="unknown"] > .compare-mark { border-color: var(--color-text-tertiary); border-style: dotted; }

.compare-scroll { position: relative; overflow-x: auto; background: var(--color-card-bg); border: 1px solid var(--glass-border); border-radius: var(--radius-plain); }
.compare-scroll table { border-collapse: separate; border-spacing: 0; width: 100%; table-layout: fixed; }
.compare-scroll th, .compare-scroll td { padding: 0.5625rem 0.25rem; border-bottom: 1px solid var(--glass-border); text-align: center; line-height: 1.35; }
.compare-scroll tr > :last-child { padding-right: 0.5rem; }
.compare-scroll tbody tr:last-child > * { border-bottom: 0; }
.compare-scroll th { font-weight: 600; color: var(--color-text-primary); vertical-align: middle; }
.compare-scroll thead th { vertical-align: bottom; padding-block: 0.875rem 0.75rem; }
.compare-scroll tr > th:first-child { width: 12.5rem; padding-left: 1rem; text-align: left; }
.compare-scroll tbody th { font-weight: 500; }
.compare-scroll tbody tr:hover > * { background: var(--color-bg-tertiary); }

.compare-notes > p { max-width: 65ch; }
.compare-notes > p + details { margin-top: 1rem; border-top: 1px solid var(--glass-border); }
.compare-notes details { border-bottom: 1px solid var(--glass-border); }
.compare-notes details + p { margin-top: 1.25rem; }
.compare-notes summary { padding: 0.75rem 0; font-weight: 600; color: var(--color-text-primary); cursor: pointer; }
.compare-notes dl { margin: 0.75rem 0 1.25rem; }
.compare-notes dl > div { display: grid; grid-template-columns: 12.5rem 1fr; gap: 0 1rem; padding: 0.375rem 0; }
.compare-notes dt { color: var(--color-text-primary); }

/* Names stand on end where they would not fit across, so every app shows at once. */
@media (max-width: 74.99rem) {
  .compare-scroll thead th > span { display: inline-block; writing-mode: vertical-rl; transform: rotate(180deg); white-space: nowrap; }
}
@media (max-width: 47.99rem) {
  .compare-scroll th, .compare-scroll td, .compare-scroll tr > :last-child { padding-inline: 0; }
  .compare-scroll tr > th:first-child { width: 7.25rem; padding-left: 0.625rem; }
  .compare-notes dl > div { grid-template-columns: 1fr; }
}
`;
