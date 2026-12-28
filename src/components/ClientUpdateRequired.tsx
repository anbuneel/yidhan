import { AccountNotice } from './AccountNotice';

/**
 * Shown before first-time passphrase setup when this web build is older than
 * `schema_version.min_web_version`. No notes exist yet, so the reader reloads
 * to update before creating their passphrase and recovery key.
 *
 * Existing accounts never see this screen: they still unlock, read, save
 * locally, pull, and export while outdated.
 */
export interface ClientUpdateRequiredProps {
  clientVersion: number;
  minVersion: number;
  onRecheck: () => void;
  isChecking: boolean;
}

export function ClientUpdateRequired({
  clientVersion,
  minVersion,
  onRecheck,
  isChecking,
}: ClientUpdateRequiredProps) {
  return (
    <AccountNotice
      testId="client-update-required"
      title="Update Yidhan to set up your account."
      action="Reload to update"
      onAction={() => window.location.reload()}
      isBusy={false}
      footer={
        <div className="space-y-3">
          <button
            type="button"
            onClick={onRecheck}
            disabled={isChecking}
            className="focus-ring bg-transparent border-none text-xs cursor-pointer underline underline-offset-4 disabled:cursor-default"
            style={{
              fontFamily: 'var(--font-ui)',
              color: 'var(--color-accent-text)',
              opacity: isChecking ? 0.5 : 1,
            }}
          >
            {isChecking ? 'Checking…' : 'Check again'}
          </button>
          <p>
            Client version {clientVersion} · minimum required {minVersion}
          </p>
        </div>
      }
    >
      <p className="text-lg">
        This version of Yidhan is out of date and cannot set up a new account.
      </p>
      <p>
        Reload the page to load the latest version before creating your passphrase and recovery key.
      </p>
    </AccountNotice>
  );
}
