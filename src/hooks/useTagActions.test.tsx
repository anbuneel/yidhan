import { act, renderHook } from '@testing-library/react';
import { beforeEach, expect, it, vi } from 'vitest';
import type { Tag } from '../types';
import { createMockNote } from '../test/factories';

const mocks = vi.hoisted(() => ({
  create: vi.fn(), update: vi.fn(), remove: vi.fn(), link: vi.fn(), unlink: vi.fn(),
}));
vi.mock('../services/offlineTags', () => ({
  createTagOffline: mocks.create, updateTagOffline: mocks.update, deleteTagOffline: mocks.remove,
}));
vi.mock('../services/offlineNotes', () => ({
  addTagToNoteOffline: mocks.link, removeTagFromNoteOffline: mocks.unlink,
}));

import { useTagActions } from './useTagActions';

const tag: Tag = { id: 'tag', name: 'Work', color: 'stone', createdAt: new Date() };
const plain = createMockNote({ id: 'plain', tags: [] });
const tagged = createMockNote({ id: 'tagged', tags: [tag] });
const triggerCoalescedSync = vi.fn();

function open() {
  return renderHook(() => useTagActions({
    userId: 'user', notes: [plain, tagged], tags: [tag], setNotes: vi.fn(), setTags: vi.fn(), setSelectedTagIds: vi.fn(),
    triggerCoalescedSync,
  })).result;
}

beforeEach(() => {
  vi.resetAllMocks();
  mocks.create.mockResolvedValue(tag);
  mocks.update.mockResolvedValue(tag);
});

it.each([
  ['adding a tag to a note', (r: ReturnType<typeof open>) => r.current.handleNoteTagToggle('plain', 'tag'), mocks.link],
  ['taking a tag off a note', (r: ReturnType<typeof open>) => r.current.handleNoteTagToggle('tagged', 'tag'), mocks.unlink],
  ['a new tag', (r: ReturnType<typeof open>) => r.current.handleSaveTag('Work', 'stone'), mocks.create],
])('%s asks for a sync, and not when it fails', async (_name, run, write) => {
  vi.spyOn(console, 'error').mockImplementation(() => {});
  const result = open();
  await act(async () => { await run(result); });
  expect(write).toHaveBeenCalledOnce();
  expect(triggerCoalescedSync).toHaveBeenCalledOnce();

  triggerCoalescedSync.mockClear();
  write.mockRejectedValue(new Error('IndexedDB write failed'));
  await act(async () => { await Promise.resolve(run(result)).catch(() => {}); });
  expect(write).toHaveBeenCalledTimes(2);
  expect(triggerCoalescedSync).not.toHaveBeenCalled();
});

it.each([
  ['editing', (r: ReturnType<typeof open>) => r.current.handleSaveTag('Home', 'stone'), mocks.update],
  ['deleting', (r: ReturnType<typeof open>) => r.current.handleDeleteTag(), mocks.remove],
])('%s a tag asks for a sync, and not when it fails', async (_name, run, write) => {
  const result = open();
  act(() => result.current.handleEditTag(tag));
  write.mockRejectedValueOnce(new Error('IndexedDB write failed'));
  await act(async () => { await run(result).catch(() => {}); });
  expect(write).toHaveBeenCalledOnce();
  expect(triggerCoalescedSync).not.toHaveBeenCalled();

  await act(async () => { await run(result); });
  expect(triggerCoalescedSync).toHaveBeenCalledOnce();
});

it('asks for none when nothing is written', async () => {
  const result = open();
  act(() => {
    result.current.handleTagToggle('tag');
    result.current.handleClearTagFilter();
    result.current.handleAddTag();
    result.current.handleCloseTagModal();
  });
  await act(async () => {
    await result.current.handleNoteTagToggle('no-such-note', 'tag');
    await result.current.handleNoteTagToggle('plain', 'no-such-tag');
    await result.current.handleDeleteTag(); // No tag is being edited.
  });
  const signedOut = renderHook(() => useTagActions({
    userId: undefined, notes: [plain], tags: [tag], setNotes: vi.fn(), setTags: vi.fn(),
    setSelectedTagIds: vi.fn(), triggerCoalescedSync,
  })).result;
  await act(async () => {
    await signedOut.current.handleNoteTagToggle('plain', 'tag');
    await signedOut.current.handleSaveTag('Work', 'stone');
  });
  expect(triggerCoalescedSync).not.toHaveBeenCalled();
});
