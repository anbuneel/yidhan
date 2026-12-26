import { afterEach, describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { PublicPage, type PublicPageNav } from './PublicPage';

vi.mock('./ComparePage', () => {
  throw new TypeError('Failed to fetch dynamically imported module');
});

const nav: PublicPageNav = {
  onLogoClick: vi.fn(),
  onChangelogClick: vi.fn(),
  onRoadmapClick: vi.fn(),
  onCompareClick: vi.fn(),
  onPrivacyClick: vi.fn(),
  onTermsClick: vi.fn(),
  onSupportClick: vi.fn(),
  onSecurityClick: vi.fn(),
};

describe('PublicPage', () => {
  afterEach(() => vi.restoreAllMocks());

  // Compare is the one page the service worker does not hold.
  it('says Compare needs a connection when there is none, and offers a way back', async () => {
    vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(false);
    render(
      <PublicPage page="compare" theme="light" onThemeToggle={vi.fn()} onSignIn={vi.fn()} onSettingsClick={vi.fn()} nav={nav} />
    );
    expect(await screen.findByText('The comparison needs a connection.')).toBeInTheDocument();
    await userEvent.click(screen.getByRole('button', { name: 'Go back to Yidhan' }));
    expect(nav.onLogoClick).toHaveBeenCalledOnce();
  });

  it('gives each page its links', async () => {
    render(
      <PublicPage page="roadmap" theme="light" onThemeToggle={vi.fn()} onSignIn={vi.fn()} onSettingsClick={vi.fn()} nav={nav} />
    );
    await userEvent.click(await screen.findByRole('button', { name: 'Compare' }));
    expect(nav.onCompareClick).toHaveBeenCalledOnce();
  });
});
