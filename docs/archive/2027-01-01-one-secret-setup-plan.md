Status: COMPLETE
Last verified: 2027-01-01

# One secret at setup

A new account saves one thing, a six-word passphrase, instead of a passphrase and a
recovery key. The recovery key becomes optional for accounts that use the six words.

The owner accepted the trade below on 2027-01-01. All three parts are merged: web (#502), iPhone
(#508) and Android (#509). Two things here were not done and moved to `docs/roadmap.md`,
"Onboarding": the form for password managers, and timing setup with three people. The phone apps
were not yet checked on real phones when this closed; the steps are in
`docs/setup/ios-device-checklist.md` (A13, A13a) and `docs/setup/android-build.md` (part 9).

## In short

- Setup goes from three steps to two: save the six words, then type two of them back.
- People who type their own passphrase still save a recovery key, as today.
- One quiet reminder about the recovery key comes later, in the library.
- The phones get a way to make a recovery key (roadmap item 185) before or with their
  new setup. Today only the web can make one after setup.
- The encryption does not change. There is no database migration.

## Why

1. **Two secrets do one job.** The suggested passphrase is random, so people save it
   rather than learn it. The recovery key is a second thing to save, usually in the same
   place.
2. **The check can pass with nothing saved.** Copy the passphrase, copy the recovery key
   over it, paste it back. Setup finishes and neither secret is kept.
3. **A password manager has nothing to save.** On the web the suggested passphrase is
   plain text, not a form field. The unlock form has no username, so a manager can also
   confuse the passphrase with the account password.

## The trade

Someone who uses the six words, never makes a recovery key, loses the words, and has no
unlocked device loses their notes for good. Today a recovery key kept somewhere else
would save them.

We accept this because a recovery key saved beside the passphrase is lost with it, and
because the reminder asks again once there are notes worth protecting. The copy must say
it plainly.

This replaces `DECISIONS.md`, 2026-11-08, "A new account writes nothing until its
recovery key is confirmed". One part of that decision stays: **nothing is written until
the check passes.**

## The new setup

**Step 1, save your passphrase.** The six words, with Copy, Print and Another one.
"Type my own instead" stays. Draft copy:

> **Save your passphrase**
> These six words open your notes on any device. Keep them in a password manager or on
> paper. Yidhan never sees them, so we can't get them back for you.

The note that tag names are not encrypted stays on this screen.

**Step 2, check your copy.** Ask for two of the six words, at positions picked at random,
such as the 2nd and the 5th. Ignore case and outer spaces. "Show the words again" goes
back without changing them. This catches a skipped save. It does not prove that one
happened, and no copy may claim it does.

Then one write sets the account up, and the library opens. There is no third screen. A
failed write stays on step 2 with Retry.

**Own passphrase.** Type it twice, then the recovery key step exactly as it is today,
then the library.

**On a phone,** ask "Use Face ID next time?" (or fingerprint) as the library opens. Today
both apps ask only after a later passphrase unlock.

The word stays "passphrase" everywhere. A new name for the six words would leave the
unlock screen with two names for one field.

## The reminder

- It shows when the account has no recovery key and the library holds five notes: the two
  starter notes and three more.
- It is a small dismissible notice in the library. It never covers a note or blocks a
  screen.
- "Make a recovery key" opens the existing kit. "Not now" ends it for that account on
  that device. The choice is stored locally and survives sign-out. It holds no secret.
- It never shows for an account whose recovery wrap is damaged or from a newer app, or
  when this app is too old to write.
- It replaces today's web offer, `RecoveryKeyOffer`, which comes back after every
  passphrase unlock. Left in place, that offer would nag every one-secret account.
- Settings → Security keeps the way to make a key at any time, and says when there is none.

## What changes underneath

**Setup service** (`accountSetup.ts`, `AccountSetup.swift`, `AccountSetup.kt`). All three
always write a `recoveryWrap` now. Each gains a second way to commit, without one:

- It is available only when the passphrase is the suggestion this setup made. An own
  passphrase cannot reach it. The server cannot tell the two apart, so this is a client
  rule, and it belongs in the service, not only in the screen.
- `recoveryWrap` is left out of the vault, never written as null or empty.
- A retry must recognise its own earlier write. That check compares the recovery wrap
  today. Without one, the salt, `wrappedKey` and `keyCheck` are enough. It must not
  require that no wrap is there: another device may have added a key since.

**Already in place.** The unlock code in all three apps accepts a vault with no recovery
wrap. The database accepts one too, and accepts a first recovery key added later
(`supabase/tests/account-vaults.test.mjs`).

**Password managers, web. Not in PR 1:** it needs the hand test below first. Put the six words in a real form as a `new-password` field,
with a username that differs from the account's, such as `name@example.com (notes)`. The
same username would let a manager overwrite the saved account password. The unlock form
gets the same username. Browsers differ, so test this by hand in Chrome, Safari, Firefox
and one password manager before relying on it. If it overwrites an account password
anywhere, leave it out and keep Copy and Print.

On the phones this needs the app linked to the website, which is not set up and waits for
the final domain. Copy is enough until then.

## Order of work

Each is a branch and a PR, because each touches key handling.

| PR | What | Needs |
|---|---|---|
| 1 | Web: setup, the reminder, the copy, the contract and the decision | — |
| 2 | iPhone: make a recovery key in Settings (185), then setup, reminder, Face ID question (built 2027-01-01) | 1 |
| 3 | Android: the same (built 2027-01-01) | 1 |

2 and 3 can run side by side. In each, the recovery key in Settings lands first, or in the
same PR as the setup. A phone must never offer one-secret setup without a way to make a
recovery key.

An account made by any version opens in every other, so the apps do not have to ship
together.

**Docs and copy in PR 1**

- `DECISIONS.md`: a new entry, and the 2026-11-08 entry flipped to Superseded.
- `docs/reference/client-contract.md`: "New account setup", plus the reminder rule.
- `docs/reference/e2ee-user-experience-claude.md`: the setup steps.
- `docs/roadmap.md`: item 185 moves up from "after version 1".
- Every place that says each account has a recovery key: `LandingPage.tsx`,
  `SecurityPage.tsx`, `PrivacyPage.tsx`, `SupportPage.tsx` and the first starter note.
  If a landing line is also in the shell in `index.html`, change both.
- `docs/progress.md` and the changelog.

PRs 2 and 3 change the starter note and setup copy in their own app.

## Tests

Where it must not fire, first:

- An own passphrase cannot finish without a recovery key, from the screen or the service.
- Closing the tab, a lock or a sign-out before the check passes writes nothing.
- Wrong words write nothing. One right word out of two writes nothing.
- "Another one" after going back makes the old words useless: the check wants the new ones.
- An account set up elsewhere meanwhile is not written over, with and without a wrap.
- A write that landed but lost its answer is recognised on retry. So is one where another
  device has added a recovery key since.
- The reminder stays away from: a new library, an account with a key, an unreadable wrap,
  an outdated app, a locked app, and an account that dismissed it.
- Dismissing it on one account does not hide it on another in the same browser.
- A passphrase unlock no longer opens the old offer.
- A reload after the write lands goes to the library, not back to step 1.

Then that it works:

- An account with no recovery wrap, made in each app, opens in the other two (vectors).
- A recovery key added later opens the vault and sets a new passphrase.
- Starter notes are there when the library first opens.
- `e2e/passphrase-setup.spec.ts` covers both routes, and the accessibility spec both steps.

**Review.** Multi-agent review for each PR, as the working agreement asks for encryption
changes. On the phones, check the screens in a simulator or emulator before merging.

## Done when

- A new account on any of the three apps reaches its library after saving one secret.
- From the sign-in landing to the library takes under a minute for someone who has not
  seen it, timed with at least three people.
- Nothing readable leaves the device that did not before.

## Left out, on purpose

- **Passkeys (135).** They wait for the final domain and a test on real devices
  (`2026-11-25-passkey-unlock-design.md`).
- **Passphrase change (25).** Until it ships, someone who lost their words but has an
  unlocked device makes a recovery key there, then uses it to choose a new passphrase.
- **Asking before practice notes move into an account.** Worth doing, but it touches
  different code and does not depend on this.

## For the owner to decide

1. **Phones before or after version 1?** Recommended: before. Setup is the first thing a
   new user sees, and item 185 is days of work. After is safe too: the phones would keep
   today's setup until then.
2. **Is the trade above acceptable?** Yes (owner, 2027-01-01).
