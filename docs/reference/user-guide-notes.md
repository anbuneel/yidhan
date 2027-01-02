# Yidhan User Guide Notes

This document collects information for a future user guide. These are explanations and tips that would be helpful for users.

---

## Copy to Clipboard Options

Yidhan offers two ways to copy a note from the editor (via the export menu or `Cmd/Ctrl+Shift+C`):

### Copy as text (plain text)
**Best for:** Email, Slack, text fields, anywhere

Example output:
```
Morning Reflection

Tags: journal, mindfulness

Today I'm grateful for the quiet moments...
• First item
• Second item
```

- Strips all HTML formatting
- Universal compatibility
- Each paragraph, heading and list item is on its own line
- Lists become `•` bullets or `1.` numbers; a list inside a list is two spaces further in
- Each line of a quote starts with `> `
- Task lists become `[ ]` or `[x]`

### Copy with formatting (HTML)
**Best for:** Google Docs, Word, rich email composers, Notion

- Preserves **bold**, *italic*, headings, lists
- Paste into rich editors maintains structure
- Provides both HTML and plain text (app chooses best format)

### When to use which?

| Destination | Recommended Option |
|-------------|-----|
| Slack, Discord, SMS | Copy as text |
| Plain text email | Copy as text |
| Google Docs, Word | Copy with formatting |
| Rich email (Gmail compose) | Copy with formatting |
| Notion, Confluence | Copy with formatting |
| Terminal, code editor | Copy as text |

**Note:** The keyboard shortcut `Cmd/Ctrl+Shift+C` uses plain text (safer default).

---

## Keyboard Shortcuts

| Shortcut | Action | Where |
|----------|--------|-------|
| `Cmd/Ctrl + N` | Create new note | Library |
| `Cmd/Ctrl + Shift + K` | Focus search | Library |
| `Escape` | Save and go back | Editor |
| `Cmd/Ctrl + Shift + C` | Copy note to clipboard | Editor |
| `Cmd/Ctrl + B` | Bold | Editor |
| `Cmd/Ctrl + I` | Italic | Editor |
| `Cmd/Ctrl + U` | Underline | Editor |

---

## Slash Commands

Type `/` in the editor to access quick commands:

| Command | What it does |
|---------|-------------|
| `/h1`, `/h2`, `/h3` | Insert headings |
| `/bullet` | Start a bullet list |
| `/numbered` | Start a numbered list |
| `/todo` | Insert a task checkbox |
| `/quote` | Insert a blockquote |
| `/code` | Insert a code block |
| `/highlight` | Highlight text |
| `/divider` | Insert a horizontal line |
| `/date` | Insert today's date (e.g., "Dec 25, 2024") |
| `/time` | Insert current time (e.g., "3:30 PM") |
| `/now` | Insert date and time |

---

## Faded notes (soft delete)

When you delete a note, it moves to "Faded notes" instead of being permanently deleted.

- Notes rest in Faded notes for **30 days**
- Access via the profile menu → "Faded notes"
- **Restore**: Brings the note back to your library
- **Release**: Permanently deletes the note
- After 30 days, notes are automatically released

---

## Temporal Chapters

Notes are automatically organized by time:

- **Pinned**: Notes you've pinned (always at top)
- **This week**: Notes from today and the seven days before it
- **March, February, January**: One line for each month of this year
- **2026, 2025**: One line for each past year

Click a month or a year to open it, and again to close it. A library with fewer than 20
notes starts with everything open.

---

## Export Options

### From Library (profile menu)
- **Export (JSON)**: Full backup of all notes and tags
- **Export (Markdown)**: All notes in a single `.md` file
- **Import notes**: Restore from JSON, Markdown, or an encrypted `.yidhan` backup with its passphrase

A JSON export, a full backup or an encrypted backup of more than 1,000 notes or
10 MB is split into `…-part-1-of-3` files, because an import takes no more than
that at a time. The browser may ask to allow several downloads. Import each part.

### From Editor (export button)
- **Copy as text**: Copy to clipboard (plain text)
- **Copy with formatting**: Copy to clipboard (HTML)
- **Download (.md)**: Save note as Markdown file
- **Download (.json)**: Save note as JSON file

### Plain exports on the iPhone

Settings → Your notes has three exports. None is encrypted, and the screen says
so. Each goes to the share sheet as data; the phone writes no file of its own.
Locked notes are left out and the count is shown. Faded notes are not exported,
as on the web. A lock stops an export that is running and closes the share
sheet.

- **Export (JSON)** writes the web's JSON export, as before.
- **Export (Markdown)** writes the web's Markdown export byte for byte: the same
  note blocks, the same conversion, and the same raw HTML block when a
  conversion would lose something. The web writes one `.md` file, not a zip,
  and so does the phone.
- **Full backup (JSON)** writes the web's "Full backup" (version 2), with your
  email, your display name, every tag in the account and the links of your open
  letters. The phone reads these from the server, so it needs a connection. If
  the read fails, the phone writes no file and says why. The web writes the
  file anyway, with an empty share list.

Where the phone differs from the web:

- **A large Markdown export is split.** Over 10 MB it becomes
  `…-part-1-of-3.md` files; the web writes one file whatever its size. A full
  backup is split at 1,000 notes or 10 MB, as on the web; each part carries the
  profile, every tag and every letter link.
- **File names use the phone's local date.** The web uses the UTC date and the
  local time.
- **A letter whose note is locked or not on the phone** is listed as
  "Untitled", with its link. The web does the same with the notes it has
  loaded.

### Encrypted backup on the iPhone

Settings → Encrypted backup. The phone writes the same `.yidhan` file the web
does: the full account export, sealed with a backup passphrase chosen for that
backup (Argon2id, then AES-256-GCM). A phone backup restores on the web, and a
web backup restores on the phone. Where the phone differs from the web:

- **Large libraries are split**, as on the web, into `…-part-1-of-3.yidhan`
  files. Each part is sealed on its own with the same passphrase. A phone part
  carries the tags its notes use. Restore each part.
- **Locked notes are left out**, as in the JSON export, and the count is shown.
- **No profile or share list.** The phone holds neither, so a phone backup
  writes an empty profile and no share links. The web's import reads neither.
- **A phone backup lists only the tags its notes carry.** A web backup lists
  every tag.

Restore (Settings → Restore a backup) picks a file in Files, asks for its
backup passphrase, shows how many notes and tags it holds, and writes nothing
until Restore is tapped. It follows the web importer's rules: 10 MB file,
1,000 notes, the same schema checks and messages, the same HTML sanitizer, the
title rule and the tag name limits. Every restored note is a new note. Nothing
is matched, merged or replaced, so restoring the same backup twice gives two
copies, as on the web. A tag already in the account is matched by name,
ignoring case, and left as it is. A new tag whose name the account already has,
or that an earlier tag in the file already took, ignoring case, refuses the
restore with the web's words ("A tag with this name already exists").

Two things differ from the web on purpose:

- **All or nothing.** The phone writes the whole backup in one step. A lock,
  sign-out or failure part way leaves the library as it was. The web imports
  note by note and can stop part way.
- **Dates.** The web reads any date its browser can parse. The phone reads the
  ISO forms the export writes; any other date becomes the time of the restore.

Restore is only offered where the phone can write notes. Restored notes are
queued and sync when the phone is online.

### What Markdown import accepts

Markdown written elsewhere is parsed as Markdown, including a file that opens
with a literal block tag — `<p> tags define paragraphs...` — where the Markdown
below the opening line used to be returned as literal text. The passthrough
follows CommonMark: a raw HTML block runs until the first blank line, and
everything after it is parsed normally.

Yidhan's own Markdown export stores a note as one raw HTML block when the
conversion would otherwise be lossy, so those notes re-import unchanged. That
fallback is why a leading HTML block is honoured at all.

### How long a Markdown export takes

Every note is verified by converting it back and comparing, which is what stops
a lossy conversion corrupting a note silently. That check runs on every note, so
a whole-library export is real work — roughly a second per hundred notes, and
longer on a slow device. The app is unresponsive while it runs.

That is deliberate. The export has to hand the file to the browser in the same
breath as the click that asked for it, or the browser may refuse to save it at
all. Waiting is the price of a backup that actually arrives.

---

## Tips

### Pin important notes
Click the pin icon on any note card to keep it at the top of your library.

### Quick search
Press `Cmd/Ctrl + Shift + K` anywhere in the library to jump to search.

### Tag filtering
Click tags in the filter bar to show only notes with those tags. Click "All notes" to clear filters.

### Theme toggle
Click the sun/moon icon in the header to switch between light and dark themes.

---

*This document will be expanded as more user-facing features are added.*
