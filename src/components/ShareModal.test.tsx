import { describe, it, expect, vi, beforeEach } from 'vitest';
import { render, screen, waitFor, fireEvent } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { ShareModal } from './ShareModal';
import { resetClientVersionForTests } from '../services/schemaVersion';
import { createMockNote, createMockNoteShare } from '../test/factories';
import * as notesService from '../services/notes';
import toast from 'react-hot-toast';

// Mock the notes service
vi.mock('../services/notes', () => ({
  getNoteShare: vi.fn(),
  createNoteShare: vi.fn(),
  updateNoteShareExpiration: vi.fn(),
  revokeNoteShare: vi.fn(),
}));

// Mock the encryption module (toBase64Url for URL generation)
vi.mock('../lib/encryption', () => ({
  toBase64Url: vi.fn((bytes: Uint8Array) => 'mock-base64url-key-' + bytes.length),
}));

// Mock react-hot-toast
vi.mock('react-hot-toast', () => ({
  default: {
    success: vi.fn(),
    error: vi.fn(),
  },
}));

describe('ShareModal', () => {
  const mockNote = createMockNote({ id: 'note-123', title: 'Test Note' });
  const defaultProps = {
    isOpen: true,
    onClose: vi.fn(),
    note: mockNote,
    userId: 'user-123',
  };

  beforeEach(() => {
    vi.clearAllMocks();
    resetClientVersionForTests();
    // Default: no existing share
    vi.mocked(notesService.getNoteShare).mockResolvedValue(null);
  });

  describe('rendering', () => {
    it('renders nothing when isOpen is false', () => {
      const { container } = render(
        <ShareModal {...defaultProps} isOpen={false} />
      );
      expect(container.firstChild).toBeNull();
    });

    it('renders modal when isOpen is true', async () => {
      render(<ShareModal {...defaultProps} />);

      await waitFor(() => {
        expect(screen.getByRole('heading', { name: 'Share as letter' })).toBeInTheDocument();
      });
    });

    it('shows loading state initially', () => {
      // Make getNoteShare hang
      vi.mocked(notesService.getNoteShare).mockImplementation(
        () => new Promise(() => {})
      );

      render(<ShareModal {...defaultProps} />);

      // Loading spinner should be visible
      expect(screen.getByRole('heading', { name: 'Share as letter' })).toBeInTheDocument();
      // Create button should not be visible during loading
      expect(screen.queryByText('Create share link')).not.toBeInTheDocument();
    });

    it('shows create share UI when no share exists', async () => {
      render(<ShareModal {...defaultProps} />);

      await waitFor(() => {
        expect(screen.getByText('Create share link')).toBeInTheDocument();
      });
      expect(screen.getByText('Link expires in')).toBeInTheDocument();
    });

    it('says in plain words who can read the copy, and what happens to the key', async () => {
      render(<ShareModal {...defaultProps} />);
      await waitFor(() => expect(screen.getByText('Create share link')).toBeInTheDocument());

      expect(screen.getByText(/^Anyone with the full link can read this copy\. They cannot edit it\./)).toBeInTheDocument();
      expect(screen.getByText(/The link stops working when it expires or when you stop sharing\./)).toBeInTheDocument();
      expect(screen.getByText(/The part after #k= is the key, and Yidhan does not keep it\./)).toBeInTheDocument();
      // No jargon left over from the old copy.
      expect(screen.queryByText(/end-to-end encrypted, read-only view/)).not.toBeInTheDocument();
      expect(screen.queryByText(/`#k=`/)).not.toBeInTheDocument();
      // Wording only: the title still stays out of the link by default.
      expect(screen.getByRole('checkbox', { name: 'Include note title in link' })).not.toBeChecked();
    });

    it('shows key-not-recoverable message when existing share found', async () => {
      const existingShare = createMockNoteShare({
        noteId: mockNote.id,
        shareToken: 'abc123',
      });
      vi.mocked(notesService.getNoteShare).mockResolvedValue(existingShare);

      render(<ShareModal {...defaultProps} />);

      await waitFor(() => {
        expect(screen.getByText(/The full link was shown once, when you made it/)).toBeInTheDocument();
      });
      expect(screen.getByText('Stop sharing and make a new link')).toBeInTheDocument();
    });
  });

  describe('creating share', () => {
    it('shows expiration options (no Never)', async () => {
      render(<ShareModal {...defaultProps} />);

      await waitFor(() => {
        expect(screen.getByText('1 day')).toBeInTheDocument();
      });
      expect(screen.getByText('7 days')).toBeInTheDocument();
      expect(screen.getByText('30 days')).toBeInTheDocument();
      // "Never" option removed for E2EE sharing
      expect(screen.queryByText('Never')).not.toBeInTheDocument();
    });

    it('creates share with selected expiration', async () => {
      const user = userEvent.setup({ delay: null });
      const newShare = createMockNoteShare({ shareToken: 'new-token' });
      const mockShareKey = new Uint8Array(32);
      vi.mocked(notesService.createNoteShare).mockResolvedValue({
        share: newShare,
        shareKey: mockShareKey,
      });

      render(<ShareModal {...defaultProps} />);

      await waitFor(() => {
        expect(screen.getByText('Create share link')).toBeInTheDocument();
      });

      // Select 30 days expiration
      await user.click(screen.getByText('30 days'));
      await user.click(screen.getByText('Create share link'));

      await waitFor(() => {
        expect(notesService.createNoteShare).toHaveBeenCalledWith(
          mockNote.id,
          'user-123',
          mockNote,
          30
        );
      });
    });

    it('shows encrypted share link after creation', async () => {
      const user = userEvent.setup({ delay: null });
      const newShare = createMockNoteShare({ shareToken: 'new-token' });
      const mockShareKey = new Uint8Array(32);
      vi.mocked(notesService.createNoteShare).mockResolvedValue({
        share: newShare,
        shareKey: mockShareKey,
      });

      render(<ShareModal {...defaultProps} />);

      await waitFor(() => {
        expect(screen.getByText('Create share link')).toBeInTheDocument();
      });

      await user.click(screen.getByText('Create share link'));

      await waitFor(() => {
        // Should show the share link with /s/ path format and #k= fragment
        expect(screen.getByText('Share link')).toBeInTheDocument();
        const input = screen.getByDisplayValue(/\/s\/new-token/);
        expect(input).toBeInTheDocument();
      });
    });

    it('shows loading state while creating', async () => {
      const user = userEvent.setup({ delay: null });
      let resolveCreate: (result: { share: ReturnType<typeof createMockNoteShare>; shareKey: Uint8Array }) => void;
      const createPromise = new Promise<{ share: ReturnType<typeof createMockNoteShare>; shareKey: Uint8Array }>((resolve) => {
        resolveCreate = resolve;
      });
      vi.mocked(notesService.createNoteShare).mockReturnValue(createPromise);

      render(<ShareModal {...defaultProps} />);

      await waitFor(() => {
        expect(screen.getByText('Create share link')).toBeInTheDocument();
      });

      await user.click(screen.getByText('Create share link'));

      expect(screen.getByText('Creating link...')).toBeInTheDocument();

      // Resolve the promise
      resolveCreate!({ share: createMockNoteShare({ shareToken: 'test' }), shareKey: new Uint8Array(32) });

      await waitFor(() => {
        expect(screen.queryByText('Creating link...')).not.toBeInTheDocument();
      });
    });

    it('shows error toast on creation failure', async () => {
      const user = userEvent.setup({ delay: null });
      vi.mocked(notesService.createNoteShare).mockRejectedValue(new Error('Failed'));

      render(<ShareModal {...defaultProps} />);

      await waitFor(() => {
        expect(screen.getByText('Create share link')).toBeInTheDocument();
      });

      await user.click(screen.getByText('Create share link'));

      await waitFor(() => {
        expect(toast.error).toHaveBeenCalledWith('Failed to create share link');
      });
    });
  });

  describe('revoking share', () => {
    it('Revoke & Re-create revokes, makes a new link, and stays open showing it', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      const existingShare = createMockNoteShare({ noteId: mockNote.id, shareToken: 'to-revoke' });
      vi.mocked(notesService.getNoteShare).mockResolvedValue(existingShare);
      vi.mocked(notesService.revokeNoteShare).mockResolvedValue(undefined);
      vi.mocked(notesService.createNoteShare).mockResolvedValue({
        share: createMockNoteShare({ noteId: mockNote.id, shareToken: 'fresh-token' }),
        shareKey: new Uint8Array(32),
      });

      render(<ShareModal {...defaultProps} onClose={onClose} />);

      await waitFor(() => {
        expect(screen.getByText('Stop sharing and make a new link')).toBeInTheDocument();
      });

      await user.click(screen.getByText('Stop sharing and make a new link'));

      await waitFor(() => {
        expect(screen.getByDisplayValue(/\/s\/fresh-token.*#k=/)).toBeInTheDocument();
      });
      expect(notesService.revokeNoteShare).toHaveBeenCalledWith(mockNote.id);
      expect(notesService.createNoteShare).toHaveBeenCalledTimes(1);
      // Revoke runs before create.
      expect(vi.mocked(notesService.revokeNoteShare).mock.invocationCallOrder[0]).toBeLessThan(
        vi.mocked(notesService.createNoteShare).mock.invocationCallOrder[0]
      );
      expect(onClose).not.toHaveBeenCalled();
      expect(screen.queryByText('Stop sharing and make a new link')).toBeNull();
      expect(screen.getByText('Stop sharing')).toBeInTheDocument();
    });

    it('Revoke & Re-create keeps Create share link disabled while the new link is made', async () => {
      const user = userEvent.setup({ delay: null });
      vi.mocked(notesService.getNoteShare).mockResolvedValue(createMockNoteShare({ noteId: mockNote.id }));
      vi.mocked(notesService.revokeNoteShare).mockResolvedValue(undefined);
      let finish: (v: Awaited<ReturnType<typeof notesService.createNoteShare>>) => void = () => {};
      vi.mocked(notesService.createNoteShare).mockReturnValue(new Promise((r) => { finish = r; }));

      render(<ShareModal {...defaultProps} />);
      await waitFor(() => expect(screen.getByText('Stop sharing and make a new link')).toBeInTheDocument());
      await user.click(screen.getByText('Stop sharing and make a new link'));

      await waitFor(() => expect(notesService.createNoteShare).toHaveBeenCalledTimes(1));
      const create = screen.queryByRole('button', { name: /create share link|creating/i });
      if (create) {
        expect(create).toBeDisabled();
        await user.click(create);
      }
      expect(notesService.createNoteShare).toHaveBeenCalledTimes(1);
      finish({ share: createMockNoteShare({ noteId: mockNote.id, shareToken: 'later' }), shareKey: new Uint8Array(32) });
      await waitFor(() => expect(screen.getByDisplayValue(/\/s\/later/)).toBeInTheDocument());
    });

    it('Revoke & Re-create does not create a link when the revoke fails', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      vi.mocked(notesService.getNoteShare).mockResolvedValue(createMockNoteShare({ noteId: mockNote.id }));
      vi.mocked(notesService.revokeNoteShare).mockRejectedValue(new Error('nope'));

      render(<ShareModal {...defaultProps} onClose={onClose} />);
      await waitFor(() => expect(screen.getByText('Stop sharing and make a new link')).toBeInTheDocument());
      await user.click(screen.getByText('Stop sharing and make a new link'));

      await waitFor(() => expect(toast.error).toHaveBeenCalledWith('Could not stop sharing. Try again.'));
      expect(notesService.createNoteShare).not.toHaveBeenCalled();
      expect(onClose).not.toHaveBeenCalled();
      expect(screen.getByText('Stop sharing and make a new link')).toBeInTheDocument();
    });

    it('Revoke & Re-create says so, and offers a fresh create, when the new link fails', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      vi.mocked(notesService.getNoteShare).mockResolvedValue(createMockNoteShare({ noteId: mockNote.id }));
      vi.mocked(notesService.revokeNoteShare).mockResolvedValue(undefined);
      vi.mocked(notesService.createNoteShare).mockRejectedValue(new Error('down'));

      render(<ShareModal {...defaultProps} onClose={onClose} />);
      await waitFor(() => expect(screen.getByText('Stop sharing and make a new link')).toBeInTheDocument());
      await user.click(screen.getByText('Stop sharing and make a new link'));

      await waitFor(() => expect(toast.error).toHaveBeenCalledWith('The old link no longer works, but a new one could not be made.'));
      expect(onClose).not.toHaveBeenCalled();
      expect(screen.getByText('Create share link')).toBeInTheDocument();
    });

    it('revokes share from just-created view', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      const newShare = createMockNoteShare({ shareToken: 'just-created' });
      vi.mocked(notesService.createNoteShare).mockResolvedValue({
        share: newShare,
        shareKey: new Uint8Array(32),
      });
      vi.mocked(notesService.revokeNoteShare).mockResolvedValue(undefined);

      render(<ShareModal {...defaultProps} onClose={onClose} />);

      // Create a share first
      await waitFor(() => {
        expect(screen.getByText('Create share link')).toBeInTheDocument();
      });
      await user.click(screen.getByText('Create share link'));

      // Now revoke it
      await waitFor(() => {
        expect(screen.getByText('Stop sharing')).toBeInTheDocument();
      });
      await user.click(screen.getByText('Stop sharing'));

      await waitFor(() => {
        expect(notesService.revokeNoteShare).toHaveBeenCalledWith(mockNote.id);
        expect(toast.success).toHaveBeenCalledWith('Sharing stopped. The link no longer works.');
        expect(onClose).toHaveBeenCalled();
      });
    });

    it('disables creating a new letter when client is outdated, while Stop sharing still works', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      localStorage.setItem('yidhan_client_outdated_floor', JSON.stringify({ minVersion: 2 }));
      resetClientVersionForTests({ clearStorage: false });

      // No existing share -> create button disabled and notice shown.
      vi.mocked(notesService.getNoteShare).mockResolvedValue(null);
      const { unmount } = render(<ShareModal {...defaultProps} onClose={onClose} />);
      await waitFor(() => expect(screen.getByText('Create share link')).toBeInTheDocument());
      expect(screen.getByRole('button', { name: 'Create share link' })).toBeDisabled();
      expect(screen.getByText(/Reload Yidhan to update before sharing a new letter/)).toBeInTheDocument();
      unmount();

      // Existing share -> Stop sharing works without recreating.
      vi.mocked(notesService.getNoteShare).mockResolvedValue(createMockNoteShare({ noteId: mockNote.id }));
      vi.mocked(notesService.revokeNoteShare).mockResolvedValue(undefined);
      render(<ShareModal {...defaultProps} onClose={onClose} />);
      await waitFor(() => expect(screen.getByRole('button', { name: 'Stop sharing' })).toBeInTheDocument());
      expect(screen.queryByText('Stop sharing and make a new link')).not.toBeInTheDocument();

      await user.click(screen.getByRole('button', { name: 'Stop sharing' }));
      await waitFor(() => expect(notesService.revokeNoteShare).toHaveBeenCalledWith(mockNote.id));
      expect(notesService.createNoteShare).not.toHaveBeenCalled();
    });
  });

  describe('modal interactions', () => {
    it('closes when close button is clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();

      render(<ShareModal {...defaultProps} onClose={onClose} />);

      // The close button is disabled while the share loads. Waiting only for it
      // to exist let the click land on a disabled button under CI load.
      await waitFor(() => {
        expect(screen.getByLabelText('Close')).toBeEnabled();
      });

      await user.click(screen.getByLabelText('Close'));

      expect(onClose).toHaveBeenCalled();
    });

    it('closes when backdrop is clicked', async () => {
      const onClose = vi.fn();

      render(<ShareModal {...defaultProps} onClose={onClose} />);

      // Wait for loading to finish — backdrop onClick is disabled while isProcessing
      await waitFor(() => {
        expect(screen.getByText('Link expires in')).toBeInTheDocument();
      });

      fireEvent.click(screen.getByLabelText('Close share dialog'));

      expect(onClose).toHaveBeenCalled();
    });

    it('does not close modal content when clicked', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();

      render(<ShareModal {...defaultProps} onClose={onClose} />);

      await waitFor(() => {
        expect(screen.getByRole('heading', { name: 'Share as letter' })).toBeInTheDocument();
      });

      // Click the heading (inside the modal content)
      await user.click(screen.getByRole('heading', { name: 'Share as letter' }));

      expect(onClose).not.toHaveBeenCalled();
    });

    it('disables close during processing', async () => {
      const user = userEvent.setup({ delay: null });
      const onClose = vi.fn();
      // Make getNoteShare hang to keep in loading state
      vi.mocked(notesService.getNoteShare).mockImplementation(
        () => new Promise(() => {})
      );

      render(<ShareModal {...defaultProps} onClose={onClose} />);

      // Try to click close button
      const closeButton = screen.getByLabelText('Close');
      expect(closeButton).toBeDisabled();
      await user.click(closeButton);

      expect(onClose).not.toHaveBeenCalled();
    });
  });
});
