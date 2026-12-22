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

export interface ComparisonCell {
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

export const COMPARISON_GROUPS = [
  {
    title: 'Privacy',
    features: [
      { id: 'e2ee', label: 'End-to-end encrypted', means: 'Every note, without turning anything on. The maker cannot read it.' },
      { id: 'noAccount', label: 'No account needed', means: 'You can write and keep notes without signing up.' },
      { id: 'openSource', label: 'Open source', means: 'Anyone can read and reuse the app’s code.' },
      { id: 'appLock', label: 'Lock', means: 'A passcode, passphrase, fingerprint or face opens the app or a note.' },
    ],
  },
  {
    title: 'Devices',
    features: [
      { id: 'web', label: 'Any browser', means: 'The full app, with nothing to install.' },
      { id: 'ios', label: 'iPhone and iPad app', means: 'An app from the App Store.' },
      { id: 'android', label: 'Android app', means: 'An app from an app store.' },
      { id: 'mac', label: 'Mac app', means: 'An app, not a browser tab.' },
      { id: 'windows', label: 'Windows app', means: 'An app, not a browser tab.' },
      { id: 'linux', label: 'Linux app', means: 'An app, not a browser tab.' },
      { id: 'offline', label: 'Works offline', means: 'You can write and edit without a connection.' },
      { id: 'freeSync', label: 'Free sync', means: 'The same notes on all your devices without paying.' },
    ],
  },
  {
    title: 'Writing',
    features: [
      { id: 'markdown', label: 'Markdown', means: 'Typing # or ** formats the text.' },
      { id: 'checklists', label: 'Checklists', means: 'Lists you can tick off.' },
      { id: 'images', label: 'Images', means: 'Pictures inside a note.' },
      { id: 'tables', label: 'Tables', means: 'Tables inside a note.' },
      { id: 'files', label: 'PDFs and files', means: 'Files attached to a note.' },
      { id: 'drawing', label: 'Drawing', means: 'Draw or write by hand in a note.' },
      { id: 'audio', label: 'Voice recording', means: 'Record sound inside a note.' },
      { id: 'focus', label: 'Focus mode', means: 'Hides the controls while you write.' },
      { id: 'wordCount', label: 'Word count', means: 'Shows how many words you have written.' },
      { id: 'history', label: 'Earlier versions', means: 'Go back to what a note said before.' },
    ],
  },
  {
    title: 'Organising',
    features: [
      { id: 'folders', label: 'Folders', means: 'Folders, notebooks or groups.' },
      { id: 'tags', label: 'Tags', means: 'Tags or labels.' },
      { id: 'noteLinks', label: 'Links between notes', means: 'One note can link to another.' },
      { id: 'reminders', label: 'Reminders', means: 'A note can remind you at a set time.' },
    ],
  },
  {
    title: 'Capture and AI',
    features: [
      { id: 'clipper', label: 'Web clipper', means: 'The maker’s own browser extension that saves pages.' },
      { id: 'widgets', label: 'Home screen widget', means: 'On iPhone or Android.' },
      { id: 'ai', label: 'Built-in AI', means: 'AI writing, summaries or chat from the maker. Some people want this and some do not.' },
    ],
  },
  {
    title: 'Sharing',
    features: [
      { id: 'collab', label: 'Edit together', means: 'Several people edit one note at the same time.' },
      { id: 'publicLink', label: 'Share by link', means: 'Anyone with the link can read it, with no account.' },
    ],
  },
  {
    title: 'Moving in and out',
    features: [
      { id: 'exportAll', label: 'Export everything', means: 'All notes at once, in a format other apps can open.' },
      { id: 'importNotes', label: 'Import', means: 'Bring notes in from other apps or from files.' },
    ],
  },
  {
    title: 'Cost',
    features: [{ id: 'free', label: 'Free version', means: 'One you can keep using, not a trial.' }],
  },
] as const;

export type FeatureId = (typeof COMPARISON_GROUPS)[number]['features'][number]['id'];

const REPO = 'https://github.com/anbuneel/yidhan';
const SITE = 'https://yidhan.vercel.app';

export const YIDHAN: ComparisonApp = {
  id: 'yidhan',
  name: 'Yidhan',
  summary: 'Encrypted notes and writing. We make this one.',
  cost: 'Free',
  site: SITE,
  cells: {
    e2ee: { answer: 'yes', note: 'Titles and text. Tag names and dates are not encrypted.', source: `${SITE}/security` },
    noAccount: { answer: 'partly', note: 'Only in the practice space. Those notes stay in one browser, not encrypted.', source: `${SITE}/demo` },
    openSource: { answer: 'yes', note: 'The whole app, under the AGPL.', source: REPO },
    appLock: { answer: 'yes', note: 'A passphrase, with a timer. No fingerprint or face.', source: `${SITE}/security` },
    web: { answer: 'yes', source: SITE },
    ios: { answer: 'no', note: 'Works in Safari, and you can add it to the Home Screen.', source: `${REPO}#readme` },
    android: { answer: 'no', note: 'Works in Chrome, which can install it. It is not in an app store.', source: `${REPO}#readme` },
    mac: { answer: 'no', note: 'Works in the browser.', source: `${REPO}#readme` },
    windows: { answer: 'no', note: 'Works in the browser.', source: `${REPO}#readme` },
    linux: { answer: 'no', note: 'Works in the browser.', source: `${REPO}#readme` },
    offline: { answer: 'yes', note: 'After the first visit.', source: `${REPO}#readme` },
    freeSync: { answer: 'yes', source: `${SITE}/support` },
    markdown: { answer: 'yes', note: 'Formats as you type.', source: `${REPO}#readme` },
    checklists: { answer: 'yes', source: `${REPO}#readme` },
    images: { answer: 'no', note: 'Being explored.', source: `${SITE}/roadmap` },
    tables: { answer: 'no', source: `${REPO}/blob/main/docs/roadmap.md` },
    files: { answer: 'no', source: `${REPO}/blob/main/docs/roadmap.md` },
    drawing: { answer: 'no', source: `${REPO}/blob/main/docs/roadmap.md` },
    audio: { answer: 'no', source: `${REPO}#readme` },
    focus: { answer: 'yes', source: `${REPO}#readme` },
    wordCount: { answer: 'yes', source: `${REPO}#readme` },
    history: { answer: 'no', note: 'Undo works while a note is open. Older versions are not kept.', source: `${REPO}/blob/main/docs/roadmap.md` },
    folders: { answer: 'no', note: 'By choice. Notes fall into chapters by date.', source: `${REPO}/blob/main/PRODUCT.md` },
    tags: { answer: 'yes', source: `${REPO}#readme` },
    noteLinks: { answer: 'no', source: `${REPO}/blob/main/docs/roadmap.md` },
    reminders: { answer: 'no', note: 'By choice. It never sends notifications.', source: `${REPO}/blob/main/PRODUCT.md` },
    clipper: { answer: 'no', source: `${REPO}/blob/main/docs/roadmap.md` },
    widgets: { answer: 'no', source: `${REPO}/blob/main/docs/roadmap.md` },
    ai: { answer: 'no', note: 'Our server cannot read your notes, so it cannot offer this.', source: `${REPO}/blob/main/PRODUCT.md` },
    collab: { answer: 'no', note: 'By choice. It does not fit the encryption.', source: `${REPO}/blob/main/PRODUCT.md` },
    publicLink: { answer: 'yes', note: 'Read only. The link expires within 30 days.', source: `${SITE}/security` },
    exportAll: { answer: 'yes', note: 'JSON or Markdown.', source: `${REPO}#readme` },
    importNotes: { answer: 'yes', note: 'Markdown files or a Yidhan backup. Not straight from other apps.', source: `${REPO}#readme` },
    free: { answer: 'yes', note: 'There is no paid plan.', source: `${SITE}/support` },
  },
};
