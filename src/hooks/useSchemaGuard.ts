/**
 * Reads the database's migration level and minimum web client version once the
 * reader is signed in, and rechecks client compatibility on demand, reconnect,
 * and foregrounding.
 *
 * Both checks start as `unknown` (unless a persisted outdated floor exists for
 * this build) and fail open on network errors. `compatibility` guards a database
 * behind the client; `clientVersion` guards a client behind `min_web_version`.
 */

import { useCallback, useEffect, useState, useSyncExternalStore } from 'react';
import {
  checkSchemaCompatibility,
  getClientVersionStatus,
  refreshClientVersion,
  subscribeClientVersion,
  type ClientVersionStatus,
  type SchemaCompatibility,
} from '../services/schemaVersion';

export interface SchemaGuard {
  compatibility: SchemaCompatibility;
  /** True while a schema check is in flight, so a Retry button can say so. */
  isChecking: boolean;
  recheck: () => void;
  clientVersion: ClientVersionStatus;
  /** True while a client-version check is in flight. */
  isCheckingClientVersion: boolean;
  recheckClientVersion: () => void;
}

const PENDING: SchemaCompatibility = { status: 'unknown', reason: 'unreachable' };

export function useSchemaGuard(enabled: boolean, userId?: string): SchemaGuard {
  const [compatibility, setCompatibility] = useState<SchemaCompatibility>(PENDING);
  const [isChecking, setIsChecking] = useState(false);
  const [attempt, setAttempt] = useState(0);

  const clientVersion = useSyncExternalStore(subscribeClientVersion, getClientVersionStatus);
  const [isCheckingClientVersion, setIsCheckingClientVersion] = useState(false);
  const [clientAttempt, setClientAttempt] = useState(0);

  useEffect(() => {
    if (!enabled) {
      setCompatibility(PENDING);
      return;
    }
    let cancelled = false;
    setIsChecking(true);
    void checkSchemaCompatibility()
      .then((result) => { if (!cancelled) setCompatibility(result); })
      .finally(() => { if (!cancelled) setIsChecking(false); });
    return () => { cancelled = true; };
  }, [enabled, attempt]);

  useEffect(() => {
    if (!enabled) {
      setIsCheckingClientVersion(false);
      return;
    }
    let cancelled = false;
    const runCheck = () => {
      setIsCheckingClientVersion(true);
      void refreshClientVersion(userId).finally(() => {
        if (!cancelled) setIsCheckingClientVersion(false);
      });
    };
    runCheck();
    const onVisible = () => { if (document.visibilityState === 'visible') runCheck(); };
    window.addEventListener('online', runCheck);
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      cancelled = true;
      window.removeEventListener('online', runCheck);
      document.removeEventListener('visibilitychange', onVisible);
    };
  }, [enabled, userId, clientAttempt]);

  const recheck = useCallback(() => setAttempt((n) => n + 1), []);
  const recheckClientVersion = useCallback(() => setClientAttempt((n) => n + 1), []);

  return {
    compatibility,
    isChecking,
    recheck,
    clientVersion,
    isCheckingClientVersion,
    recheckClientVersion,
  };
}
