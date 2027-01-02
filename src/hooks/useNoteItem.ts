import { useCallback, useEffect, useMemo, useRef, useState, type MouseEvent } from 'react';
import type { Note, NoteDeleteHandler } from '../types';
import { sanitizeHtml, escapeHtml, htmlToPlainText } from '../utils/sanitize';
import { parseSearchQuery } from '../utils/searchQuery';
import { buildSearchSnippet, highlightSearchText } from '../utils/searchText';
import { splitFirstLine } from '../utils/noteFirstLine';
import { truncateHtmlForPreview, plainPreviewLimits } from '../utils/notePreview';

/**
 * Shared by a library note card and a list row, so both name, preview, highlight and
 * delete a note the same way.
 */

interface NotePreviewOptions {
  /**
   * Show this many characters of plain text instead of the rich HTML preview: the
   * phone's compact card and the list row. Leave out for a full card.
   */
  plainChars?: number;
  searchQuery?: string;
  searchMatchTerms?: readonly string[];
}

export interface NotePreview {
  /** The title, or the first line of an untitled note. Plain text. */
  displayTitle: string;
  /** The title escaped once (or highlighted) for innerHTML. */
  highlightedTitle: string;
  /** Search match snippet as highlighted HTML, or null outside a matching search. */
  searchSnippet: string | null;
  /** Plain text preview ending in "..." when cut. Empty unless `plainChars` is set. */
  plainPreview: string;
  /** Sanitized rich preview. Empty when `plainChars` is set or a snippet shows. */
  htmlPreview: string;
  /** What to show when there is no preview. */
  emptyPreviewText: string;
}

export function useNotePreview(
  note: Pick<Note, 'title' | 'content'>,
  { plainChars, searchQuery, searchMatchTerms }: NotePreviewOptions
): NotePreview {
  const isPlain = plainChars !== undefined;

  const parsedSearchTerms = useMemo(
    () => searchQuery
      ? parseSearchQuery(searchQuery).textTerms.map(({ normalized }) => normalized)
      : [],
    [searchQuery]
  );
  const searchTerms = searchMatchTerms ?? parsedSearchTerms;
  const hasSearchTerms = searchTerms.length > 0;
  const hasTitle = Boolean(note.title);

  // Outside search, slice long notes on block boundaries once so first-line
  // extraction and preview rendering do not scan the whole document twice.
  const previewSource = useMemo(() => {
    if (hasSearchTerms) return note.content;
    if (!hasTitle || !isPlain) return truncateHtmlForPreview(note.content).html;
    return note.content;
  }, [hasSearchTerms, hasTitle, note.content, isPlain]);

  // A note with no title shows the first line of its body instead, and the preview
  // starts from the second line. Display only: the stored title stays empty.
  const firstLineSplit = useMemo(
    () => (hasTitle ? null : splitFirstLine(previewSource)),
    [hasTitle, previewSource]
  );
  const firstLine = firstLineSplit?.text ?? '';
  const displayTitle = note.title || firstLine;

  // Run DOMPurify only for what this render mode needs: plain previews and search
  // results need plain text; full cards without a search snippet need HTML.
  // Outside search, slice long notes on block boundaries before sanitising.
  const needsPlainText = isPlain || hasSearchTerms;
  const { plainText, plainTextTruncated } = useMemo(() => {
    if (!needsPlainText) return { plainText: '', plainTextTruncated: false };
    if (hasSearchTerms) {
      // The title shows the first line, so the snippet skips it. A first line cut at
      // the cap is only partly shown: keep it, or a match past the cut shows nowhere.
      const body = firstLineSplit && firstLineSplit.text && !firstLineSplit.cut
        ? firstLineSplit.restHtml
        : note.content;
      return { plainText: htmlToPlainText(body), plainTextTruncated: false };
    }
    const body = firstLineSplit?.text ? firstLineSplit.restHtml : note.content;
    const preview = truncateHtmlForPreview(body, plainPreviewLimits(plainChars ?? 0));
    return { plainText: htmlToPlainText(preview.html), plainTextTruncated: preview.truncated };
  }, [needsPlainText, hasSearchTerms, note.content, firstLineSplit, plainChars]);
  const plainPreview = isPlain
    ? plainText.slice(0, plainChars) +
      (plainText.length > plainChars || plainTextTruncated ? '...' : '')
    : '';
  // Search snippets cover every content match. Operators are metadata filters,
  // so only the parsed free-text remainder is highlighted.
  const searchSnippet = useMemo(() => {
    if (!hasSearchTerms) return null;
    return buildSearchSnippet(plainText, searchTerms);
  }, [hasSearchTerms, plainText, searchTerms]);
  const needsHtmlPreview = !isPlain && !searchSnippet;
  // Sanitized HTML preview preserves task list checkboxes, formatting structure
  const htmlPreview = useMemo(() => {
    if (!needsHtmlPreview) return '';
    const body = firstLineSplit ? firstLineSplit.restHtml : previewSource;
    const preview = hasSearchTerms ? truncateHtmlForPreview(body).html : body;
    return sanitizeHtml(preview);
  }, [needsHtmlPreview, firstLineSplit, previewSource, hasSearchTerms]);
  const highlightedTitle = useMemo(() => {
    // A title is plain text (validateNoteTitle); escape it once for innerHTML.
    if (!hasSearchTerms) return escapeHtml(displayTitle);
    return highlightSearchText(displayTitle, searchTerms);
  }, [hasSearchTerms, displayTitle, searchTerms]);
  // A note that is only a first line has nothing left to preview.
  const emptyPreviewText = firstLine ? '' : 'No content';

  return { displayTitle, highlightedTitle, searchSnippet, plainPreview, htmlPreview, emptyPreviewText };
}

const DELETE_FAILED_MESSAGE = 'This note could not be faded. Try again.';

/**
 * Delete and keyboard focus for a card or row.
 *
 * Delete plays the element's `.deleting` animation, then calls `onDelete` once on
 * `animationend` (or on unmount, if a search change removes the element first). A
 * failed delete brings the note back with an inline error.
 */
export function useNoteItemActions<T extends HTMLElement>(
  noteId: string,
  onDelete: NoteDeleteHandler,
  isFocused: boolean
) {
  const [isDeleting, setIsDeleting] = useState(false);
  const [deleteError, setDeleteError] = useState<string | null>(null);
  const itemRef = useRef<T>(null);
  const deleteRequestedRef = useRef(false);
  const mountedRef = useRef(true);
  const noteIdRef = useRef(noteId);
  const onDeleteRef = useRef(onDelete);
  noteIdRef.current = noteId;
  onDeleteRef.current = onDelete;

  const handleDeleteClick = useCallback((e: MouseEvent) => {
    e.stopPropagation();
    deleteRequestedRef.current = false;
    setDeleteError(null);
    setIsDeleting(true);
  }, []);

  useEffect(() => {
    mountedRef.current = true;
    return () => {
      mountedRef.current = false;
    };
  }, []);

  useEffect(() => {
    if (isFocused) {
      itemRef.current?.scrollIntoView?.({ block: 'nearest', inline: 'nearest' });
      itemRef.current?.focus({ preventScroll: true });
    }
  }, [isFocused]);

  const requestDelete = useCallback(() => {
    if (deleteRequestedRef.current) return;
    deleteRequestedRef.current = true;

    void Promise.resolve()
      .then(() => onDeleteRef.current(noteIdRef.current))
      .then((deleted) => {
        if (deleted === false && mountedRef.current) {
          setIsDeleting(false);
          setDeleteError(DELETE_FAILED_MESSAGE);
        }
      })
      .catch(() => {
        if (mountedRef.current) {
          setIsDeleting(false);
          setDeleteError(DELETE_FAILED_MESSAGE);
        }
      });
  }, []);

  useEffect(() => {
    if (!isDeleting) return;
    const el = itemRef.current;
    if (!el) {
      requestDelete();
      return;
    }
    const handleAnimationEnd = () => requestDelete();
    el.addEventListener('animationend', handleAnimationEnd, { once: true });
    return () => {
      el.removeEventListener('animationend', handleAnimationEnd);
      // Search/filter changes can unmount the item before animationend. The
      // ref guard makes cleanup and animation completion one logical action.
      requestDelete();
    };
  }, [isDeleting, requestDelete]);

  return { itemRef, isDeleting, deleteError, handleDeleteClick };
}
