import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// The Android app keeps the login session, and the vault keys when "Remember this
// browser" is on, in the WebView's storage. The unlock screen and the privacy page say
// they stay on the device, so Android must not copy the app's files to a Google backup
// or to a new phone. `allowBackup="false"` alone is not enough: from Android 12, some
// phones still copy files between devices unless the extraction rules say no.
const MAIN = resolve(process.cwd(), 'android/app/src/main');
const DOMAINS = [
  'root', 'file', 'database', 'sharedpref', 'external',
  'device_root', 'device_file', 'device_database', 'device_sharedpref',
];

describe('Android backup policy', () => {
  const parse = (path: string) => new DOMParser().parseFromString(readFileSync(resolve(MAIN, path), 'utf8'), 'text/xml');

  it('turns backup off and names the extraction rules', () => {
    const application = parse('AndroidManifest.xml').querySelector('application');
    expect(application?.getAttribute('android:allowBackup')).toBe('false');
    expect(application?.getAttribute('android:dataExtractionRules')).toBe('@xml/data_extraction_rules');
  });

  it.each(['cloud-backup', 'device-transfer'])('leaves every file out of %s', (section) => {
    const rules = parse('res/xml/data_extraction_rules.xml').querySelector(`data-extraction-rules > ${section}`);
    expect(rules?.querySelectorAll('include')).toHaveLength(0);
    const excluded = [...(rules?.querySelectorAll('exclude') ?? [])].map((rule) => [rule.getAttribute('domain'), rule.getAttribute('path')]);
    expect(excluded).toEqual(DOMAINS.map((domain) => [domain, '.']));
  });
});
