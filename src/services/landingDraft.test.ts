import { beforeEach, describe, expect, it } from 'vitest';
import { DEMO_STORAGE_KEY, type DemoState } from './demoStarters';
import { forgetLandingDraft, isOwnDraft, readLandingDraft, saveLandingDraft, writeLandingDraft } from './landingDraft';

const saved = (id: string | null) =>
  (JSON.parse(localStorage.getItem(DEMO_STORAGE_KEY)!) as DemoState).notes.find((note) => note.localId === id)!;
const saveText = (text: string) => {
  writeLandingDraft(text);
  return saved(saveLandingDraft()).content;
};

describe('landing draft', () => {
  beforeEach(() => {
    localStorage.clear();
    forgetLandingDraft();
  });

  it.each([
    ['one blank line', 'One\n\nTwo', '<p>One</p><p></p><p>Two</p>'],
    ['several blank lines', 'One\n\n\nTwo', '<p>One</p><p></p><p></p><p>Two</p>'],
    ['a line of spaces', 'One\n   \nTwo', '<p>One</p><p></p><p>Two</p>'],
    ['a single line break', 'One\nTwo', '<p>One</p><p>Two</p>'],
    ['Windows line ends', 'One\r\n\r\nTwo', '<p>One</p><p></p><p>Two</p>'],
  ])('keeps %s', (_name, text, html) => {
    expect(saveText(text)).toBe(html);
  });

  it('drops blank lines before the first word and after the last', () => {
    expect(saveText('\n\nOne\n\n')).toBe('<p>One</p>');
  });

  it('escapes what looks like markup', () => {
    expect(saveText('<img src=x onerror=alert(1)> & co')).toBe('<p>&lt;img src=x onerror=alert(1)&gt; &amp; co</p>');
  });

  it('starts empty, and has nothing to save until there is a word', () => {
    expect(readLandingDraft()).toBe('');
    expect(isOwnDraft(' \n ')).toBe(false);
    writeLandingDraft(' \n ');
    expect(saveLandingDraft()).toBeNull();
    expect(localStorage.getItem(DEMO_STORAGE_KEY)).toBeNull();
  });
});
