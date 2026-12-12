import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, fireEvent, within } from '@testing-library/react';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { LandingPage } from './LandingPage';
import { SecurityPage } from './SecurityPage';
import { HERO_STARTER_NOTE_ID, STARTER_NOTES } from '../services/demoStarters';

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
    onPrivacyClick: vi.fn(),
    onTermsClick: vi.fn(),
    onSupportClick: vi.fn(),
  };
  const view = render(<LandingPage {...props} />);
  return { ...props, container: view.container };
}

const sampleLinks = () =>
  screen.getAllByRole('link').filter((link) => link.classList.contains('landing-sample'));

describe('LandingPage', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('leads with private writing, and states encryption, offline and open source on the first screen', () => {
    const { container } = renderLanding();

    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent(/^A calm, private place to write\.$/);
    const sub = container.querySelector('.landing-sub') as HTMLElement;
    expect(sub).toHaveTextContent(
      'Notes are encrypted on your device before they sync. Works offline. Free and open source.'
    );
    expect(screen.getByText(/free to use\. no account needed to try\./i)).toBeInTheDocument();
  });

  it('keeps the passphrase, recovery key and visible metadata out of the hero', () => {
    const { container } = renderLanding();

    const hero = container.querySelector('.landing-intro') as HTMLElement;
    expect(hero).not.toHaveTextContent(/passphrase|recovery key|tag names/i);
  });

  it('never uses retired mood phrases or free-forever promises', () => {
    renderLanding();

    expect(document.body).not.toHaveTextContent(/quiet space|calm space/i);
    expect(document.body).not.toHaveTextContent(/free forever/i);
  });

  it('the privacy section states what stays visible and the recovery limit, not an absolute', () => {
    renderLanding();

    const section = screen.getByRole('heading', { name: /your writing is private/i }).closest('section') as HTMLElement;
    expect(section).toHaveTextContent(/encrypted on your device before they sync/i);
    expect(section).toHaveTextContent(/dates, note sizes and tag names are not encrypted/i);
    expect(section).toHaveTextContent(/choose a passphrase and get a recovery key/i);
    expect(section).toHaveTextContent(/if you lose both, we can’t get your notes back/i);
    // No claim the security page cannot back: nothing absolute, nothing about audits.
    expect(document.body).not.toHaveTextContent(/not even us/i);
    expect(document.body).not.toHaveTextContent(/nobody else can read/i);
    expect(document.body).not.toHaveTextContent(/audited|independently reviewed/i);
  });

  it('the privacy section links to the security page, in-app on a plain click only', () => {
    const props = renderLanding();
    const link = screen.getByRole('link', { name: /how encryption works/i });
    expect(link).toHaveAttribute('href', '/security');

    fireEvent.click(link, { ctrlKey: true });
    expect(props.onSecurityClick).not.toHaveBeenCalled();

    fireEvent.click(link);
    expect(props.onSecurityClick).toHaveBeenCalledTimes(1);
  });

  it('the security page still backs each thing the privacy section says stays visible', () => {
    render(<SecurityPage
      theme="dark"
      onThemeToggle={vi.fn()}
      onSignIn={vi.fn()}
      onLogoClick={vi.fn()}
      onChangelogClick={vi.fn()}
      onRoadmapClick={vi.fn()}
    />);

    expect(screen.getByText(/what is protected, what is visible, and what we have not solved yet/i)).toBeInTheDocument();
    expect(screen.getByText(/Timestamps\./)).toBeInTheDocument();
    expect(screen.getByText(/Sizes\./)).toBeInTheDocument();
    expect(screen.getByText(/Tag names\./)).toBeInTheDocument();
    expect(screen.getByText(/this has not had one yet/i)).toBeInTheDocument();
  });

  it('holds the draft, samples, hidden-features overview, privacy, FAQ and closing action in one sheet', () => {
    const { container } = renderLanding();

    const sheets = container.querySelectorAll('.landing-sheet');
    expect(sheets).toHaveLength(1);
    const sheet = sheets[0] as HTMLElement;
    expect(sheet.querySelector('.landing-manuscript-title')).toHaveTextContent('Opening draft');
    expect(within(sheet).getByRole('heading', { name: /see what writing looks like/i })).toBeInTheDocument();
    expect(within(sheet).getByRole('heading', { name: /what stays out of the way/i })).toBeInTheDocument();
    expect(within(sheet).getByRole('heading', { name: /your writing is private/i })).toBeInTheDocument();
    expect(within(sheet).getByRole('heading', { name: /common questions/i })).toBeInTheDocument();
    expect(within(sheet).getByText('Start with one note.')).toBeInTheDocument();
    // The hero stays on the page, outside the sheet.
    expect(sheet.querySelector('.landing-headline')).toBeNull();
    // No editor toolbar picture, no note cards and no ornament dots in the sheet.
    expect(sheet.querySelector('.landing-manuscript-toolbar, .note-card')).toBeNull();
    expect(sheet).not.toHaveTextContent(/· · ·|•/);
  });

  it('covers chapters, search, Share as Letter, and phone and offline use in the overview section', () => {
    renderLanding();
    const section = screen.getByRole('heading', { name: /what stays out of the way/i }).closest('section') as HTMLElement;

    expect(within(section).getByText('Chapters')).toBeInTheDocument();
    expect(within(section).getByText('Search')).toBeInTheDocument();
    expect(within(section).getByText('Share as Letter')).toBeInTheDocument();
    expect(within(section).getByText('Phone and offline')).toBeInTheDocument();
    expect(section).toHaveTextContent(/expires within 30 days/i);
    expect(section).toHaveTextContent(/link fragment/i);
    // The share dialog says "Stop sharing"; the landing copy uses the same words.
    expect(section).toHaveTextContent(/you can stop sharing at any time/i);
    expect(section).not.toHaveTextContent(/revoke/i);
  });

  it('answers the four FAQ questions: browsers/installing, free/funding, importing, and recovery', () => {
    renderLanding();
    const section = screen.getByRole('heading', { name: /common questions/i }).closest('section') as HTMLElement;

    expect(within(section).getByText(/which browsers work, and can i install it\?/i)).toBeInTheDocument();
    expect(section).toHaveTextContent(/most browsers/i);
    expect(section).toHaveTextContent(/add to home screen/i);
    expect(section).not.toHaveTextContent(/firefox/i);

    expect(within(section).getByText(/what is free, and how is it paid for\?/i)).toBeInTheDocument();
    expect(section).toHaveTextContent(/agpl-3\.0/i);
    expect(section).toHaveTextContent(/maintained by one person/i);
    expect(section).toHaveTextContent(/everything that is free today stays free/i);
    // A future paid add-on would make "no paid tiers" untrue.
    expect(section).not.toHaveTextContent(/no ads, paid tiers|feature gates/i);
    expect(section).not.toHaveTextContent(/free forever|low-cost hosting/i);

    expect(within(section).getByText(/can i import or export my notes\?/i)).toBeInTheDocument();
    expect(section).toHaveTextContent(/markdown/i);
    expect(section).toHaveTextContent(/\.yidhan/i);
    // Import and export live in the profile menu, not Settings, and import cannot read
    // a .yidhan backup.
    expect(section).toHaveTextContent(/the profile menu exports all your notes as json or markdown/i);
    expect(section).toHaveTextContent(/import cannot read \.yidhan files/i);
    expect(section).toHaveTextContent(/offered\s+when you delete your account/i);
    expect(section).not.toHaveTextContent(/from settings you can import/i);

    expect(within(section).getByText(/what if i forget my passphrase\?/i)).toBeInTheDocument();
    expect(section).toHaveTextContent(/recovery key/i);
    expect(section).toHaveTextContent(/lose both/i);
  });

  it('names each sample link by the title and preview it shows', () => {
    renderLanding();
    for (const opener of sampleLinks()) {
      expect(opener).not.toHaveAttribute('aria-label');
      const title = opener.querySelector('.landing-sample-title')!.textContent!;
      expect(opener).toHaveAccessibleName(expect.stringContaining(title));
    }
  });

  it('gives each sample a one-line plain-text preview, not markup', () => {
    renderLanding();
    const openers = sampleLinks();
    for (const opener of openers) {
      const preview = opener.querySelector('.landing-sample-preview')!;
      expect(preview.textContent!.length).toBeGreaterThan(0);
      expect(preview.textContent).not.toMatch(/[<>]/);
    }
  });

  it('the index.html shell carries the same hero copy and links as the page', () => {
    const html = readFileSync(resolve(__dirname, '../../index.html'), 'utf8');
    const shell = new DOMParser().parseFromString(html, 'text/html');
    const shellIntro = shell.querySelector('.boot-intro') as HTMLElement;
    const normalise = (text: string | null) => (text ?? '').replace(/\s+/g, ' ').trim();

    const { container } = renderLanding();

    expect(normalise(shellIntro.querySelector('h1')!.textContent)).toBe(
      normalise(container.querySelector('.landing-headline')!.textContent)
    );
    const shellSubs = Array.from(shellIntro.querySelectorAll('p:not(.boot-micro)')).map((p) => normalise(p.textContent));
    const pageSubs = Array.from(container.querySelectorAll('.landing-sub')).map((p) => normalise(p.textContent));
    expect(shellSubs).toEqual(pageSubs);
    expect(normalise(shellIntro.querySelector('.boot-micro')!.textContent)).toBe(
      normalise(container.querySelector('.landing-micro')!.textContent)
    );
    const links = Array.from(shellIntro.querySelectorAll('p:not(.boot-micro) a')).map((a) => [
      a.textContent,
      a.getAttribute('href'),
    ]);
    expect(links).toEqual([
      ['encrypted on your device', '/security'],
      ['Free and open source', 'https://github.com/anbuneel/yidhan/blob/main/LICENSE'],
    ]);
    expect(html).not.toMatch(/not even us|quiet space|calm space|free forever/i);
    expect(html).toContain('og-image.png?v=5');
  });

  it('every Try writing opens the Practice Space draft and never an in-page editor', () => {
    const props = renderLanding();

    const buttons = screen.getAllByRole('button', { name: /try writing/i });
    // The two labelled buttons. The sample sheet opens its own note instead.
    expect(buttons).toHaveLength(2);
    buttons.forEach((button) => fireEvent.click(button));

    expect(props.onDemoDraftClick).toHaveBeenCalledTimes(2);
    expect(props.onDemoNoteClick).not.toHaveBeenCalled();
    expect(props.onStartWriting).not.toHaveBeenCalled();
    expect(screen.queryByRole('textbox')).not.toBeInTheDocument();
  });

  it('the sample sheet opens the note it shows, not a blank draft, on plain click only', () => {
    const props = renderLanding();

    const sheet = screen.getByRole('link', { name: 'Edit this note in the practice space' });
    expect(sheet).toHaveAttribute('href', `/demo/n/${HERO_STARTER_NOTE_ID}`);

    fireEvent.click(sheet, { metaKey: true });
    expect(props.onDemoNoteClick).not.toHaveBeenCalled();

    fireEvent.click(sheet);
    expect(props.onDemoNoteClick).toHaveBeenCalledTimes(1);
    expect(props.onDemoNoteClick).toHaveBeenCalledWith(HERO_STARTER_NOTE_ID);
    expect(props.onDemoDraftClick).not.toHaveBeenCalled();
    expect(props.onStartWriting).not.toHaveBeenCalled();
  });

  it('the sample sheet shows exactly the title and text of the note it opens', () => {
    const { container } = renderLanding();
    const starter = STARTER_NOTES.find((note) => note.localId === HERO_STARTER_NOTE_ID)!;
    const paragraphs = new DOMParser()
      .parseFromString(starter.content, 'text/html')
      .querySelectorAll('p');

    expect(container.querySelector('.landing-manuscript-title')).toHaveTextContent(starter.title);
    const shown = [...container.querySelectorAll('.landing-manuscript-text p')].map((p) => p.textContent?.trim());
    expect(shown).toEqual([...paragraphs].map((p) => p.textContent?.trim()));
  });

  it('the keep-and-sync link opens sign-up without also opening the draft', () => {
    const props = renderLanding();

    fireEvent.click(screen.getByRole('button', { name: /create an account to keep your notes/i }));

    expect(props.onStartWriting).toHaveBeenCalledTimes(1);
    expect(props.onDemoDraftClick).not.toHaveBeenCalled();
  });

  it('each sample note links to its own practice route and opens that note on plain click only', () => {
    const props = renderLanding();

    const openers = sampleLinks();
    expect(openers).toHaveLength(3);
    expect(screen.queryByText('Welcome to Yidhan')).not.toBeInTheDocument();
    expect(screen.queryByRole('heading', { name: 'Opening draft' })).not.toBeInTheDocument();

    const expectedIds = ['starter-used-books', 'starter-revision', 'starter-tuesday'];
    openers.forEach((opener, index) => {
      expect(opener).toHaveAttribute('href', `/demo/n/${expectedIds[index]}`);
    });

    // Modified clicks keep default browser navigation instead of firing the in-app handler.
    fireEvent.click(openers[0], { metaKey: true });
    expect(props.onDemoNoteClick).not.toHaveBeenCalled();

    openers.forEach((opener) => fireEvent.click(opener));
    expect(props.onDemoNoteClick.mock.calls.map((c) => c[0])).toEqual(expectedIds);
    expect(props.onDemoClick).not.toHaveBeenCalled();
  });

  it('routes a plain click on Browse sample notes in-app but leaves a modified click to the browser', () => {
    const props = renderLanding();
    const link = screen.getByRole('link', { name: /browse sample notes/i });
    expect(link).toHaveAttribute('href', '/demo');

    fireEvent.click(link, { metaKey: true });
    expect(props.onDemoClick).not.toHaveBeenCalled();

    fireEvent.click(link);
    expect(props.onDemoClick).toHaveBeenCalledTimes(1);
  });

  it('the hero encryption link and the privacy link both reach the security page', () => {
    const props = renderLanding();

    fireEvent.click(screen.getByRole('link', { name: /encrypted on your device/i }));
    fireEvent.click(screen.getByRole('link', { name: /how encryption works/i }));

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
