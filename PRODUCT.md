# Product

<!-- impeccable:product-schema 1 -->

What is true about Yidhan now, and what will never be true. For *why* things
became this way see `DECISIONS.md`; for what shipped see `docs/progress.md`; for
what is deferred see `docs/roadmap.md`.

## North star

Anyone can write a thought down in seconds, find it on any of their devices, and know that no
one else can read it unless they share it.

## What this is

A calm, distraction-free app for writing and taking notes, for general use. Named
from Tamil origins meaning "Bright Spring". Thoughts are encrypted end-to-end,
stored offline-first, and synced across devices. Live at https://yidhan.vercel.app.

## Platform

web

The Android app is being rebuilt as a native Kotlin app (`DECISIONS.md`, 2026-12-25;
plan in `docs/plans/2026-12-25-android-kotlin-app-plan.md`). The Capacitor wrapper is
retired and was never released. Until the Kotlin app ships, Android users install the
web app from Chrome. The Kotlin app keeps the same design language and does not follow
native Material conventions. It goes to Google Play: `docs/setup/android-play-store.md`.

The iPhone app is native SwiftUI, in progress (`DECISIONS.md`, 2026-12-11). It reads
and writes the same encrypted notes as the web app and keeps the same design language:
Piazzolla, the theme tokens, sentence case. It uses iOS navigation and gestures, not
iOS default styling.

## Who it is for

Anyone who writes things down and wants them kept private: notes, lists, drafts,
journals, schoolwork and work notes. That includes high-school and college students
as much as working adults (`DECISIONS.md`, 2026-12-19). No age range and no one kind
of writing is assumed.

What they share is how they want to work, not who they are. They want a calm place
with little to learn and nothing to set up. They capture quickly, organise loosely,
and read from any device, including one they do not own, such as a school laptop.

General purpose describes the range of writing, not the range of features. It is one
person's app: they are **not** teams, not knowledge-base builders, and not people who
want to configure things. The permanent non-goals below still hold.

## Positioning

Private and calm, together. The server cannot read note content (zero-knowledge
end-to-end encryption), and the writing space is deliberately restrained. Neither
half is the claim alone: private tools are usually dense, and calm tools usually read
your notes. Notion, Obsidian, Bear and Apple Notes cannot honestly claim both.

The landing page leads with both at once: you can write anything, and we can't read it.
It shows this instead of saying it, by encrypting what a visitor types on the page. What
the app does comes next, then what we can and can't see.

## Operating context

- Capture is quick and often on a phone, sometimes offline. A thought must land before
  the impulse passes, with no setup.
- Organising is loose: tags and pinning, not folders or structure.
- Reading happens on any device, after sync.
- Visitors can write on the landing page and in `/demo` before signing up, and keep it.
  Those drafts are local and labelled as not encrypted.
- Unlocking needs the user's passphrase on each device. If it is lost, a recovery key
  opens the notes, and the user then sets a new passphrase. On the web and the iPhone
  a recovery key is optional with the suggested passphrase and required with the user's own,
  and both can make or replace one after setup. Android still requires one at setup. All
  three unlock with it. Without the passphrase or a recovery key the notes are lost: there is no
  server-side recovery.

## Current phase

Pre-launch, single developer, public web app, with native iPhone and Android apps in progress.
The encryption posture is already load-bearing: server rows are encrypted-only and
the database fails closed on plaintext. That constrains every feature — anything
that needs the server to read note content is off the table by construction, not
by preference.

## Success criteria

1. Opening the app lowers the user's heart rate. Relief, then curiosity, then
   trust — in that order.
2. A thought can be captured before the impulse passes, offline, without setup.
3. The user believes their notes are private, and is right to.
4. Nothing in the interface asks for attention it has not earned.

## Hard constraints

- **Zero-knowledge.** The server must never be able to read note title or content.
  Tags and timestamps are the accepted metadata leak; that trade is recorded in
  `DECISIONS.md` and is not to be widened casually.
- **Offline-first.** Every write must land locally and survive with no network.
- **Solo maintenance.** Anything that needs a team to operate is out of scope,
  including infrastructure that cannot be run by one person from a laptop.
- **WCAG AA across all themes**, with `prefers-reduced-motion` honoured globally.

## Evidence on hand

- Sample notes for the landing page and demo: `src/services/demoStarters.ts`. Starter
  notes for new accounts: `src/components/PassphraseSetup.tsx`.
- Release notes rendered in the app: `src/data/changelog.ts`.
- Public roadmap: `src/data/roadmap.ts`.
- **No testimonials, user counts, reviews or press exist.** Do not invent any, and do
  not imply them.

## Product principles

1. **Privacy is structural.** If a feature needs the server to read content, it does
   not ship. No exceptions for convenience.
2. **Restraint is the product.** Fewer elements beat more. A feature has to earn its
   place against the calm it costs.
3. **Never lose words.** Local writes, offline saves, and a failed save that keeps the
   draft on screen all come before a clean-looking state.
4. **Honest over smooth.** Show real status ("Synced" only when the server confirms),
   real empty states, and real limits: without the passphrase or the recovery key, no one
   can recover the notes.
5. **The interface recedes.** Nothing asks for attention it has not earned.

## Permanent non-goals

These are refused on principle, not deferred. Proposals to add them should be
declined with a pointer here rather than re-litigated.

- **Engagement mechanics.** No streaks, no gamification, no notifications, no
  badges, no "you haven't written in 3 days".
- **Feature parity with Notion/Obsidian.** The product competes on restraint.
  Databases, backlink graphs, plugin systems and nested workspaces are all no.
- **Real-time multi-user collaboration.** It is incompatible with the encryption
  model and with the product's reason to exist. Sharing is one-way, by capability
  link, and that is the whole of it.
- **Server-side content intelligence.** Any feature requiring the server to read
  note content — search indexing, AI summarisation, recommendations — is refused.
  Client-side equivalents are open.
- **Ads, tracking, or selling behavioural data.** Ever.

## Judgment calls

When the code does not settle a question, decide in favour of: fewer elements over
more; the calmer of two animations; the honest empty state over the hidden one;
and the option that keeps the server ignorant.
