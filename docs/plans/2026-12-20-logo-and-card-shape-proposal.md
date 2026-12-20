Status: PROPOSAL
Last verified: 2026-12-20

# The logo's leaf and the note card's shape

Roadmap item 181. The owner said on 2026-12-20 that the note in the logo does not match
the note card in the app, and that it nags. They love the logo. This records the
measurements, two opinions and the options, for a later decision. Nothing has changed in
the product.

## What the mismatch is

The corner pattern already matches: small top-left, big top-right, small bottom-right,
big bottom-left. The proportions do not.

| | Logo leaf | Note card |
|---|---|---|
| Size | 50.5 wide by 62.5 tall (`mark.svg`); 8 by 9 (`mark-small.svg`) | About 300px wide, height varies |
| Big corners | 25.25, and 4 in the small mark: half the width | 24px: about 8% of the width |
| Small corners | 3.25 and 3.25, equal | 2px and 4px, unequal |
| Orientation | Portrait, about 4:5 | Usually wider than tall |

On the editor sheet, 24px is 2 to 3% of the width.

So the logo reads as a leaf. The card reads as a rounded rectangle with two sharper
corners.

## Where the card radius lives

`--radius-card: 2px 24px 4px 24px` in `src/index.css`. It is used by:

- `NoteCard.tsx`, `FadedNoteCard.tsx`, and both layers of `SwipeableNoteCard.tsx`
- the editor sheet, the landing sheet, the landing library picture and the landing
  sample, in `src/index.css`
- a hardcoded copy on `.boot-manuscript` in `index.html`, which must change with the token
- the iOS note card (`DESIGN.md`, Cards)

Card padding is 24px on full cards (20px at the bottom) and 12px on compact cards.

## Two opinions

**Claude, first pass.** Keep the logo. Raise the big corners on note cards only to
32 to 40px, make the small corners 3px and 3px, and leave the editor sheet at 24px by
splitting the token.

**Gemini.** Change neither. Its reasons:

- 36px on a 300px card is 12% of the width. The logo is 50%, and portrait. A text card
  cannot get there, so a small bump costs work and leaves the mismatch.
- A 40px corner cuts 11.7px inward. Compact cards have 12px padding. It also crowds
  the pin button's focus ring.
- Splitting the token invites drift between the cards, the landing page and the boot
  shell.
- The 2026-11-11 erratum already showed the card is not the logo: the sun behind a
  pinned card's corner shipped for an hour and was withdrawn.

**Claude, after Gemini.** Gemini is right that 32 to 40px is a half measure. That part of
the first recommendation is dropped.

## Recommendation to revisit

1. Keep the logo as it is.
2. Keep note cards at 24px. Make the small corners equal, 3px and 3px, as in the logo.
   This touches the web token, the `index.html` copy and the iOS card together.
3. Show the true leaf shape, with corners at half the width, on brand surfaces: the
   landing sheet first, then an empty state, the lock screen or the splash. The logo's
   shape then appears in the product without bending a text card to fit it.
   `DESIGN.md` already says the landing sheet "is the leaf".
4. Keep the leaf corner on the editor sheet. It is faint, but it ties the sheet to the
   cards.

## Options not recommended

- **Change the logo to the card's proportions.** It becomes a generic document icon.
  The big corners are what make it a leaf at 16 to 48px.
- **Match the card to the logo fully.** A corner at half the card's width cuts into the
  title and the preview.
- **A radius that scales with card width**, such as `clamp(20px, 12cqi, 36px)`. No split
  token, but it tops out near 12% and has the compact-card risk above.
- **Drop the leaf corner from wide sheets**, where it barely reads. Tidy, but it removes
  the one link between the sheet and the cards.
- **Leave everything alone.** Valid if the mocks do not settle the nag.

## Next step when this is picked up

Mock the true leaf on the landing sheet and one empty state, beside the logo, in both
themes. Mock the card at `3px 24px 3px 24px`. The owner picks by eye. Any change needs a
`DECISIONS.md` entry, because `DESIGN.md` names the current values and says nothing but
cards and sheets takes the leaf corner.

## Not checked

- 32 to 40px was never rendered. The clipping numbers are geometry, not screenshots.
- The iOS card's current radius values were not read.
