import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, cleanup, fireEvent, waitFor, within } from '@testing-library/react';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { LandingPage } from './LandingPage';
import { SecurityPage } from './SecurityPage';
import { DEMO_STORAGE_KEY, STARTER_NOTES, type DemoState } from '../services/demoStarters';
import { forgetLandingDraft, SAMPLE_CIPHERTEXT, SAMPLE_TEXT } from '../services/landingDraft';

// No AuthContext mock: the public shell renders this page with no AuthProvider.

vi.mock('../hooks/useInstallPrompt', () => ({
  useInstallPrompt: () => ({ isInstallable: false, isInstalled: false, triggerInstall: vi.fn() }),
}));

function renderLanding() {
  const props = {
    onStartWriting: vi.fn(),
    onSignIn: vi.fn(),
    theme: 'dark' as const,
    onThemeToggle: vi.fn(),
    onDemoClick: vi.fn(),
    onDemoDraftClick: vi.fn(),
    onDemoNoteClick: vi.fn(),
    onSecurityClick: vi.fn(),
    onChangelogClick: vi.fn(),
    onRoadmapClick: vi.fn(),
    onCompareClick: vi.fn(),
    onPrivacyClick: vi.fn(),
    onTermsClick: vi.fn(),
    onSupportClick: vi.fn(),
  };
  const view = render(<LandingPage {...props} />);
  return { ...props, container: view.container };
}

const sampleLinks = () =>
  screen.getAllByRole('link').filter((link) => link.classList.contains('landing-sample'));

const note = () => screen.getByRole('textbox', { name: /your note/i }) as HTMLTextAreaElement;
const type = (value: string) => fireEvent.change(note(), { target: { value } });
const cipher = () => screen.getByRole('img', { name: /your note, encrypted/i });
const stored = (): DemoState | null => JSON.parse(localStorage.getItem(DEMO_STORAGE_KEY) ?? 'null');
const ownNotes = () =>
  (stored()?.notes ?? []).filter((n) => !STARTER_NOTES.some((starter) => starter.localId === n.localId));

describe('LandingPage', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    localStorage.clear();
    forgetLandingDraft();
  });

  describe('copy', () => {
    it('says what Yidhan is, and states encryption, offline and open source, on the first screen', () => {
      const { container } = renderLanding();

      expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent(/^Write anything\. We can’t read it\.$/);
      expect(container.querySelector('.landing-hero .landing-sub')).toHaveTextContent(
        'Yidhan is a notes app that encrypts your notes on your device before they sync. It works offline. It’s free and open source.'
      );
      expect(screen.getByText('You don’t need an account to try it.')).toBeInTheDocument();
    });

    it('makes no claim the security page cannot back, and no mood or forever promise', () => {
      renderLanding();
      expect(document.body).not.toHaveTextContent(/not even us|nobody else can read/i);
      expect(document.body).not.toHaveTextContent(/audited|independently reviewed/i);
      expect(document.body).not.toHaveTextContent(/quiet space|calm/i);
      expect(document.body).not.toHaveTextContent(/free forever|no paid/i);
    });

    it('lists what we can see beside what we cannot, and the recovery limit', () => {
      renderLanding();
      const section = screen.getByRole('heading', { name: /what we can and can’t see/i }).closest('section') as HTMLElement;
      const items = (name: string) =>
        within(within(section).getByRole('heading', { name }).parentElement!).getAllByRole('listitem').map((li) => li.textContent);

      expect(items('We can’t see')).toEqual(['Your notes', 'Their titles', 'Your passphrase']);
      expect(items('We can see')).toEqual([
        'Your email address',
        'When you write',
        'How many notes you have, and how long they are',
        'The names of your tags',
      ]);
      expect(section).toHaveTextContent(/if you lose both, we can’t get your notes back/i);
    });

    it('the security page still backs each thing the list says we can see', () => {
      render(<SecurityPage
        theme="dark"
        onThemeToggle={vi.fn()}
        onSignIn={vi.fn()}
        onLogoClick={vi.fn()}
        onChangelogClick={vi.fn()}
        onRoadmapClick={vi.fn()}
        onCompareClick={vi.fn()}
      />);

      for (const term of [/Timestamps\./, /Sizes\./, /Tag names\./, /Counts and structure\./, /Account details\./]) {
        expect(screen.getByText(term)).toBeInTheDocument();
      }
      expect(screen.getByText(/this has not had one yet/i)).toBeInTheDocument();
    });

    it('answers installing, sharing, export and cost', () => {
      const { container } = renderLanding();
      const facts = container.querySelector('.landing-facts') as HTMLElement;

      expect(facts).toHaveTextContent(/add to home screen/i);
      expect(facts).toHaveTextContent(/expires within 30 days, and you can stop sharing sooner/i);
      expect(facts).toHaveTextContent(/markdown or json/i);
      expect(facts).toHaveTextContent(/what’s free today stays free/i);
      expect(facts).toHaveTextContent(/one person makes yidhan/i);
      expect(facts).not.toHaveTextContent(/settings|revoke/i);
    });

    it('says practice notes are not encrypted until there is an account', () => {
      renderLanding();
      expect(screen.getByText(/stays in this browser, unencrypted, until you make an account/i)).toBeInTheDocument();
    });
  });

  describe('the sheet', () => {
    it('opens on the sample, and encrypts what is typed with a new result each time', async () => {
      renderLanding();
      expect(note()).toHaveValue(SAMPLE_TEXT);
      expect(cipher()).toHaveTextContent(SAMPLE_CIPHERTEXT);

      type('Hello');
      await waitFor(() => expect(cipher()).not.toHaveTextContent(SAMPLE_CIPHERTEXT));
      const first = cipher().textContent;
      expect(atob(first!)).not.toContain('Hello');

      type('Hello.');
      await waitFor(() => expect(cipher().textContent).not.toBe(first));
    });

    it('stores nothing until the visitor moves on', () => {
      renderLanding();
      type('Not yet');
      expect(stored()).toBeNull();
    });

    it('Keep writing saves the words, escaped, and opens that note', () => {
      const props = renderLanding();
      type('One <b>line</b> & more\n\nTwo');
      fireEvent.click(screen.getAllByRole('button', { name: 'Keep writing' })[0]);

      const [saved] = ownNotes();
      expect(saved.content).toBe('<p>One &lt;b&gt;line&lt;/b&gt; &amp; more</p><p>Two</p>');
      expect(props.onDemoNoteClick).toHaveBeenCalledExactlyOnceWith(saved.localId);
      expect(props.onDemoDraftClick).not.toHaveBeenCalled();
      expect(stored()!.notes).toHaveLength(STARTER_NOTES.length + 1);
    });

    it('Create an account saves the words before opening sign-up', () => {
      const props = renderLanding();
      type('Keep this');
      props.onStartWriting.mockImplementation(() => expect(ownNotes()).toHaveLength(1));
      fireEvent.click(screen.getAllByRole('button', { name: 'Create an account' })[0]);
      expect(props.onStartWriting).toHaveBeenCalledTimes(1);
    });

    it('saves nothing when the sample is untouched or the note is blank', () => {
      const props = renderLanding();
      fireEvent.click(screen.getAllByRole('button', { name: 'Create an account' })[0]);
      type('  \n ');
      fireEvent.click(screen.getAllByRole('button', { name: 'Try writing' })[0]);
      expect(props.onDemoDraftClick).toHaveBeenCalledTimes(1);
      expect(stored()).toBeNull();
    });

    it('keeps the words across a remount, and does not save them twice', () => {
      renderLanding();
      type('Still here');
      fireEvent.click(screen.getAllByRole('button', { name: 'Keep writing' })[0]);
      cleanup();

      renderLanding();
      expect(note()).toHaveValue('Still here');
      fireEvent.click(screen.getAllByRole('button', { name: 'Keep writing' })[0]);
      expect(ownNotes()).toHaveLength(1);
    });

    it('never overwrites a note edited since in the practice space', () => {
      renderLanding();
      type('First');
      fireEvent.click(screen.getAllByRole('button', { name: 'Keep writing' })[0]);
      const state = stored()!;
      state.notes[0].content = '<p>Edited in the practice space</p>';
      localStorage.setItem(DEMO_STORAGE_KEY, JSON.stringify(state));

      type('First, longer');
      fireEvent.click(screen.getAllByRole('button', { name: 'Keep writing' })[0]);
      expect(ownNotes().map((n) => n.content)).toEqual(['<p>First, longer</p>', '<p>Edited in the practice space</p>']);
    });

    it('leaves the practice notes a visitor already has alone', () => {
      const mine = { localId: 'demo-mine', title: 'Mine', content: '<p>A</p>', pinned: false, tagIds: [], createdAt: 1, updatedAt: 1 };
      localStorage.setItem(DEMO_STORAGE_KEY, JSON.stringify({ version: 1, notes: [mine], tags: [], metadata: { totalNotesCreated: 1 } }));
      renderLanding();
      type('New');
      fireEvent.click(screen.getAllByRole('button', { name: 'Keep writing' })[0]);
      expect(stored()!.notes).toHaveLength(2);
      expect(stored()!.notes[1]).toEqual(mine);
    });

    it.each([
      ['Keep writing', 'onDemoDraftClick'],
      ['Create an account', 'onStartWriting'],
    ] as const)('stops once and says so when storage is refused, then %s goes on', (name, handler) => {
      const props = renderLanding();
      type('No room');
      const setItem = vi.spyOn(localStorage, 'setItem').mockImplementation(() => { throw new Error('full'); });
      // The lower button: the note itself is off screen, so focus has to go to it.
      const button = () => screen.getAllByRole('button', { name }).at(-1)!;
      fireEvent.click(button());

      expect(props[handler]).not.toHaveBeenCalled();
      expect(screen.getByRole('alert')).toHaveTextContent(/can’t save your note\. copy it first/i);
      expect(note()).toHaveFocus();
      expect(note()).toHaveValue('No room');
      expect(note().selectionEnd! - note().selectionStart!).toBe('No room'.length);

      fireEvent.click(button());
      setItem.mockRestore();
      expect(props[handler]).toHaveBeenCalledTimes(1);
    });

    it('a second press saves when storage is back, and new words are warned about again', () => {
      const props = renderLanding();
      type('Try twice');
      const setItem = vi.spyOn(localStorage, 'setItem').mockImplementation(() => { throw new Error('full'); });
      fireEvent.click(screen.getAllByRole('button', { name: 'Create an account' })[0]);
      type('Try twice, longer');
      expect(screen.queryByRole('alert')).toBeNull();
      fireEvent.click(screen.getAllByRole('button', { name: 'Create an account' })[0]);
      expect(props.onStartWriting).not.toHaveBeenCalled();

      setItem.mockRestore();
      fireEvent.click(screen.getAllByRole('button', { name: 'Create an account' })[0]);
      expect(ownNotes().map((n) => n.content)).toEqual(['<p>Try twice, longer</p>']);
      expect(props.onStartWriting).toHaveBeenCalledTimes(1);
    });

    it('does not warn over an untouched sample, whatever storage does', () => {
      const props = renderLanding();
      const setItem = vi.spyOn(localStorage, 'setItem').mockImplementation(() => { throw new Error('full'); });
      fireEvent.click(screen.getAllByRole('button', { name: 'Create an account' })[0]);
      setItem.mockRestore();
      expect(props.onStartWriting).toHaveBeenCalledTimes(1);
      expect(screen.queryByRole('alert')).toBeNull();
    });

    it('stops over a damaged practice space too, and leaves it as it was', () => {
      const props = renderLanding();
      localStorage.setItem(DEMO_STORAGE_KEY, '{"version":1,"notes":[]}');
      type('Keep me');
      fireEvent.click(screen.getAllByRole('button', { name: 'Keep writing' })[0]);
      expect(props.onDemoDraftClick).not.toHaveBeenCalled();
      expect(screen.getByRole('alert')).toBeInTheDocument();
      expect(localStorage.getItem(DEMO_STORAGE_KEY)).toBe('{"version":1,"notes":[]}');
    });

    it('never shows the sample’s ciphertext beside other words when encryption fails', async () => {
      renderLanding();
      const encrypt = vi.spyOn(crypto.subtle, 'encrypt').mockRejectedValue(new Error('no crypto'));
      type('Mine');
      await waitFor(() => expect(screen.queryByRole('img', { name: /your note, encrypted/i })).toBeNull());
      expect(document.body).not.toHaveTextContent(SAMPLE_CIPHERTEXT);
      encrypt.mockRestore();
    });

    it('signing in forgets the words', () => {
      renderLanding();
      type('Private');
      cleanup();
      forgetLandingDraft();
      renderLanding();
      expect(note()).toHaveValue(SAMPLE_TEXT);
    });
  });

  describe('links', () => {
    it('both Try writing buttons open a blank draft', () => {
      const props = renderLanding();
      const buttons = screen.getAllByRole('button', { name: /^try writing$/i });
      expect(buttons).toHaveLength(2);
      buttons.forEach((button) => fireEvent.click(button));
      expect(props.onDemoDraftClick).toHaveBeenCalledTimes(2);
      expect(props.onStartWriting).not.toHaveBeenCalled();
    });

    it('each card shows a starter in full and opens it on a plain click only', () => {
      const props = renderLanding();
      const cards = sampleLinks();
      expect(cards.map((card) => card.getAttribute('href'))).toEqual(STARTER_NOTES.map((n) => `/demo/n/${n.localId}`));
      cards.forEach((card, i) => {
        expect(card).not.toHaveAttribute('aria-label');
        expect(card).toHaveAccessibleName(expect.stringContaining(STARTER_NOTES[i].title));
        expect(card.textContent).not.toMatch(/[<>]/);
      });

      fireEvent.click(cards[0], { metaKey: true });
      expect(props.onDemoNoteClick).not.toHaveBeenCalled();
      cards.forEach((card) => fireEvent.click(card));
      expect(props.onDemoNoteClick.mock.calls.map((c) => c[0])).toEqual(STARTER_NOTES.map((n) => n.localId));
    });

    it('routes a plain click on the practice space link in-app but leaves a modified click to the browser', () => {
      const props = renderLanding();
      const link = screen.getByRole('link', { name: /see all the notes/i });
      expect(link).toHaveAttribute('href', '/demo');
      fireEvent.click(link, { metaKey: true });
      expect(props.onDemoClick).not.toHaveBeenCalled();
      fireEvent.click(link);
      expect(props.onDemoClick).toHaveBeenCalledTimes(1);
    });

    it('both encryption links reach the security page, on a plain click only', () => {
      const props = renderLanding();
      const links = [/encrypts your notes on your device/i, /how encryption works/i].map((name) => screen.getByRole('link', { name }));
      links.forEach((link) => expect(link).toHaveAttribute('href', '/security'));
      fireEvent.click(links[0], { ctrlKey: true });
      expect(props.onSecurityClick).not.toHaveBeenCalled();
      links.forEach((link) => fireEvent.click(link));
      expect(props.onSecurityClick).toHaveBeenCalledTimes(2);
    });

    it('the open-source link points to the licence, not just the repository', () => {
      renderLanding();
      expect(screen.getByRole('link', { name: /free and open source/i })).toHaveAttribute(
        'href',
        'https://github.com/anbuneel/yidhan/blob/main/LICENSE'
      );
    });

    it('the header sign-in reaches sign-in, not sign-up', () => {
      const props = renderLanding();
      fireEvent.click(screen.getByRole('button', { name: /^sign in$/i }));
      expect(props.onSignIn).toHaveBeenCalledTimes(1);
      expect(props.onStartWriting).not.toHaveBeenCalled();
    });
  });

  it('the index.html shell carries the same first screen as the page', () => {
    const html = readFileSync(resolve(__dirname, '../../index.html'), 'utf8');
    const shell = new DOMParser().parseFromString(html, 'text/html').querySelector('.boot-hero')!;
    const { container } = renderLanding();
    const page = container.querySelector('.landing-hero')!;
    const text = (root: Element, selector: string) =>
      [...root.querySelectorAll(selector)].map((el) => el.textContent!.replace(/\s+/g, ' ').trim());

    expect(text(shell, 'h1')).toEqual(text(page, 'h1'));
    expect(text(shell, '.boot-label')).toEqual(text(page, '.landing-half-label'));
    expect(shell.querySelector('.boot-note')!.textContent).toBe(SAMPLE_TEXT);
    expect(shell.querySelector('.boot-cipher')!.textContent).toBe(SAMPLE_CIPHERTEXT);
    expect(text(shell, '.boot-sub')).toEqual(text(page, '.landing-sub'));
    expect(text(shell, '.boot-micro')).toEqual(text(page, '.landing-micro'));
    expect(text(shell, '.boot-cta, .boot-signup')).toEqual(text(page, '.landing-actions button'));
    const links = (root: Element, selector: string) => [...root.querySelectorAll(selector)].map((a) => a.getAttribute('href'));
    expect(links(shell, '.boot-sub a')).toEqual(links(page, '.landing-sub a'));
    expect(html).toContain('og-image.png?v=6');
  });
});
