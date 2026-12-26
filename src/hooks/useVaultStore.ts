/**
 * The signed-in account's vault store (item 136), read at sign-in, when the app comes
 * back to the foreground and on reconnect. Before the vault had its own table, changes
 * from another device arrived with the hourly token refresh.
 */

import { useEffect, useState, useSyncExternalStore } from 'react';
import type { User } from '@supabase/supabase-js';
import { clearOtherVaultCopies, createVaultStore } from '../services/vaultStore';
import type { VaultState, VaultStore } from '../services/vaultStore';

export function useVaultStore(user: User | null, authLoading: boolean): [VaultStore, VaultState] {
  const [store] = useState(createVaultStore);
  const userId = user?.id ?? null;
  // During render, like the key clearing in EncryptionContext: a frame with the last
  // account's vault must not paint.
  store.open(user);
  const state = useSyncExternalStore(store.subscribe, store.getState);

  useEffect(() => {
    if (!authLoading) clearOtherVaultCopies(userId);
  }, [userId, authLoading]);

  useEffect(() => {
    if (!userId) return;
    const refresh = () => { void store.refresh(); };
    const onVisible = () => { if (document.visibilityState === 'visible') refresh(); };
    refresh();
    document.addEventListener('visibilitychange', onVisible);
    window.addEventListener('online', refresh);
    return () => {
      document.removeEventListener('visibilitychange', onVisible);
      window.removeEventListener('online', refresh);
    };
  }, [store, userId]);

  return [store, state];
}
