# E2EE User Experience Reference

**Version:** 1.0
**Last Updated:** 2026-11-08
**Status:** Living Document
**Author:** Claude (Opus 4.6)

---

## Original Prompt

> Refresh my memory on the expected behavior of the E2EE enhancement as a user

---

## Overview

Yidhan's End-to-End Encryption (E2EE) protects note content with a user-chosen passphrase. Keys are derived locally and never sent to the server. This document describes the complete user-facing behavior.

---

## 1. First-Time Setup (New User)

On the web since v3.44.0 and on the iPhone since v3.45.0. Two steps on one full-screen card
that blocks the library, each labelled "Step N of 2". On the iPhone, the recovery key has Share
in place of Print, the six words have only Copy, and the library opens with "Use Face ID next time?". Android still has the earlier three
steps, with a recovery key for everyone.

1. **Sign up** via email/password, Google or GitHub.
2. **Step 1, "Save your passphrase".** A passphrase made on the device: six words from a
   1,831-word list, joined by hyphens, about 65 bits of entropy. **Copy**, **Print** and
   **Another one** are there. The copy says that Yidhan cannot get the words back.
   - **Type my own instead** shows Passphrase and Confirm fields with the strength
     meter. The policy is the same as everywhere: at least 12 characters, two
     character classes, strength Fair or better.
   - **Continue** runs Argon2id once (a second or two) and moves to step 2.
     **Nothing is written to the server yet.**
3. **Step 2, for the six words: "Check your copy".** The writer types two of the words, at
   positions picked at random. Case and outer spaces do not matter. **Show the words again**
   goes back to step 1 with the same words. No recovery key is made.
4. **Step 2, for the writer's own passphrase: the recovery key.** The recovery kit from
   Settings, with no way to skip it: the key is shown once with Copy and Print, then typed
   back. **Back** returns to step 1 and puts the key away; Continue makes a new one.
5. **Saving.** One write to the account's row in `account_vaults` sets it up:
   `encryption_salt`, a legacy key-check no passphrase opens, and the whole `vault` with its
   key-check and, for step 2's recovery key, `recoveryWrap`. The vault key `K` is 64 random
   bytes, never derived from the passphrase. Neither the passphrase nor the recovery key is
   sent, stored or logged.
6. The starter notes are written locally and **the library opens by itself**.

### The reminder

An account with no recovery key sees one line in the library once it holds five notes, the two
starter notes counted. **Make a recovery key** opens the kit. **Not now** ends the reminder for
that account on that device. Settings can make a key at any time: under Security on the web,
under Recovery key on the iPhone.

### Interruptions

| Closed or reloaded during | What the account holds | Next sign-in |
|---|---|---|
| Step 1, or step 2 before the check passes | Nothing: no salt, no vault | Setup again from step 1, with a new suggestion. Typing the earlier passphrase with "Type my own instead" is fine; an earlier recovery key never worked |
| Step 2, save in flight | Either nothing, or the complete setup | Nothing: step 1. Complete: the unlock screen |
| After the save | The complete setup | A refresh in the same tab restores into the library. A new tab asks for the passphrase |

An account set up in another tab or on another device while step 2 is open is never
overwritten: Save says so, and a reload unlocks it with that passphrase.

Accounts set up before item 27 keep the legacy path: they unlock with the passphrase,
migrate to the vault (item 24), and get the reminder above if they have no recovery key. They
never see the setup.

### When the account cannot be read

The setup opens only when the server has answered that the account has no key. If the
answer does not come and this device holds no copy of the row, the app shows "Could not
reach your account." with **Try again** and **Sign out**. A device that has opened the
account before unlocks from its copy, offline too.

---

## 2. Returning User (Re-opening the App)

### Same tab, page refresh
- Keys survive in `sessionStorage` → automatic unlock, no passphrase prompt

### New tab or closed browser
- `sessionStorage` is gone → **"Unlock Your Notes"** screen appears
- User enters passphrase → keys re-derived → verified against stored key-check blob
- Wrong passphrase: "Incorrect passphrase. Please try again."
- Option to sign out if unable to remember

### "Remember this browser" (opt-in, since v3.4.0)
- Checkbox on the unlock screen: "Remember this browser"
- When enabled, persists a `SessionKeyBlob` in `localStorage` (survives browser restarts)
- Keys verified against `encryption_key_check` on restore to detect stale keys after passphrase change
- Activity-gated restore after auto-lock (keys stay out of memory during idle)
- Cleared on manual lock, sign-out, or user switch
- Default: off (opt-in for convenience vs. security tradeoff)

### Different device
- Keys are per-device (never synced) → must enter passphrase again

---

## 3. Vault Locking (Active Session)

### Manual Lock
- Location: Settings → Security → "Lock now"
- Keys zeroed out from memory + sessionStorage
- Immediately returns to unlock screen
- Toast: "Vault locked"

### Auto-Lock (Configurable)
- Location: Settings → Security → a preset, or Details → "Lock after idle"
- Options: Off / 15 minutes / 1 hour
- Default: 1 hour for new accounts (My device). Accounts that never chose keep Off
- Tracks: mouse, keyboard, touch, scroll activity
- When triggered: same as manual lock + toast "Vault locked after inactivity"

---

## 4. Two Independent Timeout Layers

| Layer | What it does | Configured where |
|-------|-------------|-----------------|
| **Vault auto-lock** | Locks encryption keys, keeps you logged in | Security → preset, or Details → "Lock after idle" |
| **Session timeout** | Signs you out of the entire app | Security → preset, or Details → "Sign out after idle" |

Session timeout shows a zen-styled warning modal: "Your session is about to fade" with options to **Stay** or **Sign out now**.

### Session timeout options
- Options: 30 minutes / 1 hour / 24 hours / 1 week (default) / Never (for 90 days)
- The chosen timeout always applies. There is no trusted-device switch.
- Never lasts 90 days from when it was chosen, then falls back to 1 week with a notice.
- An app left open checks this every hour and each time it comes back to the foreground, so a tab or installed app that stays open past day 90 falls back too.

---

## 5. What Gets Encrypted

| Encrypted | NOT Encrypted |
|-----------|--------------|
| Note title + content (JSON blob, AES-256-GCM) | Tags (plaintext, for filtering/search) |
| | Timestamps, pinned status, metadata |

Each note is encrypted with AAD (Additional Authenticated Data) of `noteId:userId` to prevent note-swapping attacks.

---

## 6. Sharing: E2EE Share as Letter

**"Share as Letter" works with E2EE enabled** (since v3.5.0). Each share link generates a unique per-note AES-256-GCM key embedded in the URL fragment (`#k=<base64url>`). The server stores only ciphertext via the `fetch_shared_note` RPC — it never sees the plaintext.

- Share links have a configurable TTL (1, 7, or 30 days)
- Revoking a share soft-deletes it (`revoked_at` timestamp)
- The recipient decrypts client-side using the key from the URL fragment
- URL format: `/s/<token>/<slug>#k=<key>`

---

## 7. E2EE Migration (Existing Users)

For users who had plaintext notes before E2EE was added:

1. Settings → Security → **"Encrypt existing notes"**
2. Navigate to `/migrate` page
3. **Must export a JSON backup first** (safety net, required)
4. Confirm backup via checkbox
5. Progress bar: "X / Y notes (Z%)"
6. Summary screen shows encrypted / already-encrypted / failed counts
7. Return to library

Tags remain plaintext after migration.

---

## 8. Cross-Device Mental Model

| Concept | Behavior |
|---------|----------|
| **Login password** | Proves who you are (server knows) |
| **Passphrase** | Unlocks your notes (server never knows) |
| **Each device/tab** | Independent vault session |
| **Page refresh** | Stays unlocked (sessionStorage persists) |
| **Close tab** | Vault locks (sessionStorage cleared) |
| **Forget passphrase** | A recovery key opens the notes; without one, they are gone unless a browser is still unlocked |

---

## 9. Key Storage Locations

| Where | What | Lifetime |
|-------|------|----------|
| React state (memory) | Encryption + HMAC keys | Until component unmounts or lock |
| sessionStorage | Exported session keys | Survives refresh, cleared on tab close |
| Supabase `account_vaults` | Salts, wrapped keys, key-checks, IVs | Permanent (not secret) |
| localStorage, `yidhan-<user id>-vault-copy` | A copy of that row, so the notes unlock offline | Kept on lock, removed on sign-out or account switch |

Keys are securely zeroed out (overwritten with 0s) when the vault locks.

---

## 10. Edge Cases & Security Details

### Password reset vs. passphrase
- Resetting the **login password** (via Supabase auth recovery) does NOT help with a forgotten E2EE passphrase
- The "Reset your password" form says so: a new password signs you in, and only the passphrase or the recovery key opens the notes
- These are separate credentials with separate purposes

### Cross-tab behavior
- Each browser tab has independent sessionStorage
- Opening Yidhan in a second tab requires entering the passphrase again

### Sync during locked vault
- Incoming realtime updates stored encrypted in IndexedDB
- On unlock: full refetch with decryption happens

### Conflict detection
- Uses HMAC-SHA-256 content hashes (not plaintext comparison)
- Encrypted payloads compared without decrypting
- Conflicts shown via "Two Paths" modal
- An unsettled conflict is kept on the device, with the other version still encrypted. "Not now" closes the modal; it opens again on the next launch, when the note is opened, and on a manual refresh

### Sentry privacy
- Breadcrumb scrubber strips `encrypted_payload`, `encryption_iv`, `encryption_version`, `content_hash` before sending to Sentry
- Encrypted note content never reaches error tracking

---

## 11. Settings Organization

### Security Tab Layout

**On this device**
- Status: "Your notes are unlocked on this device" / "Your notes are locked"
- "Lock now" button (manual lock)
- One choice of three presets, read back from the stored settings:

| Preset | Lock after idle | Remember this browser | Sign out after idle |
|---|---|---|---|
| Shared device | 15 minutes | Off | 1 hour |
| My device (new accounts) | 1 hour | Off | 1 week |
| Stay unlocked | Off | On | 1 week |

- Any other combination shows "Custom". Opening the tab never changes a setting.
- Picking a preset sets "Remember this browser" first. If it cannot be stored, nothing
  else changes and the tab says so.
- **Details** holds the individual controls: Lock after idle, Remember this browser,
  Sign out after idle.

**Recovery key**
- Make or replace a recovery key (while unlocked)
- "Change passphrase" row: points to "Use your recovery key" on the unlock screen

**E2EE Migration** (visible if plaintext notes exist)
- "Encrypt existing notes" button → navigates to `/migrate`

---

## 12. Key UX Principles

1. **Recovery key, nothing else** — No admin reset. A forgotten passphrase is recovered only with the recovery key made at setup or in Settings.
2. **Per-Device Keys** — Keys never leave the device. Each device is an independent vault.
3. **Session Persistence** — Keys survive refresh but not tab close. Simple mental model.
4. **Two Independent Timeouts** — Vault lock (keeps you logged in) vs. session timeout (logs you out).
5. **Non-Intrusive** — Unlock happens once per session. Automatic if sessionStorage exists.
6. **Zen Language** — "Session is about to fade" not "expire". Matches Yidhan's calm aesthetic.

---

*This document describes the user-facing E2EE behavior as of v3.1.0 (February 2026).*
