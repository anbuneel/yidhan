import { describe, expect, it } from 'vitest';
import { COMPARISON_GROUPS, YIDHAN } from './comparison';
import { OTHER_APPS } from './comparisonApps';

const FEATURES = COMPARISON_GROUPS.flatMap((group) => group.features.map((feature) => feature.id));
const APPS = [YIDHAN, ...OTHER_APPS];

it('names each app once', () => {
  expect(new Set(APPS.map((app) => app.id)).size).toBe(APPS.length);
  // The ids go into the URL fragment as a comma-separated list.
  for (const app of APPS) expect(app.id).toMatch(/^[a-z0-9-]+$/);
});

// The page promises each of these to the reader, about other people's products.
describe.each(APPS.map((app) => [app.name, app] as const))('%s', (_name, app) => {
  it('answers every row and no others', () => {
    expect(Object.keys(app.cells).sort()).toEqual([...FEATURES].sort());
  });

  it('gives a source for every confirmed answer', () => {
    const missing = FEATURES.filter((id) => app.cells[id].answer !== 'unknown' && !app.cells[id].source);
    expect(missing).toEqual([]);
  });

  it('says what the limit is on every "partly"', () => {
    const missing = FEATURES.filter((id) => app.cells[id].answer === 'partly' && !app.cells[id].note);
    expect(missing).toEqual([]);
  });

  it('links only over https', () => {
    const links = [app.site, app.pricing, ...FEATURES.map((id) => app.cells[id].source)];
    for (const link of links) if (link) expect(new URL(link).protocol).toBe('https:');
  });

  it('quotes no prices, which go out of date and differ by country', () => {
    const text = [app.summary, app.cost, ...FEATURES.map((id) => app.cells[id].note ?? '')].join(' ');
    expect(text).not.toMatch(/[$€£]\s?\d/);
  });
});
