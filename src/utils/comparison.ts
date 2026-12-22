import {
  COMPARISON_GROUPS,
  type Answer,
  type ComparisonApp,
  type FeatureId,
} from '../data/comparison';

/** What the reader has chosen on `/compare`. */
export interface ComparisonChoice {
  apps: string[];
  needs: FeatureId[];
}

const FEATURE_IDS: readonly FeatureId[] = COMPARISON_GROUPS.flatMap((group) => group.features.map((f) => f.id));

export interface Match {
  yes: number;
  partly: number;
}

export function matchNeeds(app: ComparisonApp, needs: readonly FeatureId[]): Match {
  const count = (answer: Answer) => needs.filter((id) => app.cells[id].answer === answer).length;
  return { yes: count('yes'), partly: count('partly') };
}

/** "All 3", "2 of 3" or "1 of 3, 1 partly". */
export function describeMatch({ yes, partly }: Match, total: number): string {
  if (yes === total) return total === 1 ? 'Yes' : `All ${total}`;
  return `${yes} of ${total}${partly ? `, ${partly} partly` : ''}`;
}

/**
 * With needs marked, the apps that meet most of them come first, then those that partly
 * meet more, then A to Z. Yidhan gets no preference. With none marked, the given order.
 */
export function sortByNeeds(apps: readonly ComparisonApp[], needs: readonly FeatureId[]): ComparisonApp[] {
  if (needs.length === 0) return [...apps];
  const scored = apps.map((app) => ({ app, match: matchNeeds(app, needs) }));
  scored.sort(
    (a, b) =>
      b.match.yes - a.match.yes || b.match.partly - a.match.partly || a.app.name.localeCompare(b.app.name, 'en')
  );
  return scored.map(({ app }) => app);
}

/** True when the apps do not all give the same answer. */
export function answersDiffer(apps: readonly ComparisonApp[], id: FeatureId): boolean {
  return new Set(apps.map((app) => app.cells[id].answer)).size > 1;
}

/**
 * The choice lives in the URL fragment, so a comparison can be bookmarked or sent. The
 * fragment never reaches the server, so we do not learn which apps anyone is weighing up.
 *
 * Returns null when the fragment holds no comparison. Unknown names are dropped.
 */
export function readComparisonHash(hash: string, appIds: readonly string[]): ComparisonChoice | null {
  const params = new URLSearchParams(hash.replace(/^#/, ''));
  if (!params.has('apps') && !params.has('need')) return null;
  const list = (key: string) => (params.get(key) ?? '').split(',');
  const apps = list('apps');
  const needs = list('need');
  return {
    apps: appIds.filter((id) => apps.includes(id)),
    needs: FEATURE_IDS.filter((id) => needs.includes(id)),
  };
}

export function writeComparisonHash({ apps, needs }: ComparisonChoice): string {
  return `#apps=${apps.join(',')}${needs.length ? `&need=${needs.join(',')}` : ''}`;
}
