/**
 * Replace half an emoji (an unpaired surrogate) with U+FFFD, the character a screen already
 * shows for it. The iPhone and Android apps cannot open a note that holds one. The length
 * stays the same, and a whole emoji is not touched: with the `u` flag it is one character.
 */
export function wellFormed(text: string): string {
  return text.replace(/[\uD800-\uDFFF]/gu, '\uFFFD');
}
