# PR 400 review: findings not acted on

Item 136, the web part. The findings that were fixed are listed in the pull request.

## Rejected: "Isolate the vault-store mocks across test suites" (Codex, P2)

**Claim:** `vaultStore.test.ts` fails when it runs with `EncryptionContext.test.tsx`.

**Checked:** the failure is real, but this change does not cause it. When one Vitest
worker runs several files in the `vmThreads` pool, mocks from one file reach the next.
`main` (6af41db) fails the same way:

| Command on `main` | Result |
|---|---|
| `npx vitest run --maxWorkers=1 src/contexts` | 81 of 95 tests fail |
| `npx vitest run --maxWorkers=1 src/services` | 22 of 346 tests fail |

With the default number of workers, the two named files passed together three times out of
three, and the full suite passes. Changing the new file would not help the others. The fix
belongs in the `pool` setting in `vite.config.ts`, which was chosen for a Windows bug.

## Left as they are: rare cases

- **A setup write that lands in another account.** It needs a second tab to switch account
  in the milliseconds before the write. `DECISIONS.md`, 2026-12-21, says why the database
  grant was not widened for it. The first account is safe. The other one needs its row
  deleted by hand.
- **A key restore that finishes after a lock or sign-out.** Already so on `main`. The
  account change that follows a sign-out clears the keys.
- **A second tab that briefly shows "Could not reach your account."** Its read ran just
  before the other tab finished the setup. Try again, or coming back to the tab, fixes it.
