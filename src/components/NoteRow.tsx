import { memo } from 'react';
import type { Note, NoteDeleteHandler } from '../types';
import { formatRelativeTime } from '../utils/formatTime';
import { TagBadgeList } from './TagBadge';
import { PinnedMark } from './NoteCard';
import { useNotePreview, useNoteItemActions } from '../hooks/useNoteItem';
import {
  DELETE_ICON_PATH,
  HOVER_ICON_CLASSES,
  PIN_ICON_PATH,
  TOUCH_ICON_CLASSES,
} from './noteItemClasses';

/** Enough plain text to fill a wide row; CSS cuts it shorter with an ellipsis. */
const ROW_PREVIEW_CHARS = 160;

interface NoteRowProps {
  note: Note;
  onClick: (id: string) => void;
  onDelete: NoteDeleteHandler;
  onTogglePin: (id: string, pinned: boolean) => void;
  searchQuery?: string;
  searchMatchTerms?: readonly string[];
  isFocused?: boolean;
}

const ICON_BUTTON_CLASSES = `
  relative z-20
  size-10
  rounded-full
  flex items-center justify-center
  transition-opacity duration-200
  focus:outline-none
  focus:ring-2
  focus:ring-[var(--color-accent)]
  focus-visible:opacity-100
  text-[var(--color-text-tertiary)]
  shrink-0
`;

/**
 * One note on one line, for the library's list view (roadmap item 30).
 *
 * It does what a card does, with the same accessible names, so keyboard navigation,
 * focus return and tests find it the same way: a `Note: <title>` group holding an
 * `Open note: <title>` button, plus pin and delete. Layout is in index.css
 * (`.note-row`): a grid on a wide screen, two lines under 700px.
 */
export const NoteRow = memo(function NoteRow({
  note,
  onClick,
  onDelete,
  onTogglePin,
  searchQuery,
  searchMatchTerms,
  isFocused = false,
}: NoteRowProps) {
  const {
    displayTitle,
    highlightedTitle,
    searchSnippet,
    plainPreview,
    emptyPreviewText,
  } = useNotePreview(note, { plainChars: ROW_PREVIEW_CHARS, searchQuery, searchMatchTerms });
  const { itemRef, isDeleting, deleteError, handleDeleteClick } =
    useNoteItemActions<HTMLDivElement>(note.id, onDelete, isFocused);
  const name = displayTitle || 'Untitled';
  // A cut that lands after a space would leave "word ..."; close it up.
  const preview = plainPreview.replace(/\s+\.\.\.$/, '...');

  const handlePinClick = (e: React.MouseEvent) => {
    e.stopPropagation();
    onTogglePin(note.id, !note.pinned);
  };

  return (
    <div
      ref={itemRef}
      role="group"
      data-library-card-id={note.id}
      tabIndex={isFocused ? 0 : -1}
      aria-label={`Note: ${name}`}
      className={`
        group
        note-row
        relative
        cursor-pointer
        focus:outline-none
        focus:ring-2
        focus:ring-inset
        focus:ring-[var(--color-accent)]
        ${isDeleting ? 'deleting' : ''}
      `}
    >
      <button
        type="button"
        className="absolute inset-0 z-10 h-full w-full border-0 bg-transparent p-0 focus-ring"
        aria-label={`Open note: ${name}`}
        // One tab stop per row, as on a card: while the row holds the J/K roving
        // focus, the row is the stop and this button leaves the tab order.
        tabIndex={isFocused ? -1 : undefined}
        onClick={() => onClick(note.id)}
      />

      {/* Title: plain text, escaped once (or highlighted) for innerHTML */}
      <h3
        className="note-row-title truncate text-base font-medium leading-snug"
        style={{ fontFamily: 'var(--font-display)', color: 'var(--color-text-primary)' }}
        dangerouslySetInnerHTML={{ __html: highlightedTitle || 'Untitled' }}
      />

      {/* One line of plain text, cut with an ellipsis, never a fade */}
      {searchSnippet ? (
        <p
          className="note-row-preview search-snippet truncate text-sm"
          style={{ fontFamily: 'var(--font-body)', color: 'var(--color-text-secondary)' }}
          dangerouslySetInnerHTML={{ __html: searchSnippet }}
        />
      ) : (
        <p
          className="note-row-preview truncate text-sm"
          style={{ fontFamily: 'var(--font-body)', color: 'var(--color-text-secondary)' }}
        >
          {preview || emptyPreviewText}
        </p>
      )}

      <div className="note-row-tags min-w-0 overflow-hidden whitespace-nowrap">
        {note.tags && note.tags.length > 0 && <TagBadgeList tags={note.tags} maxDisplay={1} />}
      </div>

      <time
        className="note-row-date italic text-xs whitespace-nowrap text-right"
        dateTime={note.updatedAt.toISOString()}
        style={{ fontFamily: 'var(--font-body)', color: 'var(--color-text-tertiary)' }}
      >
        {formatRelativeTime(note.updatedAt)}
      </time>

      {/* Pin and delete follow the card's rule: hidden until hover on a pointer
          device, always shown at full strength on touch. A pinned note keeps its mark. */}
      <div className="note-row-actions flex items-center">
        <button
          type="button"
          onClick={handlePinClick}
          className={`
            ${ICON_BUTTON_CLASSES}
            ${note.pinned ? 'opacity-100' : `${HOVER_ICON_CLASSES} ${TOUCH_ICON_CLASSES}`}
          `}
          aria-label={note.pinned ? 'Unpin note' : 'Pin note'}
          title={note.pinned ? 'Unpin note' : 'Pin note'}
        >
          {note.pinned ? (
            <PinnedMark />
          ) : (
            <svg className="size-4" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d={PIN_ICON_PATH} />
            </svg>
          )}
        </button>
        <button
          type="button"
          onClick={handleDeleteClick}
          disabled={isDeleting}
          className={`${ICON_BUTTON_CLASSES} ${HOVER_ICON_CLASSES} ${TOUCH_ICON_CLASSES}`}
          aria-label="Delete note"
          title="Delete note"
        >
          <svg className="size-4" fill="none" stroke="currentColor" viewBox="0 0 24 24">
            <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d={DELETE_ICON_PATH} />
          </svg>
        </button>
      </div>

      {deleteError && (
        <p
          role="alert"
          className="note-row-error relative z-20 text-xs"
          style={{ color: 'var(--color-destructive)' }}
        >
          {deleteError}
        </p>
      )}
    </div>
  );
}, (prev, next) =>
  prev.note === next.note &&
  prev.searchQuery === next.searchQuery &&
  prev.searchMatchTerms === next.searchMatchTerms &&
  prev.isFocused === next.isFocused &&
  prev.onClick === next.onClick &&
  prev.onDelete === next.onDelete &&
  prev.onTogglePin === next.onTogglePin
);
