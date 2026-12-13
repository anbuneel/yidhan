#!/usr/bin/env npx tsx
/**
 * Theme generator. Writes the Light and Dark themes from src/themes/ into the
 * THEME-START/THEME-END block of src/index.css, and into the iOS app's
 * Theme.generated.swift (scripts/theme-swift.ts).
 *
 * Usage:
 *   npm run theme:generate              # Update index.css and Theme.generated.swift
 *   npm run theme:generate -- --preview # Print the CSS block without writing
 *   npm run theme:generate -- --check   # Exit 1 if either file differs; write nothing
 */

import * as fs from 'fs';
import * as path from 'path';
import { fileURLToPath } from 'url';
import { generateThemeBlock, THEME_BLOCK_PATTERN } from '../src/themes';
import { generateThemeSwift, THEME_SWIFT_PATH } from './theme-swift';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const block = generateThemeBlock();

if (process.argv.includes('--preview')) {
  console.log(block);
  process.exit(0);
}

const indexCssPath = path.join(__dirname, '../src/index.css');
const indexCss = fs.readFileSync(indexCssPath, 'utf-8');

if (!THEME_BLOCK_PATTERN.test(indexCss)) {
  console.error('Could not find the /* THEME-START */ ... /* THEME-END */ block in src/index.css.');
  process.exit(1);
}

// A function, so `$` sequences in the CSS are never read as replacement patterns.
const nextCss = indexCss.replace(THEME_BLOCK_PATTERN, () => block);
const swiftPath = path.join(__dirname, '..', THEME_SWIFT_PATH);
const nextSwift = generateThemeSwift();

if (process.argv.includes('--check')) {
  const currentSwift = fs.existsSync(swiftPath) ? fs.readFileSync(swiftPath, 'utf-8') : '';
  const stale = [
    nextCss !== indexCss && 'src/index.css',
    nextSwift !== currentSwift && THEME_SWIFT_PATH,
  ].filter(Boolean);
  if (stale.length > 0) {
    console.error(`Out of date: ${stale.join(', ')}. Run npm run theme:generate.`);
    process.exit(1);
  }
  console.log('Theme files are up to date.');
  process.exit(0);
}

fs.writeFileSync(indexCssPath, nextCss);
fs.mkdirSync(path.dirname(swiftPath), { recursive: true });
fs.writeFileSync(swiftPath, nextSwift);
console.log(`Updated src/index.css and ${THEME_SWIFT_PATH} with the Light and Dark themes.`);
