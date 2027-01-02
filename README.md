# Yidhan

A notes app that encrypts your notes on your device before they sync.

**Live Demo:** [https://yidhan.vercel.app](https://yidhan.vercel.app)

![React](https://img.shields.io/badge/React-19-blue)
![TypeScript](https://img.shields.io/badge/TypeScript-5-blue)
![Supabase](https://img.shields.io/badge/Supabase-PostgreSQL-green)
![Deployed on Vercel](https://img.shields.io/badge/Deployed%20on-Vercel-black)

## Features

- **End-to-End Encryption** - Note titles and content encrypted client-side with AES-256-GCM before reaching the server; passphrase-derived keys via Argon2id, fail-closed plaintext handling, and optional "Remember this browser" persistence
- **Rich Text Editor** - Format your notes with bold, italic, headers, lists, quotes, code blocks, and task lists with checkboxes
- **Cross-Device Sync** - Notes sync across devices in ~3 seconds with incremental pull, server-authoritative timestamps, and pagination
- **Recoverable Sync Failures** - Repeated sync failures move into a blocked state with a visible retry action instead of silently dropping local changes
- **Real-time Updates** - Changes appear instantly across tabs and devices with self-echo suppression
- **Calm Design** - A quiet off-white or green-black page with a faint grain, smooth white cards, one green, and the leaf mark
- **Light & Dark Themes** - Light and Dark, following the device setting until you choose one
- **Tag Organization** - Organize notes with tags and filter by multiple tags
- **Tag Management** - Create, edit, and delete tags
- **Landing Page** - Type a note and see the encrypted copy the server would get; the words carry into the practice space and sign-up
- **Practice Space** - Full-featured demo at `/demo` without signup; notes persist in localStorage
- **Seamless Onboarding** - Demo content auto-saves after signup, email confirmation with resend options
- **Export/Import** - Backup notes to JSON or Markdown, restore from backups
- **Rich Card Previews** - Content-sized masonry cards show formatted previews and center gracefully when a chapter has only one or two notes
- **Quick Delete** - Delete notes directly from card view with confirmation
- **Personalized Avatar** - Profile shows your initials from name or email
- **Settings Page** - Update display name, change password, toggle theme
- **Password Reset** - Forgot password flow with email recovery
- **Smart Auto-save** - Auto-saves 800ms after you stop typing with "Saving..." → "Saved ✓" → "Synced" indicator
- **OAuth Sign-In** - Sign in with Google or GitHub
- **Secure** - User authentication with row-level security
- **Error Boundary** - Graceful error handling with user-friendly recovery UI
- **Starter Notes** - New accounts start with two encrypted starter notes covering encryption, recovery keys, and formatting shortcuts
- **Security Hardened** - XSS prevention, input validation, sanitized error messages, app-wide security headers, and encrypted-only server note enforcement
- **Pin Notes** - Pin important notes to the top of your library
- **Toast Notifications** - Modern, non-intrusive feedback for all actions
- **Network Detection** - Alerts when you go offline or come back online
- **Error Monitoring** - Optional Sentry integration with privacy-aware session replay
- **Resilient Saves** - Auto-retry with exponential backoff, smart error handling (4xx fail fast, 5xx/network retry)
- **Test Coverage** - Comprehensive tests with Vitest (coverage thresholds enforced in CI), React Testing Library, and Playwright E2E tests
- **CI/CD Pipeline** - Automated testing, coverage enforcement, and builds via GitHub Actions
- **Code Splitting** - Lazy-loaded editor for faster initial page loads
- **Sticky Toolbar** - Formatting toolbar stays visible while scrolling long notes; vertical sidebar on wide screens
- **Manuscript Atmosphere** - Editorial blockquotes, hairline dividers, ghost-writing placeholder, and viewport-following manuscript glow
- **Slash Commands** - Type `/` for quick formatting: headings, lists, quotes, code blocks, timestamps, and more
- **Focus Mode** - Ctrl+Shift+F (desktop) / triple-tap (mobile) hides all editor chrome for distraction-free writing with vignette overlay
- **Bottom Toolbar** - Mobile formatting toolbar fixed at thumb zone with heading cycle button and keyboard-aware positioning
- **Keyboard Shortcuts** - `Cmd/Ctrl+N` for new note, `Cmd/Ctrl+K` for search, `Escape` to go back
- **Note Timestamps** - Created and edited dates displayed in the editor
- **Public Changelog** - Browse version history and recent updates
- **Public Roadmap** - See what's coming next and features being explored
- **Footer Navigation** - Quick links to Changelog, Roadmap, and GitHub
- **PWA Support** - Install to home screen for app-like experience, offline UI shell loads instantly
- **Install Prompt** - Friendly reminder to install after using the app
- **Offline Editing** - Notes persist locally with IndexedDB, automatic sync when back online
- **Safe Startup Hydration** - Startup cache hydration merges server state without clearing queued local work
- **Conflict Resolution** - "Two Paths" modal for resolving concurrent edits across devices
- **Share as Letter** - End-to-end encrypted share links with per-note keys; server never sees plaintext (1, 7, or 30 days)
- **Swipe Gestures** - Swipe left to delete, right to pin/unpin notes (mobile)
- **Pull-to-Refresh** - Pull down on note list to sync notes (mobile)
- **iOS Install Guide** - Visual 3-step tutorial for iOS Safari PWA installation
- **Resume Where You Left Off** - Cursor and scroll positions persist across sessions; shows helpful chip to jump back to your spot
- **iOS Spring Animations** - Native-feeling bouncy transitions on cards and modals
- **Card Entrance Animation** - Beautiful cascading reveal when notes load
- **Apple Splash Screens** - Branded launch images for all iOS devices (no white flash)

## Mobile & PWA

Yidhan is designed mobile-first with progressive enhancement toward native-like experiences:

| Platform | Status | Install Method |
|----------|--------|----------------|
| **Android (PWA)** | ✅ Fully supported | Chrome → Install prompt |
| **Android (Native)** | 🚧 In development | Kotlin app in `android/`, not released ([Play Store steps](docs/setup/android-play-store.md)) |
| **iOS (PWA)** | ⚠️ Safari limitations | Safari → Add to Home Screen |
| **iOS (Native)** | 🚧 Planned | App Store (requires macOS build) |

**Current capabilities:**
- Offline editing with IndexedDB persistence
- Background sync when connection restored
- View Transitions for smooth navigation
- Touch-optimized with 48px minimum targets

See [the roadmap](docs/roadmap.md) for what's planned on mobile.

## Tech Stack

- **Frontend:** React 19, TypeScript, Vite
- **Styling:** Tailwind CSS v4
- **Rich Text:** Tiptap (ProseMirror)
- **Backend:** Supabase (PostgreSQL, Auth, Real-time)
- **Native:** Kotlin and Jetpack Compose on Android, SwiftUI on iOS (both in development)
- **Fonts:** Piazzolla for notes, Commissioner for the interface, Courier Prime for code, Literata as an optional writing font (self-hosted, no third-party font requests)

Bundled fonts use the SIL Open Font License 1.1. Full notices ship with the web and native builds:
[Piazzolla](public/licenses/fonts/piazzolla-OFL.txt),
[Commissioner](public/licenses/fonts/commissioner-OFL.txt),
[Courier Prime](public/licenses/fonts/courier-prime-OFL.txt), and
[Literata](public/licenses/fonts/literata-OFL.txt).

## Documentation

- **[PRODUCT.md](PRODUCT.md)** — Why Yidhan exists, who it's for, and what it will never do
- **[DESIGN.md](DESIGN.md)** — The visual system: tokens, themes, typography, principles
- **[DECISIONS.md](DECISIONS.md)** — Why the architecture became what it is
- **[CLAUDE.md](CLAUDE.md)** — Working agreement and architectural invariants (for contributors and agents)
- **[docs/progress.md](docs/progress.md)** — What shipped, and when
- **[docs/roadmap.md](docs/roadmap.md)** — What's deferred, and what's refused
- **[docs/technical-spec.md](docs/technical-spec.md)** — Database schema and system architecture

Older material lives in `docs/archive/`. It is frozen and not authoritative.

## Getting Started

### Prerequisites

- Node.js 20.19 or later in the 20 line, or 22.12 or later (what Vite requires)
- A [Supabase](https://supabase.com) account (free tier works)

### Installation

1. Clone the repository
   ```bash
   git clone https://github.com/anbuneel/yidhan.git
   cd yidhan
   ```

2. Install dependencies
   ```bash
   npm install
   ```

3. Set up Supabase
   - Create a new project at [supabase.com](https://supabase.com)
   - Run the SQL schema (see [Database Setup](#database-setup))
   - Copy your project URL and anon key

4. Configure environment variables
   ```bash
   cp .env.example .env.local
   ```
   Edit `.env.local` with your Supabase credentials:
   ```
   VITE_SUPABASE_URL=https://your-project.supabase.co
   VITE_SUPABASE_ANON_KEY=your-anon-key
   ```

5. Start the development server
   ```bash
   npm run dev
   ```

### Database Setup

The live schema includes tables for notes, tags, note_tags, and note_shares, plus E2EE columns, soft-delete, sync triggers, and RLS policies. Apply the migrations in `supabase/migrations/` in order to set up a new Supabase project. See [docs/technical-spec.md](docs/technical-spec.md) for the full schema reference.

## Scripts

| Command | Description |
|---------|-------------|
| `npm run dev` | Start development server |
| `npm run build` | Build for production |
| `npm run lint` | Run ESLint |
| `npm run preview` | Preview production build |
| `npm run typecheck` | Type check without emitting |
| `npm run test` | Run tests in watch mode |
| `npm run test:run` | Run tests once |
| `npm run test:coverage` | Run tests with coverage report and threshold enforcement |
| `npm run check:changed` | **Run before pushing** - Typecheck, lint and the tests that import a changed file. CI runs the rest |
| `npm run check` | Typecheck, lint, every unit test and the build |
| `npm run e2e` | Run Playwright E2E tests |
| `npm run e2e:ui` | Open Playwright UI for interactive testing |
| `npm run e2e:headed` | Run E2E tests with visible browser |
| `npm run e2e:report` | View E2E test HTML report |
| `npm run e2e:sw` | Service worker update tests (real production build) |
| `npm run doctor` | React Doctor checks |

## Project Structure

```
src/
├── components/   # React components
├── contexts/     # Auth and encryption contexts
├── data/         # Changelog and roadmap (product surfaces)
├── hooks/        # Custom React hooks
├── lib/          # Supabase client
├── services/     # Notes, tags, encrypted notes, sync engine
├── themes/       # Theme definitions
├── types/        # TypeScript types
├── utils/        # Export/import, sanitization, storage helpers
└── index.css     # Design system & styles
```

Browse `src/` for the current file list — it is the inventory, and any listing
here would drift from it.

## Export & Import

### Export Options (via Profile menu)
- **JSON** - Full backup including notes, tags, and metadata. Can be re-imported.
- **Markdown** - Human-readable combined `.md` file with all notes.

### Import Options
- **JSON** (`.json`) - Restore from backup, automatically creates missing tags
- **Markdown** (`.md`) - Import single note, extracts title from first `# Heading`

### Import Limits
- Maximum file size: 10MB
- Maximum notes per import: 1,000

## Design Philosophy

Yidhan is a calm page, with the writer's words in a serif:

- **Asymmetric corners** on cards (`2px 24px 4px 24px`)
- **One green** for buttons and links, and marigold only in the logo sun, pinned mark, and editor glow
- **A serif for the words, a sans for the interface** (Piazzolla and Commissioner)
- **Theme-aware logo** - the leaf mark and wordmark are inline SVG; the leaf follows the theme and the sun stays marigold
- **A faint grain** on the page background only; cards and the editor stay smooth
- **Gentle animations** that feel natural

## Deployment

This app is deployed on [Vercel](https://vercel.com). To deploy your own instance:

1. Fork this repository
2. Import to Vercel
3. Add environment variables:
   - `VITE_SUPABASE_URL`
   - `VITE_SUPABASE_ANON_KEY`
   - `VITE_SENTRY_DSN` (optional - for error monitoring)
4. Update Supabase Auth settings:
   - Set **Site URL** to your Vercel domain
   - Add your Vercel domain to **Redirect URLs**

## Security

Yidhan implements several security measures:

- **XSS Prevention** - All user content (titles, imported data) is sanitized using DOMPurify
- **Input Validation** - File size limits, JSON schema validation, tag name length limits
- **Error Sanitization** - Technical errors are mapped to user-friendly messages
- **Password Policy** - Minimum 8 character passwords required
- **Row-Level Security** - Database policies ensure users can only access their own data
- **Launch E2EE Enforcement** - Server notes must have encrypted payload metadata and empty plaintext title/content columns

For security audits, see `supabase/migrations/security_audit_checklist.sql`.

## License

GNU Affero General Public License v3.0 (AGPL-3.0). See [LICENSE](LICENSE) for the full text.
