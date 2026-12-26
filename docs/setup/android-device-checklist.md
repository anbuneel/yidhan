# Android device checklist

Every check that was put off because the owner has no Android phone, and the ones to run before a
build goes to Google Play. Building is in `docs/setup/android-build.md`, the submission in
`docs/setup/android-play-store.md`.

Written on 2026-12-26. **Not run.** On-screen names are from the code on that date.

## How to run it

- Use a test account and made-up text, never real notes.
- A release build for the last run, from Play's internal testing track. It is the only one that
  R8 has shrunk.
- Editing, sync, tags, trash and letters work only for the test account while
  `EditingPermission.realAccountsMayEdit` is off (`android-build.md`, "The test account"). A build
  from Play has no test account, so the release run needs the switch on.

**Where** says what a line needs:

- **Emu:** an emulator on a computer can do it. CI's emulators run tests, not these lines.
- **Phone:** only a real phone shows it.
- **Samsung:** a Samsung phone.

## Record it

In the PR or the `docs/progress.md` entry for the build: date, `versionCode`, each phone and
Android version, and pass or fail per line. A failed line gets a GitHub issue. "Ran it, all good"
is not a record.

## Install and unlock

| ID | Do | See | Where |
|---|---|---|---|
| S1 | Install, sign in with email and password, unlock | The library shows the account's notes | Emu |
| S2 | Sign in with Google, then GitHub | The browser opens and comes back to the app, which asks for the passphrase. A real browser and account chooser differ from an emulator's | Emu, Phone |
| S3 | Time the first unlock on the slowest phone you have | It opens, with no freeze or crash. Note the seconds. In a debug build, Logcat `UNLOCK-TIMING` | Phone |
| S4 | Settings > turn on fingerprint or face unlock, lock, unlock with it | It unlocks. A real sensor, not the emulator's button | Phone, Samsung |
| S5 | Add a new fingerprint in the phone's settings, then open Yidhan | It asks for the passphrase. `scripts/fingerprint-test.sh` covers this on an emulator, except on Android 9 | Emu, Phone |
| S6 | Set **Lock after idle** to 15 minutes, press Home, turn the screen off, wait 30 minutes | Coming back asks for the passphrase or fingerprint. Phones delay alarms while idle, each maker differently | Phone |
| S7 | Try a screenshot, and open the recent apps | Neither shows the notes | Emu, Phone |
| S8 | Turn the phone to the side and back on the library, a note and Settings | Nothing is lost or cut off | Emu, Phone |
| S9 | Sign in, restart the phone, open Yidhan. Then change the phone's PIN and restart again | Still signed in both times. The stored sign-in needs a key in the phone's own Keystore, which each maker builds | Phone, Samsung |
| S10 | Unlock once with a connection. Restart the phone, turn on airplane mode, open Yidhan and enter the passphrase | The notes open. Turn airplane mode off: they stay open, and an edit syncs. The copy of the key records needs a Keystore key too | Phone, Samsung |

## The keyboard

The editor was checked by tests that send Android's input calls. **No real keyboard on a phone has
typed into it** (plan session K4-1, PR #414). Run cases 1a to 8 in a note, once with **Gboard**, and
once with **Samsung Keyboard** on a Samsung phone. Turn on auto-correction, suggestions and glide
typing first. Make each starting line in the note yourself (bold is the **B** button).

An emulator with a Google Play image has Gboard and is worth a first pass. It is not a substitute,
and it has no Samsung Keyboard.

| Case | Start | Do | See | Where |
|---|---|---|---|---|
| 1a | "hello world", with "llo" bold | Tap after "hello", type s, Space | "hellos world"; "llos" bold | Phone, Samsung |
| 1b | the same | Tap after "hello", Backspace four times, type ey, Space | "hey world"; no letter doubled or lost | Phone, Samsung |
| 1c | an empty line | Type he, press B, type llo, press B, type s, Space | "hellos" with "llo" bold | Phone, Samsung |
| 2a | "see now" | Tap after "see", Space, press B, type teh, Space | If corrected, "the" is bold; the rest plain | Phone, Samsung |
| 2b | "please recieve this", "recieve" bold | Pick "receive" from the suggestions | "receive" once, bold, neighbours plain | Phone, Samsung |
| 2c | "one " | Press B, glide two words | Both bold, one space between | Phone, Samsung |
| 3 | a heading, a line with italic, a list | Select all, type hello, Space | One heading "hello", no marker left | Phone, Samsung |
| 4a | a two-item list | With a hardware keyboard, Shift+Return after item 1, type more | "more" under "one", no bullet of its own | Emu, Phone |
| 4b | a numbered list, one, two | Return after "one", type new, Return twice, type out | "new" is item 2, "out" a plain line, "two" starts at 1 | Phone, Samsung |
| 4c | a bullet list, one, two | Backspace twice just before "two" | First a plain line, then joined to "one" | Phone, Samsung |
| 4d | a list at the top of the note | Backspace just before the first item | It becomes a plain line. Note if nothing happens | Phone, Samsung |
| 5a | "one two ", "two" bold | Type three bold words, Undo until nothing changes, Redo to the end | Words go one at a time and come back bold | Phone, Samsung |
| 5b | "one " | Type hel with no Space, Undo, type x, Space | "one x"; "hel" does not come back | Phone, Samsung |
| 5c | "one two three", "two" bold | Select "two", delete, use the keyboard's undo | "two" comes back bold | Phone, Samsung |
| 6a | a note of 400 lines | Fling to the end, type, then in the middle | The caret stays above the keyboard; letters keep up | Phone |
| 6b | the same | Close the keyboard, open it, turn the phone | The caret is on screen each time | Phone |
| 7 | "one two ", "two" bold | Dictate a short sentence at the end | It is there once; "two" stays bold | Phone |
| 8 | "one " | Copy bold text from a web page and paste | The words arrive, plain | Emu, Phone |

The spike has a screen for these cases with Pass and Fail buttons and a **Copy** report, on branch
`claude/android-k4-1` (PR #414). It tests the spike's editor, not the one that ships, so use it only
to reproduce a failure.

## Editor, on a phone

| ID | Do | See | Where |
|---|---|---|---|
| K1 | Select a word, tap the link button, type an address. Then close the dialog with each of its buttons | The keyboard does not cover the dialog's lower buttons while it is open. After it closes the keyboard comes back and the caret is where it was | Phone, Samsung |
| K2 | Make a code block of 1,000 lines (paste them on the web first). Type in the middle and at the end of it | Note how typing feels on your slowest phone. Letters keep up; the page does not jump | Phone |
| K3 | Type in a long note with glide typing for a few minutes | No lag, no lost words | Phone |

## Editing and sync

Run the numbered steps in `android-build.md`, "Try editing on an emulator" (steps 3 to 12) on the
phone. An emulator can do them all. A phone adds real networks and background limits:

| ID | Do | See | Where |
|---|---|---|---|
| Y1 | Edit on mobile data, switch to Wi-Fi mid-edit, then to airplane mode and back | Nothing lost or doubled | Phone |
| Y2 | Edit in airplane mode, leave the app, turn the network on, do not open the app. Wait 15 minutes | The web has the edit. Makers that kill background apps may delay it: note which phone | Phone, Samsung |
| Y3 | The same with battery saver on | As Y2, or later; it arrives when the app is opened | Phone |

**The two-device test** is in `android-build.md`, "The two-device test". It takes an emulator and a
desktop browser, and it decides the editing switch. Run it before the switch, and part 1 again on a
phone. **Emu, Phone.**

## Letters

| ID | Do | See | Where |
|---|---|---|---|
| L1 | The steps in `android-build.md`, "Try a letter on an emulator" | As written there | Emu |
| L2 | Share a **real letter**: share a made-up note, send the link with the share sheet to another person or phone (Messages, Gmail, WhatsApp), open it there | The link arrives whole, with its `#k=` part, and opens. Some apps cut long links or preview them: note which | Phone |

## Backups and export

| ID | Do | See | Where |
|---|---|---|---|
| X1 | Settings > **Encrypted backup**. Save it to the phone's files, then to Drive | The files save. A large library splits into several | Emu, Phone |
| X2 | Restore that backup on the phone, and on the web | Every note arrives. Restoring again adds none. A wrong passphrase says so | Emu, Phone |
| X3 | Uninstall, install again, sign in, restore the file from Drive | As X2 | Phone |
| X4 | Export (JSON), Export (Markdown), and save a note as PDF and print it | The files open in another app; the PDF has the note | Emu, Phone |

## Release build

| ID | Do | See | Where |
|---|---|---|---|
| M1 | With the minified build from internal testing: sign in, unlock, edit, sync, lock, unlock by fingerprint, make a backup, leave a change to send in the background | Everything works as in the debug build. Only the Argon2id key, the database open and the background job were checked minified, on an emulator (`android-build.md`, "Release build") | Emu, Phone |
| M2 | On a 16 KB page device or the 16 KB emulator image, install and unlock | It opens and unlocks | Emu |

## Not on this list

Accessibility with TalkBack and the largest font size have not been planned as a check anywhere.
Add them if you want them before release.
