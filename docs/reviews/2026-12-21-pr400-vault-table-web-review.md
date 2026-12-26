# PR 400 review: findings not acted on

Item 136, the web part. The findings that were fixed are listed in the pull request.

## Settled on `main`: "Isolate the vault-store mocks across test suites" (Codex, P2)

`vaultStore.test.ts` fails when it runs with `EncryptionContext.test.tsx` in one Vitest worker,
because mocks from one file reach the next. It was first rejected here, because other files on
`main` failed the same way and the cause was the pool setting, not this change. Commit fb8892dd
then stopped Vitest from ever running with one worker. Checked on 2026-12-26, on one core: 17
tests fail before the merge with `main`, as the finding says, and none after it.

## Left as they are: rare cases

- **A setup write that lands in another account.** It needs a second tab to switch account
  in the milliseconds before the write. `DECISIONS.md`, 2026-12-21, says why the database
  grant was not widened for it. The first account is safe. The other one needs its row
  deleted by hand.
- **A key restore that finishes after a lock or sign-out.** Already so on `main`. The
  account change that follows a sign-out clears the keys.
- **A second tab that briefly shows "Could not reach your account."** Its read ran just
  before the other tab finished the setup. Try again, or coming back to the tab, fixes it.
