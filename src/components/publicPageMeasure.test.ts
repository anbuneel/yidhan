import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// The public pages capped at 800px, about 100–120 characters a line. Body text now
// caps at about 65–72 characters. `ch` is the width of "0", and Piazzolla's average
// letter (spaces included) is 0.66 of that: measured in Chrome at 1280px on the
// privacy, terms, security and support pages, which gave 0.653 to 0.665. 48ch, the
// cap under the previous serif, held 72 to 75 Piazzolla characters; 45ch holds 67 to
// 71. The 5rem is the container's own side padding.
const PAGES = ['PrivacyPage', 'TermsPage', 'SupportPage', 'SecurityPage', 'ChangelogPage', 'RoadmapPage'];

describe.each(PAGES)('%s line length', (page) => {
  const source = readFileSync(resolve(__dirname, `${page}.tsx`), 'utf8');

  it('caps the content column at a ch measure that holds 65–72 Piazzolla characters', () => {
    const match = /className="max-w-\[calc\((\d+)ch\+5rem\)\][^"]*px-6 sm:px-10[^"]*"\s+data-measure="public-page"/.exec(source);
    expect(match, 'measured content column').not.toBeNull();
    const ch = Number(match![1]);
    // 0.66ch is Piazzolla's average character at body size, measured in the browser.
    expect(ch / 0.66).toBeGreaterThanOrEqual(65);
    expect(ch / 0.66).toBeLessThanOrEqual(72);
  });

  it('no longer uses the 800px cap', () => {
    expect(source).not.toContain('max-w-[800px]');
  });
});
