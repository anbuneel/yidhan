import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

const css = readFileSync(resolve(__dirname, '../index.css'), 'utf8').replace(/\r\n/g, '\n');
const editor = readFileSync(resolve(__dirname, '../components/Editor.tsx'), 'utf8');

/** Every rule whose body reads var(--editor-measure), by selector. */
function selectorsReadingMeasure(): string[] {
  const selectors: string[] = [];
  for (const match of css.matchAll(/([^{}]+)\{([^}]*)\}/g)) {
    if (match[2].includes('var(--editor-measure)')) selectors.push(match[1].replace(/\/\*[\s\S]*?\*\//g, '').trim());
  }
  return selectors;
}

describe('page width CSS', () => {
  it('keeps the current 900px measure as the default token', () => {
    expect(css).toMatch(/--editor-measure: 900px;/);
    expect(css).not.toMatch(/data-editor-width="default"/);
  });

  it('only the wide choice raises the measure, and stops short of the sidebar rail', () => {
    expect(css).toMatch(/:root\[data-editor-width="wide"\] \{\s*--editor-measure: var\(--editor-measure-wide\);/);
    expect(css).toMatch(/@media \(min-width: 1100px\) \{\s*:root\[data-editor-width="wide"\] \{\s*--editor-measure: min\(var\(--editor-measure-wide\), calc\(100vw - 2 \* var\(--editor-rail-room\)\)\);/);
  });

  it('is read in CSS only by the sidebar rail, which sits in the margin it leaves', () => {
    expect(selectorsReadingMeasure()).toEqual(['.editor-sidebar']);
  });

  it('sizes the editor sheet, banner and footer from the token, with no fixed width left', () => {
    expect(editor).not.toMatch(/max-w-\[900px\]/);
    expect(editor.match(/max-w-\[var\(--editor-measure\)\]/g)).toHaveLength(3);
  });
});
