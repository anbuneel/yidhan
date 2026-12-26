#!/usr/bin/env npx tsx
/**
 * Theme generator. Writes the Light and Dark themes from src/themes/ into the
 * THEME-START/THEME-END block of src/index.css, the iOS app's Theme.generated.swift
 * (scripts/theme-swift.ts) and the Android app's theme files (scripts/theme-kotlin.ts).
 *
 * Usage:
 *   npm run theme:generate              # Update every generated theme file
 *   npm run theme:generate -- --preview # Print the CSS block without writing
 *   npm run theme:generate -- --check   # Exit 1 if any file differs; write nothing
 */

import * as fs from 'fs';
import * as path from 'path';
import { fileURLToPath } from 'url';
import { generateThemeBlock, THEME_BLOCK_PATTERN } from '../src/themes';
import { generateThemeAndroid } from './theme-kotlin';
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
const outputs: Record<string, string> = {
  'src/index.css': nextCss,
  [THEME_SWIFT_PATH]: generateThemeSwift(),
  ...generateThemeAndroid(),
};
const absolute = (file: string) => path.join(__dirname, '..', file);

if (process.argv.includes('--check')) {
  const stale = Object.entries(outputs)
    .filter(([file, next]) => !fs.existsSync(absolute(file)) || fs.readFileSync(absolute(file), 'utf-8') !== next)
    .map(([file]) => file);
  if (stale.length > 0) {
    console.error(`Out of date: ${stale.join(', ')}. Run npm run theme:generate.`);
    process.exit(1);
  }
  console.log('Theme files are up to date.');
  process.exit(0);
}

for (const [file, next] of Object.entries(outputs)) {
  fs.mkdirSync(path.dirname(absolute(file)), { recursive: true });
  fs.writeFileSync(absolute(file), next);
}
console.log(`Updated ${Object.keys(outputs).join(', ')} with the Light and Dark themes.`);
