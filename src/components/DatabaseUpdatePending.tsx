import { AccountNotice } from './AccountNotice';

/**
 * Shown when this build needs a migration the database has not had applied (item 36).
 *
 * The alternative — which is what happened before this screen existed — is that every
 * write fails RLS, blocks in the sync queue, and the reader is told nothing. So this
 * says three things plainly: nothing is lost, nothing new can be written yet, and it
 * is not something they can fix.
 */
export interface DatabaseUpdatePendingProps {
  /** The migration level the database is actually at. */
  appliedVersion: number;
  /** The level this build needs. */
  requiredVersion: number;
  onRetry: () => void;
  isRetrying: boolean;
}

export function DatabaseUpdatePending({
  appliedVersion,
  requiredVersion,
  onRetry,
  isRetrying,
}: DatabaseUpdatePendingProps) {
  return (
    <AccountNotice
      testId="database-update-pending"
      title="A database update is pending."
      action="Check again"
      onAction={onRetry}
      isBusy={isRetrying}
      footer={<p>Database at version {appliedVersion} · this version needs {requiredVersion}</p>}
    >
      <p className="text-lg">
        This version of Yidhan is newer than the database it syncs with, so it is
        holding off on writing anything until they match.
      </p>
      <p>
        Your notes are safe and unchanged. Nothing has been lost, and nothing you write
        now would reach them — so it is better to wait a few minutes and try again.
      </p>
    </AccountNotice>
  );
}
