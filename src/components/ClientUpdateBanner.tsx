import { useState } from 'react';

/**
 * Non-blocking banner shown to signed-in readers when this web build is below
 * `schema_version.min_web_version`.
 *
 * Reading, searching, local saves, pulls, export, Stop sharing, and account
 * deletion stay available; sending queued changes pauses until the page reloads
 * onto a newer build.
 */
export interface ClientUpdateBannerProps {
  onRecheck: () => void;
  isChecking: boolean;
  /** Flush open editors and verify no held saves remain before reloading. */
  onReload: () => Promise<void> | void;
}

export function ClientUpdateBanner({ onRecheck, isChecking, onReload }: ClientUpdateBannerProps) {
  const [isReloading, setIsReloading] = useState(false);

  const handleReload = async () => {
    if (isReloading) return;
    setIsReloading(true);
    try {
      await onReload();
    } finally {
      setIsReloading(false);
    }
  };

  return (
    <div
      role="status"
      data-testid="client-update-banner"
      className="w-full px-4 py-2.5 flex flex-wrap items-center justify-between gap-3 text-sm"
      style={{
        background: 'var(--color-bg-secondary)',
        borderBottom: '1px solid var(--glass-border)',
        fontFamily: 'var(--font-ui)',
        color: 'var(--color-text-primary)',
      }}
    >
      <p className="m-0 leading-snug" style={{ color: 'var(--color-text-secondary)' }}>
        Update required to sync. Your edits are saved on this device, and syncing will resume after you reload.
      </p>
      <div className="flex items-center gap-2 shrink-0">
        <button
          type="button"
          onClick={onRecheck}
          disabled={isChecking || isReloading}
          className="focus-ring px-3 py-1.5 rounded-[var(--radius-button)] text-xs font-medium disabled:opacity-50"
          style={{
            fontFamily: 'var(--font-ui)',
            background: 'transparent',
            border: '1px solid var(--glass-border)',
            color: 'var(--color-text-secondary)',
          }}
        >
          {isChecking ? 'Checking…' : 'Check again'}
        </button>
        <button
          type="button"
          onClick={() => { void handleReload(); }}
          disabled={isReloading}
          className="focus-ring px-3 py-1.5 rounded-[var(--radius-button)] text-xs font-medium disabled:opacity-50"
          style={{
            fontFamily: 'var(--font-ui)',
            background: 'var(--color-cta-bg)',
            color: 'var(--color-cta-text)',
          }}
        >
          {isReloading ? 'Saving…' : 'Reload to update'}
        </button>
      </div>
    </div>
  );
}
