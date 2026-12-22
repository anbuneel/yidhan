import { useEffect, useState } from 'react';
import { COMPARISON_CHECKED, COMPARISON_GROUPS, YIDHAN, type Answer, type ComparisonApp, type ComparisonCell, type FeatureId } from '../data/comparison';
import { OTHER_APPS } from '../data/comparisonApps';
import type { Theme } from '../types';
import {
  answersDiffer,
  describeMatch,
  matchNeeds,
  readComparisonHash,
  sortByNeeds,
  writeComparisonHash,
  type ComparisonChoice,
} from '../utils/comparison';
import { Footer } from './Footer';
import { HeaderShell } from './HeaderShell';

/**
 * `/compare`: Yidhan and other note and writing apps, answer by answer. The reader marks
 * what they need, picks apps, and reads them side by side. Every answer links to the
 * page it was checked on. The data and its rules are in src/data/comparison.ts.
 *
 * This chunk is left out of the service worker's precache (vite.config.ts): it is large,
 * and nobody needs it offline. PublicPage.tsx covers a visit without a connection.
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
  /** The JavaScript-off document cannot offer a choice, so it shows every app. */
  showAllApps?: boolean;
}

/** Yidhan first, because this is its page; the rest A to Z. */
const APPS: readonly ComparisonApp[] = [
  YIDHAN,
  ...[...OTHER_APPS].sort((a, b) => a.name.localeCompare(b.name, 'en')),
];
const APP_IDS = APPS.map((app) => app.id);
const DEFAULT_CHOICE: ComparisonChoice = {
  apps: ['yidhan', 'apple-notes', 'google-keep', 'notion', 'obsidian'],
  needs: [],
};

const ANSWER_WORDS: Record<Answer, string> = {
  yes: 'Yes',
  partly: 'Partly',
  no: 'No',
  unknown: 'Not confirmed',
};

const CHECKED_ON = new Intl.DateTimeFormat('en-GB', { dateStyle: 'long', timeZone: 'UTC' }).format(
  new Date(COMPARISON_CHECKED)
);

function readChoice(): ComparisonChoice {
  const fromHash = typeof window === 'undefined' ? null : readComparisonHash(window.location.hash, APP_IDS);
  return fromHash ?? DEFAULT_CHOICE;
}

function toggled<T>(list: readonly T[], item: T): T[] {
  return list.includes(item) ? list.filter((each) => each !== item) : [...list, item];
}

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

function AnswerCell({ app, feature, cell }: { app: ComparisonApp; feature: string; cell: ComparisonCell }) {
  return (
    <td role="cell" data-app={app.name}>
      <div>
        <AnswerMark answer={cell.answer} />
        {cell.note && <p className="compare-note">{cell.note}</p>}
        {cell.source && (
          <p className="compare-source">
            <OutsideLink href={cell.source} label={`Source for ${app.name}, ${feature}`}>Source</OutsideLink>
          </p>
        )}
      </div>
    </td>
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
  showAllApps = false,
}: ComparePageProps) {
  const [choice, setChoice] = useState<ComparisonChoice>(() =>
    showAllApps ? { apps: APP_IDS, needs: [] } : readChoice()
  );
  const [onlyNeeds, setOnlyNeeds] = useState(false);
  const [onlyDifferences, setOnlyDifferences] = useState(false);
  const [showSources, setShowSources] = useState(false);

  // A link to another comparison, followed from this page, changes only the fragment.
  useEffect(() => {
    const onHashChange = () => setChoice(readChoice());
    window.addEventListener('hashchange', onHashChange);
    return () => window.removeEventListener('hashchange', onHashChange);
  }, []);

  const choose = (next: ComparisonChoice) => {
    setChoice(next);
    // Keep the router's own history state; replacing is not a navigation.
    window.history.replaceState(window.history.state, '', writeComparisonHash(next));
  };
  const toggleNeed = (id: FeatureId) => choose({ ...choice, needs: toggled(choice.needs, id) });
  const toggleApp = (id: string) => choose({ ...choice, apps: toggled(choice.apps, id) });

  const { needs } = choice;
  const listed = sortByNeeds(APPS, needs);
  const shown = listed.filter((app) => choice.apps.includes(app.id));
  const groups = COMPARISON_GROUPS.map((group) => ({
    title: group.title,
    features: group.features.filter(
      ({ id }) =>
        (!onlyNeeds || needs.length === 0 || needs.includes(id)) &&
        (!onlyDifferences || shown.length < 2 || answersDiffer(shown, id))
    ),
  })).filter((group) => group.features.length > 0);
  const rowCount = groups.reduce((sum, group) => sum + group.features.length, 0);

  return (
    <div className="min-h-screen flex flex-col" style={{ background: 'var(--page-background)' }}>
      <HeaderShell
        theme={theme}
        onThemeToggle={onThemeToggle}
        onLogoClick={onLogoClick}
        onSignIn={onSignIn}
        onSettingsClick={onSettingsClick}
      />

      <main className={`compare flex-1${showSources ? '' : ' compare-hide-sources'}`}>
        <header className="compare-prose">
          <h1>Compare note and writing apps</h1>
          <p>
            Here are {APPS.length} apps for notes and writing, and what each one does.{' '}
            <span className="compare-controls">
              Mark what you need, pick the apps you are weighing up, and read them side by side.
            </span>
          </p>
          <p>
            We make Yidhan, so check our work. Each answer comes from the app maker’s own pages
            and links to the one we used. We last checked them on {CHECKED_ON}. Where we could
            not confirm something, the table says so.
          </p>
        </header>

        <section className="compare-controls" aria-labelledby="compare-needs">
          <div className="compare-heading">
            <h2 id="compare-needs">What do you need?</h2>
            {needs.length > 0 && (
              <button type="button" className="compare-action focus-ring" onClick={() => choose({ ...choice, needs: [] })}>
                Clear
              </button>
            )}
          </div>
          <div className="compare-needs">
            {COMPARISON_GROUPS.map((group) => (
              <fieldset key={group.title}>
                <legend>{group.title}</legend>
                {group.features.map(({ id, label }) => (
                  <label key={id} className="compare-check">
                    <input type="checkbox" checked={needs.includes(id)} onChange={() => toggleNeed(id)} />
                    {label}
                  </label>
                ))}
              </fieldset>
            ))}
          </div>
        </section>

        <section className="compare-controls" aria-labelledby="compare-apps">
          <div className="compare-heading">
            <h2 id="compare-apps">Which apps?</h2>
            {choice.apps.length > 0 && (
              <button type="button" className="compare-action focus-ring" onClick={() => choose({ ...choice, apps: [] })}>
                Clear
              </button>
            )}
          </div>
          <p className="compare-hint">
            {needs.length > 0
              ? 'The apps that do most of what you marked come first.'
              : 'Yidhan, then A to Z. Mark what you need above to sort them by it.'}
          </p>
          <ul className="compare-apps">
            {listed.map((app) => (
              <li key={app.id}>
                <label className="compare-check">
                  <input
                    type="checkbox"
                    checked={choice.apps.includes(app.id)}
                    onChange={() => toggleApp(app.id)}
                  />
                  <span>
                    <span className="compare-app-name">{app.name}</span>
                    {needs.length > 0 ? (
                      <span className="compare-app-detail">{describeMatch(matchNeeds(app, needs), needs.length)}</span>
                    ) : (
                      <span className="compare-app-detail compare-app-summary">{app.summary}</span>
                    )}
                  </span>
                </label>
              </li>
            ))}
          </ul>
        </section>

        <section aria-labelledby="compare-table">
          <div className="compare-heading">
            <h2 id="compare-table">Side by side</h2>
          </div>
          <div className="compare-controls compare-view">
            <label className="compare-check">
              <input type="checkbox" checked={onlyDifferences} onChange={() => setOnlyDifferences(!onlyDifferences)} />
              Only where they differ
            </label>
            {needs.length > 0 && (
              <label className="compare-check">
                <input type="checkbox" checked={onlyNeeds} onChange={() => setOnlyNeeds(!onlyNeeds)} />
                Only what I marked
              </label>
            )}
            <label className="compare-check">
              <input type="checkbox" checked={showSources} onChange={() => setShowSources(!showSources)} />
              Show sources
            </label>
            <span role="status" className="compare-hint">
              {shown.length} {shown.length === 1 ? 'app' : 'apps'}, {rowCount} {rowCount === 1 ? 'row' : 'rows'}
            </span>
          </div>

          {shown.length === 0 ? (
            <p className="compare-empty">Pick an app above to see it here.</p>
          ) : (
            // The table scrolls sideways when the apps do not fit, so the keyboard must reach it.
            <div className="compare-scroll focus-ring" role="region" aria-labelledby="compare-table" tabIndex={0}>
              {/* Phones lay the rows out as blocks, which drops the table's own semantics; the roles keep them. */}
              <table role="table">
                <thead role="rowgroup">
                  <tr role="row">
                    <th role="columnheader" scope="col">App</th>
                    {shown.map((app) => (
                      <th role="columnheader" scope="col" key={app.id}>{app.name}</th>
                    ))}
                  </tr>
                </thead>
                <tbody role="rowgroup">
                  <tr role="row">
                    <th role="rowheader" scope="row">What it is</th>
                    {shown.map((app) => (
                      <td role="cell" data-app={app.name} key={app.id}>
                        <div>
                          <p>{app.summary}</p>
                          <p><OutsideLink href={app.site} label={`${app.name} website`}>Website</OutsideLink></p>
                        </div>
                      </td>
                    ))}
                  </tr>
                  <tr role="row">
                    <th role="rowheader" scope="row">How you pay</th>
                    {shown.map((app) => (
                      <td role="cell" data-app={app.name} key={app.id}>
                        <div>
                          <p>{app.cost}</p>
                          {app.pricing && (
                            <p><OutsideLink href={app.pricing} label={`${app.name} prices`}>Prices</OutsideLink></p>
                          )}
                        </div>
                      </td>
                    ))}
                  </tr>
                </tbody>
                {groups.map((group) => (
                  <tbody role="rowgroup" key={group.title}>
                    <tr role="row" className="compare-group">
                      <th role="rowheader" scope="rowgroup">{group.title}</th>
                      {/* The names again, so a long table still says whose column is whose. */}
                      {shown.map((app) => <td role="cell" key={app.id}>{app.name}</td>)}
                    </tr>
                    {group.features.map(({ id, label, means }) => (
                      <tr role="row" key={id} data-needed={needs.includes(id) || undefined}>
                        <th role="rowheader" scope="row">
                          {label}
                          <span className="compare-means">{means}</span>
                        </th>
                        {shown.map((app) => (
                          <AnswerCell key={app.id} app={app} feature={label} cell={app.cells[id]} />
                        ))}
                      </tr>
                    ))}
                  </tbody>
                ))}
              </table>
            </div>
          )}
          {shown.length > 0 && rowCount === 0 && (
            <p className="compare-empty">These apps give the same answer on every row.</p>
          )}
        </section>

        <section className="compare-prose">
          <h2>How to read it</h2>
          <dl>
            <div><dt><AnswerMark answer="yes" /></dt><dd>The app does this today. If it has a free version, that version does it.</dd></div>
            <div><dt><AnswerMark answer="partly" /></dt><dd>It does, with a limit. The note says which: a paid plan, some devices, a plugin, or something to turn on.</dd></div>
            <div><dt><AnswerMark answer="no" /></dt><dd>It does not. For an app with no version for a device, its web page may still open there.</dd></div>
            <div><dt><AnswerMark answer="unknown" /></dt><dd>The maker’s pages did not settle it, so we left it open.</dd></div>
          </dl>
          <p>
            Apps change. If an answer is wrong or out of date,{' '}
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
  padding: 0 1.5rem 5rem;
  display: flex;
  flex-direction: column;
  gap: 3rem;
  font-family: var(--font-ui);
  font-size: 0.875rem;
  line-height: 1.5;
  color: var(--color-text-secondary);
}
.compare > section { min-width: 0; }
[data-theme="dark"] .compare { color-scheme: dark; }
.compare h1, .compare h2 { font-family: var(--font-display); font-weight: 600; color: var(--color-text-primary); text-wrap: balance; }
.compare h1 { font-size: clamp(2rem, 6vw, 2.75rem); line-height: 1.15; letter-spacing: -0.02em; margin-bottom: 1rem; }
.compare h2 { font-size: 1.25rem; }
.compare-prose { max-width: 45ch; font-family: var(--font-note); font-size: 1rem; line-height: 1.65; }
.compare-prose p + p { margin-top: 0.75rem; }
.compare-prose dl { margin: 1rem 0; display: grid; gap: 0.5rem; }
.compare-prose dl > div { display: grid; grid-template-columns: 8.5rem 1fr; }
.compare-prose dt { font-family: var(--font-ui); font-size: 0.875rem; line-height: 1.9; }

.compare-heading { display: flex; align-items: baseline; gap: 1rem; margin-bottom: 0.75rem; }
.compare-action { font-weight: 500; color: var(--color-accent-text); min-height: 1.5rem; }
.compare-action:hover { text-decoration: underline; }
.compare-hint { color: var(--color-text-tertiary); }
.compare-check { display: flex; align-items: flex-start; gap: 0.5rem; padding: 0.25rem 0; font-weight: 500; cursor: pointer; }
.compare-check input { flex: none; width: 1rem; height: 1rem; margin: 0.16rem 0 0; accent-color: var(--color-accent); }
.compare-check:has(input:checked) { color: var(--color-text-primary); }
@media (pointer: coarse) { .compare-check { padding: 0.5rem 0; } }

.compare-needs { columns: 9.5rem; column-gap: 1.5rem; }
.compare-needs fieldset { min-width: 0; break-inside: avoid; padding-bottom: 1.25rem; }
.compare-needs legend { color: var(--color-text-tertiary); margin-bottom: 0.125rem; }
.compare-apps { list-style: none; margin: 0.75rem 0 0; padding: 0; display: grid; grid-template-columns: repeat(auto-fill, minmax(15rem, 1fr)); gap: 0.25rem 1.5rem; }
.compare-app-name, .compare-app-detail { display: block; }
.compare-app-detail { font-weight: 400; font-size: 0.8125rem; line-height: 1.4; color: var(--color-text-tertiary); }
.compare-view { display: flex; flex-wrap: wrap; align-items: center; gap: 0 1.5rem; margin-bottom: 0.75rem; }
.compare-view [role="status"] { margin-left: auto; }
.compare-empty { padding: 1.5rem 0; }

.compare-scroll { overflow-x: auto; background: var(--color-card-bg); border: 1px solid var(--glass-border); border-radius: var(--radius-plain); }
.compare table { border-collapse: separate; border-spacing: 0; width: 100%; }
.compare th, .compare td { min-width: 11rem; padding: 0.75rem 1rem; text-align: left; vertical-align: top; border-bottom: 1px solid var(--glass-border); }
.compare tbody:last-child tr:last-child > * { border-bottom: 0; }
.compare th { font-weight: 600; color: var(--color-text-primary); }
.compare tr > th:first-child { position: sticky; left: 0; z-index: 1; width: 14rem; min-width: 14rem; background: var(--color-card-bg); border-right: 1px solid var(--glass-border); }
.compare tr[data-needed] > th:first-child { color: var(--color-accent-text); }
.compare tr.compare-group > th:first-child, .compare tr.compare-group > td { padding-block: 0.5rem; font-weight: 600; background: var(--color-bg-tertiary); color: var(--color-text-secondary); }
.compare-means { display: block; margin-top: 0.125rem; font-weight: 400; font-size: 0.8125rem; line-height: 1.4; color: var(--color-text-tertiary); }
.compare-note { margin-top: 0.125rem; font-size: 0.8125rem; line-height: 1.45; }
.compare-link { color: var(--color-accent-text); font-weight: 500; text-decoration: underline; text-underline-offset: 3px; }
.compare-hide-sources .compare-source { display: none; }

/* The word carries the answer; the shape repeats it for a quick scan. */
.compare-answer { display: inline-flex; align-items: center; gap: 0.4375rem; font-weight: 600; color: var(--color-text-primary); }
.compare-answer[data-answer="no"], .compare-answer[data-answer="unknown"] { font-weight: 500; color: var(--color-text-tertiary); }
.compare-mark { flex: none; width: 0.625rem; height: 0.625rem; border-radius: 50%; border: 1.5px solid var(--color-accent); }
[data-answer="yes"] > .compare-mark { background: var(--color-accent); }
[data-answer="partly"] > .compare-mark { background: linear-gradient(90deg, var(--color-accent) 50%, transparent 50%); }
[data-answer="no"] > .compare-mark { border-color: var(--color-text-tertiary); }
[data-answer="unknown"] > .compare-mark { border-color: var(--color-text-tertiary); border-style: dotted; }

@media (max-width: 47.99rem) {
  .compare-apps { grid-template-columns: 1fr 1fr; }
  .compare-app-summary { display: none; }
  .compare table, .compare tbody, .compare tr { display: block; }
  .compare thead, .compare tr.compare-group > td { display: none; }
  .compare th, .compare td, .compare tr > th:first-child { display: block; position: static; width: auto; min-width: 0; border-right: 0; }
  .compare tr:not(.compare-group) > th { border-bottom: 0; padding-bottom: 0.25rem; }
  .compare td { display: grid; grid-template-columns: 7rem 1fr; gap: 0.75rem; border-bottom: 0; padding-block: 0.375rem; }
  .compare td::before { content: attr(data-app); color: var(--color-text-secondary); }
  .compare tr > td:last-child { padding-bottom: 0.875rem; border-bottom: 1px solid var(--glass-border); }
}
`;
