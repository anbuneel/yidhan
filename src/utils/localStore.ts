/**
 * localStorage for things the app can do without. A browser set to block site data
 * throws on the `localStorage` property itself, and a full one throws on write; the
 * public pages must still open in both.
 */

/** The stored value, or null when there is none or the browser refuses the read. */
export function readLocal(key: string): string | null {
  try {
    return localStorage.getItem(key);
  } catch {
    return null;
  }
}

/** Store a value if the browser allows it. */
export function writeLocal(key: string, value: string): void {
  try {
    localStorage.setItem(key, value);
  } catch {
    // Kept for this visit only.
  }
}
