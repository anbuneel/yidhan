import { useState } from 'react';
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { render, screen, fireEvent, waitFor } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { HeaderShell } from './HeaderShell';
import { BottomSheet } from './BottomSheet';
// HeaderShell reads the optional form: the public shell renders it with no provider.
import { useOptionalAuth as useAuth } from '../contexts/authState';
import { mockViewportWidth } from '../test/viewport';

// Mock the auth context
vi.mock('../contexts/authState', () => ({
  useOptionalAuth: vi.fn(),
}));

describe('HeaderShell', () => {
  const defaultProps = {
    theme: 'dark' as const,
    onThemeToggle: vi.fn(),
  };

  const mockSignOut = vi.fn();

  beforeEach(() => {
    vi.clearAllMocks();
    // Default: unauthenticated
    vi.mocked(useAuth).mockReturnValue({
      user: null,
      signOut: mockSignOut,
      signIn: vi.fn(),
      signUp: vi.fn(),
      signInWithGoogle: vi.fn(),
      signInWithGitHub: vi.fn(),
      resetPassword: vi.fn(),
      updatePassword: vi.fn(),
      updateProfile: vi.fn(),
      clearPasswordRecovery: vi.fn(),
      initiateOffboarding: vi.fn(),
      cancelOffboarding: vi.fn(),
      isPasswordRecovery: false,
      isDeparting: false,
      daysUntilRelease: null,
      loading: false,
    });
  });

  it('closes the profile menu and consumes Escape before editor exit', () => {
    vi.mocked(useAuth).mockReturnValue({ ...vi.mocked(useAuth).getMockImplementation()!(), user: { id: 'fixture', user_metadata: {} } } as ReturnType<typeof useAuth>);
    render(<HeaderShell {...defaultProps} />);
    const trigger = screen.getByRole('button', { name: 'Profile menu' });
    fireEvent.click(trigger);
    expect(screen.getByRole('menu')).toBeVisible();
    const event = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    fireEvent(document, event);
    expect(event.defaultPrevented).toBe(true);
    expect(screen.queryByRole('menu')).toBeNull();
    expect(trigger).toHaveFocus();
  });

  it('renders signed out with no auth provider, as the public shell does', () => {
    vi.mocked(useAuth).mockReturnValue(null);
    render(<HeaderShell {...defaultProps} onSignIn={vi.fn()} />);
    expect(screen.queryByRole('button', { name: 'Profile menu' })).toBeNull();
    expect(screen.getByRole('button', { name: /sign in/i })).toBeInTheDocument();
  });

  describe('rendering', () => {
    it('renders the logo by default', () => {
      render(<HeaderShell {...defaultProps} />);
      expect(screen.getByRole('img', { name: 'Yidhan' })).toBeInTheDocument();
    });

    it('renders clickable logo when onLogoClick is provided', async () => {
      const user = userEvent.setup({ delay: null });
      const onLogoClick = vi.fn();
      render(<HeaderShell {...defaultProps} onLogoClick={onLogoClick} />);

      await user.click(screen.getByRole('button', { name: 'Yidhan' }));
      expect(onLogoClick).toHaveBeenCalled();
    });

    it('renders custom left content instead of logo', () => {
      render(
        <HeaderShell
          {...defaultProps}
          leftContent={<div data-testid="custom-left">Custom</div>}
        />
      );

      expect(screen.getByTestId('custom-left')).toBeInTheDocument();
      expect(screen.queryByRole('img', { name: 'Yidhan' })).not.toBeInTheDocument();
    });

    // Center content used to render in both slots, one hidden by CSS. Two copies of the
    // search input shared one id, so anything that found it by id got the hidden one
    // below 640px. It now renders once, in the slot the viewport shows.
    describe('center slot', () => {
      let viewport: ReturnType<typeof mockViewportWidth> | null = null;
      afterEach(() => {
        viewport?.restore();
        viewport = null;
      });

      const renderCenter = () =>
        render(
          <HeaderShell
            {...defaultProps}
            center={<input id="slot-search" placeholder="Search..." />}
          />
        );

      it('renders the center once, in the row-1 slot, on a wide screen', () => {
        viewport = mockViewportWidth(1024);
        renderCenter();

        expect(screen.getAllByPlaceholderText('Search...')).toHaveLength(1);
        expect(document.querySelectorAll('#slot-search')).toHaveLength(1);
        expect(screen.getByTestId('header-center-wide')).toContainElement(screen.getByPlaceholderText('Search...'));
        expect(screen.queryByTestId('header-center-narrow')).not.toBeInTheDocument();
      });

      it('renders the center once, in the row-2 slot, below 640px', () => {
        viewport = mockViewportWidth(375);
        renderCenter();

        expect(document.querySelectorAll('#slot-search')).toHaveLength(1);
        expect(screen.getByTestId('header-center-narrow')).toContainElement(screen.getByPlaceholderText('Search...'));
        expect(screen.queryByTestId('header-center-wide')).not.toBeInTheDocument();
      });

      it('treats exactly 640px as wide, matching Tailwind sm', () => {
        viewport = mockViewportWidth(640);
        renderCenter();
        expect(screen.getByTestId('header-center-wide')).toBeInTheDocument();
      });

      it('moves the center to the other slot when the viewport crosses 640px', () => {
        viewport = mockViewportWidth(1024);
        renderCenter();

        viewport.resize(375);
        expect(screen.getByTestId('header-center-narrow')).toContainElement(screen.getByPlaceholderText('Search...'));
        expect(document.querySelectorAll('#slot-search')).toHaveLength(1);

        viewport.resize(800);
        expect(screen.getByTestId('header-center-wide')).toContainElement(screen.getByPlaceholderText('Search...'));
        expect(document.querySelectorAll('#slot-search')).toHaveLength(1);
      });

      describe('with centerInlineFrom="lg"', () => {
        const renderLg = () =>
          render(
            <HeaderShell
              {...defaultProps}
              centerInlineFrom="lg"
              center={<input id="slot-search" placeholder="Search..." />}
            />
          );

        it.each([375, 640, 768, 1023])('keeps the center in row 2 at %ipx', (width) => {
          viewport = mockViewportWidth(width);
          renderLg();
          expect(screen.getByTestId('header-center-narrow')).toContainElement(screen.getByPlaceholderText('Search...'));
          expect(screen.getByTestId('header-center-narrow')).toHaveClass('lg:hidden');
          expect(screen.queryByTestId('header-center-wide')).not.toBeInTheDocument();
        });

        it('moves the center into row 1 from exactly 1024px, matching Tailwind lg', () => {
          viewport = mockViewportWidth(1024);
          renderLg();
          expect(screen.getByTestId('header-center-wide')).toContainElement(screen.getByPlaceholderText('Search...'));
          expect(screen.getByTestId('header-center-wide')).toHaveClass('hidden', 'lg:flex');
          expect(document.querySelectorAll('#slot-search')).toHaveLength(1);

          viewport.resize(900);
          expect(screen.getByTestId('header-center-narrow')).toContainElement(screen.getByPlaceholderText('Search...'));
          expect(document.querySelectorAll('#slot-search')).toHaveLength(1);
        });

        it('leaves the default at 640px for headers that do not ask', () => {
          viewport = mockViewportWidth(768);
          renderCenter();
          expect(screen.getByTestId('header-center-wide')).toHaveClass('hidden', 'sm:flex');
        });
      });

      it('renders neither slot when there is no center', () => {
        viewport = mockViewportWidth(375);
        render(<HeaderShell {...defaultProps} />);
        expect(screen.queryByTestId('header-center-narrow')).not.toBeInTheDocument();
        expect(screen.queryByTestId('header-center-wide')).not.toBeInTheDocument();
      });
    });

    it('renders right actions with separator', () => {
      render(
        <HeaderShell
          {...defaultProps}
          rightActions={<button>Delete</button>}
        />
      );

      expect(screen.getByText('Delete')).toBeInTheDocument();
    });
  });

  describe('theme toggle', () => {
    it('shows moon icon for light theme', () => {
      render(<HeaderShell {...defaultProps} theme="light" />);
      expect(screen.getByLabelText('Toggle theme')).toBeInTheDocument();
    });

    it('shows sun icon for dark theme', () => {
      render(<HeaderShell {...defaultProps} theme="dark" />);
      expect(screen.getByLabelText('Toggle theme')).toBeInTheDocument();
    });

    it('calls onThemeToggle when clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onThemeToggle = vi.fn();
      render(<HeaderShell {...defaultProps} onThemeToggle={onThemeToggle} />);

      await user.click(screen.getByLabelText('Toggle theme'));
      expect(onThemeToggle).toHaveBeenCalled();
    });
  });

  describe('unauthenticated state', () => {
    it('shows Sign In button when onSignIn provided', () => {
      const onSignIn = vi.fn();
      render(<HeaderShell {...defaultProps} onSignIn={onSignIn} />);

      expect(screen.getByText('Sign in')).toBeInTheDocument();
    });

    it('calls onSignIn when Sign In clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onSignIn = vi.fn();
      render(<HeaderShell {...defaultProps} onSignIn={onSignIn} />);

      await user.click(screen.getByText('Sign in'));
      expect(onSignIn).toHaveBeenCalled();
    });

    it('does not show avatar button', () => {
      render(<HeaderShell {...defaultProps} />);
      expect(screen.queryByLabelText('Profile menu')).not.toBeInTheDocument();
    });
  });

  describe('authenticated state', () => {
    beforeEach(() => {
      vi.mocked(useAuth).mockReturnValue({
        user: {
          id: 'user-123',
          email: 'john@example.com',
          user_metadata: { full_name: 'John Doe' },
          app_metadata: {},
          aud: 'authenticated',
          created_at: '2024-01-01',
        },
        signOut: mockSignOut,
        signIn: vi.fn(),
        signUp: vi.fn(),
        signInWithGoogle: vi.fn(),
        signInWithGitHub: vi.fn(),
        resetPassword: vi.fn(),
        updatePassword: vi.fn(),
        updateProfile: vi.fn(),
        clearPasswordRecovery: vi.fn(),
        initiateOffboarding: vi.fn(),
        cancelOffboarding: vi.fn(),
        isPasswordRecovery: false,
        isDeparting: false,
        daysUntilRelease: null,
        loading: false,
      });
    });

    it('shows avatar with initials', () => {
      render(<HeaderShell {...defaultProps} />);
      expect(screen.getByLabelText('Profile menu')).toBeInTheDocument();
      expect(screen.getByText('JD')).toBeInTheDocument(); // John Doe initials
    });

    it('shows first letter of email if no name', () => {
      vi.mocked(useAuth).mockReturnValue({
        user: {
          id: 'user-123',
          email: 'alice@example.com',
          user_metadata: {},
          app_metadata: {},
          aud: 'authenticated',
          created_at: '2024-01-01',
        },
        signOut: mockSignOut,
        signIn: vi.fn(),
        signUp: vi.fn(),
        signInWithGoogle: vi.fn(),
        signInWithGitHub: vi.fn(),
        resetPassword: vi.fn(),
        updatePassword: vi.fn(),
        updateProfile: vi.fn(),
        clearPasswordRecovery: vi.fn(),
        initiateOffboarding: vi.fn(),
        cancelOffboarding: vi.fn(),
        isPasswordRecovery: false,
        isDeparting: false,
        daysUntilRelease: null,
        loading: false,
      });

      render(<HeaderShell {...defaultProps} />);
      expect(screen.getByText('A')).toBeInTheDocument();
    });

    it('opens profile menu when avatar clicked', async () => {
      const user = userEvent.setup({ delay: null });
      render(<HeaderShell {...defaultProps} />);

      await user.click(screen.getByLabelText('Profile menu'));

      expect(screen.getByText('John Doe')).toBeInTheDocument();
      expect(screen.getByText('john@example.com')).toBeInTheDocument();
      expect(screen.getByText('Sign out')).toBeInTheDocument();
    });

    it('closes profile menu when clicking outside', async () => {
      const user = userEvent.setup({ delay: null });
      render(<HeaderShell {...defaultProps} />);

      await user.click(screen.getByLabelText('Profile menu'));
      expect(screen.getByText('Sign out')).toBeInTheDocument();

      // Simulate click outside using fireEvent (mousedown is what the handler listens for)
      fireEvent.mouseDown(document.body);

      expect(screen.queryByText('Sign out')).not.toBeInTheDocument();
    });

    it('calls signOut when Sign out clicked', async () => {
      const user = userEvent.setup({ delay: null });
      render(<HeaderShell {...defaultProps} />);

      await user.click(screen.getByLabelText('Profile menu'));
      await user.click(screen.getByText('Sign out'));

      expect(mockSignOut).toHaveBeenCalled();
    });

    it('shows Settings when onSettingsClick provided', async () => {
      const user = userEvent.setup({ delay: null });
      const onSettingsClick = vi.fn();
      render(<HeaderShell {...defaultProps} onSettingsClick={onSettingsClick} />);

      await user.click(screen.getByLabelText('Profile menu'));
      expect(screen.getByText('Settings')).toBeInTheDocument();

      await user.click(screen.getByText('Settings'));
      expect(onSettingsClick).toHaveBeenCalled();
    });

    it('returns focus to the profile avatar trigger when Settings opened from the menu closes', async () => {
      function Harness() {
        const [showSettings, setShowSettings] = useState(false);
        return (
          <>
            <HeaderShell {...defaultProps} onSettingsClick={() => setShowSettings(true)} />
            <BottomSheet
              isOpen={showSettings}
              onClose={() => setShowSettings(false)}
              title="Settings"
            >
              <button type="button">Inside settings</button>
            </BottomSheet>
          </>
        );
      }

      const user = userEvent.setup({ delay: null });
      render(<Harness />);
      const avatarTrigger = screen.getByLabelText('Profile menu');

      await user.click(avatarTrigger);
      await user.click(screen.getByRole('menuitem', { name: 'Settings' }));

      const dialog = await screen.findByRole('dialog');
      await waitFor(() => expect(dialog.contains(document.activeElement)).toBe(true));

      fireEvent.keyDown(document, { key: 'Escape' });
      expect(screen.queryByRole('dialog')).toBeNull();
      expect(avatarTrigger).toHaveFocus();
    });

    it('renders custom menu sections', async () => {
      const user = userEvent.setup({ delay: null });
      const menuItem = {
        label: 'Export Notes',
        icon: <span data-testid="export-icon">📤</span>,
        onClick: vi.fn(),
      };

      render(
        <HeaderShell
          {...defaultProps}
          menuSections={[{ items: [menuItem] }]}
        />
      );

      await user.click(screen.getByLabelText('Profile menu'));
      expect(screen.getByText('Export Notes')).toBeInTheDocument();
      expect(screen.getByTestId('export-icon')).toBeInTheDocument();

      await user.click(screen.getByText('Export Notes'));
      expect(menuItem.onClick).toHaveBeenCalled();
    });

    it('shows a section hint as plain text that describes only that section\'s items', async () => {
      const user = userEvent.setup({ delay: null });
      const onExport = vi.fn();
      render(
        <HeaderShell
          {...defaultProps}
          menuSections={[
            { items: [{ label: 'Export (JSON)', icon: null, onClick: onExport }], hint: 'Exported files are not encrypted.' },
            { items: [{ label: 'Import notes', icon: null, onClick: vi.fn() }] },
          ]}
        />
      );

      await user.click(screen.getByLabelText('Profile menu'));
      const hint = screen.getByText('Exported files are not encrypted.');
      const exportItem = screen.getByRole('menuitem', { name: 'Export (JSON)' });
      expect(exportItem).toHaveAccessibleDescription('Exported files are not encrypted.');
      expect(screen.getByRole('menuitem', { name: 'Import notes' })).not.toHaveAttribute('aria-describedby');
      expect(screen.getAllByRole('menuitem').map((item) => item.textContent)).not.toContain('Exported files are not encrypted.');
      expect(hint).not.toHaveAttribute('role');
      expect(hint).not.toHaveAttribute('tabindex');
      expect(hint.tagName).toBe('DIV');
      expect(hint.className).toContain('text-xs');
      expect(hint.getAttribute('style')).not.toMatch(/opacity/);

      await user.click(hint);
      expect(onExport).not.toHaveBeenCalled();
      expect(screen.getByRole('menu')).toBeInTheDocument();
    });

    it('shows no hint for a section without one', async () => {
      const user = userEvent.setup({ delay: null });
      render(
        <HeaderShell
          {...defaultProps}
          menuSections={[{ items: [{ label: 'Faded notes', icon: null, onClick: vi.fn() }] }]}
        />
      );

      await user.click(screen.getByLabelText('Profile menu'));
      expect(screen.queryByText(/not encrypted/)).not.toBeInTheDocument();
      expect(screen.getByRole('menuitem', { name: 'Faded notes' })).not.toHaveAttribute('aria-describedby');
    });

    it('renders menu item badges', async () => {
      const user = userEvent.setup({ delay: null });
      const menuItem = {
        label: 'Notifications',
        icon: <span>🔔</span>,
        onClick: vi.fn(),
        badge: <span data-testid="badge">5</span>,
      };

      render(
        <HeaderShell
          {...defaultProps}
          menuSections={[{ items: [menuItem] }]}
        />
      );

      await user.click(screen.getByLabelText('Profile menu'));
      expect(screen.getByTestId('badge')).toBeInTheDocument();
    });
  });

  describe('initials extraction', () => {
    it('extracts initials from two-word name', () => {
      vi.mocked(useAuth).mockReturnValue({
        user: {
          id: 'user-123',
          email: 'test@example.com',
          user_metadata: { full_name: 'Alice Brown' },
          app_metadata: {},
          aud: 'authenticated',
          created_at: '2024-01-01',
        },
        signOut: mockSignOut,
        signIn: vi.fn(),
        signUp: vi.fn(),
        signInWithGoogle: vi.fn(),
        signInWithGitHub: vi.fn(),
        resetPassword: vi.fn(),
        updatePassword: vi.fn(),
        updateProfile: vi.fn(),
        clearPasswordRecovery: vi.fn(),
        initiateOffboarding: vi.fn(),
        cancelOffboarding: vi.fn(),
        isPasswordRecovery: false,
        isDeparting: false,
        daysUntilRelease: null,
        loading: false,
      });

      render(<HeaderShell {...defaultProps} />);
      expect(screen.getByText('AB')).toBeInTheDocument();
    });

    it('extracts single initial from one-word name', () => {
      vi.mocked(useAuth).mockReturnValue({
        user: {
          id: 'user-123',
          email: 'test@example.com',
          user_metadata: { full_name: 'Charlie' },
          app_metadata: {},
          aud: 'authenticated',
          created_at: '2024-01-01',
        },
        signOut: mockSignOut,
        signIn: vi.fn(),
        signUp: vi.fn(),
        signInWithGoogle: vi.fn(),
        signInWithGitHub: vi.fn(),
        resetPassword: vi.fn(),
        updatePassword: vi.fn(),
        updateProfile: vi.fn(),
        clearPasswordRecovery: vi.fn(),
        initiateOffboarding: vi.fn(),
        cancelOffboarding: vi.fn(),
        isPasswordRecovery: false,
        isDeparting: false,
        daysUntilRelease: null,
        loading: false,
      });

      render(<HeaderShell {...defaultProps} />);
      expect(screen.getByText('C')).toBeInTheDocument();
    });

    it('extracts first and last initials from multi-word name', () => {
      vi.mocked(useAuth).mockReturnValue({
        user: {
          id: 'user-123',
          email: 'test@example.com',
          user_metadata: { full_name: 'John Middle Smith' },
          app_metadata: {},
          aud: 'authenticated',
          created_at: '2024-01-01',
        },
        signOut: mockSignOut,
        signIn: vi.fn(),
        signUp: vi.fn(),
        signInWithGoogle: vi.fn(),
        signInWithGitHub: vi.fn(),
        resetPassword: vi.fn(),
        updatePassword: vi.fn(),
        updateProfile: vi.fn(),
        clearPasswordRecovery: vi.fn(),
        initiateOffboarding: vi.fn(),
        cancelOffboarding: vi.fn(),
        isPasswordRecovery: false,
        isDeparting: false,
        daysUntilRelease: null,
        loading: false,
      });

      render(<HeaderShell {...defaultProps} />);
      expect(screen.getByText('JS')).toBeInTheDocument();
    });
  });
});
