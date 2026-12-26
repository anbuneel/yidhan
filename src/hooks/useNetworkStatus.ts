import { useCallback, useSyncExternalStore } from 'react';
import toast from 'react-hot-toast';

export interface NetworkStatus {
  /** Whether the device/browser reports being online */
  isOnline: boolean;
  /** Callback to register for reconnect events (used by sync engine) */
  onReconnect: (callback: () => void) => () => void;
}

// Singleton state to prevent duplicate listeners across hook instances
let isInitialized = false;
let currentOnlineStatus = typeof navigator !== 'undefined' ? navigator.onLine : true;
let wasOffline = !currentOnlineStatus;
const reconnectCallbacks = new Set<() => void>();
const subscribers = new Set<() => void>();

function notifySubscribers() {
  subscribers.forEach((sub) => sub());
}

function handleStatusChange(isOnline: boolean) {
  const previousStatus = currentOnlineStatus;
  currentOnlineStatus = isOnline;

  if (isOnline && wasOffline) {
    toast('Back online.', {
      icon: '〇',
      duration: 3000,
      style: {
        background: 'var(--color-bg-secondary)',
        color: 'var(--color-text-primary)',
        border: '1px solid var(--glass-border)',
      },
    });
    // Trigger all reconnect callbacks (for sync engine)
    reconnectCallbacks.forEach((cb) => cb());
  } else if (!isOnline && previousStatus) {
    toast('Offline. Your notes are saved on this device.', {
      icon: '雲',
      duration: 4000,
      style: {
        background: 'var(--color-bg-secondary)',
        color: 'var(--color-text-primary)',
        border: '1px solid var(--glass-border)',
      },
    });
  }

  wasOffline = !isOnline;
  notifySubscribers();
}

function initializeBrowserNetwork() {
  currentOnlineStatus = navigator.onLine;
  wasOffline = !navigator.onLine;
  notifySubscribers();

  window.addEventListener('online', () => handleStatusChange(true));
  window.addEventListener('offline', () => handleStatusChange(false));
}

function getSnapshot(): boolean {
  return currentOnlineStatus;
}

function subscribe(callback: () => void): () => void {
  subscribers.add(callback);

  // Initialize listeners only once
  if (!isInitialized) {
    isInitialized = true;
    initializeBrowserNetwork();
  }

  return () => {
    subscribers.delete(callback);
  };
}

/**
 * Hook that monitors network connectivity and shows toast notifications
 * when the user goes offline or comes back online.
 *
 * Uses calm messaging:
 * - Offline is presented as natural, not alarming
 * - Online return is quiet, not celebratory
 *
 * Uses singleton pattern to prevent duplicate listeners when called
 * from multiple components (App, useSyncEngine, useSyncStatus).
 */
export function useNetworkStatus(): NetworkStatus {
  // Use useSyncExternalStore for singleton pattern
  const isOnline = useSyncExternalStore(subscribe, getSnapshot, () => true);

  const onReconnect = useCallback((callback: () => void) => {
    reconnectCallbacks.add(callback);
    return () => {
      reconnectCallbacks.delete(callback);
    };
  }, []);

  return { isOnline, onReconnect };
}
