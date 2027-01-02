import { useCallback, useEffect, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { useAuth } from '../contexts/AuthContext';
import { useEncryption } from '../contexts/EncryptionContext';
import type { AccountSetup } from '../contexts/EncryptionContext';
import type { DerivedKeys } from '../lib/encryption';
import { KdfCancelledError } from '../lib/argon2';
import { generatePassphrase } from '../lib/passphraseGenerator';
import { createEncryptedNote } from '../services/encryptedNotes';
import {
  evaluatePassphraseStrength,
  MIN_PASSPHRASE_LENGTH,
  validatePassphrasePolicy,
  type PassphraseStrengthLabel,
} from '../utils/passphrasePolicy';
import { PassphraseCheck } from './PassphraseCheck';
import { RecoveryKeyKit } from './RecoveryKeyKit';
import { printKeySheet } from './printKeySheet';
import { VaultScreenCard } from './VaultScreenCard';
import {
  vaultInputStyle,
  vaultPrimaryButtonStyle,
  vaultQuietButtonStyle,
  vaultSecondaryButtonStyle,
} from './vaultScreenStyles';
import { PasswordInput } from './PasswordInput';

/**
 * First-time setup in two steps (item 27; `DECISIONS.md`, 2027-01-01).
 *
 * 1. A passphrase: six words made here, or the writer's own.
 * 2. For the six words, type two of them back. For the writer's own, save a recovery
 *    key and type it back, because a passphrase a person makes up is easier to forget.
 *
 * Nothing reaches the server until step 2 is passed. Then one write sets the account up
 * (`services/accountSetup.ts`) and the library opens. Closing the tab before that leaves
 * the account as it was, and the next sign-in opens this screen again at step 1.
 *
 * Lazy-loaded by the account gate, with the word list behind the suggestion.
 */

const STRENGTH_COLORS: Record<PassphraseStrengthLabel, string> = {
  'Too short': 'var(--color-destructive)',
  Weak: 'var(--color-destructive)',
  Fair: 'var(--color-accent)',
  Good: 'var(--color-cta-bg)',
  Strong: 'var(--color-cta-bg)',
};

const STARTER_NOTES = [
  {
    title: 'Welcome to Yidhan',
    content: `<p>Your note titles and content are encrypted on this device before they sync. We can’t read them.</p>
<p>Keep your passphrase somewhere safe. If you lose it and have no recovery key, we can’t get your notes back. You can make a recovery key in Settings, under Security, on the web.</p>
<p>Edit or delete this note whenever you like.</p>`,
    pinned: true,
  },
  {
    title: 'Things you can type',
    content: `<p>Type / in a note to format it:</p>
<ul>
<li>/h2 for a heading</li>
<li>/quote for a block quote</li>
<li>/todo for a checklist</li>
</ul>
<p>In search, try is:pinned, or put a phrase in quotes to match it exactly.</p>`,
    pinned: false,
  },
];

/** Create the starter notes. Nice to have: a failure never blocks setup. */
async function createStarterNotes(userId: string, keys: DerivedKeys, onNoteQueued?: () => void): Promise<void> {
  try {
    for (const starter of STARTER_NOTES) {
      await createEncryptedNote(userId, starter.title, starter.content, keys, starter.pinned);
      onNoteQueued?.();
    }
  } catch {
    console.error('Failed to create starter notes');
  }
}

/** Copy for a failed setup write. The recovery kit's own copy speaks of an existing vault. */
function setupErrorMessage(err: unknown): string {
  const code = (err as { code?: string } | null)?.code;
  if (code === 'offline') {
    return 'You’re offline. Finishing setup needs a connection. Try again once you’re back online.';
  }
  if (code === 'changed' || code === 'exists') {
    return 'This account was set up in another tab or on another device. Reload this page to unlock it with that passphrase.';
  }
  if (code === 'client-outdated') return 'Update Yidhan before setting up your account. Reload the page to update.';
  return 'Setup didn’t finish. Try again.';
}

type Step = 'passphrase' | 'check' | 'recovery' | 'opening';
type Mode = 'suggested' | 'own';

const titleStyle = {
  fontFamily: 'var(--font-display)',
  color: 'var(--color-text-primary)',
  fontWeight: 500,
} as const;
const bodyStyle = { color: 'var(--color-text-secondary)', fontFamily: 'var(--font-ui)' } as const;
const quietStyle = { color: 'var(--color-text-tertiary)', fontFamily: 'var(--font-ui)' } as const;

function StepLabel({ step }: { step: 1 | 2 }) {
  return (
    <p className="text-xs mb-2" style={quietStyle}>
      Step {step} of 2
    </p>
  );
}

interface PassphraseSetupProps {
  /** A starter note is stored and waits to be sent. */
  onNoteQueued?: () => void;
}

export function PassphraseSetup({ onNoteQueued }: PassphraseSetupProps) {
  const { user } = useAuth();
  const { beginAccountSetup, finishAccountSetup, setupDone } = useEncryption();
  // A remount after the write landed goes on to the library, not back to step 1.
  const [step, setStep] = useState<Step>(() => (setupDone ? 'opening' : 'passphrase'));
  const [mode, setMode] = useState<Mode>('suggested');
  const [suggested, setSuggested] = useState(() => generatePassphrase());
  const [own, setOwn] = useState('');
  const [confirm, setConfirm] = useState('');
  const [copied, setCopied] = useState(false);
  const [error, setError] = useState('');
  const [isPreparing, setIsPreparing] = useState(false);
  const [isSavingKey, setIsSavingKey] = useState(false);
  /** A save sent its write. It may have landed, so Back would abandon a setup the server holds. */
  const [writeSent, setWriteSent] = useState(false);
  const [saveError, setSaveError] = useState('');
  const [starterNotesDone, setStarterNotesDone] = useState(setupDone);
  const setupRef = useRef<AccountSetup | null>(null);
  const finishedRef = useRef(false);
  const mountedRef = useRef(true);
  const headingRef = useRef<HTMLHeadingElement>(null);
  const wentBackRef = useRef(false);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
      // Before the write this zeroes the key; after it, the keys stay installed.
      setupRef.current?.discard();
      setupRef.current = null;
      document.body.classList.remove('printing-recovery-key');
    };
  }, []);

  // Back removed the button that was pressed. Focus on the heading announces step 1.
  useEffect(() => {
    if (step !== 'passphrase' || !wentBackRef.current) return;
    wentBackRef.current = false;
    headingRef.current?.focus();
  }, [step]);

  // The library loads its notes once the keys are installed, so the starter notes are
  // written first. Waits for `setupDone`: before it, the context holds no keys to install.
  useEffect(() => {
    if (!setupDone || !starterNotesDone || finishedRef.current) return;
    finishedRef.current = true;
    finishAccountSetup();
  }, [setupDone, starterNotesDone, finishAccountSetup]);

  const passphrase = mode === 'suggested' ? suggested : own;
  const ownStrength = evaluatePassphraseStrength(own);
  const canContinue = !isPreparing && (
    mode === 'suggested' || (validatePassphrasePolicy(own) === null && own === confirm)
  );

  const handleCopy = async () => {
    try {
      await navigator.clipboard.writeText(suggested);
      setCopied(true);
      window.setTimeout(() => { if (mountedRef.current) setCopied(false); }, 2000);
    } catch {
      setError('Copying didn’t work here. Write the passphrase down instead.');
    }
  };

  const handleAnother = () => {
    setSuggested(generatePassphrase());
    setCopied(false);
    setError('');
  };

  const handleContinue = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    if (mode === 'own') {
      const policyError = validatePassphrasePolicy(own);
      if (policyError) {
        setError(policyError);
        return;
      }
      if (own !== confirm) {
        setError('The two passphrases don’t match.');
        return;
      }
    }
    setIsPreparing(true);
    try {
      const setup = await beginAccountSetup(passphrase, { suggested: mode === 'suggested' });
      if (!mountedRef.current) {
        setup.discard();
        return;
      }
      setupRef.current?.discard();
      setupRef.current = setup;
      setSaveError('');
      setStep(mode === 'suggested' ? 'check' : 'recovery');
    } catch (err) {
      // A lock or sign-out stopped it. Not an error to show.
      if (err instanceof KdfCancelledError) return;
      if (mountedRef.current) {
        setError(err instanceof Error ? err.message : 'Setup didn’t start. Try again.');
      }
    } finally {
      if (mountedRef.current) setIsPreparing(false);
    }
  };

  // Step 2 to step 1. A recovery key shown so far is put away, and Continue
  // makes a new one: going back never moves past the check.
  const handleBack = () => {
    setupRef.current?.discard();
    setupRef.current = null;
    setError('');
    wentBackRef.current = true;
    setStep('passphrase');
  };

  const prepareKit = useCallback(async () => {
    const setup = setupRef.current;
    if (!setup) throw new Error('Choose a passphrase first.');
    const kit = setup.prepareRecoveryKit();
    return {
      displayKey: kit.displayKey,
      discard: kit.discard,
      commit: async () => {
        setIsSavingKey(true);
        try {
          await kit.commit();
        } finally {
          if (mountedRef.current) {
            setIsSavingKey(false);
            setWriteSent(setup.writeAttempted());
          }
        }
      },
    };
  }, []);

  /** The account is stored. */
  const handleSaved = useCallback(async () => {
    setStep('opening');
    const keys = setupRef.current?.committedKeys();
    if (user && keys) await createStarterNotes(user.id, keys, onNoteQueued);
    if (mountedRef.current) setStarterNotesDone(true);
  }, [user, onNoteQueued]);

  // The two words were right.
  const handleCheckPassed = async () => {
    const setup = setupRef.current;
    if (!setup || isSavingKey) return;
    setSaveError('');
    setIsSavingKey(true);
    try {
      await setup.commitWithoutRecoveryKey();
      await handleSaved();
    } catch (err) {
      if (mountedRef.current) setSaveError(setupErrorMessage(err));
    } finally {
      if (mountedRef.current) {
        setIsSavingKey(false);
        setWriteSent(setup.writeAttempted());
      }
    }
  };

  if (step === 'check') {
    return (
      <VaultScreenCard>
        <StepLabel step={2} />
        <PassphraseCheck
          passphrase={suggested}
          onPassed={() => { void handleCheckPassed(); }}
          isSaving={isSavingKey}
          error={saveError}
        />
        <button
          type="button"
          onClick={handleBack}
          disabled={isSavingKey || writeSent}
          className="w-full py-2 mt-2 text-xs hover:underline"
          style={vaultQuietButtonStyle}
        >
          Show the words again
        </button>
      </VaultScreenCard>
    );
  }

  if (step === 'recovery') {
    return (
      <VaultScreenCard>
        <StepLabel step={2} />
        <RecoveryKeyKit
          prepare={prepareKit}
          onDone={() => { void handleSaved(); }}
          titleAs="h1"
          accountEmail={user?.email ?? undefined}
          describeError={setupErrorMessage}
        />
        <button
          type="button"
          onClick={handleBack}
          disabled={isSavingKey || writeSent}
          className="w-full py-2 mt-2 text-xs hover:underline"
          style={vaultQuietButtonStyle}
        >
          Back
        </button>
      </VaultScreenCard>
    );
  }

  if (step === 'opening') {
    return (
      <VaultScreenCard>
        <p role="status" className="text-sm" style={bodyStyle}>Opening your notes…</p>
      </VaultScreenCard>
    );
  }

  return (
    <VaultScreenCard>
      <StepLabel step={1} />
      <h1 ref={headingRef} tabIndex={-1} className="text-2xl mb-2 outline-none" style={titleStyle}>
        {mode === 'suggested' ? 'Save your passphrase' : 'Choose a passphrase'}
      </h1>
      <p className="mb-6 text-sm" style={bodyStyle}>
        {mode === 'suggested'
          ? 'These six words open your notes on any device. Keep them in a password manager or on paper. Yidhan never sees them, so we can’t get them back for you.'
          : 'It opens your notes on any device, and Yidhan never sees it. Next, you’ll save a recovery key in case you forget it.'}
      </p>

      <form onSubmit={(e) => { void handleContinue(e); }} className="space-y-4">
        {mode === 'suggested' ? (
          <div>
            <p
              data-sensitive
              data-testid="suggested-passphrase"
              aria-label="Your passphrase"
              className="p-3 text-sm select-all"
              style={{
                ...vaultInputStyle,
                fontFamily: 'ui-monospace, monospace',
                lineHeight: 1.8,
                wordBreak: 'break-word',
              }}
            >
              {suggested}
            </p>
            <div className="flex gap-2 mt-3">
              <button
                type="button"
                onClick={() => { void handleCopy(); }}
                disabled={isPreparing}
                className="flex-1 py-2 text-sm"
                style={vaultSecondaryButtonStyle}
              >
                {copied ? 'Copied' : 'Copy'}
              </button>
              <button
                type="button"
                onClick={printKeySheet}
                disabled={isPreparing}
                className="flex-1 py-2 text-sm"
                style={vaultSecondaryButtonStyle}
              >
                Print
              </button>
              <button
                type="button"
                onClick={handleAnother}
                disabled={isPreparing}
                className="flex-1 py-2 text-sm"
                style={vaultSecondaryButtonStyle}
              >
                Another one
              </button>
            </div>
            <button
              type="button"
              onClick={() => { setMode('own'); setError(''); }}
              disabled={isPreparing}
              className="w-full py-2 mt-2 text-xs hover:underline"
              style={vaultQuietButtonStyle}
            >
              Type my own instead
            </button>
            {/* On body, so printing it can hide everything else. */}
            {createPortal(
              <div data-sensitive className="recovery-kit-sheet" aria-hidden="true">
                <h1>Yidhan passphrase</h1>
                {user?.email && <p>For {user.email}</p>}
                <p className="recovery-kit-sheet-key">{suggested}</p>
                <p>
                  These words open your notes on any device. Keep this page somewhere safe. Anyone
                  who can sign in to your account and has these words can read your notes.
                </p>
              </div>,
              document.body
            )}
          </div>
        ) : (
          <>
            <div>
              <label htmlFor="passphrase" className="block text-xs mb-1" style={bodyStyle}>
                Passphrase
              </label>
              <PasswordInput
                id="passphrase"
                revealLabel="passphrase"
                autoComplete="new-password"
                value={own}
                onChange={(e) => setOwn(e.target.value)}
                placeholder={`At least ${MIN_PASSPHRASE_LENGTH} characters`}
                autoFocus
                disabled={isPreparing}
                className="w-full px-3 py-2 text-sm focus-ring"
                style={vaultInputStyle}
              />
              {ownStrength && (
                <div className="mt-2 space-y-1">
                  <div className="text-xs" style={{ color: ownStrength.label === 'Fair' ? 'var(--color-accent-text)' : STRENGTH_COLORS[ownStrength.label], fontFamily: 'var(--font-ui)' }}>
                    Strength: {ownStrength.label}
                  </div>
                  <div aria-hidden="true" className="grid grid-cols-4 gap-1">
                    {Array.from({ length: 4 }, (_, index) => (
                      <div
                        key={index}
                        className="h-1 rounded-full"
                        style={{
                          background: index < ownStrength.score
                            ? STRENGTH_COLORS[ownStrength.label]
                            : 'var(--glass-border)',
                        }}
                      />
                    ))}
                  </div>
                </div>
              )}
            </div>
            <div>
              <label htmlFor="confirm" className="block text-xs mb-1" style={bodyStyle}>
                Confirm passphrase
              </label>
              <PasswordInput
                id="confirm"
                revealLabel="passphrase"
                autoComplete="new-password"
                value={confirm}
                onChange={(e) => setConfirm(e.target.value)}
                placeholder="Type it again"
                disabled={isPreparing}
                className="w-full px-3 py-2 text-sm focus-ring"
                style={vaultInputStyle}
              />
              {confirm && own !== confirm && (
                <p className="text-xs mt-1" style={quietStyle}>
                  These don&rsquo;t match yet.
                </p>
              )}
            </div>
            <button
              type="button"
              onClick={() => { setMode('suggested'); setError(''); }}
              disabled={isPreparing}
              className="w-full py-2 text-xs hover:underline"
              style={vaultQuietButtonStyle}
            >
              Use a passphrase made for me
            </button>
          </>
        )}

        <p className="text-xs" style={quietStyle}>
          Tag names are not encrypted; only note titles and content are.
        </p>

        {error && (
          <p role="alert" className="text-xs" style={{ color: 'var(--color-destructive)' }}>
            {error}
          </p>
        )}

        <button
          type="submit"
          disabled={!canContinue}
          className="w-full py-2 text-sm transition-opacity"
          style={vaultPrimaryButtonStyle(canContinue)}
        >
          {isPreparing ? 'Preparing…' : 'Continue'}
        </button>
      </form>
    </VaultScreenCard>
  );
}
