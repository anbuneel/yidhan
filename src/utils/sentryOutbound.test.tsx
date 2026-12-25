/**
 * What a report holds when it leaves the browser. Real Sentry, started with the app's own
 * options; only the network is fake. `sentryClient.test.ts` covers the scrubbers alone.
 */
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { addBreadcrumb, captureException, flush, getIsolationScope } from '@sentry/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { createMockNote } from '../test/factories';
import { NoteCard } from '../components/NoteCard';
import { NoteRow } from '../components/NoteRow';
import { startSentry } from './sentryClient';

const config = {
  dsn: 'https://00000000000000000000000000000000@placeholder.example/0',
  environment: 'test',
};

// Silenced once, before Sentry starts, and not with a spy. Sentry wraps whatever
// console.warn is at its first start, so putting a spy in or taking one out later would
// remove that wrapper and hide a leak.
console.warn = () => {};

const bodies: string[] = [];
const fakeFetch = vi.fn(async (_url: unknown, request?: RequestInit) => {
  const body = request?.body;
  bodies.push(typeof body === 'string' ? body : new TextDecoder().decode(body as Uint8Array));
  return new Response('', { status: 200 });
});

/** Report an unrelated error and return everything that was sent. */
async function sendReport(): Promise<string> {
  captureException(new Error('later, unrelated error'));
  await flush(2000);
  const sent = bodies.join('\n');
  // Without this, a report that was never sent would pass every check below.
  expect(sent).toContain('later, unrelated error');
  return sent;
}

beforeEach(() => {
  bodies.length = 0;
  vi.stubGlobal('fetch', fakeFetch);
  getIsolationScope().clearBreadcrumbs();
  startSentry(config);
});

describe('an error report after using the library', () => {
  const surfaces = [
    ['card', NoteCard],
    ['row', NoteRow],
  ] as const;

  for (const [surface, Component] of surfaces) {
    const renderNote = (note: Parameters<typeof createMockNote>[0]) =>
      render(
        <Component note={createMockNote(note)} onClick={vi.fn()} onDelete={vi.fn()} onTogglePin={vi.fn()} />
      );

    it(`holds no note title after a ${surface} is clicked open`, async () => {
      renderNote({ title: 'Zsecret title' });
      await userEvent.setup({ delay: null }).click(screen.getByRole('button', { name: /^Open note/ }));
      expect(await sendReport()).not.toContain('Zsecret');
    });

    it(`holds no body text after an untitled ${surface} is opened`, async () => {
      renderNote({ title: '', content: '<p>Zsecret first line</p>' });
      await userEvent.setup({ delay: null }).click(screen.getByRole('button', { name: /^Open note/ }));
      expect(await sendReport()).not.toContain('Zsecret');
    });

    it(`holds no note title after a ${surface} is opened from the keyboard`, async () => {
      renderNote({ title: 'Zsecret title' });
      screen.getByRole('button', { name: /^Open note/ }).focus();
      await userEvent.setup({ delay: null }).keyboard('a{Enter}');
      expect(await sendReport()).not.toContain('Zsecret');
    });
  }
});

describe('an error report after a console message', () => {
  it('holds none of the logged values', async () => {
    console.warn('Sync error:', { details: 'Key (name)=(Zsecret tag) already exists.' });
    expect(await sendReport()).not.toContain('Zsecret');
  });
});

describe('the breadcrumbs that stay', () => {
  it('still sends route changes and the app’s own reliability breadcrumbs', async () => {
    window.history.pushState({}, '', '/privacy');
    addBreadcrumb({ category: 'reliability.sync', message: 'Realtime change could not be persisted locally' });
    const sent = await sendReport();
    window.history.pushState({}, '', '/');
    expect(sent).toContain('"category":"navigation"');
    expect(sent).toContain('Realtime change could not be persisted locally');
  });
});
