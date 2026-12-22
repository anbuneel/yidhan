import { describe, expect, it } from 'vitest';
import { YIDHAN, type Answer, type ComparisonApp, type FeatureId } from '../data/comparison';
import { hasAuthCallback } from '../appGate';
import {
  answersDiffer,
  describeMatch,
  matchNeeds,
  readComparisonHash,
  sortByNeeds,
  writeComparisonHash,
} from './comparison';

function app(name: string, answers: Partial<Record<FeatureId, Answer>>): ComparisonApp {
  const cells = Object.fromEntries(
    Object.keys(YIDHAN.cells).map((id) => [id, { answer: answers[id as FeatureId] ?? 'no' }])
  ) as ComparisonApp['cells'];
  return { ...YIDHAN, id: name.toLowerCase(), name, cells };
}

describe('sortByNeeds', () => {
  const needs: FeatureId[] = ['images', 'tables'];

  it('keeps the given order when nothing is marked', () => {
    const apps = [app('Zed', {}), app('Alpha', { images: 'yes' })];
    expect(sortByNeeds(apps, []).map((a) => a.name)).toEqual(['Zed', 'Alpha']);
  });

  it('puts most needs met first, then most partly met, then A to Z', () => {
    const apps = [
      app('None', {}),
      app('Beta', { images: 'yes' }),
      app('Alpha', { images: 'yes' }),
      app('Partly', { images: 'yes', tables: 'partly' }),
      app('Both', { images: 'yes', tables: 'yes' }),
    ];
    expect(sortByNeeds(apps, needs).map((a) => a.name)).toEqual(['Both', 'Partly', 'Alpha', 'Beta', 'None']);
  });

  it('gives Yidhan no head start', () => {
    const sorted = sortByNeeds([YIDHAN, app('Other', { images: 'yes' })], ['images']);
    expect(sorted.map((a) => a.name)).toEqual(['Other', 'Yidhan']);
  });

  it('does not count an unconfirmed answer as met', () => {
    expect(matchNeeds(app('Unsure', { images: 'unknown' }), ['images'])).toEqual({ yes: 0, partly: 0 });
  });
});

it('describes a match in words', () => {
  expect(describeMatch({ yes: 3, partly: 0 }, 3)).toBe('All 3');
  expect(describeMatch({ yes: 1, partly: 1 }, 3)).toBe('1 of 3, 1 partly');
  expect(describeMatch({ yes: 0, partly: 0 }, 1)).toBe('0 of 1');
});

it('sees a difference only when the answers are not all the same', () => {
  const [a, b] = [app('A', { images: 'yes' }), app('B', { images: 'yes', tables: 'partly' })];
  expect(answersDiffer([a, b], 'images')).toBe(false);
  expect(answersDiffer([a, b], 'tables')).toBe(true);
});

describe('the comparison in the URL fragment', () => {
  const ids = ['yidhan', 'notion', 'bear'];

  it('round-trips', () => {
    const choice = { apps: ['yidhan', 'bear'], needs: ['e2ee', 'tables'] as FeatureId[] };
    expect(readComparisonHash(writeComparisonHash(choice), ids)).toEqual(choice);
  });

  it('keeps an empty choice of apps empty', () => {
    expect(readComparisonHash(writeComparisonHash({ apps: [], needs: [] }), ids)).toEqual({ apps: [], needs: [] });
  });

  it('drops names it does not know', () => {
    expect(readComparisonHash('#apps=bear,<script>&need=e2ee,constructor', ids)).toEqual({
      apps: ['bear'],
      needs: ['e2ee'],
    });
  });

  it('leaves other fragments alone', () => {
    expect(readComparisonHash('', ids)).toBeNull();
    expect(readComparisonHash('#section', ids)).toBeNull();
    expect(readComparisonHash('#access_token=abc', ids)).toBeNull();
  });

  // A match would start the whole app and Supabase for a signed-out visitor.
  it('is never taken for a sign-in callback', () => {
    expect(hasAuthCallback('', writeComparisonHash({ apps: ids, needs: ['e2ee'] }))).toBe(false);
  });
});
