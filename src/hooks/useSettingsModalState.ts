import { useState } from 'react';

/**
 * Open state for the Settings modal, closed on vault transitions and sign-out.
 *
 * The modal lives in `App`, above the vault gate, so its state outlives a lock
 * or sign-out. Any lock closes it ("Lock now", auto-lock and sign-out alike),
 * and an unlock also clears it if it was left open on a public page while locked.
 */
export function useSettingsModalState(isUnlocked: boolean, isSignedIn = true) {
  const [isOpen, setIsOpen] = useState(false);
  const [wasUnlocked, setWasUnlocked] = useState(isUnlocked);

  if (wasUnlocked !== isUnlocked) {
    setWasUnlocked(isUnlocked);
    if (isOpen) setIsOpen(false);
  }
  if (!isSignedIn && isOpen) {
    setIsOpen(false);
  }

  return [isOpen, setIsOpen] as const;
}
