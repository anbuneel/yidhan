import { readFileSync } from 'node:fs';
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
