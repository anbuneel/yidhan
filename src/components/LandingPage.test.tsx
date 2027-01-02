import { describe, it, expect, vi, beforeEach } from 'vitest';
import { act, render, screen, cleanup, fireEvent } from '@testing-library/react';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { LandingPage } from './LandingPage';
import { SecurityPage } from './SecurityPage';
import { DEMO_STORAGE_KEY, STARTER_NOTES, type DemoState } from '../services/demoStarters';
import { forgetLandingDraft, SAMPLE_TEXT } from '../services/landingDraft';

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

const note = () => screen.getByRole('textbox', { name: /your note/i });
const type = (value: string) => {
  fireEvent.focus(note());
  note().textContent = value;
  fireEvent.input(note());
};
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
    it('says what Yidhan is on the first screen', () => {
      const { container } = renderLanding();
      expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent(/^Start with a sentence\.$/);
      expect(container.querySelector('.landing-offer .landing-sub')).toHaveTextContent(
        'Yidhan is a writing app for notes, drafts and letters. It works offline, and your notes are the same on every device.'
      );
    });

    it('makes no claim the security page cannot back, and no mood or forever promise', () => {
      renderLanding();
      expect(document.body).not.toHaveTextContent(/not even us|nobody else can read/i);
      expect(document.body).not.toHaveTextContent(/audited|independently reviewed/i);
      expect(document.body).not.toHaveTextContent(/quiet space|calm/i);
      expect(document.body).not.toHaveTextContent(/free forever|no paid/i);
      // Signing up asks for a passphrase, so there is something to set up.
      expect(document.body).not.toHaveTextContent(/nothing to set up/i);
    });

    it('states encryption, offline, export, cost and the passphrase limit as facts', () => {
      renderLanding();
      const facts = screen.getByRole('region', { name: 'About Yidhan' });
      expect(facts).toHaveTextContent(/encrypted on your device before they sync, so we can’t read them/i);
      expect(facts).toHaveTextContent(/passphrase opens them\. If you lose it, we can’t get them back/i);
      expect(facts).toHaveTextContent(/save on your device first, and sync when you’re back online/i);
      expect(facts).toHaveTextContent(/markdown or json/i);
      expect(facts).toHaveTextContent(/free and open source, with no ads\. One person makes it/i);
    });

    it('says practice notes are not encrypted until there is an account, once there is a note', () => {
      renderLanding();
      const disclosure = /stays in this browser, unencrypted, until you make an account/i;
      expect(screen.queryByText(disclosure)).toBeNull();
      type('Mine');
      expect(screen.getByText(disclosure)).toBeInTheDocument();
      expect(screen.getByRole('heading', { name: 'Keep this one.' })).toBeInTheDocument();
    });

    it('the security page still says what we can see, which this page no longer lists', () => {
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
  });

  describe('the note', () => {
    it('shows an example, opens a blank page on focus, and brings the example back if nothing is written', () => {
      renderLanding();
      expect(note()).toHaveTextContent(SAMPLE_TEXT);
      fireEvent.focus(note());
      expect(note()).toBeEmptyDOMElement();
      fireEvent.blur(note());
      expect(note()).toHaveTextContent(SAMPLE_TEXT);
    });

    it('keeps the words on focus and blur once there are some', () => {
      renderLanding();
      type('Mine');
      fireEvent.blur(note());
      fireEvent.focus(note());
      expect(note()).toHaveTextContent(/^Mine$/);
    });

    it('carries the words to the card at the end of the page', () => {
      const { container } = renderLanding();
      expect(container.querySelector('.landing-kept')).toHaveTextContent(SAMPLE_TEXT);
      type('My grandmother kept every letter.');
      expect(container.querySelector('.landing-kept p')).toHaveTextContent(/^My grandmother kept every letter\.$/);
    });

    it('a letter key on the first screen puts the caret in the note', () => {
      renderLanding();
      fireEvent.keyDown(document.body, { key: 'a' });
      expect(note()).toHaveFocus();
    });

    it.each([
      ['a shortcut', { key: 'a', metaKey: true }],
      ['Space, which scrolls', { key: ' ' }],
      ['an arrow', { key: 'ArrowDown' }],
      ['the quick-find key', { key: '/' }],
      ['a key an input method is composing', { key: 'a', isComposing: true }],
    ])('leaves the note alone for %s', (_name, init) => {
      renderLanding();
      fireEvent.keyDown(document.body, init);
      expect(note()).not.toHaveFocus();
    });

    it('takes no keys from behind a dialog, from another control, or further down the page', () => {
      renderLanding();
      const dialog = document.body.appendChild(document.createElement('div'));
      dialog.setAttribute('role', 'dialog');
      fireEvent.keyDown(document.body, { key: 'a' });
      expect(note()).not.toHaveFocus();
      dialog.remove();

      const signIn = screen.getByRole('button', { name: /^sign in$/i });
      signIn.focus();
      fireEvent.keyDown(signIn, { key: 'a' });
      expect(signIn).toHaveFocus();
      signIn.blur();

      const scrollY = vi.spyOn(window, 'scrollY', 'get').mockReturnValue(900);
      fireEvent.keyDown(document.body, { key: 'a' });
      expect(note()).not.toHaveFocus();
      scrollY.mockRestore();
    });

    it('stops listening for keys once the page is gone', () => {
      renderLanding();
      cleanup();
      expect(() => fireEvent.keyDown(document.body, { key: 'a' })).not.toThrow();
    });

    it('steps the rest of the page back while someone writes, then brings it back', () => {
      vi.useFakeTimers();
      const { container } = renderLanding();
      type('Mine');
      expect(container.querySelector('.landing-canvas')).toHaveClass('landing-writing');
      act(() => vi.advanceTimersByTime(1700));
      expect(container.querySelector('.landing-canvas')).not.toHaveClass('landing-writing');
      vi.useRealTimers();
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
      expect(saved.content).toBe('<p>One &lt;b&gt;line&lt;/b&gt; &amp; more</p><p></p><p>Two</p>');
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
      expect(note()).toHaveTextContent(/^Still here$/);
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
      expect(note()).toHaveTextContent(/^No room$/);
      expect(window.getSelection()!.toString()).toBe('No room');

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

    it('signing in forgets the words', () => {
      renderLanding();
      type('Private');
      cleanup();
      forgetLandingDraft();
      renderLanding();
      expect(note()).toHaveTextContent(SAMPLE_TEXT);
    });
  });

  describe('links', () => {
    it('Try writing and the editor link open a blank draft', () => {
      const props = renderLanding();
      fireEvent.click(screen.getByRole('button', { name: /^try writing$/i }));
      const link = screen.getByRole('link', { name: 'open the editor' });
      expect(link).toHaveAttribute('href', '/demo/new');
      fireEvent.click(link, { metaKey: true });
      expect(props.onDemoDraftClick).toHaveBeenCalledTimes(1);
      fireEvent.click(link);
      expect(props.onDemoDraftClick).toHaveBeenCalledTimes(2);
      expect(props.onStartWriting).not.toHaveBeenCalled();
    });

    it('the editor link takes the visitor’s words along', () => {
      const props = renderLanding();
      type('Take me');
      fireEvent.click(screen.getByRole('link', { name: 'keep writing in the editor' }));
      expect(props.onDemoNoteClick).toHaveBeenCalledExactlyOnceWith(ownNotes()[0].localId);
    });

    it('the encryption link reaches the security page, on a plain click only', () => {
      const props = renderLanding();
      const link = screen.getByRole('link', { name: /encrypted on your device/i });
      expect(link).toHaveAttribute('href', '/security');
      fireEvent.click(link, { ctrlKey: true });
      expect(props.onSecurityClick).not.toHaveBeenCalled();
      fireEvent.click(link);
      expect(props.onSecurityClick).toHaveBeenCalledTimes(1);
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
    const page = container.querySelector('.landing-sheet')!;
    const text = (root: Element, selector: string) =>
      [...root.querySelectorAll(selector)].map((el) => el.textContent!.replace(/\s+/g, ' ').trim());

    expect(text(shell, 'h1')).toEqual(text(page, 'h1'));
    expect(shell.querySelector('.boot-note')!.textContent).toBe(SAMPLE_TEXT);
    expect(text(shell, '.boot-sub')).toEqual(text(page, '.landing-sub'));
    expect(text(shell, '.boot-micro')).toEqual(text(page, '.landing-micro'));
    expect(text(shell, '.boot-cta')).toEqual(text(page, '.landing-actions button'));
    expect(shell.querySelector('a')!.getAttribute('href')).toBe(page.querySelector('a')!.getAttribute('href'));
    expect(html).toContain('og-image.png?v=6');
  });
});
