import { removeCreatedRows } from './createdRows.mjs';

/**
 * Removes the notes and tags this run created, and no other run's. `createdRows.mjs` has the
 * guardrails. Most tests leave their notes and tags behind, so without this the shared test
 * account grows with every run, and the empty-state test in `notes.spec.ts` always skips.
 */
export default async function globalTeardown(): Promise<void> {
  await removeCreatedRows();
}
