import { useId, useState, useEffect, useRef, useMemo, useSyncExternalStore, type ReactNode } from 'react';
import type { Theme } from '../types';
import { useOptionalAuth } from '../contexts/authState';
import { Logo } from './Logo';

/**
 * Where the center content (the search box) moves up into row 1. Below it, the center
 * sits in its own row 2. Each entry pairs the media query with the Tailwind classes
 * for the same width, so the CSS and the JS slot choice never disagree.
 */
const CENTER_INLINE_FROM = {
  // Tailwind v4's `sm`. The signed-in library and the public pages use this.
  sm: { query: '(min-width: 40rem)', wideSlot: 'hidden sm:flex', narrowSlot: 'sm:hidden', rightZone: 'ml-auto sm:ml-0' },
  // Tailwind v4's `lg`. For a row 1 too full to also hold a search box below 1024px.
  lg: { query: '(min-width: 64rem)', wideSlot: 'hidden lg:flex', narrowSlot: 'lg:hidden', rightZone: 'ml-auto lg:ml-0' },
} as const;

type HeaderCenterInlineFrom =keyof typeof CENTER_INLINE_FROM;

function subscribeToQuery(query: string, onChange: () => void): () => void {
  if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') return () => {};
  const mql = window.matchMedia(query);
  if (typeof mql.addEventListener === 'function') {
    mql.addEventListener('change', onChange);
    return () => mql.removeEventListener('change', onChange);
  }
  mql.addListener?.(onChange);
  return () => mql.removeListener?.(onChange);
}

function readQuery(query: string): boolean {
  if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') return true;
  return window.matchMedia(query).matches;
}

/**
 * Extract initials from a full name or email
 */
function getInitials(fullName?: string, email?: string): string {
  if (fullName && fullName.trim()) {
    const parts = fullName.trim().split(/\s+/);
    if (parts.length >= 2) {
      return (parts[0][0] + parts[parts.length - 1][0]).toUpperCase();
    }
    return parts[0][0].toUpperCase();
  }

  if (email) {
    return email[0].toUpperCase();
  }

  return '?';
}

export interface MenuItemConfig {
  label: string;
  icon: ReactNode;
  onClick: () => void;
  badge?: ReactNode;
}

export interface MenuSectionConfig {
  items: MenuItemConfig[];
  /** Supporting text shown under the items. Each item in the section is described by it. */
  hint?: string;
}

interface HeaderShellProps {
  /** Current theme */
  theme: Theme;
  /** Theme toggle callback */
  onThemeToggle: () => void;
  /** Logo click callback (usually navigates to home/library) */
  onLogoClick?: () => void;
  /** Override left zone with custom content (e.g., logo + breadcrumb). If provided, replaces default logo. */
  leftContent?: ReactNode;
  /** Center content - varies by page (search bar, breadcrumb, etc.) */
  center?: ReactNode;
  /** Page-specific actions to show before theme toggle (e.g., delete button) */
  rightActions?: ReactNode;
  /** Shown last in the row, after Sign in. The landing page's sign-up button. */
  trailingAction?: ReactNode;
  /** Settings click callback (for authenticated users) */
  onSettingsClick?: () => void;
  /** Sign in click callback (for unauthenticated users) */
  onSignIn?: () => void;
  /** Additional menu sections to show before Sign out (for authenticated users) */
  menuSections?: MenuSectionConfig[];
  /** The breakpoint at which `center` joins row 1. Defaults to `sm` (640px). */
  centerInlineFrom?: HeaderCenterInlineFrom;
}

export function HeaderShell({
  theme,
  onThemeToggle,
  onLogoClick,
  leftContent,
  center,
  rightActions,
  trailingAction,
  onSettingsClick,
  onSignIn,
  menuSections,
  centerInlineFrom = 'sm',
}: HeaderShellProps) {
  // Optional: the public pages render without an AuthProvider until sign-in (item 61,
  // step 5). No provider means nobody is signed in, and the profile menu never shows.
  const auth = useOptionalAuth();
  const user = auth?.user ?? null;
  const isAuthenticated = !!user;
  const [isProfileMenuOpen, setIsProfileMenuOpen] = useState(false);
  // The center renders in one slot only. Rendering it in both, one hidden by CSS, put
  // two search inputs with the same id in the document, and focusing by id reached the
  // hidden one below 640px. The CSS classes on each slot stay, so layout is unchanged.
  const centerSlots = CENTER_INLINE_FROM[centerInlineFrom];
  const { subscribe, getSnapshot } = useMemo(
    () => ({
      subscribe: (onChange: () => void) => subscribeToQuery(centerSlots.query, onChange),
      getSnapshot: () => readQuery(centerSlots.query),
    }),
    [centerSlots.query]
  );
  const isWideHeader = useSyncExternalStore(subscribe, getSnapshot, () => true);
  const profileMenuRef = useRef<HTMLDivElement>(null);
  const hintIdPrefix = useId();

  // Get user display info
  const userFullName = user?.user_metadata?.full_name as string | undefined;
  const userEmail = user?.email;
  const userInitials = useMemo(
    () => getInitials(userFullName, userEmail),
    [userFullName, userEmail]
  );
  const userDisplayName = userFullName || userEmail || 'User';

  useEffect(() => {
    if (!isProfileMenuOpen) return;
    const dismiss = (event: KeyboardEvent) => {
      if (event.key !== 'Escape' || event.defaultPrevented || profileMenuRef.current?.closest('[inert]')) return;
      event.preventDefault();
      event.stopPropagation();
      setIsProfileMenuOpen(false);
      profileMenuRef.current?.querySelector<HTMLButtonElement>('button[aria-expanded]')?.focus();
    };
    document.addEventListener('keydown', dismiss, true);
    return () => document.removeEventListener('keydown', dismiss, true);
  }, [isProfileMenuOpen]);

  // Close profile menu when clicking outside
  useEffect(() => {
    const handleClickOutside = (e: MouseEvent) => {
      if (profileMenuRef.current && !profileMenuRef.current.contains(e.target as Node)) {
        setIsProfileMenuOpen(false);
      }
    };
    if (isProfileMenuOpen) {
      document.addEventListener('mousedown', handleClickOutside);
    }
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [isProfileMenuOpen]);

  return (
    <header className="px-4 md:px-12 shrink-0">
      {/* Row 1: Logo + Center (desktop) + Right actions */}
      <div className="h-16 flex items-center">
        {/* Left Zone - Custom content or default Logo */}
        <div className="shrink-0 flex items-center min-w-0">
          {leftContent || (
            <Logo onClick={onLogoClick} />
          )}
        </div>

        {/* Center Zone - Hidden on mobile, visible on desktop */}
        <div
          data-testid={center && isWideHeader ? 'header-center-wide' : undefined}
          className={`${centerSlots.wideSlot} flex-1 justify-center items-center min-w-0 mx-4`}
        >
          {isWideHeader ? center : null}
        </div>

        {/* Right Zone - Theme Toggle + Avatar/Sign in (fixed position) */}
        <div className={`${centerSlots.rightZone} flex items-center gap-1 shrink-0`}>
        {/* Page-specific right actions (e.g., delete button) */}
        {rightActions}

        {/* Separator - only show if rightActions provided */}
        {rightActions && (
          <div
            data-testid="header-actions-separator"
            className="w-px h-5 md:h-6 shrink-0 mx-0.5 md:mx-1 max-[399px]:mx-0"
            style={{ background: 'var(--glass-border)' }}
          />
        )}

        {/* Theme Toggle */}
        <button type="button"
          onClick={onThemeToggle}
          className="
            size-9
            rounded-full
            flex items-center justify-center
            transition-all duration-300
            focus:outline-none
            focus:ring-2
            focus:ring-[var(--color-accent)]
            hover:text-[var(--color-accent)]
            hover:bg-[var(--color-bg-secondary)]
          "
          style={{ color: 'var(--color-text-secondary)' }}
          aria-label="Toggle theme"
          data-testid="theme-toggle"
        >
          {theme === 'light' ? (
            <svg className="size-5" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M20.354 15.354A9 9 0 018.646 3.646 9.003 9.003 0 0012 21a9.003 9.003 0 008.354-5.646z" />
            </svg>
          ) : (
            <svg className="size-5" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M12 3v1m0 16v1m9-9h-1M4 12H3m15.364 6.364l-.707-.707M6.343 6.343l-.707-.707m12.728 0l-.707.707M6.343 17.657l-.707.707M16 12a4 4 0 11-8 0 4 4 0 018 0z" />
            </svg>
          )}
        </button>

        {/* Avatar (authenticated) or Sign in (unauthenticated) */}
        {isAuthenticated ? (
          <div className="relative" ref={profileMenuRef}>
            <button type="button"
              onClick={() => setIsProfileMenuOpen(!isProfileMenuOpen)}
              className="
                size-9
                rounded-full
                flex items-center justify-center
                transition-all duration-300
                focus:outline-none
                focus:ring-2
                focus:ring-[var(--color-accent)]
                hover:opacity-90
                text-sm font-medium
              "
              style={{
                background: 'var(--color-accent)',
                color: 'var(--color-on-accent)',
              }}
              aria-label="Profile menu"
              aria-expanded={isProfileMenuOpen}
              title={userDisplayName}
              data-testid="avatar-button"
            >
              {userInitials}
            </button>

            {/* Dropdown Menu */}
            {isProfileMenuOpen && (
              <div
                role="menu"
                aria-label="Profile menu"
                className="
                  absolute right-0 top-full mt-2
                  min-w-[200px]
                  py-2
                  rounded-lg
                  shadow-[var(--shadow-lg)]
                  z-50
                "
                style={{
                  background: 'var(--color-bg-secondary)',
                  border: '1px solid var(--glass-border)',
                }}
              >
                {/* User info section */}
                <div className="px-4 py-2">
                  <div
                    className="text-sm font-medium truncate"
                    style={{
                      fontFamily: 'var(--font-ui)',
                      color: 'var(--color-text-primary)',
                    }}
                  >
                    {userFullName || 'User'}
                  </div>
                  <div
                    className="text-xs truncate mt-0.5"
                    style={{
                      fontFamily: 'var(--font-ui)',
                      color: 'var(--color-text-tertiary)',
                    }}
                  >
                    {userEmail}
                  </div>
                </div>

                <div
                  className="my-1 mx-3"
                  style={{ borderTop: '1px solid var(--glass-border)' }}
                />

                {onSettingsClick && (
                  <button type="button"
                    role="menuitem"
                    onClick={() => {
                      setIsProfileMenuOpen(false);
                      // Move focus back to the persistent avatar trigger before opening Settings
                      // so the modal captures it instead of this unmounting menu item.
                      profileMenuRef.current?.querySelector<HTMLButtonElement>('button[aria-expanded]')?.focus();
                      onSettingsClick();
                    }}
                    className="
                      w-full px-4 py-2.5
                      flex items-center gap-3
                      text-left text-sm
                      transition-colors duration-150
                      hover:bg-[var(--color-bg-tertiary)]
                    "
                    style={{
                      fontFamily: 'var(--font-ui)',
                      color: 'var(--color-text-secondary)',
                    }}
                  >
                    <svg className="size-4" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                      <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M10.325 4.317c.426-1.756 2.924-1.756 3.35 0a1.724 1.724 0 002.573 1.066c1.543-.94 3.31.826 2.37 2.37a1.724 1.724 0 001.065 2.572c1.756.426 1.756 2.924 0 3.35a1.724 1.724 0 00-1.066 2.573c.94 1.543-.826 3.31-2.37 2.37a1.724 1.724 0 00-2.572 1.065c-.426 1.756-2.924 1.756-3.35 0a1.724 1.724 0 00-2.573-1.066c-1.543.94-3.31-.826-2.37-2.37a1.724 1.724 0 00-1.065-2.572c-1.756-.426-1.756-2.924 0-3.35a1.724 1.724 0 001.066-2.573c-.94-1.543.826-3.31 2.37-2.37.996.608 2.296.07 2.572-1.065z" />
                      <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M15 12a3 3 0 11-6 0 3 3 0 016 0z" />
                    </svg>
                    Settings
                  </button>
                )}

                {/* Custom menu sections */}
                {menuSections?.map((section, sectionIndex) => {
                  const hintId = section.hint ? `${hintIdPrefix}-hint-${sectionIndex}` : undefined;
                  return (
                  <div key={section.items.map((item) => item.label).join('|')}>
                    <div
                      className="my-1 mx-3"
                      style={{ borderTop: '1px solid var(--glass-border)' }}
                    />
                    {section.items.map((item) => (
                      <button type="button"
                        key={item.label}
                        role="menuitem"
                        aria-describedby={hintId}
                        onClick={() => {
                          setIsProfileMenuOpen(false);
                          // Restore focus to the persistent avatar trigger before invoking a
                          // menu action (which may open a modal) so focus returns here on close.
                          profileMenuRef.current?.querySelector<HTMLButtonElement>('button[aria-expanded]')?.focus();
                          item.onClick();
                        }}
                        className="
                          w-full px-4 py-2.5
                          flex items-center gap-3
                          text-left text-sm
                          transition-colors duration-150
                          hover:bg-[var(--color-bg-tertiary)]
                        "
                        style={{
                          fontFamily: 'var(--font-ui)',
                          color: 'var(--color-text-secondary)',
                        }}
                      >
                        {item.icon}
                        <span className="flex-1">{item.label}</span>
                        {item.badge}
                      </button>
                    ))}
                    {section.hint && (
                      // Plain text, not a menu item: no role, no tab stop, not clickable.
                      <div
                        id={hintId}
                        className="px-4 pb-2 text-xs font-normal"
                        style={{
                          fontFamily: 'var(--font-ui)',
                          color: 'var(--color-text-tertiary)',
                        }}
                      >
                        {section.hint}
                      </div>
                    )}
                  </div>
                  );
                })}

                <div
                  className="my-1 mx-3"
                  style={{ borderTop: '1px solid var(--glass-border)' }}
                />

                <button type="button"
                  role="menuitem"
                  onClick={() => {
                    setIsProfileMenuOpen(false);
                    void (auth?.requestSignOut ? auth.requestSignOut() : auth?.signOut());
                  }}
                  className="
                    w-full px-4 py-2.5
                    flex items-center gap-3
                    text-left text-sm
                    transition-colors duration-150
                    hover:bg-[var(--color-bg-tertiary)]
                  "
                  style={{
                    fontFamily: 'var(--font-ui)',
                    color: 'var(--color-text-secondary)',
                  }}
                >
                  <svg className="size-4" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                    <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d="M17 16l4-4m0 0l-4-4m4 4H7m6 4v1a3 3 0 01-3 3H6a3 3 0 01-3-3V7a3 3 0 013-3h4a3 3 0 013 3v1" />
                  </svg>
                  Sign out
                </button>
              </div>
            )}
          </div>
        ) : (
          onSignIn && (
            <button type="button"
              onClick={onSignIn}
              className="header-sign-in h-9 px-3 md:px-4 inline-flex items-center rounded-[var(--radius-button)] text-sm font-medium transition-all duration-200"
              style={{
                fontFamily: 'var(--font-ui)',
                color: 'var(--color-accent-text)',
                background: 'var(--color-bg-secondary)',
                border: '1px solid var(--color-accent-muted)',
              }}
              onMouseEnter={(e) => {
                e.currentTarget.style.color = 'var(--color-cta-text)';
                e.currentTarget.style.background = 'var(--color-cta-bg)';
                e.currentTarget.style.borderColor = 'var(--color-cta-bg)';
              }}
              onMouseLeave={(e) => {
                e.currentTarget.style.color = 'var(--color-accent-text)';
                e.currentTarget.style.background = 'var(--color-bg-secondary)';
                e.currentTarget.style.borderColor = 'var(--color-accent-muted)';
              }}
            >
              Sign in
            </button>
          )
        )}
        {trailingAction}
        </div>
      </div>

      {/* Row 2: the center content below the `centerInlineFrom` breakpoint */}
      {center && !isWideHeader && (
        <div data-testid="header-center-narrow" className={`${centerSlots.narrowSlot} pb-3`}>
          {center}
        </div>
      )}
    </header>
  );
}
