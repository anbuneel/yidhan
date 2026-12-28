import { beforeEach, describe, expect, it, vi } from 'vitest';
import { renderHook, waitFor } from '@testing-library/react';

const mocks = vi.hoisted(() => ({ error: vi.fn(), success: vi.fn(), migrate: vi.fn() }));
vi.mock('react-hot-toast', () => ({ default: { error: mocks.error, success: mocks.success } }));
vi.mock('../services/demoStorage', () => ({ DEMO_CONTENT_STORAGE_KEY: 'yidhan-demo-content', hasDemoState: () => true }));
vi.mock('../services/landingDraft', () => ({ forgetLandingDraft: vi.fn() }));
vi.mock('../services/encryptedNotes', () => ({ createEncryptedNote: vi.fn() }));
vi.mock('../services/demoMigration', () => ({
  migrateDemoToAccount: mocks.migrate,
}));

import { useDemoMigration } from './useDemoMigration';
import type { DerivedKeys } from '../lib/encryption';

function run(isHydrating = false, keys: DerivedKeys | null = {} as DerivedKeys) {
  const setNotes = vi.fn();
  renderHook(() => useDemoMigration({
    userId: 'user-1', keys, isHydrating, setNotes, setTags: vi.fn(), onNoteCreated: vi.fn(),
    triggerCoalescedSync: vi.fn(),
  }));
  return setNotes;
}

beforeEach(() => {
  vi.clearAllMocks();
  vi.spyOn(console, 'error').mockImplementation(() => undefined);
});

describe('useDemoMigration', () => {
  it('brings the practice notes over', async () => {
    mocks.migrate.mockResolvedValue({ migratedNotes: [{ id: 'n' }], newTags: [], noteCount: 1 });
    const setNotes = run();
    await waitFor(() => expect(mocks.success).toHaveBeenCalledWith('Your demo note has been migrated!'));
    expect(setNotes).toHaveBeenCalledTimes(1);
  });

  it('says so when it fails, and adds nothing', async () => {
    mocks.migrate.mockRejectedValue(new TypeError('Failed to fetch dynamically imported module'));
    const setNotes = run();
    await waitFor(() => expect(mocks.error).toHaveBeenCalledTimes(1));
    expect(setNotes).not.toHaveBeenCalled();
  });

  it('does nothing while locked or still downloading', async () => {
    run(true);
    run(false, null);
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(mocks.migrate).not.toHaveBeenCalled();
  });
});
