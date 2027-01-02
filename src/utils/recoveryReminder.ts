// Lazy with the reminder itself. `App` holds the note count, so this stays out of the shell.
const key = (userId: string) => `yidhan-${userId}-recovery-reminder`;

/** Whether this account said "Not now" in this browser. Unreadable storage counts as yes: never nag. */
export function isRecoveryReminderDismissed(userId: string): boolean {
  try {
    return localStorage.getItem(key(userId)) !== null;
  } catch {
    return true;
  }
}

/** Kept after sign-out. It holds no secret. */
export function dismissRecoveryReminder(userId: string): void {
  try {
    localStorage.setItem(key(userId), 'dismissed');
  } catch {
    // Storage is blocked, so the reminder never showed after a reload anyway.
  }
}
