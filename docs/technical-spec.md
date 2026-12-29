# Yidhan - Technical Specification

**Version:** 1.1
**Last Updated:** 2026-06-21
**Status:** Living Document
**Author:** Claude (Opus 4.5)

---

## Original Prompt

> Can you reverse engineer the application and create a Spec and PRD documentation?

---

## System Overview

Yidhan is a React-based Single Page Application (SPA) with a Supabase backend providing PostgreSQL database, authentication, and real-time subscriptions.

### Technology Stack

| Layer | Technology | Version |
|-------|------------|---------|
| **Frontend Framework** | React | 19.2.0 |
| **Language** | TypeScript | 5.9.3 |
| **Build Tool** | Vite | 7.2.4 |
| **Styling** | Tailwind CSS | 4.1.17 |
| **Rich Text Editor** | Tiptap (ProseMirror) | 3.13.0 |
| **Layout** | react-masonry-css | 1.0.16 |
| **Backend** | Supabase | 2.86.2 |
| **Error Monitoring** | Sentry | 10.30.0 |
| **Unit Testing** | Vitest | 4.0.15 |
| **E2E Testing** | Playwright | 1.57.0 |

---

## Architecture

### High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│                         CLIENT (Browser)                         │
├─────────────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────────────┐  │
│  │   React     │  │   Tiptap    │  │    react-masonry-css    │  │
│  │   19.2.0    │  │   Editor    │  │       Layout            │  │
│  └──────┬──────┘  └──────┬──────┘  └───────────┬─────────────┘  │
│         │                │                     │                 │
│  ┌──────┴────────────────┴─────────────────────┴──────────────┐ │
│  │                    App State (App.tsx)                      │ │
│  │  • notes: Note[]  • tags: Tag[]  • view: ViewMode          │ │
│  │  • selectedNote   • searchQuery  • selectedTags            │ │
│  └──────────────────────────┬──────────────────────────────────┘ │
│                             │                                    │
│  ┌──────────────────────────┴──────────────────────────────────┐ │
│  │                    Service Layer                             │ │
│  │  • notes.ts (CRUD, soft-delete, shares)                     │ │
│  │  • tags.ts (CRUD, note associations)                        │ │
│  └──────────────────────────┬──────────────────────────────────┘ │
│                             │                                    │
│  ┌──────────────────────────┴──────────────────────────────────┐ │
│  │                 Supabase Client (supabase.ts)               │ │
│  └──────────────────────────┬──────────────────────────────────┘ │
└─────────────────────────────┼───────────────────────────────────┘
                              │ HTTPS
┌─────────────────────────────┼───────────────────────────────────┐
│                      SUPABASE CLOUD                              │
├─────────────────────────────┼───────────────────────────────────┤
│  ┌──────────────┐  ┌────────┴───────┐  ┌─────────────────────┐  │
│  │   Auth       │  │   PostgreSQL   │  │    Real-time        │  │
│  │   (GoTrue)   │  │   Database     │  │    Subscriptions    │  │
│  └──────────────┘  └────────────────┘  └─────────────────────┘  │
│                                                                  │
│  Row Level Security (RLS) enforced on all tables                │
└──────────────────────────────────────────────────────────────────┘
```

### Component Hierarchy

```
App.tsx (State Container)
├── AuthProvider (Context)
│   └── AuthContext.tsx
├── ErrorBoundary
├── LandingPage (unauthenticated)
│   ├── HeaderShell
│   ├── Demo Editor
│   └── Auth Modal
├── ChapteredLibrary (authenticated - library view)
│   ├── Header
│   │   └── HeaderShell
│   ├── TagFilterBar
│   ├── ChapterNav (desktop)
│   ├── TimeRibbon (mobile)
│   └── ChapterSection[]
│       └── NoteCard[]
├── Editor (note editing view)
│   ├── HeaderShell
│   ├── EditorToolbar
│   ├── RichTextEditor
│   │   └── SlashCommand
│   ├── TagSelector
│   └── WhisperBack
├── FadedNotesView
│   ├── HeaderShell
│   └── FadedNoteCard[]
├── SharedNoteView (public, no auth)
├── ChangelogPage
├── RoadmapPage
└── Modals (lazy-loaded)
    ├── SettingsModal
    ├── TagModal
    ├── ShareModal
    └── LettingGoModal
```

---

## Data Models

### Changing the schema

Apply changes in this order, or clients ship ahead of the database and writes fail
silently:

1. Update the schema in the Supabase SQL editor.
2. Add a migration under `supabase/migrations/`.
3. Update `src/types/database.ts`.
4. Update the service functions.
5. Update `src/types.ts` if the domain type changed.

Then run `supabase/migrations/verify_migration_state.sql` after deploying; every row
should read `applied`. `MISSING` is a fault. `waiting for ...` is a later step by hand that no
client needs.

Live updates need `notes`, `tags` and `note_tags` in the `supabase_realtime`
publication. `enable_realtime_publication.sql` adds them, and the verify script has a
row for each. A table left out sends nothing and raises no error. A new synced table
must be added to both files.

### Database Schema

```sql
-- Notes table
CREATE TABLE notes (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
  title TEXT NOT NULL DEFAULT '',    -- Must stay empty in launch builds
  content TEXT NOT NULL DEFAULT '',  -- Must stay empty in launch builds
  pinned BOOLEAN DEFAULT FALSE NOT NULL,
  deleted_at TIMESTAMPTZ DEFAULT NULL,  -- Soft-delete
  created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  display_updated_at TIMESTAMPTZ DEFAULT NULL,
  updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  encrypted_payload TEXT NOT NULL,
  encryption_iv TEXT NOT NULL,
  encryption_version INTEGER NOT NULL,
  content_hash TEXT NOT NULL,
  CONSTRAINT notes_launch_encrypted_only CHECK (
    title = '' AND
    content = '' AND
    encrypted_payload <> '' AND
    encryption_iv <> '' AND
    encryption_version IS NOT NULL AND
    content_hash <> ''
  )
);

-- Tags table
CREATE TABLE tags (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
  name TEXT NOT NULL,
  color TEXT NOT NULL DEFAULT 'stone',
  created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  UNIQUE(user_id, name)
);

-- Junction table (many-to-many)
CREATE TABLE note_tags (
  note_id UUID REFERENCES notes(id) ON DELETE CASCADE NOT NULL,
  tag_id UUID REFERENCES tags(id) ON DELETE CASCADE NOT NULL,
  PRIMARY KEY (note_id, tag_id)
);

-- Share links table
CREATE TABLE note_shares (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  note_id UUID REFERENCES notes(id) ON DELETE CASCADE NOT NULL,
  user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
  share_token VARCHAR(32) UNIQUE NOT NULL,
  encrypted_payload TEXT NOT NULL,
  encryption_iv TEXT NOT NULL,
  encryption_version INTEGER NOT NULL,
  expires_at TIMESTAMPTZ NOT NULL,
  revoked_at TIMESTAMPTZ DEFAULT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  CONSTRAINT note_shares_launch_encrypted_only CHECK (
    encrypted_payload <> '' AND
    encryption_iv <> '' AND
    encryption_version IS NOT NULL AND
    expires_at <= created_at + INTERVAL '30 days'
  )
);

-- Account deletion requests (server-owned; offboarding feature enabled after live verification)
CREATE TABLE account_deletion_requests (
  user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE PRIMARY KEY,
  requested_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  release_at TIMESTAMPTZ NOT NULL,
  cancelled_at TIMESTAMPTZ,
  status TEXT NOT NULL DEFAULT 'pending',
  attempt_count INTEGER NOT NULL DEFAULT 0,
  last_attempt_at TIMESTAMPTZ,
  next_attempt_at TIMESTAMPTZ,
  processing_started_at TIMESTAMPTZ,
  processing_worker_id TEXT,
  app_data_deleted_at TIMESTAMPTZ,
  released_at TIMESTAMPTZ,
  error TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  updated_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  CONSTRAINT account_deletion_requests_status_check CHECK (
    status IN ('pending', 'processing', 'cancelled', 'released', 'failed')
  ),
  CONSTRAINT account_deletion_requests_no_cancel_after_delete_check CHECK (
    app_data_deleted_at IS NULL OR (status <> 'cancelled' AND cancelled_at IS NULL)
  )
);

-- Short-lived server-verifiable sensitive-action confirmations
CREATE TABLE sensitive_action_confirmations (
  id UUID DEFAULT extensions.gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE NOT NULL,
  action TEXT NOT NULL,
  token_hash TEXT NOT NULL UNIQUE,
  method TEXT NOT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL,
  expires_at TIMESTAMPTZ NOT NULL,
  consumed_at TIMESTAMPTZ
);

-- Append-only account deletion worker audit
CREATE TABLE account_deletion_audit (
  id BIGSERIAL PRIMARY KEY,
  user_id UUID,
  user_id_hash TEXT,
  requested_at TIMESTAMPTZ,
  release_at TIMESTAMPTZ,
  attempt_count INTEGER,
  outcome TEXT NOT NULL,
  detail TEXT,
  worker_id TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW() NOT NULL
);
```

Vault access model (`add_account_vaults.sql`, design in
`docs/plans/2026-12-21-vault-table-design.md`). The web, the iPhone and Android read and
write this table, and need `schema_version` 2:
- `account_vaults` holds one row per account: the salts, wraps and key checks as JSON in `data`, and a `revision`. No key is stored.
- `authenticated` users may read their own row, insert `data`, and update `data` with `revision`. Nobody may delete it; it goes with the auth user.
- Every update must send the stored `revision` plus one. Triggers refuse anything else, a counter that goes down, a removed vault, and setup for an account that still has a key in `user_metadata`.
- A client treats a read that failed as "unavailable", never as "not set up": only no row, together with no key in a fresh `user_metadata`, opens the setup.
- `account_vaults_snapshot` is a temporary copy for migration B. No client role may read it. It is dropped by hand about a week after migration B.
- `user_metadata` still holds the old copy until migration B (`remove_old_vault_copies.sql`) replaces it with a fixed marker, `encryption_salt: "moved"` and `vault: { "version": 2 }`. An account set up since #400 has the marker already. Run `supabase/vault_copies_preflight.sql` first; `supabase/undo_remove_old_vault_copies.sql` puts the rows back. `schema_version` stays at 2.

Advisory minimum client versions (`add_min_client_versions.sql`, design in `docs/plans/2026-11-07-public-launch-plan.md`):
- Adds `min_web_version`, `min_ios_version` and `min_android_version` (`integer NOT NULL DEFAULT 1 CHECK (>= 1)`) to `public.schema_version`, leaving `schema_version.version` at 2.
- Readable by `authenticated` under the existing `schema_version_select_authenticated` policy; writable only from the SQL editor. Clients read these columns in a request separate from `version` and carry on if that request fails.

Account deletion access model:
- `authenticated` users may only `SELECT` their own deletion request row and may request/cancel through SECURITY DEFINER RPCs.
- `request_account_deletion(confirmation_token)` consumes a short-lived server-minted confirmation token before creating the 14-day release request.
- `cancel_account_deletion()` cancels only while `status` is `pending` or `failed` with `app_data_deleted_at IS NULL`. Once processing starts or app data is deleted, it raises `55000`.
- Email/password users mint confirmation tokens by verifying their password in `confirm-sensitive-action`.
- Google/GitHub users mint confirmation tokens by starting and verifying an email OTP in `confirm-sensitive-action`; typed-email confirmation is not accepted.
- `service_role`-only worker RPCs claim due rows without abandoning them after 10 attempts (23h retry backoff from attempt 10+), lock and verify processing state inside `delete_account_app_data` while stamping `app_data_deleted_at` in the same transaction, mark failures/skips, read aggregate backlog health (`get_account_deletion_health`), and write audit records.
- `process-account-deletions` sends optional Sentry failure/overdue alerts (counts and fixed codes only, no PII) and cron check-ins when `SENTRY_DSN` is configured.
- `ACCOUNT_OFFBOARDING_ENABLED` is `true` after production verification, a scheduler smoke test, and a throwaway-account deletion drill pass.

### Entity Relationship Diagram

```
┌─────────────┐       ┌─────────────┐       ┌─────────────┐
│   users     │       │    notes    │       │    tags     │
│  (auth)     │       │             │       │             │
├─────────────┤       ├─────────────┤       ├─────────────┤
│ id (PK)     │──┐    │ id (PK)     │    ┌──│ id (PK)     │
│ email       │  │    │ user_id(FK) │←───┤  │ user_id(FK) │
│ metadata    │  │    │ title       │    │  │ name        │
└─────────────┘  │    │ content     │    │  │ color       │
                 │    │ pinned      │    │  └─────────────┘
                 │    │ deleted_at  │    │
                 │    │ created_at  │    │
                 │    │ updated_at  │    │
                 │    └──────┬──────┘    │
                 │           │           │
                 │    ┌──────┴──────┐    │
                 │    │  note_tags  │    │
                 │    ├─────────────┤    │
                 │    │ note_id(FK) │────┘
                 │    │ tag_id(FK)  │─────┘
                 │    └─────────────┘
                 │
                 │    ┌─────────────┐
                 │    │ note_shares │
                 │    ├─────────────┤
                 └───→│ user_id(FK) │
                      │ note_id(FK) │
                      │ share_token │
                      │ expires_at  │
                      └─────────────┘
```

### TypeScript Types

```typescript
// Application types (src/types.ts)
interface Note {
  id: string;
  title: string;
  content: string;  // HTML
  createdAt: Date;
  updatedAt: Date;
  tags: Tag[];
  pinned: boolean;
  deletedAt?: Date | null;
}

interface Tag {
  id: string;
  name: string;
  color: TagColor;
  createdAt: Date;
}

type TagColor =
  | 'terracotta' | 'gold' | 'forest' | 'stone'
  | 'indigo' | 'clay' | 'sage' | 'plum';

type ViewMode = 'library' | 'editor' | 'changelog' | 'roadmap' | 'faded';

interface NoteShare {
  id: string;
  noteId: string;
  userId: string;
  shareToken: string;
  expiresAt: Date | null;
  createdAt: Date;
}
```

---

## State Management

### Application State (App.tsx)

```typescript
// Core state
const [notes, setNotes] = useState<Note[]>([]);
const [tags, setTags] = useState<Tag[]>([]);
const [view, setView] = useState<ViewMode>('library');
const [selectedNoteId, setSelectedNoteId] = useState<string | null>(null);

// UI state
const [searchQuery, setSearchQuery] = useState('');
const [selectedTags, setSelectedTags] = useState<string[]>([]);
const [theme, setTheme] = useState<Theme>('dark');

// Share state
const [shareToken, setShareToken] = useState<string | null>(null);
```

### Auth State (AuthContext)

```typescript
interface AuthContextType {
  user: User | null;
  loading: boolean;
  signIn: (email: string, password: string) => Promise<void>;
  signUp: (email: string, password: string, fullName: string) => Promise<void>;
  signInWithGoogle: () => Promise<void>;
  signInWithGitHub: () => Promise<void>;
  signOut: () => Promise<void>;
  resetPassword: (email: string) => Promise<void>;
  updatePassword: (newPassword: string) => Promise<void>;
  updateProfile: (fullName: string) => Promise<void>;
  isPasswordRecovery: boolean;
  isDeparting: boolean;
  daysUntilRelease: number | null;
  initiateOffboarding: () => Promise<void>;
  cancelOffboarding: () => Promise<void>;
}
```

### Real-time Subscriptions

```typescript
// Notes subscription (App.tsx)
supabase
  .channel('notes-changes')
  .on('postgres_changes', {
    event: '*',
    schema: 'public',
    table: 'notes',
    filter: `user_id=eq.${userId}`,
  }, handleNoteChange)
  .subscribe();

// Tags subscription (similar pattern)
```

---

## Service Layer

### Notes Service (src/services/notes.ts)

| Function | Description |
|----------|-------------|
| `fetchNotes()` | Fetch all active notes with tags (JOIN) |
| `createNote(title, content)` | Create new note |
| `updateNote(id, title, content, tagIds)` | Update note with retry logic |
| `softDeleteNote(id)` | Set deleted_at timestamp |
| `restoreNote(id)` | Clear deleted_at |
| `permanentDeleteNote(id)` | Hard delete |
| `toggleNotePin(id, pinned)` | Toggle pin status |
| `searchNotes(query)` | Full-text search |
| `fetchFadedNotes()` | Get soft-deleted notes |
| `cleanupExpiredFadedNotes()` | Delete notes > 30 days |
| `createNoteShare(noteId, expiresInDays)` | Create share link |
| `fetchSharedNote(token)` | Public fetch by token |

### Tags Service (src/services/tags.ts)

| Function | Description |
|----------|-------------|
| `fetchTags()` | Fetch all tags for user |
| `createTag(name, color)` | Create new tag |
| `updateTag(id, name, color)` | Update tag |
| `deleteTag(id)` | Delete tag |
| `addTagToNote(noteId, tagId)` | Associate tag |
| `removeTagFromNote(noteId, tagId)` | Remove association |
| `subscribeToTags(callbacks)` | Real-time subscription |

### Retry Logic (src/utils/withRetry.ts)

```typescript
const result = await withRetry(
  () => saveNote(note),
  {
    maxAttempts: 3,
    baseDelay: 1000,
    shouldRetry: (error) => isRetryableError(error),
  }
);
```

**Error Discrimination:**
- 4xx errors: Fail fast (client error)
- 5xx errors: Retry with backoff
- Network errors: Retry with backoff

---

## Security Architecture

### Row Level Security (RLS)

```sql
-- Notes policy
CREATE POLICY "Users can only access own notes"
ON notes FOR ALL
USING (auth.uid() = user_id);

-- Tags policy
CREATE POLICY "Users can only access own tags"
ON tags FOR ALL
USING (auth.uid() = user_id);

-- Share tokens (public read)
CREATE POLICY "Anyone can read shares by token"
ON note_shares FOR SELECT
USING (true);
```

### Launch Encryption Invariants

- Note `title` and `content` columns remain present for compatibility, but launch builds require them to be empty at rest.
- Note plaintext lives only in the unlocked client runtime. Supabase and IndexedDB store `encrypted_payload`, `encryption_iv`, `encryption_version`, and `content_hash`.
- Share links store encrypted payloads only. The decryption key is delivered in the URL fragment and never reaches Supabase. Share expiration is required and capped at 30 days.
- Sync, hydration, realtime cache writes, conflict resolution, and decrypted fetches fail closed when a note row is missing encryption fields or leaks plaintext into `title`/`content`.

### Input Sanitization

| Function | Location | Purpose |
|----------|----------|---------|
| `sanitizeHtml()` | src/utils/sanitize.ts | Clean HTML (DOMPurify) |
| `escapeHtml()` | src/utils/sanitize.ts | Escape special chars |

### Auth Error Sanitization

```typescript
// Prevent information disclosure
const sanitizeAuthError = (error: string): string => {
  if (error.includes('rate limit')) return 'Too many attempts';
  if (error.includes('network')) return 'Network error';
  if (error.includes('already registered')) return 'Account exists';
  return 'Authentication failed';
};
```

---

## Performance Optimizations

### Code Splitting

```typescript
// Lazy-loaded components (App.tsx)
const Editor = lazy(() => import('./components/Editor'));
const SettingsModal = lazy(() => import('./components/SettingsModal'));
const TagModal = lazy(() => import('./components/TagModal'));
const ShareModal = lazy(() => import('./components/ShareModal'));
const FadedNotesView = lazy(() => import('./components/FadedNotesView'));
const SharedNoteView = lazy(() => import('./components/SharedNoteView'));
const ChangelogPage = lazy(() => import('./components/ChangelogPage'));
const RoadmapPage = lazy(() => import('./components/RoadmapPage'));
```

### Bundle Analysis

| Chunk | Size | Load |
|-------|------|------|
| Initial (index) | 333 KB | Immediate |
| Editor | 407 KB | Lazy |
| Vendor Supabase | 185 KB | Lazy |
| Vendor Sentry | 18 KB | Lazy |
| Vendor React | 4 KB | Lazy |
| **Total** | **994 KB** | |

### Auto-Save Optimization

```typescript
// Debounced save (1.5s after typing stops)
const debouncedSave = useMemo(
  () => debounce((note) => saveNote(note), 1500),
  []
);
```

---

## Authentication Flows

### Email/Password Flow

```
┌──────────┐     ┌──────────┐     ┌──────────┐
│  Client  │────→│ Supabase │────→│  Email   │
│  Signup  │     │   Auth   │     │  Verify  │
└──────────┘     └──────────┘     └──────────┘
                       │
                       ↓
              ┌──────────────┐
              │   Session    │
              │   Created    │
              └──────────────┘
```

### OAuth Flow (Google/GitHub)

```
┌──────────┐     ┌──────────┐     ┌──────────┐
│  Client  │────→│ Supabase │────→│ Provider │
│  Button  │     │ Redirect │     │  Consent │
└──────────┘     └──────────┘     └──────────┘
                                       │
                       ┌───────────────┘
                       ↓
              ┌──────────────┐
              │   Callback   │
              │   + Session  │
              └──────────────┘
```

### Password Recovery Flow

```
┌──────────┐     ┌──────────┐     ┌──────────┐
│  Forgot  │────→│ Supabase │────→│  Email   │
│ Password │     │   Auth   │     │  Link    │
└──────────┘     └──────────┘     └──────────┘
                                       │
                       ┌───────────────┘
                       ↓
              ┌──────────────┐
              │ PASSWORD_    │
              │ RECOVERY     │
              │ Event        │
              └──────────────┘
                       │
                       ↓
              ┌──────────────┐
              │  New Pass    │
              │  Form        │
              └──────────────┘
```

---

## Error Handling

### Error Boundary

```typescript
// Catches React errors + chunk loading failures
class ErrorBoundary extends Component {
  componentDidCatch(error) {
    if (isChunkLoadError(error)) {
      // New deployment - auto refresh
      window.location.reload();
    } else {
      // Log to Sentry
      Sentry.captureException(error);
    }
  }
}
```

### Toast Notifications

```typescript
// Success/error feedback
toast.success('Note saved');
toast.error('Failed to save. Please try again.');
```

### Network Status

```typescript
// useNetworkStatus hook
const { isOnline } = useNetworkStatus();

// Show zen-style messages
if (!isOnline) {
  toast('Taking a moment offline...', { icon: '🌿' });
}
```

---

## Testing Strategy

### Unit Tests (Vitest)

| Category | Coverage |
|----------|----------|
| Components | Auth, Editor, HeaderShell, ChapteredLibrary, ShareModal, TagModal, TagBadge, ErrorBoundary |
| Utilities | formatTime, sanitize, temporalGrouping, exportImport, withRetry |
| Services | notes, tags |
| Hooks | useNetworkStatus |

### E2E Tests (Playwright)

| Spec File | Coverage |
|-----------|----------|
| auth.spec.ts | Login, signup, OAuth, password reset |
| notes.spec.ts | CRUD, pin, delete, search |
| tags.spec.ts | Create, edit, delete, filter |
| sharing.spec.ts | Create share, copy link, view shared |
| export-import.spec.ts | JSON/MD export, import |
| settings.spec.ts | Profile, password, theme |

### Test Commands

```bash
npm run test        # Watch mode
npm run test:run    # Single run
npm run e2e         # Playwright headless
npm run e2e:ui      # Playwright UI
npm run check       # Full CI: typecheck + lint + test + build
```

---

## Deployment Architecture

### Infrastructure

```
┌─────────────────────────────────────────────────────────┐
│                      VERCEL                              │
├─────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────┐  │
│  │   Edge      │  │   Build     │  │   Preview       │  │
│  │   CDN       │  │   Cache     │  │   Deployments   │  │
│  └─────────────┘  └─────────────┘  └─────────────────┘  │
│                                                          │
│  Auto-deploy from main branch                           │
│  Preview deployments for PRs                            │
└─────────────────────────────────────────────────────────┘
                           │
                           ↓
┌─────────────────────────────────────────────────────────┐
│                     SUPABASE                             │
├─────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────────┐  │
│  │  PostgreSQL │  │    Auth     │  │   Real-time     │  │
│  │  Database   │  │   (GoTrue)  │  │   (Phoenix)     │  │
│  └─────────────┘  └─────────────┘  └─────────────────┘  │
└─────────────────────────────────────────────────────────┘
                           │
                           ↓
┌─────────────────────────────────────────────────────────┐
│                      SENTRY                              │
├─────────────────────────────────────────────────────────┤
│  Error tracking (scrubbed; no session replay)           │
└─────────────────────────────────────────────────────────┘
```

### Environment Variables

```bash
VITE_SUPABASE_URL=https://xxx.supabase.co
VITE_SUPABASE_ANON_KEY=xxx
VITE_SENTRY_DSN=https://xxx@xxx.ingest.sentry.io/xxx  # Optional (web)
# Edge Function (process-account-deletions) optional secrets:
# SENTRY_DSN=https://xxx@xxx.ingest.sentry.io/xxx
# SENTRY_ENVIRONMENT=production
# SENTRY_CRON_MONITOR_SLUG=process-account-deletions
# SENTRY_CRON_SCHEDULE=30 3 * * *
```

### CI/CD Pipeline (GitHub Actions)

```yaml
jobs:
  fast-checks:
    - npm run typecheck
    - npm run lint

  full-tests:
    - npm run test:run
    - npm run build

  claude-review:
    - AI code review
```

---

## PWA Configuration

### Capabilities

| Feature | Status |
|---------|--------|
| Installable | Yes |
| Offline App Shell | Yes |
| Background Sync | No (planned) |
| Push Notifications | No |

### Service Worker

```javascript
// Workbox configuration (vite-plugin-pwa)
{
  // Updates install quietly and activate on the next clean page load.
  registerType: 'prompt',
  workbox: {
    globPatterns: ['**/*.{js,css,html,ico,png,svg,woff2}'],
    runtimeCaching: [
      {
        urlPattern: /^https:\/\/fonts\.googleapis\.com/,
        handler: 'CacheFirst',
      },
    ],
  },
}
```

---

## Appendix

### File Structure

```
src/
├── components/          # React components (28)
├── contexts/            # React contexts (1)
├── data/                # Static data (changelog, roadmap)
├── hooks/               # Custom hooks (1)
├── lib/                 # External lib config (supabase)
├── services/            # API service layer (2)
├── test/                # Test setup
├── themes/              # Theme configurations (4)
├── types/               # TypeScript types
├── utils/               # Utility functions (5)
├── App.tsx              # Main component
├── App.css              # App styles
├── index.css            # Design system + Tiptap
├── main.tsx             # Entry point
└── types.ts             # Core types
```

### Key Metrics

| Metric | Value |
|--------|-------|
| Lines of Code | 20,178 |
| React Components | 34 |
| Unit Tests | 453 |
| E2E Specs | 6 |
| Bundle (initial) | 333 KB |
| Bundle (total) | 994 KB |

---

*This specification is reverse-engineered from the implemented system and serves as living documentation.*
