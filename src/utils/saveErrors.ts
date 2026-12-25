/** A failed save whose message is written for the writer and safe to show. */
class WriterFacingSaveError extends Error {}

export class VaultLockedSaveError extends WriterFacingSaveError {
  constructor() {
    super('Unlock your notes before retrying. You can copy this draft.');
    this.name = 'VaultLockedSaveError';
  }
}

/** The stored note is ciphertext this device cannot open, so nothing may write over it. */
export class UnreadableNoteSaveError extends WriterFacingSaveError {
  constructor() {
    super('This note could not be opened on this device, so it was not saved.');
    this.name = 'UnreadableNoteSaveError';
  }
}

/** An earlier write of the same note never finished, so this one could not start. */
export class SaveStuckError extends WriterFacingSaveError {
  constructor() {
    super('An earlier save of this note has not finished. Copy your words to keep them safe.');
    this.name = 'SaveStuckError';
  }
}

/** Text to show for a failed save, or '' when the error was not written for the writer. */
export function saveErrorText(error: unknown): string {
  return error instanceof WriterFacingSaveError ? error.message : '';
}
