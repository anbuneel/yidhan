/**
 * The shared search fixture. `ios/YidhanCore/Tests/Fixtures/search-ranking.json` holds
 * made-up notes and queries with the result order and highlighted terms this hook
 * gives. The iOS app's hand-written index checks the same file
 * (`SearchFixtureTests.swift`), so a change to ranking on either side shows up here or
 * there.
 */
import { renderHook } from '@testing-library/react';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { beforeAll, describe, expect, it } from 'vitest';
import { loadMiniSearch, resetMiniSearchRuntimeForTests } from '../utils/miniSearchRuntime';
import { createMockNote } from '../test/factories';
import { useNoteSearchResults } from './useNoteSearch';

interface FixtureNote {
  id: string;
  title: string;
  content: string;
  updatedAt: string;
  pinned: boolean;
  tags: string[];
  decryptionFailed: boolean;
}

interface FixtureQuery {
  query: string;
  expected: { id: string; terms: string[] }[];
}

const fixture = JSON.parse(
  readFileSync(resolve(process.cwd(), 'ios/YidhanCore/Tests/Fixtures/search-ranking.json'), 'utf8')
) as { notes: FixtureNote[]; queries: FixtureQuery[] };

const notes = fixture.notes.map((note) => createMockNote({
  id: note.id,
  title: note.title,
  content: note.content,
  createdAt: new Date(note.updatedAt),
  updatedAt: new Date(note.updatedAt),
  pinned: note.pinned,
  decryptionFailed: note.decryptionFailed || undefined,
  tags: note.tags.map((name) => ({ id: `tag-${name}`, name, color: 'terracotta' as const, createdAt: new Date(0) })),
}));

describe('shared search fixture', () => {
  beforeAll(async () => {
    resetMiniSearchRuntimeForTests();
    await loadMiniSearch();
  });

  it.each(fixture.queries.map((entry) => [JSON.stringify(entry.query), entry] as const))(
    'query %s gives the fixture order and highlights',
    (_label, entry) => {
      const { result } = renderHook(() => useNoteSearchResults(notes, entry.query, { preloadOnIdle: false }));
      const actual = result.current.notes.map((note) => ({
        id: note.id,
        terms: [...(result.current.matchedTermsByNoteId.get(note.id) ?? [])].sort(),
      }));
      expect(actual).toEqual(entry.expected);
    }
  );
});
