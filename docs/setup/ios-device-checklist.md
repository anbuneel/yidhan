# iOS device checklist

Run before each iOS build goes to the App Store, and once before the first submission
(plan item 105, `docs/plans/2026-12-11-ios-swiftui-app-plan.md`). It is the iOS
counterpart of the web's real-device pass (launch item 81). Each line is one thing to do
and what you should see. The scenarios come from the plan's "Done when" and "Test where
it should not fire" lines for 166 to 172 and 106.

Written on 2026-12-14 and not yet run as a whole. Where a line names on-screen words,
they are from the code on that date.

## How to run it

- Use made-up text only, never real notes.
- **Two iPhone sizes**: one small (an SE or mini size) and one large (a Pro Max or Plus
  size). Run every line on one; run the lines marked **Both sizes** on the other.
- **Light and dark**: run the library, a note, the editor, Settings and the conflict
  screen in each. Settings > Appearance sets it; until one is chosen the device's
  appearance applies.
- Editing, sync, tags, trash, letters and kept words are on for every account in a
  build with `EditingPermission.realAccountsMayEdit` on, and only for the configured
  test account in a build with it off (`docs/setup/ios-build.md`, "Editing and the
  test-account setting"). Lines marked **Test account** need editing on: run them on a
  test account, never the owner's real one.
- The web side is a desktop browser on the same account.

Where a line can run:

- **Sim**: the iOS Simulator on the Mac, today, with no Apple account. For offline, turn
  off the Mac's network; the simulator shares it.
- **Phone**: a real iPhone. A free Personal Team install works
  (`docs/setup/ios-build.md`, "Run on your own iPhone with a free Apple ID").
- **Membership**: needs the Apple Developer Program (TestFlight, Sign in with Apple).

## Record it

Record each run in the PR or `docs/progress.md` entry for the build: the date, the
build number, each device and iOS version, and pass or fail per line ID. A failed line
gets a GitHub issue, linked from the record. "Ran it, all good" is not a record.

## Every screen, both sizes, light and dark

| ID | Do | See | Where |
|---|---|---|---|
| S1 | Sign in, unlock, open the library, a note, the editor, Settings, Faded notes, a letter sheet and the conflict screen | No clipped or overlapping text, no control under the notch or home indicator, nothing off screen | Sim, Both sizes |
| S2 | Repeat S1 in light and in dark | Every screen follows the theme; no white flash on open | Sim |
| S3 | Set the iPhone's text size to the largest accessibility size, then Settings > Text size > the largest | Note text grows and wraps; buttons stay reachable | Sim |
| S4 | Rotate the phone | The app stays portrait (iPhone only, v1) | Phone |

## Sign-in, unlock and lock (166, 169)

| ID | Do | See | Where |
|---|---|---|---|
| A1 | Sign in with email and password, then the passphrase | The library shows the account's notes | Sim |
| A2 | Sign in with Google, then with GitHub | A browser sheet opens; after it closes the app asks for the passphrase | Sim |
| A3 | Sign in with Apple | Not built yet (169-3) | Membership |
| A4 | Wrong passphrase | The unlock screen says so; nothing opens | Sim |
| A5 | Library menu > Lock now | The unlock screen; no note visible; the passphrase is needed again | Sim |
| A6 | Library menu > Sign out | The sign-in screen. Sign in again: nothing shows before unlock | Sim |
| A6b | **Test account.** Airplane mode on, edit a note, then Library menu > Sign out. Cancel, then Sign out again and choose "Sign out anyway" | "Sign out of this phone?" names 1 note. Cancel leaves the library as it was. "Sign out anyway" goes to sign-in. With airplane mode off and the note synced, Sign out asks nothing | Phone |
| A7 | Set auto-lock to the shortest time in Settings. Go to the home screen, wait past it, come back | The unlock screen, not the library | Sim |
| A7b | From Xcode, with a note open and auto-lock on 15 minutes: type a word, go to the home screen, wait 15 minutes, pause the app in the debugger and run `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.yidhan.app.auto-lock"]`, then continue. Open the app | The unlock screen. After unlocking, the word is in the note | Phone |
| A8 | With a note open, open the App Switcher | The privacy cover, not the note | Sim, Phone |
| A8b | Unlock once with a connection. Quit the app, turn on airplane mode, open it and enter the passphrase | The notes open. An edit says "Saved here", not "Synced". Turn airplane mode off: they stay open and the edit reaches the web | Sim, Phone |
| A8c | As A8b. While offline, set a new passphrase on the web with the recovery key, and type two more words on the phone without leaving the note. Turn airplane mode off | The phone locks and says the passphrase was changed on another device. The old passphrase is refused, also in airplane mode. The new one opens the notes, and the web gets the two words | Sim, Phone |
| A8d | Restart the phone, turn on airplane mode, open the app | Still signed in, and the passphrase opens the notes | Phone |
| A8e | Sign out, turn on airplane mode, open the app | The sign-in screen | Sim |
| A8f | On a phone with the last build, unlocked once and with Face ID on: install this build over it, turn on airplane mode before the first launch, and open it with Face ID, then with the passphrase | Both open the notes. With airplane mode off they stay open, and Face ID still works after Lock now | Phone |
| A9 | Start an unlock, sign out before it finishes, sign in as another account | None of the first account's notes appear | Sim |
| A10 | From Safari, open `com.yidhan.app://anything` | The app opens; nothing changes, nobody is signed in or unlocked | Sim |
| A11 | Unlock with the recovery key | A new passphrase is asked for; no note shows until it is saved. Back out before saving: still locked | Sim |
| A12 | After A11, unlock on the web with the new passphrase | It works | Sim |
| A13 | Sign in to an account with no passphrase | Setup offers six words, then asks for two of them, and the library opens with no recovery key. With a passphrase of your own it asks for a recovery key instead. After setup, the web unlocks with that passphrase. In the Supabase dashboard, `account_vaults` has one row for this user with `revision` 1, and the user's metadata holds `"encryption_salt": "moved"` | Sim |
| A13a | After A13 with the six words, open Settings and tap Make a recovery key | The key is shown once and asked for again. Once saved, it opens the notes on the web, and Settings offers a new one. After Make a new recovery key, the old key no longer works | Sim |
| A13b | Set up another account on the web, then sign in to it on the phone | The unlock screen, never setup. The web's passphrase opens the notes | Sim |
| A14 | Start setup on the phone, finish setup for the same account on the web first, then finish on the phone | The phone goes to the unlock screen and says that the account was set up on another device. The web's passphrase opens it. `account_vaults` still has one row for it, with `revision` 1 | Sim |
| A15 | Reset the password on the web (the phone has no reset link yet), then sign in on the phone | The old password is refused; the new one works | Sim |

## Reading (166)

| ID | Do | See | Where |
|---|---|---|---|
| R1 | Write a note on the web using every format: headings, bold, italic, underline, strike, code, highlight, links, bullet, ordered and task lists, nested lists, quote, code block. Open it on the phone | Every block and mark renders | Sim, Both sizes |
| R2 | Tap a `javascript:` link and a link to another scheme | Nothing happens. `http`, `https` and `mailto` open | Sim |
| R3 | A note whose ciphertext this key cannot open, if the account has one | A locked card; it does not open in the editor | Sim |

## Editing (167), Test account

| ID | Do | See | Where |
|---|---|---|---|
| E1 | Open a note with a task list, code block, link or highlight | It opens read-only with "Edit this note on the web". Close it; the web shows no change | Sim |
| E2 | Paste rich text from Safari or Notes | Only the v1 subset stays: paragraphs, headings, bold, italic, lists | Sim |
| E3 | Type in a note, then at once go back and open another note | The words are in the first note, not the second | Sim |
| E4 | Edit a note, wait for "Synced" under the title | "Synced" shows only after the server confirms | Sim |
| E5 | Lock while words are unsaved and the network is off | After unlock, the words are in the note or under "Kept words"; none lost | Sim |
| E6 | With the note open and no unsaved words, edit it on the web. Then press Undo on the phone | The phone shows the web's words; Undo does not bring back the old words | Sim |

## Nested lists (178-1), Test account

| ID | Do | See | Where |
|---|---|---|---|
| N1 | On the web, write a note with bullet and numbered lists nested three deep. Open it on the phone, then close it with no edit | It opens editable. Markers and indents match the web. The web shows no change | Sim, Phone, Both sizes |
| N2 | In the second item of a list, tap Indent, then Outdent | The item nests under the one above, then comes back. In the first item, and in a paragraph, Indent is dimmed | Phone |
| N3 | With a hardware keyboard, press Tab and Shift-Tab in a list item | The same as Indent and Outdent. No tab character is typed, and focus stays in the note | Phone |
| N4 | In a nested item: Return in an empty item, Backspace at its start, Delete at the end of the item above it | Return and Backspace take the item one level out; Delete joins the next item's text to it | Phone |
| N5 | Edit the nested lists on the phone, wait for "Synced", open the note on the web | The web shows the same nesting and numbers, and does not autosave on open | Phone |
| N6 | A list six levels deep on the narrowest iPhone | Text wraps inside the screen; markers are not clipped | Phone |

## Checklists (178-2), Test account

| ID | Do | See | Where |
|---|---|---|---|
| C1 | On the web, write a checklist with ticked and unticked items, one nested inside another and one inside a bullet list. Open it on the phone, then close it with no edit | It opens editable. Boxes, ticks, strike-through and indents match the reader. The web shows no change | Sim, Phone, Both sizes |
| C2 | Tap a box, then tap Undo | The box ticks, the text is struck through, the caret does not move and the keyboard does not come up. Undo unticks it | Phone |
| C3 | Tap the item's text just right of the box | The caret goes there; the box does not change | Phone |
| C4 | Select two paragraphs and tap the checklist button, then tap it again | They become unticked task items, then paragraphs again | Phone |
| C5 | Tick an item on the phone, wait for "Synced", open the note on the web | The web shows it ticked and does not autosave on open | Phone |
| C6 | With VoiceOver on, put the caret in a task item and swipe to the actions | Check (or Uncheck) is offered and works | Phone |

## Offline and sync (168), Test account

| ID | Do | See | Where |
|---|---|---|---|
| O1 | Go offline. Open the library | "You are offline" with the notes from the last load | Sim, Phone |
| O2 | Offline, edit a note and make a new one | "Saved here", and "Not synced yet" on the rows | Sim, Phone |
| O3 | Back online | Within a few seconds the rows lose "Not synced yet"; the web shows the words | Sim, Phone |
| O4 | Edit on the phone and watch the note | The phone's own change comes back with no flicker and no conflict | Sim |
| O4b | Get a note into "Changed on two devices" (`ios-build.md`, "Both sides offline"). Open it and choose Not now. Pin it, then delete it and restore it from Faded notes | Each works and reaches the web. The note keeps "Changed on two devices" until a version is chosen. Faded notes offers no permanent delete for it | Phone |
| O5 | Offline on the phone, edit a note. On the web, delete it. Phone back online | The phone keeps its words as a conflict ("Deleted on another device"), not lost | Sim |
| O6 | On the web, import a JSON file with notes dated last year. Pull to refresh on the phone | The old notes appear | Sim |
| O7 | Turn on airplane mode in the middle of a pull to refresh | No duplicate notes; the next pull finishes | Phone |
| O8 | A blocked change, if one occurs | The sync line names it, with "Retry blocked changes" | Sim |

## Backgrounding mid-sync (105, 168)

| ID | Do | See | Where |
|---|---|---|---|
| B1 | Edit several notes, then go to the home screen at once | Back in the app later, the queue has emptied and the web shows every edit | Phone |
| B2 | Same, then leave the app in the background for several minutes | Nothing lost; anything not sent is retried on return | Phone |
| B3 | Lock the phone straight after a restart, before the first unlock | The database file is not readable (file protection). The simulator does not enforce this | Phone |

## Tags, trash, letters, export, settings (172)

| ID | Do | See | Where |
|---|---|---|---|
| F1 | Pin, tag, untag, delete a note; restore it from Faded notes; delete one permanently | Each change shows on the web after a reload. Test account | Sim |
| F2 | Search with `tag:`, `is:pinned`, `before:`, `after:` and a quoted phrase | The same results as the web's search | Sim |
| F3 | Share as letter, copy the link, open it in a browser | The letter opens on the web. Test account | Sim |
| F4 | Stop sharing; open the old link | The old link no longer opens. Make a new link: the new one works, the old one still does not | Sim |
| F5 | Try to share a note offline with unsaved words, a note in the trash, a note with two versions | Each refuses with its own reason | Sim |
| F6 | Settings > Export (JSON), save to Files. Import the file on the web | Every note arrives. "Exported files are not encrypted." shows before saving | Sim |
| F7 | Lock in the middle of an export | It stops; no file is written | Sim |
| F8 | If the account has locked notes, export | The count of left-out notes is shown | Sim |
| F9 | Settings > Let go of Yidhan with a throwaway account; then cancel | The account is set to be deleted; after cancelling it works as before | Sim |

## Face ID (106)

The simulator can enrol and match a face from its menu; a real face needs a phone.

| ID | Do | See | Where |
|---|---|---|---|
| I1 | Settings > Unlock with Face ID, on. Quit the app, open it | Face ID unlocks it | Sim, Phone |
| I2 | Add a new face (Settings > Face ID & Passcode) | The passphrase is asked for, not Face ID | Phone |
| I3 | Delete the app and install it again | The passphrase is asked for | Sim, Phone |
| I4 | Change the passphrase on the web, then open the app | Face ID unlocks nothing and the passphrase is asked for | Sim |
| I5 | Turn on Face ID as account A, sign out, sign in as B | Face ID does not unlock B | Sim |
| I6 | Fail Face ID | The passphrase field is offered | Sim, Phone |
| I7 | With Face ID on, open the app | Face ID starts by itself, with no tap. The passphrase box never shows first | Sim, Phone |
| I8 | With Face ID on, tap the padlock (Lock now) | The unlock screen; Face ID does not start until tapped. Swipe home and open the app: Face ID starts by itself | Sim, Phone |
| I8b | With Face ID on, quit the app, turn on airplane mode, open it | Face ID opens the notes. After A8c with Face ID on, the phone locks and Face ID is not offered until the new passphrase was used | Phone |
| I9 | With Face ID off, unlock with the passphrase | "Use Face ID next time?", once. After either answer it is not asked again | Phone |

## Two devices

`docs/setup/ios-build.md`, "The two-device test", owns these steps. They no longer
gate the editing switch, which the owner turned on on 2026-12-14. The owner reports the
offline-edit case passed. These are still to run, from that section:

- **The conflict screen with both devices offline**: its "Both sides offline" steps.
- **A lock in the middle of a sync**: "First real server", step 3.
- **Switching accounts**: "First real server", step 4.

Then the rest of that section: realtime, the first real server, and the device-only file
protection check.

## Covered by `swift test`, not on a screen

These "should not fire" cases have no step a person can run reliably. They are checked
by the Swift tests in `ios/YidhanCore` on every CI run. Read a failure in CI as a
failed line here.

- An unmigrated account, or one with the old key-check format, unlocks with only the
  writes the plan allows (166, 169-1).
- A failed save keeps the text with Retry and Copy; an empty editor never overwrites a
  note that had words (167).
- The stored note HTML corpus round-trips byte for byte (167).
- A locked note is never queued for upload; a failed membership page deletes nothing;
  two writes to one note never share a batch; a batch waits for the one before it; a
  note's insert finishes before its tag link (168).
- Sign-out during a flush leaves nothing of the first account on disk; a database
  behind the required schema version gets no writes (168).
- A callback while locked unlocks nothing; a re-wrap stops when the passphrase changed
  elsewhere; a lost response and a retry do not wrap twice; a reused or expired
  confirmation token is refused (169).
- A note in the trash past 30 days does not show; exports at and past 1,000 notes and
  10 MiB split correctly (172).
- A key that fails the key check unlocks nothing (106).

## Needs the membership

- A3, Sign in with Apple, and its "should not fire" cases: Hide My Email for someone
  who already has an account does not merge or expose the accounts; an email reaches a
  relay address; the deletion worker revokes an Apple account's token (169-3, 169-4).
- The whole list again on a TestFlight build before submission.
