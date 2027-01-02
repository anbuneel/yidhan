import { useState, type FormEvent } from 'react';
import { GENERATED_PASSPHRASE_SEPARATOR, pickTwoWords } from '../lib/passphraseGenerator';
import { vaultInputStyle, vaultPrimaryButtonStyle } from './vaultScreenStyles';

interface PassphraseCheckProps {
  /** The six words the writer was shown. */
  passphrase: string;
  /** Both words were right. */
  onPassed: () => void;
  isSaving: boolean;
  /** A save that failed. */
  error: string;
}

/**
 * Setup step 2 for a passphrase made here: type two of its six words. It catches a
 * writer who kept nothing. It cannot prove that they did, so no copy says so.
 */
export function PassphraseCheck({ passphrase, onPassed, isSaving, error }: PassphraseCheckProps) {
  const [positions] = useState(pickTwoWords);
  const [typed, setTyped] = useState<[string, string]>(['', '']);
  const [isWrong, setIsWrong] = useState(false);
  const canSubmit = !isSaving && typed.every((word) => word.trim() !== '');

  const handleSubmit = (e: FormEvent) => {
    e.preventDefault();
    if (!canSubmit) return;
    const words = passphrase.split(GENERATED_PASSPHRASE_SEPARATOR);
    const isRight = positions.every((position, i) => typed[i].trim().toLowerCase() === words[position]);
    setIsWrong(!isRight);
    if (isRight) onPassed();
  };

  const message = isWrong ? 'Those words don’t match. Check the copy you saved.' : error;

  return (
    <form onSubmit={handleSubmit}>
      <h1
        className="text-2xl mb-2"
        style={{ fontFamily: 'var(--font-display)', color: 'var(--color-text-primary)', fontWeight: 500 }}
      >
        Check your copy
      </h1>
      <p className="mb-4 text-sm" style={{ color: 'var(--color-text-secondary)', fontFamily: 'var(--font-ui)' }}>
        Look at the passphrase you saved and type these two words.
      </p>
      <div className="flex gap-3 mb-4">
        {positions.map((position, i) => (
          <div key={position} className="flex-1 min-w-0">
            <label
              htmlFor={`passphrase-word-${i}`}
              className="block text-xs mb-1"
              style={{ color: 'var(--color-text-secondary)', fontFamily: 'var(--font-ui)' }}
            >
              Word {position + 1}
            </label>
            <input
              id={`passphrase-word-${i}`}
              data-sensitive
              type="text"
              value={typed[i]}
              onChange={(e) => {
                const value = e.target.value;
                setIsWrong(false);
                setTyped((prev) => (i === 0 ? [value, prev[1]] : [prev[0], value]));
              }}
              autoComplete="off"
              autoCapitalize="none"
              autoCorrect="off"
              spellCheck={false}
              autoFocus={i === 0}
              disabled={isSaving}
              className="w-full px-3 py-2 text-sm focus-ring"
              style={vaultInputStyle}
            />
          </div>
        ))}
      </div>
      {message && (
        <p role="alert" className="mb-4 text-xs" style={{ color: 'var(--color-destructive)' }}>{message}</p>
      )}
      <button
        type="submit"
        disabled={!canSubmit}
        className="w-full py-2 text-sm"
        style={vaultPrimaryButtonStyle(canSubmit)}
      >
        {isSaving ? 'Saving…' : 'Open my notes'}
      </button>
    </form>
  );
}
