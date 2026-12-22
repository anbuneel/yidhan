/**
 * What `/compare` asks of every app, and Yidhan's own answers. The other apps are in
 * comparisonApps.ts.
 *
 * The rules, so a later edit keeps the table fair (DECISIONS.md, 2026-12-22):
 * - An answer comes from the maker's own pages, and `source` is the page that says so.
 *   An answer nobody could confirm is `unknown`, never a guess.
 * - `partly` always has a note that says what the limit is.
 * - One rule for every app, Yidhan included: a device row means an app for that device.
 *   A web page that also opens there is a `no` with a note.
 * - A feature that needs a paid plan, where a free one exists, or someone else's plugin is
 *   `partly`. An outside AI tool that connects to an app is not that app's built-in AI.
 * - After rechecking the table, move COMPARISON_CHECKED.
 */

export type Answer = 'yes' | 'partly' | 'no' | 'unknown';

interface ComparisonCell {
  answer: Answer;
  note?: string;
  source?: string;
}

export interface ComparisonApp {
  id: string;
  name: string;
  /** What kind of app it is, in a few neutral words. */
  summary: string;
  /** How you pay, without figures: prices differ by country and change often. */
  cost: string;
  site: string;
  pricing?: string;
  cells: Record<FeatureId, ComparisonCell>;
}

/** The day every answer was last checked against its source. */
export const COMPARISON_CHECKED = '2026-12-22';

/** The rows. A comment says what a yes means, where the label does not. */
export const COMPARISON_FEATURES = [
  { id: 'e2ee', label: 'End-to-end encrypted' }, // every note, without turning anything on
  { id: 'web', label: 'Any browser' }, // the full app, with nothing to install
  { id: 'ios', label: 'iPhone and iPad app' },
  { id: 'android', label: 'Android app' },
  { id: 'mac', label: 'Mac app' }, // not a browser tab
  { id: 'windows', label: 'Windows app' }, // not a browser tab
  { id: 'offline', label: 'Works offline' }, // write and edit without a connection
  { id: 'images', label: 'Images' }, // inside a note
  { id: 'tables', label: 'Tables' }, // inside a note
  { id: 'folders', label: 'Folders' }, // or notebooks, or groups
  { id: 'tags', label: 'Tags' }, // or labels
  { id: 'ai', label: 'Built-in AI' }, // from the maker, not an outside tool that connects to the app
  { id: 'collab', label: 'Edit together' }, // several people in one note at the same time
  { id: 'publicLink', label: 'Share by link' }, // anyone with the link can read it, with no account
  { id: 'exportAll', label: 'Export everything' }, // all notes at once, in a format other apps can open
  { id: 'free', label: 'Free version' }, // one you can keep using, not a trial
] as const;

type FeatureId = (typeof COMPARISON_FEATURES)[number]['id'];

const REPO = 'https://github.com/anbuneel/yidhan';
const SITE = 'https://yidhan.vercel.app';

export const YIDHAN: ComparisonApp = {
  id: 'yidhan',
  name: 'Yidhan',
  summary: 'Encrypted notes and writing. We make this one',
  cost: 'Free',
  site: SITE,
  cells: {
    e2ee: { answer: 'yes', note: 'Titles and text. Tag names and dates are not encrypted.', source: `${SITE}/security` },
    web: { answer: 'yes', source: SITE },
    ios: { answer: 'no', note: 'Works in Safari, and you can add it to the Home Screen.', source: `${REPO}#readme` },
    android: { answer: 'no', note: 'Works in Chrome, which can install it. It is not in an app store.', source: `${REPO}#readme` },
    mac: { answer: 'no', note: 'Works in the browser.', source: `${REPO}#readme` },
    windows: { answer: 'no', note: 'Works in the browser.', source: `${REPO}#readme` },
    offline: { answer: 'yes', note: 'After the first visit.', source: `${REPO}#readme` },
    images: { answer: 'no', note: 'Being explored.', source: `${SITE}/roadmap` },
    tables: { answer: 'no', source: `${REPO}/blob/main/docs/roadmap.md` },
    folders: { answer: 'no', note: 'By choice. Notes fall into chapters by date.', source: `${REPO}/blob/main/PRODUCT.md` },
    tags: { answer: 'yes', source: `${REPO}#readme` },
    ai: { answer: 'no', note: 'Our server cannot read your notes, so it cannot offer this.', source: `${REPO}/blob/main/PRODUCT.md` },
    collab: { answer: 'no', note: 'By choice. It does not fit the encryption.', source: `${REPO}/blob/main/PRODUCT.md` },
    publicLink: { answer: 'yes', note: 'Read only. The link expires within 30 days.', source: `${SITE}/security` },
    exportAll: { answer: 'yes', note: 'JSON or Markdown.', source: `${REPO}#readme` },
    free: { answer: 'yes', note: 'There is no paid plan.', source: `${SITE}/support` },
  },
};
