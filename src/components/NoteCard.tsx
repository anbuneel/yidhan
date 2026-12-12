import { memo } from 'react';
import type { Note, NoteDeleteHandler } from '../types';
import { formatRelativeTime } from '../utils/formatTime';
import { TagBadgeList } from './TagBadge';
import { useNotePreview, useNoteItemActions } from '../hooks/useNoteItem';
import {
  DELETE_ICON_PATH,
  HOVER_ICON_CLASSES,
  PIN_ICON_PATH,
  TOUCH_ICON_CLASSES,
} from './noteItemClasses';

/** Compact cards show the first 80 characters of plain text, however many lines that is. */
const COMPACT_PREVIEW_CHARS = 80;

interface NoteCardProps {
  note: Note;
  onClick: (id: string) => void;
  onDelete: NoteDeleteHandler;
  onTogglePin: (id: string, pinned: boolean) => void;
  /** The phone library's one-line card. */
  isCompact?: boolean;
  /** Keep the pin button on a compact card: the Pinned chapter's mouse unpin. */
  keepPin?: boolean;
  isDecorative?: boolean;
  searchQuery?: string;
  searchMatchTerms?: readonly string[];
  isFocused?: boolean;
}

/**
 * The mark of a pinned note: a bare marigold bookmark, 13x17, notched at 74%.
 * Experiment: marigold alone is about 2.1:1 on the white card (DESIGN.md).
 */
export function PinnedMark({ className = '' }: { className?: string }) {
  return (
    <svg
      className={`pinned-mark ${className}`}
      width="13"
      height="17"
      viewBox="0 0 13 17"
      aria-hidden="true"
      focusable="false"
    >
      <path fill="var(--color-brand-marigold)" d="M0 0H13V17L6.5 12.58L0 17Z" />
    </svg>
  );
}

export const NoteCard = memo(function NoteCard({
  note,
  onClick,
  onDelete,
  onTogglePin,
  isCompact = false,
  keepPin = false,
  isDecorative = false,
  searchQuery,
  searchMatchTerms,
  isFocused = false,
}: NoteCardProps) {
  const {
    displayTitle,
    highlightedTitle,
    searchSnippet,
    plainPreview: compactPreview,
    htmlPreview,
    emptyPreviewText,
  } = useNotePreview(note, {
    plainChars: isCompact ? COMPACT_PREVIEW_CHARS : undefined,
    searchQuery,
    searchMatchTerms,
  });
  const {
    itemRef: cardRef,
    isDeleting,
    deleteError,
    handleDeleteClick,
  } = useNoteItemActions<HTMLDivElement>(note.id, onDelete, isFocused);

  const handlePinClick = (e: React.MouseEvent) => {
    e.stopPropagation();
    onTogglePin(note.id, !note.pinned);
  };

  return (
    <div
      ref={cardRef}
      role={isDecorative ? undefined : 'group'}
      data-library-card-id={isDecorative ? undefined : note.id}
      tabIndex={isDecorative ? undefined : isFocused ? 0 : -1}
      aria-label={isDecorative ? undefined : `Note: ${displayTitle || 'Untitled'}`}
      className={`
        group
        note-card
        relative
        overflow-hidden
        flex flex-col
        transition-[box-shadow,transform,scale] duration-300
        focus:outline-none
        focus:ring-2
        focus:ring-[var(--color-accent)]
        focus:ring-offset-2
        ${isDecorative ? 'note-card-decorative' : 'cursor-pointer active:scale-[0.98]'}
        ${isDeleting ? 'deleting' : ''}
        ${isCompact ? 'note-card-compact p-3' : 'p-6 pb-5'}
      `}
      style={{
        background: 'linear-gradient(to bottom, var(--color-card-bg), color-mix(in srgb, var(--color-card-bg) 97%, var(--color-accent)))',
        border: '1px solid var(--glass-border)',
        borderRadius: 'var(--radius-card)',
        transitionTimingFunction: 'var(--ease-out-quint)',
        // Full cards size to their content so the masonry actually staggers;
        // the preview caps its own height below. Compact keeps a fixed clamp.
        minHeight: isCompact ? 'auto' : undefined,
        maxHeight: isCompact ? '120px' : undefined,
      }}
    >
      {!isDecorative && (
        <button
          type="button"
          className="absolute inset-0 z-10 h-full w-full rounded-[inherit] border-0 bg-transparent p-0 focus-ring"
          aria-label={`Open note: ${displayTitle || 'Untitled'}`}
          // One tab stop per card: while the card holds the J/K roving focus, the
          // card is the stop (Enter opens it) and this button leaves the tab order.
          tabIndex={isFocused ? -1 : undefined}
          onClick={() => onClick(note.id)}
        />
      )}

      {/* Pin button - top-right corner (full cards, and compact cards in the Pinned chapter).
          Touch screens have no hover, so an unpinned pin always shows there, and on
          any device with a touch pointer (a touch laptop reports hover); otherwise
          the corner is an invisible pin target. */}
      {(!isCompact || keepPin) && !isDecorative && (
        <button type="button"
          onClick={handlePinClick}
          className={`
            absolute top-2 right-2
            z-20
            size-10
            rounded-full
            flex items-center justify-center
            transition-opacity duration-200
            focus:outline-none
            focus:ring-2
            focus:ring-[var(--color-accent)]
            focus-visible:opacity-100
            text-[var(--color-text-tertiary)]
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
      )}
      {!isCompact && isDecorative && note.pinned && (
        <span className="absolute top-4 right-4 z-20 size-6 flex items-center justify-center" aria-hidden="true">
          <PinnedMark />
        </span>
      )}

      {/* Title row - with inline pin in compact mode. A standing pinned mark takes
          the top-right corner, so a long title wraps short of it. */}
      <div
        className={`flex items-center gap-2 ${isCompact ? 'mb-1' : 'mb-3'} ${
          isCompact ? (keepPin ? 'pr-9' : '') : note.pinned ? 'pr-6' : ''
        } shrink-0`}
      >
        {/* Inline pin icon (compact mode only, unless the pin button is kept) */}
        {isCompact && !keepPin && note.pinned && (
          <PinnedMark className="shrink-0" />
        )}
        {/* Title: plain text, escaped once (or highlighted) for innerHTML */}
        <h3
          className={`
            font-semibold
            leading-tight
            ${isCompact ? 'text-base truncate' : 'text-xl line-clamp-2'}
          `}
          style={{
            fontFamily: 'var(--font-display)',
            color: 'var(--color-text-primary)',
          }}
          dangerouslySetInnerHTML={{ __html: highlightedTitle || 'Untitled' }}
        />
      </div>

      {/* Search results use the match snippets; ordinary cards keep their rich preview. */}
      {searchSnippet ? (
        <p
          className="search-snippet text-sm overflow-hidden line-clamp-5"
          style={{
            fontFamily: 'var(--font-body)',
            color: 'var(--color-text-secondary)',
            lineHeight: 1.6,
          }}
          dangerouslySetInnerHTML={{ __html: searchSnippet }}
        />
      ) : isCompact ? (
        <p
          className="flex-1 overflow-hidden text-sm truncate"
          style={{
            fontFamily: 'var(--font-body)',
            color: 'var(--color-text-secondary)',
          }}
        >
          {compactPreview || emptyPreviewText}
        </p>
      ) : (
        <div
          className="note-card-preview"
          style={{
            fontFamily: 'var(--font-body)',
            color: 'var(--color-text-secondary)',
          }}
          // Up to five lines; a longer note ends on a full-contrast line with an
          // ellipsis (line clamp in index.css), never a fade.
          dangerouslySetInnerHTML={{ __html: htmlPreview || emptyPreviewText }}
        />
      )}

      {/* Footer: Tags + Timestamp + Delete */}
      <div className={`flex items-center justify-between mt-auto shrink-0 ${isCompact ? 'pt-2' : 'pt-4'}`}>
        {/* Tag badges */}
        <div className="flex-1 min-w-0">
          {note.tags && note.tags.length > 0 ? (
            <TagBadgeList tags={note.tags} maxDisplay={2} />
          ) : (
            <span />
          )}
        </div>

        {/* Timestamp */}
        <time
          className={`
            italic
            shrink-0
            ml-3
            ${isCompact ? 'text-xs' : 'text-[0.85rem]'}
          `}
          dateTime={note.updatedAt.toISOString()}
          style={{
            fontFamily: 'var(--font-body)',
            color: 'var(--color-text-tertiary)',
          }}
        >
          {formatRelativeTime(note.updatedAt)}
        </time>

        {/* Delete button. Shown at hover opacity on touch screens, for the same reason
            as the pin button. Compact cards are the phone library: they show it on
            touch screens only, because there is no swipe to delete
            (removed in #162 as too easy to trigger). */}
        {!isDecorative && (
          <button type="button"
            onClick={handleDeleteClick}
            disabled={isDeleting}
            className={`
              relative z-20
              size-10
              rounded-full
              ${isCompact ? 'hidden [@media(hover:none)]:flex [@media(any-pointer:coarse)]:flex' : 'flex'}
              items-center justify-center
              ${HOVER_ICON_CLASSES}
              text-[var(--color-text-tertiary)]
              ${TOUCH_ICON_CLASSES}
              transition-opacity duration-200
              focus:outline-none
              focus:ring-2
              focus:ring-[var(--color-accent)]
              focus-visible:opacity-100
              ml-2
              ${isCompact ? '-mr-2' : '-mr-4'}
              shrink-0
            `}
            style={{
              background: 'transparent',
            }}
            aria-label="Delete note"
            title="Delete note"
          >
            <svg className="size-4" fill="none" stroke="currentColor" viewBox="0 0 24 24">
              <path strokeLinecap="round" strokeLinejoin="round" strokeWidth={1.5} d={DELETE_ICON_PATH} />
            </svg>
          </button>
        )}
      </div>

      {deleteError && (
        <p
          role="alert"
          className="relative z-20 mt-3 text-xs"
          style={{ color: 'var(--color-destructive)' }}
        >
          {deleteError}
        </p>
      )}

    </div>
  );
}, (prev, next) =>
  prev.note === next.note &&
  prev.isCompact === next.isCompact &&
  prev.keepPin === next.keepPin &&
  prev.isDecorative === next.isDecorative &&
  prev.searchQuery === next.searchQuery &&
  prev.isFocused === next.isFocused
);
