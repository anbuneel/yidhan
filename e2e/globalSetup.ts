import { startCreatedRowsFile } from './createdRows.mjs';

/** Starts the list of rows this run creates. `createdRows.mjs` explains it. No network. */
export default function globalSetup(): void {
  startCreatedRowsFile();
}
