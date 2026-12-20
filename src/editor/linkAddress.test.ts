import { describe, expect, it } from 'vitest';
import { LINK_ADDRESS_ERROR, parseLinkAddress } from './linkAddress';

// The iOS Link sheet replays these rules from the corpus vectors (`linkAddresses` in
// web-note-html.json); this pins the few that matter most here.
describe('parseLinkAddress', () => {
  it('stores the parsed address, not the raw input', () => {
    expect(parseLinkAddress('  HTTPS://Example.COM:443/a b  ')).toBe('https://example.com/a%20b');
    expect(parseLinkAddress('mailto:someone@example.com')).toBe('mailto:someone@example.com');
    expect(parseLinkAddress('tel:+1 555 1234')).toBe('tel:+1 555 1234');
  });

  it('refuses what the popover refuses', () => {
    for (const input of ['', 'example.com', 'javascript:alert(1)', 'data:text/html,x', 'ftp://example.com/', '/relative']) {
      expect(parseLinkAddress(input)).toBeNull();
    }
  });

  it('says the same words as the iOS sheet', () => {
    expect(LINK_ADDRESS_ERROR).toBe('Enter a full web address, email link, or phone link.');
  });
});
