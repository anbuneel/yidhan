import { Suspense, type ComponentType, type ReactNode } from 'react';
import type { Theme } from '../types';
import type { PublicPageName } from '../routing';
import { ErrorBoundary } from './ErrorBoundary';
import { LoadingFallback } from './LoadingFallback';
import { lazyWithRetry } from '../utils/lazyWithRetry';

// Lazy so `src/data/changelog.ts` (about 19 KB gzip) leaves the entry chunk: only
// `/changelog` reads it. The Suspense below covers the fetch, and lazyWithRetry
// recovers if a mid-session deploy invalidated the chunk URL.
// scripts/check-bundle-budget.mjs fails the build if it returns to the entry.
const ChangelogPage = lazyWithRetry(() =>
  import('./ChangelogPage').then((m) => ({ default: m.ChangelogPage }))
);

// The others are lazy too (item 61, step 5): this module is on the landing page's
// critical path, and the landing reads none of them. All but Compare are precached, so
// they open offline, and the Suspense below covers the fetch.
const RoadmapPage = lazyWithRetry(() => import('./RoadmapPage').then((m) => ({ default: m.RoadmapPage })));
const PrivacyPage = lazyWithRetry(() => import('./PrivacyPage').then((m) => ({ default: m.PrivacyPage })));
const TermsPage = lazyWithRetry(() => import('./TermsPage').then((m) => ({ default: m.TermsPage })));
const SupportPage = lazyWithRetry(() => import('./SupportPage').then((m) => ({ default: m.SupportPage })));
const SecurityPage = lazyWithRetry(() => import('./SecurityPage').then((m) => ({ default: m.SecurityPage })));

// Not precached (vite.config.ts), so without a connection there is no chunk to load. Say
// so here: the error boundary would reload the page, and offline that reload has no page.
const ComparePage = lazyWithRetry<ComponentType<PageProps>>(() =>
  import('./ComparePage').then(
    (m) => ({ default: m.ComparePage }),
    (error: unknown) => {
      if (navigator.onLine) throw error;
      return { default: CompareOffline };
    }
  )
);

function CompareOffline({ onLogoClick }: PageProps) {
  return (
    <main className="min-h-screen flex flex-col items-center justify-center gap-4 px-6 text-center">
      <p>The comparison needs a connection.</p>
      {/* A full load: React keeps this screen for the rest of the session. */}
      <a href="/compare" className="focus-ring font-medium underline">Try again</a>
      <button type="button" onClick={onLogoClick} className="focus-ring font-medium underline">
        Go back to Yidhan
      </button>
    </main>
  );
}

/**
 * The public pages differ only in their body. Each was written out in App with its own
 * error boundary, suspense fallback, nav wiring and auth modal — copies of the same
 * thirty lines, which is that many places for the footer links to drift apart.
 */

export interface PublicPageNav {
  onLogoClick: () => void;
  onChangelogClick: () => void;
  onRoadmapClick: () => void;
  onCompareClick: () => void;
  onPrivacyClick: () => void;
  onTermsClick: () => void;
  onSupportClick: () => void;
  /**
   * Reached from `/privacy` only, not from the shared footer. `/privacy` says what we
   * do with your data; `/security` says what an attacker would get. The second is the
   * reader of the first's next question, and item 39 deliberately stopped there rather
   * than threading it through every page.
   */
  onSecurityClick: () => void;
}

interface PageProps extends PublicPageNav {
  theme: Theme;
  onThemeToggle: () => void;
  onSignIn: () => void;
  onSettingsClick: () => void;
}

const PAGES: Record<PublicPageName, ComponentType<PageProps>> = {
  changelog: ChangelogPage,
  roadmap: RoadmapPage,
  compare: ComparePage,
  privacy: PrivacyPage,
  terms: TermsPage,
  support: SupportPage,
  security: SecurityPage,
};

interface PublicPageProps {
  page: PublicPageName;
  theme: Theme;
  onThemeToggle: () => void;
  onSignIn: () => void;
  onSettingsClick: () => void;
  nav: PublicPageNav;
  /** The auth modal, rendered above the page when it is open. */
  authModal?: ReactNode;
}

export function PublicPage({
  page,
  theme,
  onThemeToggle,
  onSignIn,
  onSettingsClick,
  nav,
  authModal,
}: PublicPageProps) {
  const Page = PAGES[page];

  return (
    <>
      <ErrorBoundary>
        <Suspense fallback={<LoadingFallback />}>
          {/* Every page gets every link and leaves out the one to itself. */}
          <Page
            theme={theme}
            onThemeToggle={onThemeToggle}
            onSignIn={onSignIn}
            onSettingsClick={onSettingsClick}
            {...nav}
          />
        </Suspense>
      </ErrorBoundary>
      {authModal}
    </>
  );
}
