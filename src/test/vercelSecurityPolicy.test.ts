import { existsSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { describe, expect, it } from 'vitest';

// The policy is the browser's gate for every connection the app opens. Supabase
// Realtime is a WebSocket, and a browser does not let `https://host` cover `wss://host`
// on a page served from another origin: without the `wss:` source the socket is refused
// before it starts and live updates never arrive, with no visible error.
describe('vercel.json content security policy', () => {
  const vercel = JSON.parse(readFileSync(resolve(process.cwd(), 'vercel.json'), 'utf8')) as {
    headers: { source: string; headers: { key: string; value: string }[] }[];
  };
  const policies = vercel.headers
    .flatMap((entry) => entry.headers)
    .filter((header) => header.key.toLowerCase() === 'content-security-policy')
    .map((header) => header.value);
  const connectSources = (policy: string) =>
    (policy.split(';').map((part) => part.trim()).find((part) => part.startsWith('connect-src ')) ?? '').split(/\s+/).slice(1);

  it('is set', () => {
    expect(policies.length).toBeGreaterThan(0);
  });

  it('lets the app reach Supabase over both HTTPS and the realtime WebSocket', () => {
    for (const policy of policies) {
      expect(connectSources(policy)).toContain('https://*.supabase.co');
      expect(connectSources(policy)).toContain('wss://*.supabase.co');
    }
  });

  it('opens no connection to any host', () => {
    for (const policy of policies) {
      for (const source of connectSources(policy)) expect(['*', 'https:', 'wss:', 'ws:', 'http:']).not.toContain(source);
    }
  });
});

// Vite writes content-hashed files into /assets/, so browsers and the CDN can cache
// them for a year without revalidating. HTML, /sw.js, /boot.js and /s/* stay outside
// that rule so deploys and shared links never serve stale or cached private content.
describe('vercel.json cache headers', () => {
  const vercel = JSON.parse(readFileSync(resolve(process.cwd(), 'vercel.json'), 'utf8')) as {
    headers: { source: string; headers: { key: string; value: string }[] }[];
  };
  const headerValue = (source: string, key: string) =>
    vercel.headers
      .find((entry) => entry.source === source)
      ?.headers.find((header) => header.key.toLowerCase() === key.toLowerCase())?.value;

  it('marks Vite content-hashed /assets/* files as immutable for one year', () => {
    expect(headerValue('/assets/(.*)', 'Cache-Control')).toBe('public, max-age=31536000, immutable');
  });

  it('keeps public/assets absent so unhashed files cannot inherit immutable caching', () => {
    expect(existsSync(resolve(process.cwd(), 'public/assets'))).toBe(false);
  });

  it('keeps shared note routes uncached', () => {
    expect(headerValue('/s/(.*)', 'Cache-Control')).toBe('no-store, private');
    expect(headerValue('/s/(.*)', 'Surrogate-Control')).toBe('no-store');
  });

  it('leaves the catch-all rule without Cache-Control so HTML, sw.js and boot.js revalidate', () => {
    expect(headerValue('/(.*)', 'Cache-Control')).toBeUndefined();
  });

  it.each(['/', '/index.html', '/sw.js', '/boot.js', '/s/token', '/assets', '/assets-other/file.js'])(
    'does not apply the /assets/(.*) rule to %s',
    (path) => {
      const assetsRule = vercel.headers.find((entry) => entry.source === '/assets/(.*)');
      expect(assetsRule).toBeDefined();
      expect(new RegExp(`^${assetsRule!.source}$`).test(path)).toBe(false);
    }
  );
});

// A built file from an earlier deploy is gone. Answering its address with the app's page
// makes Safari report a wrong file type, not a missing file.
describe('vercel.json rewrites', () => {
  const { rewrites } = JSON.parse(readFileSync(resolve(process.cwd(), 'vercel.json'), 'utf8')) as {
    rewrites: { source: string; destination: string }[];
  };
  const catchAll = new RegExp(`^${rewrites[rewrites.length - 1].source}$`);

  it.each(['/assets/App-abc123.js', '/assets/AppShell-abc123.css'])('leaves a missing %s missing', (path) => {
    expect(catchAll.test(path)).toBe(false);
  });

  it.each(['/', '/n/abc', '/faded', '/demo/new', '/assets', '/assetsnote', '/n/assets/x', '/nowhere'])('serves the app at %s', (path) => {
    expect(catchAll.test(path)).toBe(true);
  });
});
