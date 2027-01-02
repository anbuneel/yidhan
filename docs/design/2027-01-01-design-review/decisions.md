# Design review: every decision and every suggestion

2027-01-01. Web and iPhone. Android follows each change the apps share.

**Only items marked "Agreed" are decided.** The rest is advice that the owner has not answered.
Nothing here is built unless it says so.

Codex reviewed the design first. Claude then checked each recommendation against the code and the
decision log, and drew the ones worth drawing. The owner decided from the drawings:
[Yidhan library, two ways](https://claude.ai/artifact/1d5KnbjEBRzQBsANwMbZzV) (private to the
owner). The agreed ones are copied in [pictures](pictures/).

The short version is in `DECISIONS.md`, 2027-01-01. This file has the detail a builder needs.

## Agreed

### One library page, with no separate Home

Web and iPhone. **Agreed.** Pictures: [web](pictures/library-web.jpg),
[iPhone](pictures/library-iphone.jpg)

A wall of cards does not scale to hundreds of notes. One page that stays short fixes that without
a second screen. From the top on the web: bundles, Pinned, This week, then a line for each month.
On the iPhone the bundles sit at the foot, above the search field, within reach of the thumb.

- **Turned down:** Codex's Home plus All notes. It costs a tap to reach the library, shows nearly
  the same thing twice when there are few notes, and puts bundles and pins above today's writing.
- **Drawn, not separately confirmed:** three pins and then "All 8"; six notes this week and then
  "All 13"; pins as plain rows on the iPhone; one Arrange button in place of the row of choices.

### Months replace the older chapters

Web, iPhone and Android. **Agreed**

Last week, This month, Earlier and Archive go. Pinned and This week stay. After them, each month
of this year gets one line with its count, and each past year gets one line. A month opens in
place, as chapters do now. A small library still starts with everything open.

People remember when they wrote something, and "Archive" sounds like a place you put things.
Chapters on the iPhone do not fold today, so folding is new there.

- **Turned down:** keeping the current chapters.

### A tag is drawn as a bundle of palm leaves

Web and iPhone. **Agreed**: "They feel right." Pictures: [closed](pictures/leaves-closed.jpg),
[open on the web](pictures/leaves-open-web.jpg), [open on the iPhone](pictures/leaves-open-iphone.jpg)

The first Tamil books were palm leaves tied in bundles, and the logo is already a leaf that is a
page. Each bundle is a tag the reader already has, so there is no new idea to learn, it works
offline, and the database does not change.

- **Shape:** a long thin strip with two holes.
- **Colour:** young-leaf green. No tan, no cream, no wood grain. Dark mode uses the dark greens.
- **Thread:** one, through the left hole. When the bundle is open it shows only between the leaves.
- **Thickness:** three steps, so a fuller tag looks thicker.
- **Text:** the tag name in Piazzolla at the left and the count at the right. A long title wraps
  without breaking the stack.
- **Turned down:** the first mockup (too short, brown, with a cord that bound nothing), and a fan
  of leaves for many tags (the same picture on every row tells you nothing).
- **Turned down for now:** smart collections. Their rules hold private words, so they would need
  encryption, a new table and the same rules in three apps.

### The editor: writing starts higher, and the page is quieter

Web and iPhone. **Agreed**: "It feels better." Pictures: [web](pictures/editor-web.jpg),
[web, empty note](pictures/editor-web-empty.jpg), [iPhone](pictures/editor-iphone.jpg) (left to
right: today, proposed, empty, ⋯ open, dark)

| | Today | Agreed |
|---|---|---|
| First line, web at 1280px | 240px down | 192px down |
| First line, iPhone | about 243pt down, from the code | 187pt down |
| Title of an empty note | large "Untitled" | small "Add a title" |
| Empty body | three messages in turn, larger and in italics | one still "Start writing.", set exactly like note text |
| Space between paragraphs, web | none | 0.6em, drawn as 12px |
| Under the title, web | tags, date, statistics icon, divider | tags and date. Statistics go in ⋯ |
| Under the title, iPhone | save status, with tags above the title | tags. "Synced" goes in the top bar |
| iPhone toolbar | 23 buttons that scroll, Bold tenth | B · I · H1 · Bullets · Checklist · Link · Undo · ⋯ |

On the iPhone, ⋯ opens a panel grouped as Text, Blocks, Insert and Edit. The full title height
stays reserved, so the text does not jump when a title is typed. An empty note shows no date.

- **Known cost:** older web notes with blank lines between paragraphs will look more spread out.
- **iPhone paragraphs do not change.** They already have 1em between them. Check Android, letters,
  print and card previews when the web changes.
- **Stays as it is:** the font, the line spacing, the desktop toolbar at the side, and the marigold
  glow at 8%, which the owner chose on 2026-11-24.
- **Turned down:** moving tags and dates below the text on new notes. They would sit in one place
  on a new note and another on an old one.

### Fix five bugs first

Web. **Agreed**

- A long email address runs off the screen at sign-up.
- After a password reset is sent the form stays open, and closing it asks "Discard changes?"
- "Swipe right to pin" never goes away.
- The Notes by choice shows during a word search, where it does nothing.
- The first letter typed in an empty note changes size and slant.

### The landing page is not part of this

**Agreed.** It is being redone separately. The owner does not like the ideas so far, so nothing in
the Codex proposal for it counts as a direction. One bug waits on that work: "Keep writing" drops
blank lines from a draft.

## Still open

| Question | Claude's advice |
|---|---|
| Add a Tamil typeface? This would reopen the 2026-11-09 decision | Yes, if the bundles ship. Today Tamil text looks different on each device. It costs download size |
| Where do you pick several tags, add one and edit one, once bundles replace the tag pills? | Not drawn yet |
| How do the leaves part when a bundle opens, and gather when it closes? | Make a working prototype first: 250 to 300ms, can be interrupted, nothing with reduced motion |
| Is the drawing true to real manuscripts? | Show it to someone who works with them before it ships |

## Not answered yet

### Claude would do these

| Suggestion | Where | Note |
|---|---|---|
| Account deletion says "We sent a code to…", and the button says "Schedule account deletion" | All | A bug. Waits for [anbuneel/yidhan#501](https://github.com/anbuneel/yidhan/pull/501) |
| The note fills the width of a phone | Web | The leaf corner looks clipped at full width |
| Focus mode fades to 60%, not 35% | Web | At 35% the faded text has a contrast of about 2 to 1 |
| "Copy text", beside "Copy with title" | Web, iPhone | |
| Focus mode | iPhone | After the toolbar |
| Larger type and two or three lines of preview on phone cards | Web | Match the iPhone app |
| Counts beside chapter names. No dashed dividers, no green bar | Web | |
| Calmer first visit: starter notes together, Arrange hidden until it is useful | Web | |
| A filled New note button and a smaller gap at the top | iPhone | |
| A card opens into its note | iPhone | iOS 18 and later. iOS 17 keeps the standard move |
| Return to the same place after a search | Web, iPhone | Today's behaviour was not checked |
| `#` to tag while writing, search in tags, counts on tags | All | More useful than collections |
| Sign-in like the iPhone's: small leaf, serif heading, left aligned | Web | |
| A "Check your inbox" screen with the full address on its own lines | Web | |
| Designed account emails, with a plain-text version | Web | Unexpected deletion emails should say to change the password |
| Create an account and reset a password in the app | iPhone | A new reader cannot start without the web today |
| "Your link is ready", with the warning right above Copy | Web, iPhone | |
| A beautiful page for the person who gets a letter | Web | Many people will meet Yidhan here first |

### Later, if readers ask

Typewriter scrolling, tagging many notes at once, setting a note aside, related notes, links between
notes, and "On this day".

### Claude would not do these

| Suggestion | Why not |
|---|---|
| A weaker marigold glow | The owner compared five strengths and chose 8% |
| Tighter line spacing | The current spacing is better for long text |
| A wide card for a single pin | Turned down on 2026-12-12 |
| The Yidhan name in place of "Library" on the iPhone | The title says where you are |
| Card previews all one height on the iPhone | Short notes should look short |
| Automatic tag suggestions | They interrupt writing to ask for filing |
| A red outline round "Stop sharing" | It would be the loudest thing on the screen |
| Greetings, streaks, quotes, statistics, sidebars and AI panels | Codex refused these too, and `PRODUCT.md` refuses most of them |

## Order of work

1. The five bugs. Done.
2. The editor. Done on the web and iPhone.
3. The library page, with months. Done on the web, iPhone and Android.
4. The bundles.
5. Sign-in, emails and letters.

Creating an account on the iPhone moves up if the App Store release comes first.
