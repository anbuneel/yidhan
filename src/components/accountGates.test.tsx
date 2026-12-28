/**
 * Item 26: where the recovery screens sit among the account gates.
 */

import { describe, it, expect } from 'vitest';
import { renderAccountGate } from './accountGates';
import type { AccountGateOptions } from './accountGates';
import { PassphraseUnlock } from './PassphraseUnlock';
import { LoadingFallback } from './LoadingFallback';

const base: AccountGateOptions = {
  schemaCompatibility: { status: 'ok', appliedVersion: 1 },
  isCheckingSchema: false,
  onRecheckSchema: () => {},
  vaultStatus: 'set-up',
  isUnlocked: true,
  recoveryScreen: null,
  setupScreen: false,
  onNoteQueued: () => {},
};

/** The lazy screen inside the Suspense boundary, and which of the two it is. */
function lazyChild(element: ReturnType<typeof renderAccountGate>) {
  return (element?.props as { children?: { props?: { reset?: boolean } } } | undefined)?.children?.props;
}

/** The lazy component itself: the setup and unavailable screens take no `reset`. */
function lazyChildType(element: ReturnType<typeof renderAccountGate>) {
  return (element?.props as { children?: { type?: unknown } } | undefined)?.children?.type;
}
const setupType = () => lazyChildType(renderAccountGate({ ...base, vaultStatus: 'not-set-up', isUnlocked: false }));

describe('renderAccountGate', () => {
  it('lets an unlocked writer through when nothing is pending', () => {
    expect(renderAccountGate(base)).toBeNull();
  });

  it('requires the new passphrase before the unlock screen once a recovery key opened the vault', () => {
    const gate = renderAccountGate({ ...base, isUnlocked: false, recoveryScreen: 'reset' });
    expect(gate?.type).not.toBe(PassphraseUnlock);
    expect(lazyChild(gate)).toEqual({ reset: true });
  });


  it('never shows a recovery screen before the passphrase is set up', () => {
    const gate = renderAccountGate({ ...base, vaultStatus: 'not-set-up', recoveryScreen: 'reset' });
    // The setup screen, not the recovery screen: no `reset` prop on the lazy child.
    expect(lazyChild(gate)).toEqual({ onNoteQueued: base.onNoteQueued });
  });

  it('shows the offer and the reset as different screens', () => {
    const offer = renderAccountGate({ ...base, recoveryScreen: 'offer' });
    const reset = renderAccountGate({ ...base, isUnlocked: false, recoveryScreen: 'reset' });
    expect(lazyChild(offer)).toEqual({ reset: false });
    expect(lazyChild(reset)).toEqual({ reset: true });
  });

  // Item 136, N1: a second setup would make a second key.
  describe('when the vault row is not known', () => {
    it.each(['loading', 'unavailable'] as const)('%s: neither the setup nor the unlock screen', (vaultStatus) => {
      const gate = renderAccountGate({ ...base, vaultStatus, isUnlocked: false });
      expect(gate?.type).not.toBe(PassphraseUnlock);
      if (vaultStatus === 'loading') expect(gate?.type).toBe(LoadingFallback);
      else {
        expect(lazyChildType(gate)).toBeDefined();
        expect(lazyChildType(gate)).not.toBe(setupType());
      }
    });

    it('never closes a library that is already open', () => {
      expect(renderAccountGate({ ...base, vaultStatus: 'unavailable' })).toBeNull();
      expect(renderAccountGate({ ...base, vaultStatus: 'loading' })).toBeNull();
    });

    it('keeps the setup and the recovery reset that are already on screen', () => {
      const setup = renderAccountGate({ ...base, vaultStatus: 'unavailable', isUnlocked: false, setupScreen: true });
      expect(lazyChildType(setup)).toBe(setupType());
      const reset = renderAccountGate({ ...base, vaultStatus: 'unavailable', isUnlocked: false, recoveryScreen: 'reset' });
      expect(lazyChild(reset)).toEqual({ reset: true });
    });
  });

  describe('the three-step setup (item 27)', () => {
    /** The lazy setup screen has no props; the recovery screen always has `reset`. */
    function isSetup(element: ReturnType<typeof renderAccountGate>) {
      return element !== null && element.type !== PassphraseUnlock && lazyChild(element) !== undefined
        && !('reset' in (lazyChild(element) ?? {}));
    }

    it('shows the setup to an account with no vault', () => {
      expect(isSetup(renderAccountGate({ ...base, vaultStatus: 'not-set-up', isUnlocked: false }))).toBe(true);
    });

    it('never shows the setup to an existing account, locked or unlocked', () => {
      expect(renderAccountGate({ ...base, isUnlocked: false })?.type).toBe(PassphraseUnlock);
      expect(renderAccountGate(base)).toBeNull();
      expect(isSetup(renderAccountGate({ ...base, recoveryScreen: 'offer' }))).toBe(false);
      expect(isSetup(renderAccountGate({ ...base, isUnlocked: false, recoveryScreen: 'reset' }))).toBe(false);
    });

    it('keeps the setup up after its write lands, until the writer leaves step 3', () => {
      // Set up and unlocked, but this tab's setup has not finished: step 3, not the library.
      expect(isSetup(renderAccountGate({ ...base, setupScreen: true }))).toBe(true);
      // The row is not in yet, still the same screen.
      expect(isSetup(renderAccountGate({ ...base, vaultStatus: 'not-set-up', setupScreen: true }))).toBe(true);
    });

    it('still puts the deployment guard first', () => {
      const gate = renderAccountGate({
        ...base,
        vaultStatus: 'not-set-up',
        setupScreen: true,
        schemaCompatibility: { status: 'database-behind', appliedVersion: 1, requiredVersion: 2 },
      });
      // Only the database notice takes these.
      expect(lazyChild(gate)).toMatchObject({ appliedVersion: 1, requiredVersion: 2 });
    });
  });

  describe('minimum client version gate (P2)', () => {
    const outdated = { status: 'client-outdated' as const, clientVersion: 1, minVersion: 2 };

    it('blocks first-time setup before PassphraseSetup starts', () => {
      const gate = renderAccountGate({
        ...base,
        vaultStatus: 'not-set-up',
        isUnlocked: false,
        clientVersion: outdated,
      });
      expect(lazyChild(gate)).toMatchObject({ clientVersion: 1, minVersion: 2 });
      expect(lazyChildType(gate)).not.toBe(setupType());
    });

    it('never blocks existing accounts from unlocking, recovering, or opening the library', () => {
      // Locked existing account still gets PassphraseUnlock.
      expect(
        renderAccountGate({ ...base, vaultStatus: 'set-up', isUnlocked: false, clientVersion: outdated })?.type
      ).toBe(PassphraseUnlock);
      // Unlocked existing account still reaches the library.
      expect(
        renderAccountGate({ ...base, vaultStatus: 'set-up', isUnlocked: true, clientVersion: outdated })
      ).toBeNull();
      // Recovery-key passphrase reset still renders.
      const reset = renderAccountGate({
        ...base,
        vaultStatus: 'set-up',
        isUnlocked: false,
        recoveryScreen: 'reset',
        clientVersion: outdated,
      });
      expect(lazyChild(reset)).toEqual({ reset: true });
    });
  });
});
