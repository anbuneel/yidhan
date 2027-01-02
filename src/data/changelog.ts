export type ChangeType = 'feature' | 'improvement' | 'fix';

export interface ChangelogEntry {
  version: string;
  date: string;
  changes: { type: ChangeType; text: string }[];
}

export const changelog: ChangelogEntry[] = [
  { version: '3.51.0', date: '2027-01-01', changes: [
    { type: 'feature', text: 'On iPhone and Android, older notes are grouped by month, and past years by year, in place of Last week, This month, Earlier and Archive. Each is one line with a count, and opens in place' },
  ] },
  { version: '3.50.2', date: '2027-01-01', changes: [
    { type: 'fix', text: 'On a phone browser, a swipe to pin or unpin a note is no longer lost when your notes sync while your finger is on the card' },
  ] },
  { version: '3.50.1', date: '2027-01-01', changes: [
    { type: 'fix', text: 'On the web, saving a recovery key or a new passphrase no longer says nothing has changed when the connection is lost and the save may have worked' },
    { type: 'fix', text: 'On the web, choosing a version of a note that changed on two devices no longer makes the same copy twice when the first try fails' },
    { type: 'fix', text: 'On the web, words that could not be saved now also show on the changelog, legal and support pages, with Retry and Copy' },
    { type: 'fix', text: 'On the web, copying a note now says so when the browser does not allow it' },
  ] },
  { version: '3.50.0', date: '2027-01-01', changes: [
    { type: 'improvement', text: 'On iPhone, the editor is calmer: the title comes first, your words start higher on the screen, and an empty note says only “Add a title” and “Start writing.”' },
    { type: 'improvement', text: 'On iPhone, the toolbar has eight buttons that fit without scrolling, with Bold first. Everything else is behind ⋯, as words' },
  ] },
  { version: '3.49.0', date: '2027-01-01', changes: [
    { type: 'feature', text: 'On the web, older notes are grouped by month, and past years by year, in place of Last week, This month, Earlier and Archive. Each is one line with a count, and opens in place' },
    { type: 'improvement', text: 'On the web, a month you opened is still open when you come back from a note' },
  ] },
  { version: '3.48.0', date: '2027-01-01', changes: [
    { type: 'improvement', text: 'On the web, the editor is calmer: your words start higher on the page, paragraphs have space between them, and an empty note says only “Add a title” and “Start writing.”' },
    { type: 'improvement', text: 'On the web, word, sentence and character counts moved into the editor’s ⋯ menu' },
    { type: 'fix', text: 'On the web, a title of exactly two lines no longer fades at its end, and the low strokes of Tamil letters in a title are no longer cut off' },
  ] },
  { version: '3.47.0', date: '2027-01-01', changes: [
    { type: 'feature', text: 'The home page is now one note. Type a sentence and follow it to a phone, into a library and back' },
    { type: 'fix', text: 'Blank lines you type on the home page are kept when you move on to the editor' },
  ] },
  { version: '3.46.0', date: '2027-01-01', changes: [
    { type: 'feature', text: 'On Android, you can make a recovery key in Settings, or replace the one you have' },
    { type: 'improvement', text: 'On Android, setting up a new account is shorter: save your six-word passphrase, type two of the words back, and start writing. A recovery key is optional with that passphrase, and your library reminds you once if you have none' },
  ] },
  { version: '3.45.0', date: '2027-01-01', changes: [
    { type: 'feature', text: 'On iPhone, you can make a recovery key in Settings, or replace the one you have' },
    { type: 'improvement', text: 'On iPhone, setting up a new account is shorter: save your six-word passphrase, type two of the words back, and start writing. A recovery key is optional with that passphrase, and your library reminds you once if you have none' },
  ] },
  { version: '3.44.1', date: '2027-01-01', changes: [
    { type: 'fix', text: 'On the web, asking for a password reset now shows where the link was sent, and closing that screen no longer asks about unsaved changes' },
    { type: 'fix', text: 'On the web, a long email address no longer runs off the screen after you sign up' },
  ] },
  { version: '3.44.0', date: '2027-01-01', changes: [
    { type: 'improvement', text: 'On the web, setting up a new account is shorter: save your six-word passphrase, type two of the words back, and start writing. A recovery key is optional with that passphrase. One reminder in your library replaces the offer after every unlock' },
  ] },
  { version: '3.43.11', date: '2027-01-01', changes: [
    { type: 'fix', text: 'On the web, the first letter you type in an empty note no longer changes size and slant' },
    { type: 'fix', text: 'On the web, “Swipe right to pin a note” goes away after three visits, or as soon as you pin a note' },
    { type: 'fix', text: 'On the web, a word search no longer shows the chapter and order choices, which it does not use' },
  ] },
  { version: '3.43.10', date: '2026-12-28', changes: [
    { type: 'improvement', text: 'On Android, an outdated build now pauses sending changes and asks you to update before setting up a new account or sharing a new letter, while keeping local reading, saving, pulling, export, stopping shared letters, recovery-key reset, and account deletion available' },
  ] },
  { version: '3.43.9', date: '2026-12-28', changes: [
    { type: 'fix', text: 'On the web, a synced note no longer says “Saved here” for a moment after a save' },
  ] },
  { version: '3.43.8', date: '2026-12-28', changes: [
    { type: 'improvement', text: 'On iPhone, an outdated build now pauses sending changes and asks you to update before setting up a new account or sharing a new letter, while keeping local reading, saving, pulling, export, stopping shared letters, recovery-key reset, and account deletion available' },
  ] },
  { version: '3.43.7', date: '2026-12-28', changes: [
    { type: 'improvement', text: 'On the web, an outdated browser tab now pauses sending changes and asks you to reload to update, while keeping local reading, saving, pulling, export, stopping shared letters, and account deletion available' },
    { type: 'fix', text: 'On the web, an automatic session timeout now keeps unsent local edits for your account, and signing out by hand warns before discarding unsent changes' },
  ] },
  { version: '3.43.6', date: '2026-12-28', changes: [
    { type: 'fix', text: 'On the web, a slow first download in a new browser no longer puts older words over newer ones or hides a note added meanwhile, and your notes show as soon as it ends' },
  ] },
  { version: '3.43.5', date: '2026-12-28', changes: [
    { type: 'fix', text: 'On the web, moving a note to Faded notes now reaches your other devices within seconds, not up to a minute later. So do restoring or deleting a faded note, pins, tags, new notes and imports' },
  ] },
  { version: '3.43.4', date: '2026-12-28', changes: [
    { type: 'fix', text: 'On the web, a change that arrives late no longer puts older words over newer ones in a note' },
  ] },
  { version: '3.43.3', date: '2026-12-28', changes: [
    { type: 'fix', text: 'On the web, notes no longer disappear from a browser when your sign-in ends while the app is open. A browser that is missing notes gets them back the next time it syncs' },
    { type: 'fix', text: 'On the web, a change that waits when your sign-in ends is kept and sent after you sign in again' },
  ] },
  { version: '3.43.2', date: '2026-12-27', changes: [
    { type: 'fix', text: 'On iPhone, the title of a new note no longer moves down while you type' },
  ] },
  { version: '3.43.1', date: '2026-12-26', changes: [
    { type: 'improvement', text: 'An encrypted backup file that no Yidhan app could have made is now refused on the web too, as on the phones, with the reason. Every backup you have made still opens' },
    { type: 'improvement', text: 'On iPhone, a passphrase or recovery key you change on the web now works there too' },
    { type: 'improvement', text: 'On iPhone, two devices can no longer overwrite each other’s new passphrase' },
  ] },
  { version: '3.43.0', date: '2026-12-26', changes: [
    { type: 'improvement', text: 'If you save a new passphrase or recovery key on two devices at once, the second is now told, and neither change is lost. A change made on another device is picked up when you come back to the app' },
    { type: 'fix', text: 'If Yidhan cannot reach your account on a new device, it now says so and lets you try again' },
    { type: 'fix', text: 'If the recovery key record in your account is damaged, Yidhan now says so and leaves it alone. Before, a new recovery key replaced it' },
    { type: 'feature', text: 'On iPhone, your passphrase and Face ID open your notes without a connection' },
    { type: 'improvement', text: 'On iPhone, a passphrase changed on another phone locks the app as soon as it is back online, and keeps your unsent words' },
  ] },
  { version: '3.42.14', date: '2026-12-26', changes: [
    { type: 'improvement', text: 'The privacy and support pages now cover the Android and iPhone apps, and say what is kept after you delete your account' },
    { type: 'fix', text: 'Import notes on the web lets you pick an encrypted .yidhan backup, and asks for its passphrase' },
    { type: 'fix', text: 'On iPhone, a note that changed on two devices can be pinned, tagged, deleted and restored before you choose a version' },
    { type: 'fix', text: 'On iPhone, a lost connection no longer makes a change stop and wait for Retry' },
    { type: 'fix', text: 'On iPhone, auto-lock can lock your notes while the app is in the background, when iOS allows it' },
    { type: 'fix', text: 'On iPhone, a letter whose link did not arrive the first time shows the same link when you try again' },
    { type: 'fix', text: 'On iPhone, the list button no longer joins two separate lists inside an item' },
    { type: 'fix', text: 'On iPhone, saving a new passphrase again without a connection no longer says nothing has changed when it may have' },
  ] },
  { version: '3.42.13', date: '2026-12-26', changes: [
    { type: 'fix', text: 'A change from another device no longer goes missing when you write here before it arrives. Your notes are read once more in full after this update' },
    { type: 'fix', text: 'Deleting a faded note for good no longer deletes a version from another device that you have not seen. You choose a version first' },
    { type: 'fix', text: 'Half an emoji in a note no longer keeps the note from opening on your phone. Edit an affected note once to fix it' },
  ] },
  { version: '3.42.12', date: '2026-12-25', changes: [
    { type: 'fix', text: 'On iPhone, a note you tag there can be shared as a letter once the tag has synced' },
  ] },
  { version: '3.42.11', date: '2026-12-25', changes: [
    { type: 'fix', text: 'Pinning or deleting a note deep in a long chapter keeps your place' },
    { type: 'fix', text: 'The selected note card, New note and Scroll to top show a ring when you use the keyboard' },
    { type: 'fix', text: 'Ctrl+Shift+C copies the open note on Windows and Linux' },
    { type: 'fix', text: 'Find and replace no longer matches across a line break' },
    { type: 'fix', text: 'Printing a recovery key prints only the key, even with a note open' },
    { type: 'fix', text: 'Fixes for shared note links, password reset, the Password tab, blocked site data and tabs left open during an update' },
  ] },
  { version: '3.42.10', date: '2026-12-25', changes: [
    { type: 'fix', text: 'On iPhone, when a note changed on two devices and you keep this one\'s version, it stays in your library even if the other device had faded it' },
    { type: 'fix', text: 'On iPhone, the App Switcher no longer shows faded notes, tags or a link\'s address' },
    { type: 'fix', text: 'On iPhone, a pause while typing Japanese or Chinese no longer saves the last paragraph without its alignment or outside its quote' },
  ] },
  { version: '3.42.9', date: '2026-12-25', changes: [
    { type: 'fix', text: 'Practice notes move into a new account one by one. Before, one note with a title over 200 characters held up the rest and could copy some of them again' },
    { type: 'fix', text: 'Practice notes keep their pins and dates when they move into your account' },
    { type: 'fix', text: 'The Practice Space now says when your browser could not save a note. Before, it said "Saved here" and the words were gone after a reload' },
  ] },
  { version: '3.42.8', date: '2026-12-25', changes: [
    { type: 'fix', text: '"What\'s new" and the roadmap show their entries again. Before, they could stay blank below the heading' },
    { type: 'fix', text: 'Copy as text keeps each paragraph, heading, list item and line break on its own line, and each numbered list counts from its own start' },
    { type: 'fix', text: '"Delete all" in Faded notes now also deletes a note you faded a moment before. Before, it could stay on your other devices' },
    { type: 'fix', text: 'A tag you added on one device goes away there when you remove it on another' },
  ] },
  { version: '3.42.7', date: '2026-12-25', changes: [
    { type: 'fix', text: 'Auto-lock and the sign-out timer now count the time your computer was asleep. Before, the first click after waking could start a new period and leave your notes open' },
    { type: 'fix', text: 'If the app cannot check whether your account is set to be deleted, it now tries again until it can. Before, one failed check meant you were not asked whether to stay' },
    { type: 'fix', text: 'You can no longer press Cancel while your password is being checked before deleting your account. It closed the screen, but the deletion went ahead' },
    { type: 'fix', text: 'JSON exports and backups of more than 1,000 notes or 10 MB are now split into several files, so each one can be imported again. Before, they were one file that import refused' },
    { type: 'fix', text: 'The downloads offered before you delete your account now say how many notes were left out because they could not be opened on this device' },
  ] },
  { version: '3.42.6', date: '2026-12-25', changes: [
    { type: 'fix', text: 'When a note changed on two devices and you press "Not now", both versions are kept and you are asked again when you open the note, refresh or start the app. Before, the question did not come back until you edited the note' },
    { type: 'fix', text: 'If saving your choice fails, the screen stays open so you can try again' },
    { type: 'fix', text: 'An edit made on a third device while you are choosing is no longer replaced' },
    { type: 'fix', text: 'Pinning, fading or restoring a note while offline no longer hides or replaces an edit made on another device' },
    { type: 'fix', text: 'A note you edited here and deleted for good on another device no longer comes back unless you restore it' },
  ] },
  { version: '3.42.5', date: '2026-12-25', changes: [
    { type: 'fix', text: 'When you edit the same note on two devices, the web app now shows both versions and asks which to keep. Before, that screen did not open on the web, and the edit sent last replaced the other one' },
    { type: 'fix', text: 'An edit that arrives from another device no longer replaces words this device has not sent yet' },
    { type: 'fix', text: 'You are not asked to choose when nothing you wrote is at stake, such as after an import, when the other device only pinned the note, or when the connection dropped during a save' },
  ] },
  { version: '3.42.4', date: '2026-12-25', changes: [
    { type: 'fix', text: 'A dropped connection no longer blocks a change. Before, one failed request marked it blocked until you pressed Retry. Now it waits and is sent by itself once the connection is back' },
    { type: 'fix', text: 'Retry no longer undoes something newer. Before, if fading a note was blocked and you then restored it, Retry could fade it again. The same could happen with a pin or a tag' },
    { type: 'fix', text: 'Deleting a tag, or permanently deleting a note, just after tagging no longer leaves a "1 blocked" warning that Retry could not clear' },
  ] },
  { version: '3.42.3', date: '2026-12-25', changes: [
    { type: 'fix', text: 'Error reports from the web app no longer include the titles of notes you opened. If something went wrong, a report could carry the title, or the first line of an untitled note, for notes opened earlier in that session. It could also carry a tag name. Reports no longer record clicks, key presses or console messages' },
  ] },
  { version: '3.42.2', date: '2026-12-24', changes: [
    { type: 'fix', text: 'If an earlier save of a note never finishes, the note now says "Not saved" after 10 seconds and offers Retry and Copy. Before, newer words waited behind it with no sign that they were not saved' },
    { type: 'fix', text: 'The notice for words left unsaved in a note you closed now gives the reason when there is one to give' },
  ] },
  { version: '3.42.1', date: '2026-12-22', changes: [
    { type: 'fix', text: 'Signing out now works with no connection. Before, the notes on the device were removed but you stayed signed in, to an empty library. Other devices stay signed in if you sign out while offline' },
  ] },
  { version: '3.42.0', date: '2026-12-22', changes: [
    { type: 'feature', text: 'A new page, Compare, puts Yidhan beside 11 popular note and writing apps in one table. Open an app below the table for the details and where we checked them. The link is at the foot of each page' },
  ] },
  { version: '3.41.1', date: '2026-12-21', changes: [
    { type: 'fix', text: 'Signing in on a new browser or Android device now brings down your whole library. With more than 1,000 notes, the older ones could be missing on that device, though they were always safe on the server. The app reads your library once more the next time it opens, so a device that missed some gets them back' },
  ] },
  { version: '3.41.0', date: '2026-12-20', changes: [
    { type: 'feature', text: 'On iPhone, notes with centred or aligned text, and list items that hold more than one paragraph, a quote, code or a divider, can now be edited. Before, they opened read-only. A new Align center button in the editor toolbar centres text, and a hardware keyboard has the same alignment shortcuts as the web' },
  ] },
  { version: '3.40.3', date: '2026-12-20', changes: [
    { type: 'fix', text: 'If another device changed a note while your words were being saved, typing on could write over that change with no copy. Now the "Updated on another device" notice stays, and the other device\'s version is kept as a new note before your words are saved over it' },
  ] },
  { version: '3.40.2', date: '2026-12-20', changes: [
    { type: 'fix', text: 'On iPhone, Full backup (JSON) now makes a file when you have no notes, or none this phone can open. It holds your email, tags and letter links, as the web\'s backup does' },
  ] },
  { version: '3.40.1', date: '2026-12-20', changes: [
    { type: 'fix', text: 'A Markdown export now imports back whole when a note has a code block with an empty line in it. Before, the code block stopped at the empty line and the rest of the note came back as raw text' },
  ] },
  { version: '3.40.0', date: '2026-12-20', changes: [
    { type: 'improvement', text: 'Buttons, menus, tags, dates and other controls on the web are now set in a sans-serif, Commissioner. Your notes, their titles and the words on cards stay in Piazzolla, so what you wrote stands apart from the app around it. Dates are no longer in italics. Your chosen writing font still changes only your notes' },
  ] },
  { version: '3.39.0', date: '2026-12-20', changes: [
    { type: 'improvement', text: 'The iPhone app now sets buttons, tags, dates, settings and hints in a sans typeface, Commissioner, as the web will. Your notes, titles and headings stay in Piazzolla. Dates are no longer in italics' },
  ] },
  { version: '3.38.0', date: '2026-12-20', changes: [
    { type: 'improvement', text: 'The iPhone app has a new typeface for your notes, Piazzolla. Its small letters are taller than the old one\'s, so text is as easy to read at a smaller size, and the library shows as many notes as before' },
  ] },
  { version: '3.37.0', date: '2026-12-20', changes: [
    { type: 'improvement', text: 'A new typeface on the web, Piazzolla. Its letters are taller, so small text is easier to read. Cyrillic and Greek notes are set in it too, and the landing page loads one font where it loaded two. If you chose Literata or Courier Prime as your writing font, nothing changes' },
  ] },
  { version: '3.36.0', date: '2026-12-20', changes: [
    { type: 'feature', text: 'On iPhone, notes with quotes, code blocks or divider lines can now be edited. Before, they opened read-only. Three new buttons in the editor toolbar add them, and typing > , three backticks or --- at the start of a line works as on the web' },
  ] },
  { version: '3.35.0', date: '2026-12-19', changes: [
    { type: 'feature', text: 'The iPhone app can export your notes as Markdown, and make a full backup with your email and letter links, as the web does. Both are plain files, not encrypted, and go to the share sheet' },
  ] },
  { version: '3.34.0', date: '2026-12-19', changes: [
    { type: 'feature', text: 'On iPhone, notes with links can now be edited. Before, they opened read-only. A new Link button in the editor toolbar adds, changes or removes a link, and opens it outside the app. Typing a web address followed by a space makes it a link, as on the web' },
  ] },
  { version: '3.33.0', date: '2026-12-19', changes: [
    { type: 'feature', text: 'On iPhone, notes with underline, strikethrough, inline code or highlight can now be edited. Before, they opened read-only. Four new buttons in the editor toolbar add them, and a hardware keyboard has the same shortcuts as the web' },
  ] },
  { version: '3.32.0', date: '2026-12-19', changes: [
    { type: 'feature', text: 'The iPhone app can make and restore encrypted backups (.yidhan) in Settings. A backup made on the phone restores on the web, and a web backup restores on the phone. A large library is split into files the web can restore' },
  ] },
  { version: '3.31.3', date: '2026-12-19', changes: [
    { type: 'fix', text: 'If you have unsaved words in a note and another device changes it, the other device\'s version is now kept as a new note before your words are saved over it. Before, autosave wrote over it after a moment and no copy was kept' },
  ] },
  { version: '3.31.2', date: '2026-12-19', changes: [
    { type: 'improvement', text: 'With many tags, the tag row above your notes now shows two rows on a phone too, with +N to show the rest. A tag you have selected always stays in view' },
    { type: 'fix', text: 'On a computer, the +N button that shows more tags was hidden, and the second row of tags could be cut in half. It now always shows at the end of the second row' },
  ] },
  { version: '3.31.1', date: '2026-12-19', changes: [
    { type: 'fix', text: 'A tag you create, rename or delete no longer flips back for a moment when your notes refresh at the same time' },
    { type: 'fix', text: '“Never sign out” now ends after 90 days even if the app stays open the whole time. Before, a tab or installed app left open kept it past day 90' },
  ] },
  { version: '3.31.0', date: '2026-12-17', changes: [
    { type: 'improvement', text: 'A new landing page. Type a note on it and see the encrypted copy we would get. If you keep writing or create an account, your words come with you' },
  ] },
  { version: '3.30.6', date: '2026-12-16', changes: [
    { type: 'improvement', text: 'A large library no longer pauses for a moment just after it opens. Search now gets ready in small steps in the background' },
  ] },
  { version: '3.30.5', date: '2026-12-15', changes: [
    { type: 'fix', text: 'When a change from another device arrives in the note you have open, the cursor stays where you were writing. Before, it jumped to the end of the note' },
  ] },
  { version: '3.30.4', date: '2026-12-15', changes: [
    { type: 'fix', text: 'If you are writing in a note while another device fades it, the note now stays open with your words, and you choose which version to keep. Before, it closed and moved to Faded with your newest words not yet saved to it' },
  ] },
  { version: '3.30.3', date: '2026-12-15', changes: [
    { type: 'fix', text: 'While you write, the cursor no longer jumps to the end of the note, for example out of a list onto a new line. A copy of your previous save, sent back by the server, had been replacing the words you had just typed' },
  ] },
  { version: '3.30.2', date: '2026-12-14', changes: [
    { type: 'fix', text: 'The app no longer shows an error screen when the browser blocks the live connection. Your notes still sync; changes from other devices arrive on the next sync instead of at once' },
  ] },
  { version: '3.30.1', date: '2026-12-14', changes: [
    { type: 'fix', text: 'A change made on another device now shows up here without a reload. The browser had been blocking the live connection' },
  ] },
  { version: '3.30.0', date: '2026-12-12', changes: [
    { type: 'improvement', text: 'Focus mode now fills the window, and the paragraph you are writing stays at full strength while the others fade' },
    { type: 'feature', text: 'Select some text to see how many words, sentences and characters it holds. Writing details, beside the date, now counts sentences too' },
    { type: 'feature', text: 'Print a note or save it as a PDF: choose Print or save as PDF in Note actions, or use your browser’s Print' },
    { type: 'feature', text: 'Writing font: write in Literata or Courier Prime, a typewriter face, from Settings → Editor. Newsreader stays the default' },
  ] },
  { version: '3.29.0', date: '2026-12-12', changes: [
    { type: 'feature', text: 'List view: show your library one line per note. Choose View, then List, above your notes. Cards stay the default, and the choice is remembered on this device' },
    { type: 'improvement', text: 'A Notes button in the note header takes you back to your notes. On a phone it sits where the logo was. It saves first; if the save fails, the note stays open with your words' },
    { type: 'improvement', text: 'Delete moved out of the note header. It is now the last item in the Note actions menu (the icon beside the theme switch, named Share and export until now)' },
    { type: 'improvement', text: 'Tapping the sample note on the home page opens that note in the Practice Space, ready to edit. Before, it opened a blank note. Try writing still opens a blank note' },
    { type: 'improvement', text: 'Pinned notes show a plain marigold bookmark' },
    { type: 'improvement', text: 'A new note opens with the cursor in the note, so you can start writing at once. The title is optional. Press ↑ on the first line to reach it' },
    { type: 'improvement', text: 'A note with no title shows its first line on its card' },
    { type: 'improvement', text: 'Pinned notes show as full cards, like the rest of your library' },
    { type: 'improvement', text: 'Long note previews end with an ellipsis. Before, the last lines faded out' },
    { type: 'improvement', text: 'A search that finds nothing offers Clear search, and Search all notes when a tag filter is on' },
    { type: 'improvement', text: 'Going back from a note puts keyboard focus on its card' },
    { type: 'improvement', text: 'Share as letter says in plain words who can read the link and when it stops working. "Revoke" is now "Stop sharing"' },
    { type: 'improvement', text: 'The export menus say that exported files are not encrypted' },
    { type: 'improvement', text: 'Screen readers hear how many notes match a search once you stop typing' },
    { type: 'improvement', text: 'The keyboard shortcuts list includes Enter and ↑ for moving between the title and the note' },
    { type: 'improvement', text: 'The Practice Space no longer starts with a pinned welcome note' },
    { type: 'fix', text: 'In the Practice Space, the search box no longer covers the header on a tablet or a narrow window. Below 1024 pixels wide it has its own row' },
    { type: 'fix', text: 'The Practice Space shows one "Create an account" prompt at a time, not two' },
    { type: 'fix', text: 'On phones and tablets, the pin and delete buttons on note cards are easier to see' },
    { type: 'fix', text: 'Passphrase setup now says your account signs you in. Before, it said your password does, which is not true if you sign in with Google or GitHub' },
  ] },
  { version: '3.28.2', date: '2026-12-11', changes: [
    { type: 'fix', text: 'A note title with < or & now saves and shows exactly as you typed it. Before, a title like "a < b & c" showed as "a &lt; b &amp; c", and anything after a < followed by a letter was lost. A title already saved that way shows as before; edit it once to fix it' },
    { type: 'fix', text: 'Note previews and search results show & and < as written, not as &amp; and &lt;' },
  ] },
  { version: '3.28.1', date: '2026-12-11', changes: [
    { type: 'fix', text: 'Settings now opens when you click it from a note, Faded notes, or any info page while signed in. Before, clicking Settings outside the library did nothing' },
  ] },
  { version: '3.28.0', date: '2026-12-06', changes: [
    { type: 'feature', text: 'A New note button in the editor. On a computer it is the + at the top right; on any screen it sits beside Return to notes at the end of the note. It saves the note you are in first. If that save fails, the note stays open with your words' },
    { type: 'feature', text: 'A wider page for the editor. In Settings → Editor, choose Page width: Wide to fit more words on each line on a large screen. Phones look the same either way' },
    { type: 'improvement', text: 'Spelling is checked as you write, in your browser\'s language. Right-click a word with a wavy underline to pick a correction. The check runs in your browser; your words are not sent anywhere' },
    { type: 'fix', text: 'Esc now works while you write. It leaves focus mode, and a second Esc saves and returns to your notes. Before, Esc did nothing while the cursor was in the note' },
  ] },
  { version: '3.27.11', date: '2026-12-05', changes: [
    { type: 'fix', text: 'The app no longer loads twice on the first visit after an update. The update now finishes the next time you leave the tab, and never while a note is open or a save is waiting' },
  ] },
  { version: '3.27.10', date: '2026-12-04', changes: [
    { type: 'fix', text: 'The / menu in a note now scrolls when it is taller than the screen allows, by wheel, touch or arrow keys. Before, the commands at the bottom were cut off and could not be seen' },
  ] },
  { version: '3.27.9', date: '2026-12-04', changes: [
    { type: 'improvement', text: 'Long note titles take less room. A title past 60 characters is set a size smaller, and a very long one rests at two lines. Click the title to see and edit all of it' },
    { type: 'improvement', text: 'A short note now sits on a taller page, about 60% of the screen, so it reads as a page and not a small card. The page still grows as you write' },
    { type: 'fix', text: 'On a phone, the time bar at the bottom of the library fades back after it appears for a new section. Before, it stayed fully shown until you scrolled up or touched the screen' },
    { type: 'fix', text: 'On the home page, the three sample note links are now named by the title and preview you see. Voice control can open one by saying its title' },
  ] },
  { version: '3.27.8', date: '2026-11-28', changes: [
    { type: 'fix', text: 'On a phone or a narrow window, Ctrl+K (Cmd+K on a Mac) now puts the cursor in the search box. Before, it did nothing below 640 pixels wide' },
  ] },
  { version: '3.27.7', date: '2026-11-28', changes: [
    { type: 'improvement', text: 'The library paints sooner on open. Search indexing now runs after your notes appear or when you open search, and uses less memory' },
  ] },
  { version: '3.27.6', date: '2026-11-28', changes: [
    { type: 'fix', text: 'On a touchscreen laptop or a tablet with a trackpad, clicking a note in the library works again. A mouse or trackpad click on a note, or on its pin or delete button, did nothing a moment after the library loaded' },
  ] },
  { version: '3.27.5', date: '2026-11-28', changes: [
    { type: 'fix', text: 'Opening a damaged or tampered backup file can no longer freeze or crash the app. A file that asks for an unreasonable amount of work to unlock is now refused as damaged before any work starts' },
  ] },
  { version: '3.27.4', date: '2026-11-28', changes: [
    { type: 'improvement', text: 'The app opens straight to your library when it loads quickly. It no longer shows a loading screen for a fraction of a second on every visit; the loading screen now appears only when loading takes longer' },
  ] },
  { version: '3.27.3', date: '2026-11-27', changes: [
    { type: 'improvement', text: 'The unlock screen no longer freezes while your passphrase is checked. The work that turns your passphrase into your key now runs in the background, so the screen keeps responding. Unlocking takes about as long as before' },
  ] },
  { version: '3.27.2', date: '2026-11-27', changes: [
    { type: 'improvement', text: 'The library opens and scrolls faster when you have long notes. Cards now prepare only the preview they show instead of processing the whole note' },
    { type: 'improvement', text: 'Returning to the library from a note shows your cards immediately, and search results appear sooner as you type' },
    { type: 'improvement', text: 'The sync indicator updates as soon as a change is saved or synced, including changes made in another tab. It no longer checks every ten seconds, which saves battery' },
    { type: 'fix', text: 'On a phone, the Settings sheet no longer slides back off the screen the first time you open it' },
  ] },
  { version: '3.27.1', date: '2026-11-27', changes: [
    { type: 'improvement', text: 'The app loads less code before your library shows. Sign-in, the Practice Space, sharing, export and a few rare dialogs now load when you open them, and Settings no longer loads the editor' },
    { type: 'improvement', text: 'Error reports no longer include session replay. Nothing records the page while you write; Sentry still receives crash reports, with your notes stripped out' },
    { type: 'improvement', text: 'Sentry no longer receives performance timings. It gets crash reports only, and the app has less code to load' },
  ] },
  { version: '3.27.0', date: '2026-11-27', changes: [
    { type: 'feature', text: 'Start a note from the app icon. In the installed app, long-press or right-click the icon and choose New note. If you are signed out or locked, you sign in or unlock first' },
    { type: 'feature', text: 'Ctrl+Alt+N (Cmd+Option+N on a Mac) starts a new note from inside a note. The note you are in is saved first. In the library, N still does it' },
  ] },
  { version: '3.26.3', date: '2026-11-27', changes: [
    { type: 'fix', text: 'Undo no longer brings back text that another device has since replaced. Before, pressing undo after a note updated from another device restored the old text and saved it over the other edit. Undo of your own typing after the update still works' },
    { type: 'fix', text: 'When a note shows "Updated on another device" and you choose Load changes, the words on your screen are kept as a new note named "(my version)". If they cannot be kept, nothing is replaced' },
  ] },
  { version: '3.26.2', date: '2026-11-27', changes: [
    { type: 'improvement', text: 'Screen readers now hear when a search finds nothing, and hear sign-in, unlock and password errors as they appear' },
    { type: 'improvement', text: 'Settings tabs work like tabs: arrow keys move between them, and screen readers say which one is open' },
    { type: 'improvement', text: 'The editor’s Share and export menu works from the keyboard. Arrow keys move through it, and Escape closes it without leaving the note' },
    { type: 'fix', text: 'The chapter dots beside the library now appear when you Tab to them, and the dots on a phone show a focus ring' },
    { type: 'fix', text: 'A note picked with J or K is now one Tab stop, not two' },
  ] },
  { version: '3.26.1', date: '2026-11-27', changes: [
    { type: 'fix', text: 'Refresh, resolving a sync conflict, retrying a locked note and importing no longer undo a change you make while they run. A note you create, edit, pin or delete at that moment stays as you left it' },
    { type: 'fix', text: 'A note no longer shows twice in the library when a sync finishes just as you create or restore it' },
  ] },
  { version: '3.26.0', date: '2026-11-26', changes: [
    { type: 'fix', text: 'Words typed just before you leave a note are now saved. Before, switching notes, going back to the library or pressing Back within a second of typing could lose the last words' },
    { type: 'fix', text: 'A note that showed "Not saved" is saved again when you leave it. If that save fails, a notice names the note and offers Retry and Copy, on any screen' },
    { type: 'fix', text: 'Retry never writes over newer text. If the note changed since, your words are kept as a new note' },
    { type: 'improvement', text: '"Lock now" saves first. If something cannot be saved, your notes stay unlocked and the notice offers Retry, Copy or Lock anyway' },
  ] },
  { version: '3.25.0', date: '2026-11-26', changes: [
    { type: 'fix', text: 'A note you just created, or reloaded, no longer closes by itself with "That note is no longer here." This could happen when a background sync finished at the same moment, or while the vault was still unlocking after a reload' },
    { type: 'fix', text: 'A pin or an edit no longer briefly reverts in the library when a background sync finishes at the same moment' },
  ] },
  { version: '3.24.1', date: '2026-11-26', changes: [
    { type: 'fix', text: 'Locking your notes now closes Settings. Before, Settings opened again after the next unlock, on a different tab' },
  ]},
  { version: '3.24.0', date: '2026-11-26', changes: [
    { type: 'fix', text: 'On a phone you can now delete a note from the library. Each card shows a delete button on touch screens' },
    { type: 'fix', text: 'On touch screens, Restore in Faded notes is now visible. Before, it was invisible but still tappable' },
    { type: 'fix', text: 'On narrow phones, Delete and the theme switch in the editor header are clearly apart again, with a divider between them' },
    { type: 'fix', text: 'On a phone, the scroll-to-top button now sits above the editor toolbar instead of under it' },
    { type: 'fix', text: '"Revoke & Re-create" on a shared letter now makes the new link and shows it. Before, it only revoked the old link and closed the dialog' },
    { type: 'feature', text: 'Every password and passphrase field has a show/hide button. Fields start hidden and hide again when you submit' },
    { type: 'improvement', text: 'Buttons now have one shape: softly rounded corners instead of pills. Icon buttons stay round' },
    { type: 'improvement', text: 'The library Arrange row is plain text, with the current choice underlined' },
    { type: 'improvement', text: 'Roadmap items, editor dates and the empty-note prompt are easier to read in both themes. Privacy, Terms, Support, Security, Changelog and Roadmap have shorter lines' },
    { type: 'fix', text: 'The FAQ and the Privacy and Support pages now say where import and export really are: in the profile menu. Import reads Markdown and JSON. The encrypted .yidhan backup is offered when you delete your account, and import cannot read it' },
  ] },
  { version: '3.23.0', date: '2026-11-26', changes: [
    { type: 'improvement', text: 'Settings → Security now asks one question: how is this device used? Choose Shared device, My device or Stay unlocked, and the lock and sign-out times are set for you. "Lock now" is next to it. The separate controls are still there under Details' },
    { type: 'improvement', text: 'Your current settings are kept. If they match none of the three choices, Settings shows Custom' },
    { type: 'improvement', text: 'The "This is a trusted device" switch and the "Keep me signed in" box on the sign-in screen are gone. Their only effect was to allow a sign-out time of Never. Anyone can now choose Never under Details; it lasts 90 days, as before. If you already had Never, it keeps its end date' },
    { type: 'improvement', text: 'The Settings theme row now just shows the current theme, Light or Dark' },
  ] },
  { version: '3.22.0', date: '2026-11-26', changes: [
    { type: 'fix', text: 'On touch screens, the pin and delete icons on larger note cards are now visible. Before, they were invisible, so tapping near a card’s top-right corner could pin the note instead of opening it' },
    { type: 'improvement', text: 'Plainer wording across the app: "Delete permanently" and "Delete all" in Faded notes, a day count ("Deleted in 12 days") instead of mood words, a clearer dialog when a note changed on two devices, and the account deletion date in the Letting go dialog' },
    { type: 'improvement', text: 'Every sign-up button and link now says "Create an account"' },
    { type: 'feature', text: 'Press N in the library to start a new note. Ctrl+N or Cmd+N still works in the installed app' },
    { type: 'improvement', text: 'The undo button after deleting a note stays for 8 seconds, and says where the note is if undo fails' },
    { type: 'improvement', text: 'Input placeholders are easier to read in both themes, sync captions are slightly larger, and the search box no longer grows when you focus it' },
    { type: 'improvement', text: 'The Practice Space sign-up invitation now shows at most once per browser' },
    { type: 'improvement', text: 'This page now groups releases by day, with the version numbers in small text' },
  ] },
  { version: '3.21.0', date: '2026-11-26', changes: [
    { type: 'improvement', text: 'The editor toolbar is shorter. Every toolbar now shows Bold, Italic, Heading, Bullet list and Link, then focus mode and the "More editor commands" menu. On a phone, Undo and Redo stay on the bar as icons' },
    { type: 'improvement', text: 'The "More editor commands" menu now lists only what is not on the toolbar, under the headings Text, Blocks, Insert, Edit and View' },
    { type: 'improvement', text: 'Align center now turns off when you choose it again. Left, right and justify are no longer in the menus; their keyboard shortcuts still work, and notes you already aligned keep their alignment. Date and Date and time are in the slash menu only, and the separate Time command is gone' },
    { type: 'feature', text: 'Settings has a new Editor tab with a text size setting (Small, Default, Large) for the editor and note cards. It is saved on this device. The smart typography switch moved there from the editor menu' },
    { type: 'improvement', text: 'The note menu next to Delete is now called "Share and export" and puts Share as letter first. Downloading a single note as JSON is gone; Export (JSON) in the main menu still exports your whole library' },
  ] },
  { version: '3.20.12', date: '2026-11-26', changes: [
    { type: 'fix', text: 'The session timeout you choose in Settings now always applies. Before, "This is a trusted device" quietly changed every choice except Never to 14 days. A trusted device on the default timeout is now signed out after 1 week of inactivity, not 14 days. Trusted device now only unlocks Never, and still expires after 90 days' },
    { type: 'fix', text: 'The notice that your trusted device status has expired now shows again' },
    { type: 'improvement', text: 'Settings now explains how to change your passphrase: lock your notes and use your recovery key on the unlock screen. If you have no recovery key yet, it takes you to the place to make one' },
  ] },
  { version: '3.20.11', date: '2026-11-25', changes: [
    { type: 'fix', text: 'Switching notes while a save is running no longer shows the previous note’s save status or error banner on the next note' },
  ] },
  { version: '3.20.10', date: '2026-11-25', changes: [
    { type: 'improvement', text: 'Updated the landing page to lead with private writing and tightened the hero so the editor sheet is visible above the fold on laptops and phones' },
    { type: 'improvement', text: 'Clicking a sample note on the landing page now opens that note directly in the Practice Space instead of the library, keeping any edits you already made to it' },
    { type: 'improvement', text: 'Added a short overview of chapters, search, Share as Letter, and offline phone use, plus a compact four-question FAQ on the landing page' },
  ] },
  { version: '3.20.9', date: '2026-11-25', changes: [
    { type: 'fix', text: 'Dialogs now keep keyboard focus inside while open, mark the page behind them inert, close on Escape, and return focus to the control that opened them' },
    { type: 'fix', text: 'Touch gestures and bottom sheets using spring physics now skip animations when reduced motion is turned on' },
    { type: 'fix', text: 'The Practice Space sign-up prompt now counts only notes you created or edited, and no longer opens behind another dialog or while you are typing' },
  ] },
  { version: '3.20.8', date: '2026-11-25', changes: [
    { type: 'fix', text: 'On a phone, the "More editor commands" menu now opens inside the screen above the bottom toolbar instead of falling below it' },
    { type: 'improvement', text: 'Focus mode now has a visible toggle directly on the sidebar, inline, and phone editor toolbars, so you can enter and leave it without opening a menu' },
    { type: 'fix', text: 'Switching between notes clears the editor undo history so undoing cannot bring back text from the previous note' },
    { type: 'improvement', text: 'The practice editor now shows "Demo · saved in this browser · not encrypted" while you write' },
  ] },
  { version: '3.20.7', date: '2026-11-25', changes: [
    { type: 'improvement', text: 'Updated the Support, Privacy, and Roadmap pages so recovery keys, self-serve account deletion, GitHub sign-in, and upcoming exploration items match what is live' },
    { type: 'improvement', text: 'Replaced older "quiet space" copy in the empty library, shared letters, and installed app description with plain wording, and matched button corners to pill radii' },
    { type: 'fix', text: 'Kept "+ Tag" on the tag row on phones instead of wrapping onto its own line' },
  ] },
  { version: '3.20.6', date: '2026-11-24', changes: [
    { type: 'improvement', text: 'The soft glow behind your words in the editor is back in the light theme. It is now a faint marigold, the colour of the sun in the logo, so it shows as warm light on the white page. The dark theme uses the same marigold glow' },
  ] },
  { version: '3.20.5', date: '2026-11-14', changes: [
    { type: 'improvement', text: 'Tags are now plain words instead of coloured pills. In the library, the tag you filter by is the only one in green, and underlined. On notes, tags show as small plain words. Tags no longer have colours, so the colour picker is gone. Your tags and notes are unchanged' },
  ] },
  { version: '3.20.4', date: '2026-11-11', changes: [
    { type: 'improvement', text: 'Note cards in the light theme sit flatter, with a softer shadow, and the paper grain behind the page is fainter. In the dark theme, cards are a little lighter than the page, so they are easier to tell apart' },
    { type: 'improvement', text: 'The light theme no longer has a glow behind your words in the editor. On a white page it showed as a grey patch. The dark theme keeps its glow' },
    { type: 'improvement', text: 'Small buttons such as Add tag and Return to notes are larger and firmer, so they are easier to read and press' },
    { type: 'improvement', text: 'Only dates and times are in italic now. Counts such as "4 notes" and words such as "Saved here" and "Synced" are upright' },
    { type: 'improvement', text: 'Buttons, headings and menus now use sentence case, for example "New note", "Sign in" and "This week"' },
    { type: 'improvement', text: 'Plainer wording: the search box says "Search notes...", an empty note says "Start writing.", and the practice space says "Write and edit notes without an account"' },
    { type: 'improvement', text: 'The three dots under every note are gone, and a divider inside a note is now a short line instead of three dots' },
    { type: 'improvement', text: 'The landing page has a new layout. The headline is centred, and everything below it sits on one page, the way a note does in the editor: the sample draft, the sample notes, what is private, and a last "Try writing"' },
    { type: 'improvement', text: 'In the practice space, "New note" stays the main button after you change a note. "Keep these notes" is now a link beside it, shortened to "Keep" on a phone so "Sign in" still fits' },
  ] },
  { version: '3.20.3', date: '2026-11-11', changes: [
    { type: 'improvement', text: 'The editor toolbar is now white, like the page you write on, and on a wide screen it sits clear of the page instead of touching its edge. It fades while you type and comes back when you move the mouse or select text. Its labels are larger and match each other' },
    { type: 'improvement', text: 'The pin on a pinned note is now a marigold disc with a dark green bookmark, the colours of the logo. It was pale green before' },
    { type: 'improvement', text: 'The logo is simpler: the sun no longer holds a letter. The share image now reads "A notes app built around writing"' },
    { type: 'improvement', text: 'The small logo in the header and the browser tab now shows two lines of text on the leaf. The single line it had before looked like a minus sign. In every size of the logo, the sun now sits further behind the leaf, with a thinner gap between them' },
  ] },
  { version: '3.20.2', date: '2026-11-10', changes: [
    { type: 'improvement', text: 'The landing page now leads with writing. It says what Yidhan is for and shows a draft with a revision note in the editor. What encryption covers, the passphrase and the recovery key are explained further down the page' },
    { type: 'improvement', text: 'The Practice Space has new sample notes: a story opening, an essay outline, revision notes and a short journal entry. If you had not changed the old ones, they are replaced. Any you edited stay as you left them' },
    { type: 'improvement', text: 'New accounts now start with two notes: a welcome note about encryption and your recovery key, and a short list of things you can type. The sample book, recipe and weekend notes, and the Recipes tag, are gone' },
  ] },
  { version: '3.20.1', date: '2026-11-10', changes: [
    { type: 'improvement', text: 'The light theme now has the pale, cool white of a new leaf, and the green is a fresher leaf green, in both themes. Yidhan means "Bright Spring", and the colours now show it. The logo, app icon and share image match. Text and buttons are as easy to read as before, or easier' },
    { type: 'improvement', text: 'In the light theme, the soft glow behind your words in the editor is back. It is now a faint leaf green, because a grey glow could not show on a white page' },
  ] },
  { version: '3.20.0', date: '2026-11-10', changes: [
    { type: 'improvement', text: 'Yidhan has a new look. The page is a calm off-white by day and a deep green-black at night, with one green for buttons and links. The two themes are now called Light and Dark, and still follow your device unless you pick one' },
    { type: 'improvement', text: 'Every word is now set in one serif, Newsreader, with a larger cut for note titles. Code and your recovery key use Courier Prime. Cyrillic and Greek text uses Literata, which loads only when a note needs it. Bold and italic text are now true bold and italic, not imitations' },
    { type: 'improvement', text: 'A new logo: a green leaf that is also a page, with a small marigold sun. The app icon and the browser tab icon match it' },
    { type: 'improvement', text: '"Saved" and "Synced" now show as a word with a small icon, so each state can be told apart without relying on colour. Dates and counts are in italic instead of small capitals' },
    { type: 'improvement', text: 'A faint paper grain now sits behind the page only. Notes, the editor and dialogs are smooth, so text stays crisp. Shadows are lighter, and there are none at night' },
    { type: 'fix', text: 'On a phone, the note title is now larger than the note text again' },
  ] },
  { version: '3.19.44', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'The privacy, terms, support, security, changelog and roadmap pages can now be read with JavaScript turned off. Before, those addresses showed the landing page instead' },
  ] },
  { version: '3.19.43', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'The light theme has stronger contrast: secondary text, hints, links and selected labels are darker, so all text meets the WCAG AA contrast level. White text on terracotta buttons and highlights is easier to read too. The editor sidebar is also less faded when you are not using it' },
    { type: 'fix', text: 'With Settings open, pressing Tab now stays inside Settings instead of moving to the notes behind it. Closing Settings returns you to where you were' },
    { type: 'fix', text: 'Screen readers now announce when a note is saving and when it is saved' },
  ] },
  { version: '3.19.42', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'The app opens a little sooner after you sign in: the code that turns your passphrase into a key now loads only when you unlock, set up or recover your notes, not with the rest of the app. Unlocking takes the same time, and still works offline. If that code cannot load, the unlock screen says so and you can try again' },
  ] },
  { version: '3.19.41', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'One or two pinned notes now sit as small cards at the left of the Pinned row, instead of one large card alone in the middle of a wide band. Pin a third and the row goes back to full cards' },
  ] },
  { version: '3.19.40', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'The landing page now says exactly what encryption protects: your notes are encrypted on your device before they sync, and dates, sizes and tag names stay visible. It links to the security page for the rest. It also says that trying Yidhan needs nothing set up, while an account asks for a passphrase and a recovery key' },
    { type: 'improvement', text: 'The support page now says who runs Yidhan: one person, with no company behind it. It says where to write, how soon to expect a reply, and what cannot be promised' },
  ] },
  { version: '3.19.39', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'The home page and the other public pages start much sooner: a first visit now downloads about 90 KB of script before the page is ready, down from about 300 KB. The rest of the app loads only when you sign in, start writing or open the Practice Space, and you stay on the page while it does' },
  ] },
  { version: '3.19.38', date: '2026-11-08', changes: [
    { type: 'fix', text: 'If two of your devices save the same note at almost the same moment, the second save now shows the conflict screen with both versions instead of replacing the first without a word. Before, a save that landed in that moment could be lost' },
  ] },
  { version: '3.19.37', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'Setting up a new account is now three short steps: choose a passphrase, save your recovery key, done. Yidhan suggests a passphrase made on your device, six random words you can copy in one tap, or you can type your own. The recovery key opens your notes if you ever forget your passphrase, and setup finishes once you have typed it back' },
    { type: 'improvement', text: 'Setup and the password reset form now say plainly that your account password and your passphrase are two different things: a new password signs you in, and only your passphrase or recovery key opens your notes' },
    { type: 'fix', text: 'The privacy, security and terms pages no longer say a forgotten passphrase means lost notes. Your recovery key opens them; without both, no one can, Yidhan included' },
  ] },
  { version: '3.19.36', date: '2026-11-08', changes: [
    { type: 'feature', text: 'You can now make a recovery key. If you forget your passphrase, it opens your notes, and you then choose a new passphrase. Yidhan offers one the next time you unlock with your passphrase, and you can make or replace one in Settings, under Security. You see the key once, with Copy and Print, and it starts working after you type it back. It never leaves your device' },
  ] },
  { version: '3.19.35', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'Your notes are now locked with a key of their own, kept safe by your passphrase. The next time you unlock with your passphrase, Yidhan makes the switch on its own. Nothing about your notes changes, and your passphrase stays the same. This is the groundwork for changing your passphrase and for a recovery key' },
  ] },
  { version: '3.19.34', date: '2026-11-08', changes: [
    { type: 'fix', text: 'If a note you are writing in is released on another device before your words are saved, the note now stays open and says so. You can keep the words as a new note, copy them, or let them go. Before, the note closed and the unsaved words were lost' },
  ] },
  { version: '3.19.33', date: '2026-11-08', changes: [
    { type: 'improvement', text: 'Pages start sooner: error reporting now loads after the page has finished loading instead of before it, so the first visit downloads about 80 KB less before you can use it. Errors that happen in the meantime are still reported, with your note content removed as before' },
  ] },
  { version: '3.19.32', date: '2026-11-07', changes: [
    { type: 'improvement', text: 'The first visit is lighter: the app installs for offline use after the page has finished loading, not during it, and stores about 1 MB for offline use instead of about 5 MB' },
    { type: 'improvement', text: 'The release notes now load only when you open this page, so every other page starts with less to download' },
  ] },
  { version: '3.19.31', date: '2026-11-07', changes: [
    { type: 'improvement', text: 'Yidhan is now licensed under the GNU AGPL v3. “Free and open source” on the landing page opens the licence' },
    { type: 'improvement', text: 'Each public page now names itself in the browser tab, such as “Privacy · Yidhan”. Your notes and the signed-in app keep the usual title, so a note’s title never shows in the tab' },
  ] },
  { version: '3.19.30', date: '2026-09-14', changes: [
    { type: 'fix', text: 'Importing a Markdown file that starts with an HTML tag now reads the rest of the file as Markdown instead of showing it as plain text' },
    { type: 'fix', text: 'A Markdown export that fails now tells you, instead of finishing quietly with no file saved' },
  ] },
  { version: '3.19.29', date: '2026-09-10', changes: [
    { type: 'fix', text: 'The tag picker and the writing details (the lines icon before the date) now open in front of the toolbar and the note text instead of behind them' },
    { type: 'improvement', text: 'Wide screens show one toolbar again: the vertical one beside the page. The toolbar under the title now appears only where the sidebar does not fit' },
  ] },
  { version: '3.19.28', date: '2026-09-10', changes: [
    { type: 'fix', text: 'The security.txt link on the security page now opens the file it promises, with the contact address and an expiry, instead of the not-found page' },
  ] },
  { version: '3.19.27', date: '2026-09-10', changes: [
    { type: 'improvement', text: 'The landing page’s first screen now appears before the app has finished loading, in your theme, so a shared link opens to words rather than a blank page' },
    { type: 'improvement', text: 'Links to Yidhan now unfurl with the new tagline and card' },
  ] },
  { version: '3.19.26', date: '2026-09-10', changes: [
    { type: 'improvement', text: 'The landing page now says what Yidhan is in its first line, shows the real editor beside it, and states the privacy promise once. Try writing opens a Practice Space draft at every screen size instead of an in-page text box' },
    { type: 'improvement', text: 'The Practice Space starter notes are now four short personal notes rather than a reading list, a recipe and a to-do list, and the landing page shows the same notes so what you see is what you open' },
    { type: 'improvement', text: 'An empty note now begins with “Begin where you are.” as its first placeholder' },
  ] },
  { version: '3.19.25', date: '2026-09-10', changes: [
    { type: 'fix', text: 'The note title no longer appears twice in the editor. The one in the header now shows up only after you have scrolled past the title you type into, and takes you back to it' },
  ] },
  { version: '3.19.24', date: '2026-09-08', changes: [
    { type: 'improvement', text: 'Library search now ranks title matches first and finds longer words through small typing mistakes, while keeping every search term only in memory' },
  ] },
  { version: '3.19.23', date: '2026-09-08', changes: [
    { type: 'feature', text: 'Library search now supports required words, exact phrases, tags, pinned notes, and inclusive before or after dates, with every text match highlighted' },
  ] },
  { version: '3.19.22', date: '2026-09-08', changes: [
    { type: 'fix', text: 'Short library previews now stay fully legible, and older notes remain readable instead of fading too far' },
  ] },
  { version: '3.19.21', date: '2026-09-08', changes: [
    { type: 'feature', text: 'Your library can now group chapters by when a note was written rather than when it was last edited, so revisiting an old thought no longer drags it into This Week' },
    { type: 'feature', text: 'Notes within a chapter can be ordered by last edited, when written, or by title. Both choices are remembered on this device' },
  ] },
  { version: '3.19.20', date: '2026-09-08', changes: [
    { type: 'feature', text: 'You can now move through library cards with arrow keys or J and K, then open, pin, or fade the selected note without reaching for a mouse' },
  ] },
  { version: '3.19.19', date: '2026-09-08', changes: [
    { type: 'fix', text: 'The Faded Notes badge now stays accurate after notes are restored, released, or changed on another device' },
  ] },
  { version: '3.19.18', date: '2026-09-08', changes: [
    { type: 'improvement', text: 'The full browser test suite now runs automatically on every change, so a broken flow is caught before it reaches you rather than after' },
  ] },
  { version: '3.19.17', date: '2026-09-07', changes: [
    { type: 'feature', text: 'On a phone, Start writing now opens a new note in the Practice Space with the cursor already in it, instead of dropping you at the library' },
    { type: 'improvement', text: 'Keep these notes is now the Practice Space’s main action, so carrying your practice writing into an account takes one step from anywhere' },
    { type: 'fix', text: 'The welcome note in older Practice Spaces still said practice drafts were end-to-end encrypted. They are not — they live in this browser in the clear. Untouched copies now say so; anything you edited is left exactly as you wrote it' },
    { type: 'improvement', text: 'The app shell was rebuilt from one 2,700-line file into named pieces. Nothing looks or behaves differently — it simply becomes harder for a change in one corner to break another' },
    { type: 'feature', text: 'Every note has its own address. Refreshing reopens the note you were in, links to a note work, and browser Back returns you to the library exactly where you left off' },
    { type: 'feature', text: 'Faded Notes has its own address too, so you can return to it directly' },
    { type: 'fix', text: 'Opening a note that has since been released now returns you to the library with a quiet note, instead of a blank page' },
  ] },
  { version: '3.19.16', date: '2026-09-07', changes: [
    { type: 'improvement', text: 'Markdown-shaped text pastes with its headings, lists, quotes, and other structure while rich clipboard content keeps its original formatting.' },
    { type: 'improvement', text: 'Optional smart typography turns typed quotes, dashes, and ellipses into polished punctuation without changing code.' },
    { type: 'feature', text: 'Writing details reveal word and character counts plus reading time on hover or tap.' },
    { type: 'fix', text: 'Editor controls now update immediately when the cursor moves into or out of formatted text.' },
    { type: 'feature', text: 'Find and replace works in focus mode, highlights every match, and restores the original text with one undo after Replace All.' },
    { type: 'improvement', text: 'Every editor command is reachable by mouse from phone to wide desktop, with overflow controls where space is limited.' },
    { type: 'fix', text: 'The slash-command menu stays within the viewport, follows scrolling, and reopens correctly after dismissal.' },
    { type: 'improvement', text: 'While you are writing, Cmd/Ctrl+K adds or edits a link, Cmd/Ctrl+F searches within the note, and Cmd/Ctrl+Shift+K searches every note. The shortcuts window lists all three.' },
  ] },
  { version: '3.19.15', date: '2026-09-07', changes: [
    { type: 'feature', text: 'A security page at /security sets out what encryption protects, what stays visible to us even so — timestamps, note sizes, tag names — and what we have not solved yet' },
    { type: 'improvement', text: 'Error reports no longer carry the salt used to derive your keys. It was never a secret, but it identified you across reports and served no purpose there' },
    { type: 'feature', text: 'Encrypted backups: save a .yidhan file sealed with a passphrase you choose, and open it again to restore your notes, tags, pins and dates. The backup passphrase is separate from your vault passphrase on purpose, so the file keeps opening even if you change that one' },
    { type: 'fix', text: 'If a single note cannot be opened on this device, it now appears as a locked card you can retry, and the rest of your library stays readable. Previously one unreadable note made the whole library appear empty' },
    { type: 'improvement', text: 'Exports say when a note could not be included, instead of quietly leaving it out' },
    { type: 'fix', text: 'When the app is newer than the database it syncs with, it now says so and holds off writing, instead of quietly queuing changes that could not be saved' },
  ] },
  { version: '3.19.14', date: '2026-09-07', changes: [
    { type: 'fix', text: 'Choosing a sync-conflict version now retires older queued changes so they cannot overwrite that choice later.' },
    { type: 'fix', text: 'Only one tab sends queued changes at a time, and closing a syncing tab releases the next one without stranding your notes.' },
    { type: 'fix', text: 'If fading a note fails, its card returns with a clear message and can be tried again.' },
  ] },
  { version: '3.19.13', date: '2026-09-07', changes: [
    { type: 'fix', text: 'Imported account backups retain their format version; obsolete plaintext API documentation is removed.' },
    { type: 'fix', text: 'Markdown keeps editor formatting, full account backups restore pins and dates, and shared-note labels use your readable titles' },
    { type: 'improvement', text: 'Removed unused plaintext note APIs and updated letter-sharing verification for encrypted links and the 30-day limit' },
    { type: 'fix', text: 'Exported Markdown is Markdown again: lists, numbered lists, quotes and code blocks were falling back to raw HTML, so files opened elsewhere showed tags instead of text' },
  ] },
  { version: '3.19.12', date: '2026-09-07', changes: [
    { type: 'fix', text: 'Mobile time navigation follows the library footer without reacting to unrelated page footers.' },
    { type: 'fix', text: 'Search reuses note text, mobile gesture guidance stays beside your notes, and time navigation leaves room to read' },
    { type: 'fix', text: 'Practice drafts are clearly labelled as unencrypted; receiving shared text through the app manifest is removed until private capture is ready' },
  ] },
  {
    version: '3.19.11', date: '2026-09-07',
    changes: [{ type: 'fix', text: 'Conflict copies support long titles; targeted tag refreshes keep labels current even when events arrive out of order' }, { type: 'fix', text: 'Tag changes refresh across devices, conflicts show readable comparisons and preserve a copy, and large libraries sync without cursor overflow' }, { type: 'improvement', text: 'A burst of tag changes from another device now refreshes the library once instead of once per change' }],
  },
  { version: '3.19.10', date: '2026-09-07', changes: [
    { type: 'fix', text: 'Copy feedback clears after draft recovery, and older notes verify their saved state against the server.' },
    { type: 'fix', text: 'Unsaved drafts explain when the vault needs unlocking; sync acknowledgements preserve an explicitly missing hash.' },
    { type: 'fix', text: 'Failed saves keep your draft open with Retry and Copy, including in focus mode; continuous typing saves to this device every ten seconds' },
    { type: 'improvement', text: 'Saved here confirms local storage; Synced appears only when the server has acknowledged the current content' },
    { type: 'fix', text: 'Letting a note fade always works, even when its last edit could not be saved' },
  ] },
  {
    version: '3.19.9',
    date: '2026-09-07',
    changes: [
      { type: 'fix', text: 'Escape closes tag and profile menus, and link controls offer an explicit Open link action' },
      { type: 'fix', text: 'Add, edit, and remove links from the editor controls or slash menu; Ctrl/Cmd+K links selected text, and clicking a link keeps your note open' },
      { type: 'fix', text: 'Enter in a note title moves into the writing area, Escape closes the slash menu without leaving the note, and underline formatting initializes cleanly' },
    ],
  },
  {
    version: '3.19.8',
    date: '2026-09-04',
    changes: [
      { type: 'fix', text: 'Yidhan now asks the browser to keep its offline storage, so unsynced notes are no longer at risk of being cleared under disk pressure' },
      { type: 'improvement', text: 'When the browser declines and changes are waiting to sync, the sync indicator says they are on this device only and offers to install the app, which keeps them safe' },
    ],
  },
  {
    version: '3.19.7',
    date: '2026-09-04',
    changes: [
      { type: 'fix', text: 'Bundled font licenses now ship with the app and remain available offline' },
      { type: 'improvement', text: 'Logo mark now follows your theme — a gold enso on Midnight, terracotta on Kintsugi — instead of a fixed terracotta image beside gold text' },
      { type: 'fix', text: 'Fonts ship with the app instead of loading from Google Fonts, so typography no longer depends on a third-party request or a cache that could pin a browser to fallback fonts for a year' },
      { type: 'fix', text: 'Landing headlines and the 404 page render in the light display weight they ask for, rather than silently falling back to regular' },
      { type: 'improvement', text: 'Removed 167KB of unused logo images from the install' },
    ],
  },
  {
    version: '3.19.6',
    date: '2026-09-04',
    changes: [
      { type: 'fix', text: 'App updates install again — a new version could sit waiting indefinitely, leaving browsers pinned to an old copy of the app long after a release' },
      { type: 'fix', text: 'Queued changes no longer get stuck as blocked when a note is missing on the server; the note is rebuilt from this device instead' },
      { type: 'fix', text: 'Adding a tag now waits for its note to finish syncing rather than blocking permanently' },
      { type: 'improvement', text: 'Blocked changes now say why they failed, in the sync indicator and when a retry does not clear them' },
    ],
  },
  {
    version: '3.19.5',
    date: '2026-08-09',
    changes: [
      { type: 'improvement', text: 'Note chapters now center one- and two-card groups, while content-driven card heights restore the natural masonry rhythm' },
      { type: 'improvement', text: 'Landing page now reaches the real note library sooner, closes with its privacy promise and writing CTA, and uses clearer supporting copy' },
      { type: 'improvement', text: 'Paper texture is lighter across every theme so small and low-contrast text stays crisp' },
    ],
  },
  {
    version: '3.19.4',
    date: '2026-06-23',
    changes: [
      { type: 'feature', text: 'Self-serve Letting Go account deletion is enabled after live production verification, scheduler smoke testing, and a throwaway OAuth account deletion drill' },
      { type: 'improvement', text: 'Account deletion scheduler setup now documents the required Edge Function bearer header, Vault-backed secrets, and pg_net smoke test' },
    ],
  },
  {
    version: '3.19.3',
    date: '2026-06-21',
    changes: [
      { type: 'improvement', text: 'Server-owned account deletion workflow added behind the disabled offboarding flag, with request rows, confirmation tokens, service-role worker, audit trail, schedule template, and verification SQL' },
      { type: 'fix', text: 'Account deletion re-auth no longer accepts typed email as OAuth proof; Google/GitHub accounts use a server-verified email code before the deletion token is minted' },
    ],
  },
  {
    version: '3.19.2',
    date: '2026-06-20',
    changes: [
      { type: 'improvement', text: 'Launch database hardening now enforces encrypted-only server note rows and canonical owner-scoped RLS policies' },
      { type: 'improvement', text: 'Sync, hydration, realtime, and decryption paths now reject ciphertext rows that leak plaintext or queued note writes without encryption metadata' },
      { type: 'improvement', text: 'Share links are restricted to ciphertext-only RPC access with 30-day maximum expiry enforcement and tighter function grants' },
      { type: 'improvement', text: 'One-time legacy note repair is complete and the temporary repair UI/env flag has been removed from the launch build' },
      { type: 'fix', text: 'Self-serve account offboarding is hidden until server-owned account deletion is available, and public support/privacy copy no longer promises deletion through Settings' },
    ],
  },
  {
    version: '3.19.1',
    date: '2026-06-08',
    changes: [
      { type: 'fix', text: 'Encrypted note paths now fail closed on plaintext note rows during encrypted reads, realtime persistence, sync pulls, conflict resolution, and imports' },
      { type: 'improvement', text: 'E2EE passphrase setup now enforces a 12-character minimum plus strength policy in both the setup screen and EncryptionContext' },
      { type: 'improvement', text: 'Security headers now apply app-wide, with tighter rich HTML sanitization, safer rich clipboard output, and recursive Sentry event scrubbing' },
    ],
  },
  {
    version: '3.19.0',
    date: '2026-06-07',
    changes: [
      { type: 'feature', text: 'Landing page reimagined as a quiet hero that becomes a lightweight writing surface on desktop, with first drafts carried into signup' },
      { type: 'improvement', text: 'Landing page now follows the hero with a real-product gallery showing the writing surface, Practice Space starter notes, and encryption/offline/open-source promise' },
      { type: 'improvement', text: 'Mobile landing CTA now opens the Practice Space directly to avoid soft-keyboard viewport jumps during the hero reveal' },
    ],
  },
  {
    version: '3.18.1',
    date: '2026-06-01',
    changes: [
      { type: 'improvement', text: 'Modals now use semantic <dialog> elements with proper ARIA roles, improving accessibility for screen reader users' },
      { type: 'improvement', text: 'All interactive elements consistently use native button semantics (type="button"), preventing accidental form submissions' },
      { type: 'improvement', text: 'Keyboard event listeners migrated to useEffectEvent, eliminating stale closure bugs in long-running sessions' },
      { type: 'improvement', text: 'Auth and Encryption context values memoized, reducing unnecessary re-renders for all dependent components' },
    ],
  },
  {
    version: '3.18.0',
    date: '2026-05-16',
    changes: [
      { type: 'improvement', text: 'Logo now identical across every page — same size, position, and stillness on hover' },
      { type: 'improvement', text: 'Search filters notes instead of fading non-matches; "No thoughts found" empty state replaces the in-place ghosted library' },
      { type: 'improvement', text: 'Note cards hold still on hover — only the shadow deepens, no more 3px lift' },
      { type: 'improvement', text: 'Pin and delete buttons fade in calmly; no scale-up, no red flash on delete hover' },
      { type: 'improvement', text: 'Removed the "X of Y thoughts" counter under the search bar (was causing layout shift)' },
    ],
  },
  {
    version: '3.17.1',
    date: '2026-05-17',
    changes: [
      { type: 'fix', text: 'App updates now stay quiet: service worker updates wait for the next clean load, and stale chunks recover with one guarded reload instead of showing version prompts' },
    ],
  },
  {
    version: '3.17.0',
    date: '2026-03-29',
    changes: [
      { type: 'improvement', text: 'Skip-to-content keyboard navigation link for screen readers (WCAG 2.4.1)' },
      { type: 'improvement', text: 'Touch targets enlarged on chapter navigation dots and tag pill buttons' },
      { type: 'improvement', text: 'ARIA labels added to tag filter and iOS install guide steps' },
      { type: 'fix', text: 'Modals now adapt to narrow phone screens instead of overflowing' },
      { type: 'fix', text: 'Dropdown menus and tooltips no longer extend off-screen' },
      { type: 'fix', text: 'Dark theme shadows tinted with forest green instead of pure black' },
      { type: 'fix', text: 'Delete animation uses reliable event-based timing instead of fixed timeout' },
      { type: 'improvement', text: 'Manuscript shadow and overlay colors now use design system tokens' },
      { type: 'improvement', text: 'Headlines use text-wrap: balance for better line distribution' },
      { type: 'improvement', text: 'Performance hints added to key animations for smoother rendering' },
    ],
  },
  {
    version: '3.16.0',
    date: '2026-03-28',
    changes: [
      { type: 'feature', text: 'Redesigned landing page with unified single-canvas composition, manuscript preview matching the real editor, and staggered entrance animations' },
      { type: 'improvement', text: 'Simplified signup form — Full Name removed, collected later in Settings' },
      { type: 'improvement', text: 'Auth modal now uses sheet-rising animation with calm reassurance copy' },
      { type: 'improvement', text: 'Manuscript text reveal effect with horizontal clip-path animation' },
      { type: 'improvement', text: 'Responsive mobile layout for landing page — single column stack with CTA above fold' },
      { type: 'fix', text: 'OAuth error messages now properly sanitized instead of showing raw technical errors' },
    ],
  },
  {
    version: '3.15.0',
    date: '2026-03-17',
    changes: [
      { type: 'improvement', text: 'Demo page redesigned as a "Practice Space" with integrated editorial ribbon, first-run welcome intro, and ambient warmth' },
      { type: 'improvement', text: 'Invitation modal now uses frosted backdrop and warmer keepsake-style copy' },
      { type: 'improvement', text: 'Consistent logo across all pages — Auth page now uses the same header variant' },
      { type: 'improvement', text: 'Keyboard shortcuts discoverable from demo footer' },
    ],
  },
  {
    version: '3.14.1',
    date: '2026-03-16',
    changes: [
      { type: 'improvement', text: 'Compact headers now use a Gemini-derived mark with live wordmark typography, while taller surfaces keep the painted lockup where it reads clearly' },
      { type: 'improvement', text: 'Brand rendering now uses optimized responsive WebP assets instead of the broken placeholder SVG path' },
    ],
  },
  {
    version: '3.14.0',
    date: '2026-03-15',
    changes: [
      { type: 'feature', text: 'Chapter Waterline: progressive rendering shows 6 cards per chapter initially, loading more as you scroll with a washi paper-edge waterline' },
      { type: 'feature', text: 'Focused-gaze search: non-matching cards fade gracefully instead of disappearing, preserving your spatial memory of where notes live' },
      { type: 'feature', text: 'Search snippets show context around matches with highlighted keywords' },
      { type: 'fix', text: 'Search now responds to Cmd/Ctrl+K again across the library, demo, shortcuts help, and editor save-and-search handoff' },
      { type: 'improvement', text: 'Library performance: ~80% fewer DOM nodes on initial load for large libraries (100+ notes)' },
      { type: 'improvement', text: 'Rising wave entrance animation for newly loaded cards' },
      { type: 'improvement', text: 'Accessibility polish: semantic buttons for tag edit/remove, focus-visible rings on toggle switches and footer links, keyboard-dismissable tooltips' },
    ],
  },
  {
    version: '3.13.5',
    date: '2026-03-12',
    changes: [
      { type: 'improvement', text: 'Passphrase unlock now applies a short client-side lockout after repeated failures, reducing rapid brute-force retries on shared devices' },
      { type: 'improvement', text: 'Vault key-check metadata is now versioned and bound to the user ID via AES-GCM additional authenticated data, with legacy key-checks upgrading automatically after a successful verify' },
      { type: 'improvement', text: 'Passphrase setup now shows a lightweight strength indicator and derived-key salt inputs are validated strictly at 16 bytes' },
    ],
  },
  {
    version: '3.13.4',
    date: '2026-03-12',
    changes: [
      { type: 'fix', text: 'Realtime note and tag updates now fail closed if IndexedDB persistence fails, avoiding React state drifting ahead of local storage' },
      { type: 'improvement', text: 'Sync queue processing now batches independent entities in parallel while preserving per-entity ordering' },
      { type: 'improvement', text: 'Stale sync entries now wait 24 hours before being blocked for manual retry, reducing false positives after long mobile sleep windows' },
    ],
  },
  {
    version: '3.13.3',
    date: '2026-03-12',
    changes: [
      { type: 'fix', text: 'Remembered vault sessions now include a checksum so corrupted key blobs are rejected and cleared before key import' },
      { type: 'improvement', text: 'Existing remembered-browser vault blobs now upgrade themselves to the checksummed format after a successful restore' },
    ],
  },
  {
    version: '3.13.2',
    date: '2026-03-12',
    changes: [
      { type: 'fix', text: 'Imported notes now preserve their historical chronology across devices without reusing the server sync cursor as the visible updated time' },
      { type: 'fix', text: 'Remember this browser now fails closed in both enable and disable storage-error paths, clearing persisted vault keys and avoiding misleading toggle state' },
      { type: 'improvement', text: 'Vault auto-lock, manual lock, sign-out cleanup, and remembered-browser restore paths now have explicit state-transition test coverage' },
    ],
  },
  {
    version: '3.13.1',
    date: '2026-03-11',
    changes: [
      { type: 'fix', text: 'Shared-note links now survive refresh, update prompts, and chunk-error recovery within the same browser session' },
      { type: 'fix', text: 'Hard-delete conflicts now preserve unsynced local work safely and present delete-aware recovery choices instead of misleading note-versus-note copy' },
      { type: 'fix', text: 'Direct visits and refreshes on /demo now fall back to the app shell on Vercel instead of returning 404' },
      { type: 'fix', text: 'Full backup wording now makes it explicit that share decryption keys are not included, only share metadata' },
    ],
  },
  {
    version: '3.13.0',
    date: '2026-03-10',
    changes: [
      { type: 'fix', text: 'Search now uses Cmd/Ctrl+Shift+K consistently across the app, demo, and shortcuts help, including save-and-search handoff from the editor' },
      { type: 'fix', text: 'Rendered notes now strip arbitrary classes and unsafe inline styles while preserving safe text alignment from the editor' },
      { type: 'fix', text: 'Vault session restores now verify key-check metadata before unlocking after a refresh, failing closed when stored keys are stale or corrupted' },
      { type: 'fix', text: 'Editor saves are serialized to avoid duplicate saves, false remote-update banners, and stale scroll-position writes during rapid transitions' },
    ],
  },
  {
    version: '3.12.0',
    date: '2026-03-10',
    changes: [
      { type: 'improvement', text: 'Blocked sync recovery - repeated sync failures now stay recoverable in the local queue with a manual retry action instead of being silently dropped' },
      { type: 'fix', text: 'Startup hydration no longer clears local notes, tags, or note-tag data when queued local work already exists' },
      { type: 'improvement', text: 'Encryption trust surfaces hardened - clearer unrecoverable passphrase/share-link warnings and new reliability telemetry for vault restore and decryption failures' },
    ],
  },
  {
    version: '3.11.0',
    date: '2026-03-10',
    changes: [
      { type: 'improvement', text: 'Removed swipe-left-to-delete on mobile — prevents accidental deletions, keeping the experience calm and intentional' },
    ],
  },
  {
    version: '3.10.0',
    date: '2026-03-09',
    changes: [
      { type: 'feature', text: 'Vertical sidebar toolbar — frosted glass panel with quick-access formatting on wide screens (≥1100px)' },
      { type: 'feature', text: 'Viewport-following manuscript glow — warm radial gradient that tracks your writing position' },
      { type: 'improvement', text: 'Ghost-writing placeholder — Cormorant Garamond italic, softer opacity, slower fade' },
      { type: 'improvement', text: 'Editorial blockquote — accent-colored left border with display font styling' },
      { type: 'improvement', text: 'Three-dot decorative divider (· · ·) replacing standard horizontal rules' },
      { type: 'improvement', text: 'Title zone hover-reveal — timestamps hidden by default, shown on hover or tap' },
      { type: 'improvement', text: 'Inline tag pills in editor title zone for quicker tag management' },
      { type: 'improvement', text: 'Delete dialog brand voice — "Let this note fade?" with gentler action labels' },
      { type: 'fix', text: 'Tag dropdown clicks no longer accidentally toggle timestamp visibility on mobile' },
    ],
  },
  {
    version: '3.9.1',
    date: '2026-03-07',
    changes: [
      { type: 'improvement', text: 'Sync indicator is now invisible when working — no more "N pending" flash when navigating between editor and library' },
      { type: 'improvement', text: 'Editor now shows "Saved" instead of "Synced" — honest, simple, one word' },
      { type: 'improvement', text: 'Pending sync count only appears after 30 seconds of stuck items, signaling a genuine issue rather than normal queue processing' },
    ],
  },
  {
    version: '3.9.0',
    date: '2026-03-07',
    changes: [
      { type: 'feature', text: 'New users now start with 4 starter notes and a Recipes tag — library feels alive from the first moment' },
      { type: 'feature', text: 'Landing page writing vignette — manuscript glow, ruled lines, and text that fades in line by line, showing the writing experience alongside note cards' },
      { type: 'improvement', text: 'Landing page now detects OS color preference — light-mode users see Kintsugi theme on first visit' },
      { type: 'improvement', text: 'Note cards gain a subtle aged-paper gradient (3% accent warmth at the bottom edge)' },
      { type: 'improvement', text: 'Trust signals on landing page made bolder (text-base, larger icons) for more confident first impression' },
      { type: 'improvement', text: 'Empty library state made bolder — larger title, more breathing room before first note' },
    ],
  },
  {
    version: '3.8.0',
    date: '2026-03-07',
    changes: [
      { type: 'improvement', text: 'Body font upgraded from Inter to Source Sans 3 — warmer, more distinctive typography that complements Cormorant Garamond' },
      { type: 'improvement', text: 'Removed colored top-border accent from all note cards — asymmetric wabi-sabi corners now carry the visual identity alone' },
      { type: 'improvement', text: 'Landing page CTA hierarchy refined — larger headline (4rem), bolder Start Writing button, and more visible Sign In for returning users' },
      { type: 'improvement', text: 'Mobile landing page redesigned — inline card peek replaces disconnected right panel, theme toggle and Sign In moved to header' },
      { type: 'improvement', text: 'Auth modal polished — narrower card (440px), close button moved inside, E2EE trust signal added' },
      { type: 'improvement', text: 'Welcome notes shortened to set emotional tone rather than list features — contextual discovery over upfront teaching' },
      { type: 'improvement', text: 'Chapter headers made more visible as scroll landmarks (larger text, primary color)' },
      { type: 'fix', text: 'Removed redundant backdrop-filter blur from showcase cards and auth modal (blur-on-blur with overlay)' },
      { type: 'improvement', text: 'Card backgrounds made more opaque across all themes — cards feel like card stock rather than tracing paper' },
      { type: 'improvement', text: 'Light theme card shadows strengthened with dual-layer technique for better definition on warm backgrounds' },
      { type: 'fix', text: 'Note card hover lift reduced from 6px to 3px for subtler, more paper-like interaction' },
    ],
  },
  {
    version: '3.7.0',
    date: '2026-03-06',
    changes: [
      { type: 'improvement', text: 'Shadows now use theme-aware tokens — warm terracotta tints in light mode, neutral in dark mode (6 components)' },
      { type: 'improvement', text: 'All form inputs have autoComplete hints for password managers and browser autofill (10 inputs across 5 components)' },
      { type: 'improvement', text: 'Form labels properly associated with inputs via htmlFor/id for screen reader accessibility (8 label pairs)' },
      { type: 'improvement', text: 'Card animations use smooth ease-out-quint deceleration instead of overshoot bounce' },
      { type: 'improvement', text: 'Removed unnecessary backdrop-filter blur from note cards for better scroll performance' },
      { type: 'fix', text: 'Kintsugi tertiary text contrast improved from 2.7:1 to 3.5:1 for better readability' },
      { type: 'fix', text: 'SettingsModal toggle knobs now theme-aware (were hardcoded white)' },
      { type: 'fix', text: 'Missing --color-accent-rgb CSS variable added for both light and dark themes' },
      { type: 'fix', text: 'Editor toolbar breakpoint aligned to 768px standard (was 640px)' },
    ],
  },
  {
    version: '3.6.0',
    date: '2026-03-03',
    changes: [
      { type: 'feature', text: 'Focus Mode — Ctrl+Shift+F (desktop) / triple-tap (mobile) strips editor chrome for distraction-free writing with vignette overlay and indicator pill' },
      { type: 'feature', text: 'Subtle Page Presence — elevated writing surface with "Manuscript Glow" (terracotta light / golden dark), wabi-sabi corners, and soft shadow' },
      { type: 'feature', text: 'Bottom Toolbar on Mobile — formatting tools fixed at thumb zone with heading cycle button (¶/H1/H2/H3) and upward overflow menu' },
      { type: 'improvement', text: 'Keyboard-aware toolbar positioning via Visual Viewport API (toolbar moves above virtual keyboard)' },
      { type: 'improvement', text: 'Screen reader announcements for focus mode toggle via aria-live region' },
      { type: 'improvement', text: 'Safe-area-inset-bottom support for notched devices (iPhone X+)' },
    ],
  },
  {
    version: '3.5.0',
    date: '2026-03-02',
    changes: [
      { type: 'feature', text: 'E2EE Share as Letter — share notes via encrypted capability links (per-note AES-256-GCM key in URL fragment, server never sees plaintext)' },
      { type: 'feature', text: 'New URL format: /s/<token>/<slug>#k=<key> with Vercel rewrites and security headers (no-store, no-referrer)' },
      { type: 'improvement', text: 'Soft-delete revocation model (revoked_at) replaces hard deletion for share links' },
      { type: 'improvement', text: 'Sentry replay disabled on shared note routes; URL fragments stripped from all telemetry events' },
      { type: 'improvement', text: 'Added 26 share encryption tests (base64url, token/key gen, encrypt/decrypt roundtrip, AAD binding, tamper detection)' },
    ],
  },
  {
    version: '3.4.3',
    date: '2026-03-01',
    changes: [
      { type: 'improvement', text: 'Added ~120 tests across validation, demo migration, hooks (idle timer, session timeout, vault/session settings), and components (PassphraseSetup, PassphraseUnlock, ConflictModal)' },
      { type: 'improvement', text: 'Coverage thresholds ratcheted to lines 40%, branches 35%, functions 32%, statements 38%' },
    ],
  },
  {
    version: '3.4.2',
    date: '2026-03-01',
    changes: [
      { type: 'improvement', text: 'Added ~100 unit tests covering the offline/encrypted data pipeline (encryptedNotes, offlineNotes, offlineTags, syncEngine)' },
      { type: 'improvement', text: 'Coverage thresholds ratcheted to lines 34%, branches 29%, functions 27%, statements 33%' },
      { type: 'improvement', text: 'Web Crypto polyfill centralized in shared test setup for all test files' },
    ],
  },
  {
    version: '3.4.1',
    date: '2026-03-01',
    changes: [
      { type: 'improvement', text: 'CI now enforces Vitest coverage thresholds — coverage regressions block PRs automatically' },
      { type: 'fix', text: 'Fixed 9 weak E2E assertions that could pass vacuously (broken selectors, missing assertions, conditional skips)' },
      { type: 'improvement', text: 'Coverage scoped to runtime source files for accurate reporting (~26% true baseline established)' },
    ],
  },
  {
    version: '3.4.0',
    date: '2026-02-28',
    changes: [
      { type: 'feature', text: 'Remember this browser — opt-in persistent vault unlock across browser sessions (no passphrase re-entry)' },
      { type: 'improvement', text: 'Auto-lock now clears keys from memory while preserving remembered browser state for seamless return' },
      { type: 'improvement', text: 'Restored keys verified against key-check to detect stale keys after passphrase changes' },
    ],
  },
  {
    version: '3.3.1',
    date: '2026-02-27',
    changes: [
      { type: 'improvement', text: 'Dark mode CTA buttons now use vibrant gold with dark text instead of dull olive (WCAG AAA contrast)' },
      { type: 'improvement', text: 'Checkboxes unified across editor, card previews, and forms with consistent sizing and tick marks' },
    ],
  },
  {
    version: '3.3.0',
    date: '2026-02-26',
    changes: [
      { type: 'improvement', text: 'Settings Security tab restructured with clear section headings (Encryption Vault, Session & Trust) and distinct labels' },
      { type: 'improvement', text: 'All modal backdrops now use consistent blur overlay for better visual separation' },
      { type: 'improvement', text: 'Glass border contrast increased across all four themes for crisper UI boundaries' },
      { type: 'improvement', text: 'Dark theme helper text contrast improved for better readability' },
      { type: 'fix', text: 'Removed dead E2EE migration code (MigrationPage, migrationE2EE utility) — clean slate for launch' },
      { type: 'fix', text: 'Account offboarding link moved to Profile tab only (no longer shown on Security tab)' },
    ],
  },
  {
    version: '3.2.4',
    date: '2026-02-25',
    changes: [
      { type: 'fix', text: 'Destructive buttons now meet WCAG AA contrast in all themes via new --color-destructive-text token' },
      { type: 'fix', text: 'ErrorBoundary, SharedNoteView, ChangelogPage, and RoadmapPage now use theme tokens instead of hardcoded colors' },
    ],
  },
  {
    version: '3.2.3',
    date: '2026-02-25',
    changes: [
      { type: 'fix', text: 'Unified all remaining action buttons to CTA tokens for consistent WCAG AA contrast across all themes (17 files, ~35 edits)' },
      { type: 'fix', text: 'Toggle/indicator buttons now use --color-on-accent for proper theme-adaptive text (ConflictModal, ShareModal, HeaderShell)' },
      { type: 'fix', text: 'Replaced 6+ hardcoded hex colors with theme tokens (SwipeableNoteCard gradients, checkbox checkmarks, destructive hover states)' },
    ],
  },
  {
    version: '3.2.2',
    date: '2026-02-24',
    changes: [
      { type: 'fix', text: 'E2EE migration no longer clobbers note timestamps — original updated_at preserved via RPC' },
    ],
  },
  {
    version: '3.2.1',
    date: '2026-02-24',
    changes: [
      { type: 'fix', text: 'All primary action buttons now use WCAG AA contrast-safe CTA tokens across all four themes (16 files)' },
      { type: 'fix', text: 'Account deletion "Let go" button now uses distinct destructive styling instead of CTA tokens' },
      { type: 'improvement', text: 'New --color-on-accent token for toolbar active state, adapts per theme (white in light, dark in dark)' },
    ],
  },
  {
    version: '3.2.0',
    date: '2026-02-24',
    changes: [
      { type: 'feature', text: 'Elevated landing page with 45/55 asymmetric split, staggered two-column card showcase, and entrance choreography' },
      { type: 'feature', text: 'CTA button accessibility tokens (ctaBg/ctaText) ensuring WCAG AA contrast across all four themes' },
      { type: 'improvement', text: 'Note cards now display a subtle accent border-top with color transition on hover' },
      { type: 'improvement', text: 'Landing page respects prefers-reduced-motion with animation: none override' },
      { type: 'fix', text: 'Fixed CTA button contrast ratios: Kintsugi 5.44:1, Washi 7.10:1, Midnight 4.62:1, Mori 4.72:1' },
    ],
  },
  {
    version: '3.1.0',
    date: '2026-02-23',
    changes: [
      { type: 'feature', text: 'Vault session persistence: passphrase survives page refresh (cleared on tab close)' },
      { type: 'feature', text: 'Lock vault: manually lock your encryption vault from Settings > Security' },
      { type: 'feature', text: 'Auto-lock timer: automatically lock vault after 15 or 60 minutes of inactivity' },
    ],
  },
  {
    version: '3.0.0',
    date: '2026-02-22',
    changes: [
      { type: 'feature', text: 'End-to-end encryption: note titles and content are encrypted client-side before reaching the server' },
      { type: 'feature', text: 'Passphrase setup and unlock screens for key management' },
      { type: 'feature', text: 'One-time migration to encrypt existing plaintext notes (Settings > Security)' },
      { type: 'improvement', text: 'Conflict resolution now handles encrypted notes across all three paths (keep local, keep server, keep both)' },
      { type: 'improvement', text: 'Demo-to-account migration creates encrypted notes instead of plaintext' },
      { type: 'improvement', text: 'Sentry breadcrumb scrubber strips encrypted fields before error reporting' },
      { type: 'fix', text: 'Keys properly cleared from memory on signout, preventing stale passphrase bypass' },
    ],
  },
  {
    version: '2.11.1',
    date: '2026-02-21',
    changes: [
      { type: 'fix', text: 'Shared notes ("Share as Letter") now preserve all rich text formatting (headings, lists, blockquotes, code blocks, task lists)' },
      { type: 'fix', text: 'Highlighted text (<mark>) no longer stripped from notes by HTML sanitizer' },
      { type: 'fix', text: 'Shared notes now show proper error message for network/database failures instead of misleading "faded note" message' },
    ],
  },
  {
    version: '2.11.0',
    date: '2026-02-16',
    changes: [
      { type: 'feature', text: 'Cross-device sync: edits now reach other devices in ~3 seconds (down from ~32s)' },
      { type: 'feature', text: 'Note-specific "Synced" indicator confirms when your note reaches the cloud' },
      { type: 'feature', text: 'Remote update banner: see when another device edits the same note, choose to load or keep' },
      { type: 'improvement', text: 'Pull-to-refresh now syncs with server and shows honest status feedback' },
      { type: 'improvement', text: 'Page refresh preserves your place in the editor instead of dumping to library' },
      { type: 'improvement', text: 'Auto-save debounce reduced from 1.5s to 800ms for faster save cycles' },
      { type: 'fix', text: 'Mobile app-switching no longer loses unsaved edits (visibility flush)' },
      { type: 'fix', text: 'Server timestamp standardization prevents clock-skew sync issues across devices' },
      { type: 'fix', text: 'One-time sync cursor migration fixes legacy skewed timestamps' },
    ],
  },
  {
    version: '2.10.1',
    date: '2026-02-12',
    changes: [
      { type: 'fix', text: 'Improved dark mode contrast for timestamps, icons, and tertiary text (WCAG AA compliant)' },
      { type: 'improvement', text: 'Tighter list indentation for better readability in deeply nested lists' },
    ],
  },
  {
    version: '2.10.0',
    date: '2026-01-31',
    changes: [
      { type: 'feature', text: 'Configurable session timeout (30min, 1hr, 24hr, 1 week, or never)' },
      { type: 'feature', text: '"Keep me signed in" / trusted device option extends timeout to 14 days' },
      { type: 'feature', text: 'Re-authentication required for sensitive actions (full backup, account deletion)' },
      { type: 'feature', text: 'New Security tab in Settings with timeout dropdown and trusted device toggle' },
      { type: 'improvement', text: 'Default session timeout increased from 30 minutes to 1 week' },
      { type: 'improvement', text: 'Per-user session settings stored securely in localStorage' },
    ],
  },
  {
    version: '2.9.0',
    date: '2026-01-26',
    changes: [
      { type: 'improvement', text: 'Gold caret color matches brand accent for a distinctive writing feel' },
      { type: 'improvement', text: 'Refined typography: bolder text (400 weight) and tighter line-height (1.75) for better readability' },
      { type: 'improvement', text: 'Further reduced dark mode grain for a cleaner, calmer background' },
      { type: 'improvement', text: 'Enhanced light mode with visible paper grain, warmer cards, and bolder shadows' },
      { type: 'feature', text: 'Slash command icons - visual icons for all 13 commands in the / menu' },
      { type: 'feature', text: 'Animated placeholder - rotating hints when editor is empty (every 30s)' },
      { type: 'feature', text: 'Mobile toolbar overflow menu - compact toolbar with essential tools and "more" menu' },
    ],
  },
  {
    version: '2.8.3',
    date: '2026-01-26',
    changes: [
      { type: 'fix', text: 'Avoid brief login flicker by waiting for auth state to settle before hiding the loader' },
    ],
  },
  {
    version: '2.8.2',
    date: '2026-01-25',
    changes: [
      { type: 'improvement', text: 'Reduced dark mode background grain for a calmer visual experience' },
    ],
  },
  {
    version: '2.8.1',
    date: '2026-01-22',
    changes: [
      { type: 'fix', text: 'App no longer shows loading spinner when returning from another tab' },
    ],
  },
  {
    version: '2.8.0',
    date: '2026-01-20',
    changes: [
      { type: 'feature', text: 'Resume where you left off - cursor and scroll position restored when reopening notes' },
      { type: 'feature', text: '"Resume" chip appears for long notes, letting you jump to your last editing spot' },
      { type: 'improvement', text: 'Editor positions persist across sessions (stored in localStorage)' },
      { type: 'fix', text: 'Focus decision now uses current content state instead of saved content' },
    ],
  },
  {
    version: '2.7.0',
    date: '2026-01-16',
    changes: [
      { type: 'feature', text: 'Button press states - tactile scale feedback on tap for native feel' },
      { type: 'feature', text: 'Visual Viewport API - proper keyboard handling with CSS variables' },
      { type: 'feature', text: 'Gesture hint overlay - one-time tutorial for swipe gestures on mobile' },
      { type: 'feature', text: 'iOS-style bottom sheet - Settings modal slides up on mobile' },
      { type: 'improvement', text: 'iOS install guide detects non-Safari browsers with "Open in Safari" prompt' },
    ],
  },
  {
    version: '2.6.1',
    date: '2026-01-15',
    changes: [
      { type: 'improvement', text: 'Mobile landing page: Sign In link now visible without scrolling' },
      { type: 'improvement', text: 'Reordered CTAs: "explore first" before "sign in" follows natural user journey' },
    ],
  },
  {
    version: '2.6.0',
    date: '2026-01-15',
    changes: [
      { type: 'feature', text: 'Automatic condensed cards on mobile - compact view shows more notes on small screens' },
      { type: 'improvement', text: 'Responsive card sizing - full cards on desktop, compact on mobile (<700px)' },
    ],
  },
  {
    version: '2.5.2',
    date: '2026-01-13',
    changes: [
      { type: 'fix', text: 'App no longer auto-refreshes when switching browser tabs - update prompt shown instead' },
      { type: 'improvement', text: 'Offline chunk errors now properly fall back to ErrorBoundary for retry' },
      { type: 'improvement', text: 'Reduced service worker update frequency from hourly to every 4 hours' },
    ],
  },
  {
    version: '2.5.1',
    date: '2026-01-12',
    changes: [
      { type: 'fix', text: 'Sync queue entries now clear correctly after processing to prevent stuck pending counts' },
    ],
  },
  {
    version: '2.5.0',
    date: '2026-01-12',
    changes: [
      { type: 'feature', text: 'Landing page redesign - cleaner split layout with sample note cards and trust signals' },
      { type: 'feature', text: 'OAuth-first auth - Google/GitHub sign-in buttons now appear first for faster onboarding' },
      { type: 'improvement', text: 'Unified demo strategy - removed inline demo, surfaces /demo "Explore" mode' },
      { type: 'improvement', text: 'Practice Space access - "Explore" link prominently surfaces the full demo experience' },
      { type: 'improvement', text: 'Reduced dark mode grain for a calmer visual experience' },
    ],
  },
  {
    version: '2.4.0',
    date: '2026-01-11',
    changes: [
      { type: 'feature', text: 'Session timeout - auto-logout after 30 minutes with 5-minute warning modal' },
      { type: 'feature', text: 'Keyboard shortcuts modal - press ? to see all shortcuts, slash commands, and gestures' },
      { type: 'feature', text: 'Full account backup - export all data including share links when leaving' },
      { type: 'improvement', text: 'Rate limit handling - graceful 429 error detection with automatic retry' },
      { type: 'improvement', text: 'Retry-After header support for respecting server-specified wait times' },
      { type: 'improvement', text: 'Shortcuts link added to footer for easy access to help' },
    ],
  },
  {
    version: '2.3.1',
    date: '2026-01-11',
    changes: [
      { type: 'fix', text: 'Note cards now have proper vertical spacing on touch devices' },
      { type: 'fix', text: 'Sync queue entries no longer get stuck forever when exceptions occur' },
      { type: 'fix', text: 'Stale sync entries (>1hr, 3+ retries) are automatically cleaned up' },
      { type: 'fix', text: 'Pull-to-refresh now correctly detects scroll position with nested containers' },
      { type: 'fix', text: 'Swipe-to-delete gracefully recovers UI if delete fails (shake animation feedback)' },
      { type: 'fix', text: 'iOS install guide animation completes smoothly on dismiss' },
      { type: 'fix', text: 'Improved compatibility with older iOS Safari versions (iOS < 14)' },
      { type: 'improvement', text: 'Swipe gesture feels snappier (150ms vs 200ms delay)' },
    ],
  },
  {
    version: '2.3.0',
    date: '2026-01-10',
    changes: [
      { type: 'feature', text: 'iOS Safari install guide - visual tutorial for adding Yidhan to home screen' },
      { type: 'feature', text: 'Apple splash screens - branded launch images for all iOS devices' },
      { type: 'feature', text: 'Swipe gestures - swipe left to delete, right to pin/unpin notes (mobile)' },
      { type: 'feature', text: 'Pull-to-refresh - pull down on note list to sync (mobile)' },
      { type: 'improvement', text: 'iOS-style spring animations for cards, modals, and transitions' },
      { type: 'improvement', text: 'Card entrance animation with cascading stagger effect' },
    ],
  },
  {
    version: '2.2.0',
    date: '2026-01-09',
    changes: [
      { type: 'feature', text: 'Practice Space - full demo experience at /demo without signing up' },
      { type: 'feature', text: 'Demo notes persist in browser localStorage with full editor features' },
      { type: 'feature', text: 'Soft signup prompt after creating 3+ notes and spending 5+ minutes' },
      { type: 'feature', text: 'Automatic migration of demo notes when you create an account' },
      { type: 'feature', text: 'ImpermanenceRibbon - gentle reminder that demo notes aren\'t synced to cloud' },
      { type: 'improvement', text: '"Explore without signing up" link added to landing page' },
    ],
  },
  {
    version: '2.1.1',
    date: '2026-01-09',
    changes: [
      { type: 'fix', text: 'Android app no longer gets stuck on loading screen after login (defense-in-depth timeout protection)' },
      { type: 'improvement', text: 'IndexedDB operations now have timeout protection for Android WebView edge cases' },
    ],
  },
  {
    version: '2.1.0',
    date: '2026-01-08',
    changes: [
      { type: 'feature', text: 'Share Target - share text from other apps directly to Yidhan (Android/Chrome)' },
      { type: 'feature', text: 'Install prompt - friendly reminder to add Yidhan to your home screen after engagement' },
      { type: 'improvement', text: 'Install link added to landing page footer for easy PWA installation' },
    ],
  },
  {
    version: '2.0.0',
    date: '2026-01-07',
    changes: [
      { type: 'feature', text: 'Offline editing - notes now persist locally and sync automatically when you reconnect' },
      { type: 'feature', text: 'Conflict resolution - "Two Paths" modal helps you choose when edits conflict' },
      { type: 'feature', text: 'Sync indicator - subtle status shows pending changes and offline state' },
      { type: 'fix', text: 'Mobile time ribbon touch targets improved for easier navigation' },
    ],
  },
  {
    version: '1.9.11',
    date: '2025-12-29',
    changes: [
      { type: 'fix', text: 'Dark mode delete button now uses proper red color instead of coral' },
      { type: 'improvement', text: 'Delete confirmation dialog accessibility improvements' },
    ],
  },
  {
    version: '1.9.10',
    date: '2025-12-29',
    changes: [
      { type: 'improvement', text: 'Smart chunk loading - auto-retries and quietly reloads on version updates when safe' },
      { type: 'improvement', text: 'Preserves unsaved work during version updates by detecting active editing' },
    ],
  },
  {
    version: '1.9.9',
    date: '2025-12-29',
    changes: [
      { type: 'fix', text: 'Shared notes now viewable by unauthenticated users (fixed RLS policy)' },
    ],
  },
  {
    version: '1.9.8',
    date: '2025-12-29',
    changes: [
      { type: 'improvement', text: 'Codebase cleanup - removed ~230 lines of verified dead code' },
      { type: 'improvement', text: 'Removed legacy Library component (replaced by ChapteredLibrary)' },
      { type: 'improvement', text: 'Removed unused theme utilities and type exports' },
    ],
  },
  {
    version: '1.9.7',
    date: '2025-12-28',
    changes: [
      { type: 'improvement', text: 'Smart retry logic - 4xx errors fail fast, only network/5xx errors retry' },
      { type: 'improvement', text: 'Save tracking - navigation now awaits in-flight saves to prevent data loss' },
      { type: 'improvement', text: 'Sentry privacy - note content masked in session replays' },
      { type: 'improvement', text: 'Accessibility - Space key now works for keyboard navigation' },
      { type: 'improvement', text: 'Error tokens - consistent error colors across light and dark themes' },
    ],
  },
  {
    version: '1.9.6',
    date: '2025-12-28',
    changes: [
      { type: 'fix', text: 'Honest offline messaging - no longer implies sync capability that does not exist' },
      { type: 'improvement', text: 'Defense-in-depth XSS protection - shared notes now explicitly sanitized' },
      { type: 'fix', text: 'Delete race condition - fixed stale closure bug in note deletion' },
    ],
  },
  {
    version: '1.9.5',
    date: '2025-12-28',
    changes: [
      { type: 'feature', text: 'Auto-retry for note saves - 3 attempts with exponential backoff on network failure' },
      { type: 'improvement', text: 'Honest save status - indicator now reflects actual save result, not just timer' },
      { type: 'improvement', text: 'Error notification - toast message when save fails after retries' },
      { type: 'fix', text: 'Optimistic update rollback - reverts local changes if server save fails' },
    ],
  },
  {
    version: '1.9.4',
    date: '2025-12-28',
    changes: [
      { type: 'improvement', text: 'Share link privacy notice - tooltip explains browser history implications' },
      { type: 'improvement', text: 'Security documentation - share token implementation verified and documented' },
    ],
  },
  {
    version: '1.9.3',
    date: '2025-12-28',
    changes: [
      { type: 'improvement', text: 'Bundle optimization - 44% reduction in initial load size (596KB → 332KB)' },
      { type: 'improvement', text: 'Lazy loading for views, modals, and vendor dependencies' },
      { type: 'improvement', text: 'Vendor chunking - Supabase, Sentry, React cached independently' },
    ],
  },
  {
    version: '1.9.2',
    date: '2025-12-28',
    changes: [
      { type: 'improvement', text: 'Accessibility improvements - proper ARIA roles for dialogs, menus, and form labels' },
      { type: 'improvement', text: 'Auth modal now supports Escape key to close (with dirty form confirmation)' },
      { type: 'improvement', text: 'E2E test infrastructure updated for auth and notes flows' },
    ],
  },
  {
    version: '1.9.1',
    date: '2025-12-26',
    changes: [
      { type: 'feature', text: 'GitHub OAuth login - sign in with your GitHub account' },
      { type: 'improvement', text: 'OAuth buttons now displayed side-by-side for cleaner layout' },
    ],
  },
  {
    version: '1.9.0',
    date: '2025-12-26',
    changes: [
      { type: 'feature', text: 'Share as Letter - create temporary, read-only links to share notes quietly' },
      { type: 'feature', text: 'Configurable link expiration - 1 day, 7 days, 30 days, or never' },
      { type: 'feature', text: 'Beautiful shared note view - read-only display with preserved formatting and tags' },
      { type: 'improvement', text: 'Share links respect wabi-sabi philosophy - impermanent, one-way, no tracking' },
    ],
  },
  {
    version: '1.8.0',
    date: '2025-12-26',
    changes: [
      { type: 'feature', text: 'Account offboarding ("Letting Go") - graceful departure with 14-day grace period' },
      { type: 'feature', text: 'Export keepsakes before departing - download your notes as Markdown or JSON' },
      { type: 'feature', text: 'Return during grace period - sign back in to cancel departure and stay' },
      { type: 'improvement', text: 'Wabi-sabi offboarding language - "fade", "release", "keepsakes" instead of delete/cancel' },
    ],
  },
  {
    version: '1.7.1',
    date: '2025-12-25',
    changes: [
      { type: 'feature', text: 'Copy note to clipboard - plain text or with formatting for pasting anywhere' },
      { type: 'feature', text: 'Keyboard shortcut Cmd/Ctrl+Shift+C to copy entire note' },
      { type: 'improvement', text: 'Reorganized export menu with copy options and download sections' },
      { type: 'improvement', text: 'Friendly "New version available" message when app updates during use' },
      { type: 'fix', text: 'Auto-refresh when deployment causes chunk loading errors' },
    ],
  },
  {
    version: '1.7.0',
    date: '2025-12-25',
    changes: [
      { type: 'feature', text: 'PWA support - install Yidhan to your home screen for app-like experience' },
      { type: 'feature', text: 'Offline app shell - UI loads instantly even without connection' },
      { type: 'improvement', text: 'Warm paper texture on light mode for consistent wabi-sabi feel' },
      { type: 'improvement', text: 'Zen-style network messages - calm, non-alarming offline notifications' },
    ],
  },
  {
    version: '1.6.5',
    date: '2025-12-24',
    changes: [
      { type: 'fix', text: 'Hide password settings tab for Google OAuth users (they authenticate via Google)' },
    ],
  },
  {
    version: '1.6.4',
    date: '2025-12-24',
    changes: [
      { type: 'improvement', text: 'Faded Notes now uses consistent header with theme toggle and profile menu' },
    ],
  },
  {
    version: '1.6.3',
    date: '2025-12-24',
    changes: [
      { type: 'improvement', text: 'Fade animation when deleting notes - gentle visual transition before removal' },
      { type: 'improvement', text: 'Organic time phrases in Faded Notes - "Just arrived", "Resting quietly", "Fading gently", "Nearly gone"' },
      { type: 'improvement', text: 'Enhanced Faded Notes visual treatment - sepia tint, softer shadows, lighter typography' },
      { type: 'improvement', text: 'Removed delete confirmation dialog - undo toast provides quicker, less intrusive safety net' },
    ],
  },
  {
    version: '1.6.2',
    date: '2025-12-24',
    changes: [
      { type: 'improvement', text: 'Softer language for Faded Notes - "Release" instead of "Delete Forever", "Keep Resting" instead of "Cancel"' },
      { type: 'improvement', text: 'Undo toast when deleting notes - 5 second window to restore' },
      { type: 'improvement', text: 'Forward-looking time display - "Releasing in X days" instead of "X days left"' },
      { type: 'improvement', text: 'Updated empty state copy - "Nothing fading away" with friendlier message' },
    ],
  },
  {
    version: '1.6.1',
    date: '2025-12-24',
    changes: [
      { type: 'feature', text: 'Expanded slash commands - /h1, /h2, /h3, /bullet, /numbered, /todo, /quote, /code, /highlight' },
    ],
  },
  {
    version: '1.6.0',
    date: '2025-12-24',
    changes: [
      { type: 'feature', text: 'Demo-to-signup bridge - "Save this note" button appears after typing in demo editor' },
      { type: 'feature', text: 'Demo content migration - notes typed in demo are automatically saved after signup' },
      { type: 'feature', text: 'Enhanced empty library state with CTA button and keyboard shortcut hint' },
      { type: 'improvement', text: 'Email confirmation flow - resend email and change email options with countdown timer' },
      { type: 'improvement', text: 'Signup form polish - optional name label, password requirements hint, modal dismiss confirmation' },
      { type: 'improvement', text: 'Google OAuth now shows "Instant" badge to indicate faster signup' },
      { type: 'improvement', text: 'Mobile landing page now shows sample note card' },
      { type: 'improvement', text: 'Loading spinner added to auth submit button' },
    ],
  },
  {
    version: '1.5.0',
    date: '2025-12-23',
    changes: [
      { type: 'feature', text: 'Single note export - export individual notes as Markdown or JSON from the editor' },
      { type: 'fix', text: 'Markdown import now correctly splits combined exports into separate notes' },
      { type: 'fix', text: 'Tags are now preserved during Markdown import/export' },
      { type: 'fix', text: 'Task lists (checkboxes) are now preserved during Markdown import/export' },
      { type: 'improvement', text: 'Batch import with progress indicator - importing large numbers of notes is now much faster' },
      { type: 'improvement', text: 'Unified export format for single and bulk Markdown exports' },
    ],
  },
  {
    version: '1.4.5',
    date: '2025-12-23',
    changes: [
      { type: 'fix', text: 'Formatting toolbar now stays visible when scrolling through long notes' },
      { type: 'improvement', text: 'Toolbar moved to sticky header zone for reliable positioning' },
    ],
  },
  {
    version: '1.4.4',
    date: '2025-12-21',
    changes: [
      { type: 'improvement', text: 'Integrated editor breadcrumb - logo and note title now flow together as a connected navigation path' },
      { type: 'feature', text: 'Organic footer in editor - "Return to notes" link at end of content with Escape key hint' },
      { type: 'feature', text: 'WhisperBack floating button - appears when scrolled, positioned for easy thumb access on mobile' },
      { type: 'improvement', text: 'Save indicator moved to right actions for cleaner header layout' },
    ],
  },
  {
    version: '1.4.3',
    date: '2025-12-21',
    changes: [
      { type: 'improvement', text: 'Pixel-perfect header consistency - Logo, theme toggle, and avatar are now in the exact same position on every page' },
      { type: 'improvement', text: 'New HeaderShell component ensures uniform header structure across Library, Editor, Landing, Changelog, and Roadmap pages' },
      { type: 'improvement', text: 'Reduced code redundancy by eliminating SimpleHeader in favor of shared HeaderShell' },
    ],
  },
  {
    version: '1.4.2',
    date: '2025-12-21',
    changes: [
      { type: 'improvement', text: 'Unified header layout - theme toggle and avatar now in consistent position across all pages' },
      { type: 'improvement', text: 'Editor page now includes profile avatar with settings and sign out' },
      { type: 'improvement', text: 'Theme toggle always visible on mobile (no longer hidden in dropdown)' },
    ],
  },
  {
    version: '1.4.1',
    date: '2025-12-21',
    changes: [
      { type: 'improvement', text: 'Mobile header now fits properly without horizontal scroll' },
      { type: 'improvement', text: 'Tag filter bar with dynamic scroll fade indicators' },
      { type: 'improvement', text: 'More compact tag pills on mobile screens' },
      { type: 'feature', text: 'Mobile-responsive header with compact search bar and reduced spacing' },
      { type: 'fix', text: 'Prevent horizontal page overflow on mobile devices' },
    ],
  },
  {
    version: '1.4.0',
    date: '2025-12-21',
    changes: [
      { type: 'feature', text: 'Temporal chapter organization (This Week, Last Week, This Month, Earlier, Archive)' },
      { type: 'feature', text: 'Dedicated Pinned chapter for quick access to important notes' },
      { type: 'feature', text: 'Soft-delete with "Faded Notes" - recover deleted notes within 30 days' },
      { type: 'feature', text: 'TimeRibbon mobile navigation with smart auto-hide' },
      { type: 'feature', text: 'ChapterNav desktop sidebar for quick chapter jumping' },
      { type: 'feature', text: 'Collapsible chapter sections with note counts and preview titles' },
      { type: 'improvement', text: 'Compact whisper headers for cleaner layout' },
      { type: 'improvement', text: 'Scroll-direction aware navigation (shows on scroll up)' },
    ],
  },
  {
    version: '1.3.1',
    date: '2025-12-20',
    changes: [
      { type: 'fix', text: 'Cursor position now preserved when switching browser tabs' },
    ],
  },
  {
    version: '1.3.0',
    date: '2025-12-18',
    changes: [
      { type: 'feature', text: 'Public changelog and roadmap pages' },
      { type: 'feature', text: 'Footer navigation with quick links' },
    ],
  },
  {
    version: '1.2.0',
    date: '2025-12-16',
    changes: [
      { type: 'feature', text: 'Pin notes to top of library' },
      { type: 'feature', text: 'Slash commands (/date, /time, /now, /divider)' },
      { type: 'feature', text: 'Keyboard shortcut Cmd/Ctrl+N to create new note' },
      { type: 'feature', text: 'Created/edited timestamps below note title' },
      { type: 'improvement', text: 'Sticky formatting toolbar in editor' },
      { type: 'improvement', text: 'Smart cursor focus for new vs existing notes' },
      { type: 'fix', text: 'Card text fade effect alignment' },
    ],
  },
  {
    version: '1.1.0',
    date: '2025-12-12',
    changes: [
      { type: 'feature', text: 'Landing page with interactive demo' },
      { type: 'feature', text: 'Network connectivity detection with offline alerts' },
      { type: 'feature', text: 'Toast notifications for feedback' },
      { type: 'feature', text: 'Error monitoring with Sentry integration' },
      { type: 'improvement', text: 'Code splitting for faster initial load' },
      { type: 'improvement', text: 'Mobile responsive auth modal' },
    ],
  },
  {
    version: '1.0.0',
    date: '2025-12-01',
    changes: [
      { type: 'feature', text: 'Wabi-sabi design with light and dark themes' },
      { type: 'feature', text: 'Card-based note library with responsive masonry grid' },
      { type: 'feature', text: 'Rich text editor with formatting toolbar' },
      { type: 'feature', text: 'Note creation, editing, and deletion with card-level actions' },
      { type: 'feature', text: 'Auto-save with debounce and "Saving..."/"Saved" indicator' },
      { type: 'feature', text: 'Tag-based organization with color picker' },
      { type: 'feature', text: 'Tag filtering bar with search integration' },
      { type: 'feature', text: 'Rich HTML preview in note cards' },
      { type: 'feature', text: 'Real-time sync across devices via Supabase' },
      { type: 'feature', text: 'Google OAuth and email authentication' },
      { type: 'feature', text: 'Password reset flow with email recovery' },
      { type: 'feature', text: 'Profile avatar with user initials' },
      { type: 'feature', text: 'Settings modal with display name, password change, and theme toggle' },
      { type: 'feature', text: 'Breadcrumb navigation in editor' },
      { type: 'feature', text: 'Export to JSON and Markdown' },
      { type: 'feature', text: 'Import from backup files' },
      { type: 'feature', text: 'Search with Cmd/Ctrl+K shortcut' },
    ],
  },
];
