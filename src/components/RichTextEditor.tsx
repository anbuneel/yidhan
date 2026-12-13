import { useEditor, useEditorState, EditorContent, type Editor } from '@tiptap/react';
import StarterKit from '@tiptap/starter-kit';
import Placeholder from '@tiptap/extension-placeholder';
import TextAlign from '@tiptap/extension-text-align';
import Highlight from '@tiptap/extension-highlight';
import TaskList from '@tiptap/extension-task-list';
import TaskItem from '@tiptap/extension-task-item';
import { Extension } from '@tiptap/core';
import { DOMParser as ProseMirrorDOMParser } from '@tiptap/pm/model';
import { Selection } from '@tiptap/pm/state';
import { replaceContentWithFreshHistory } from '../utils/editorHistory';
import type { EditorView } from '@tiptap/pm/view';
import { useEffect, useEffectEvent, useRef, useMemo, useCallback, useState } from 'react';
import { SlashCommand } from './SlashCommand';
import { FindReplace } from '../editor/FindReplace';
import { CurrentBlock } from '../editor/CurrentBlock';
import { SmartTypography } from '../editor/SmartTypography';
import { markdownToHtml } from '../utils/markdownToHtml';
import { sanitizeHtml } from '../utils/sanitize';
import {
  saveCursorPosition as persistCursorPosition,
  getEditorPosition,
  createThrottledSave,
  type CursorPosition,
  type ThrottledSave,
} from '../utils/editorPosition';

// Cursor position persistence constant
const CURSOR_SAVE_THROTTLE_MS = 2000; // Save cursor position at most every 2 seconds

// Animated placeholder messages (rotate every 30 seconds when empty)
const PLACEHOLDER_MESSAGES = [
  'Start writing.',
  'What\'s on your mind?',
  'Type / for commands',
];
const PLACEHOLDER_ROTATION_MS = 30000; // 30 seconds between rotations

// Module-level cache to store cursor positions by noteId
// This persists across component remounts (including React StrictMode double-mount)
// and allows restoring cursor position when switching browser tabs
// Works alongside localStorage for cross-session persistence
const cursorPositionCache = new Map<string, { from: number; to: number }>();

// Track which notes have had their initial focus applied (for new notes)
const initialFocusApplied = new Set<string>();

function isMarkdownClipboardText(text: string): boolean {
  return /(^|\n)\s*(?:#{1,6}\s|>|[-*+]\s|\d+\.\s|```|---\s*$)/m.test(text)
    || /(?:\*\*[^*]+\*\*|~~[^~]+~~|`[^`]+`|\[[^\]]+\]\([^)]+\))/.test(text);
}

function handlePaste(view: EditorView, event: ClipboardEvent): boolean {
  const clipboard = event.clipboardData;
  if (!clipboard || clipboard.getData('text/html').trim()) return false;

  const text = clipboard.getData('text/plain');
  if (!text || !isMarkdownClipboardText(text)) return false;

  event.preventDefault();
  const wrapper = document.createElement('div');
  wrapper.innerHTML = sanitizeHtml(markdownToHtml(text));
  const slice = ProseMirrorDOMParser.fromSchema(view.state.schema).parseSlice(wrapper, {
    preserveWhitespace: true,
  });
  view.dispatch(view.state.tr.replaceSelection(slice).scrollIntoView().setMeta('paste', true));
  return true;
}

/**
 * True when the caret sits on the first line of the document, so ArrowUp has
 * nowhere left to go inside the body.
 */
function isCaretOnFirstLine(view: EditorView): boolean {
  const { selection, doc } = view.state;
  if (!selection.empty) return false;
  const { $from } = selection;
  if (!$from.parent.isTextblock) return false;
  // Only the first textblock of the document.
  if ($from.start() !== Selection.atStart(doc).$from.start()) return false;
  if ($from.parentOffset === 0) return true;
  try {
    return view.endOfTextblock('up');
  } catch {
    // No layout to measure (tests): only the very start counts.
    return false;
  }
}

/** True when another field or a dialog holds focus, so the body must not take it. */
function focusIsElsewhere(editorDom: HTMLElement): boolean {
  const active = document.activeElement;
  if (!active || active === document.body || active === document.documentElement) return false;
  return !editorDom.contains(active);
}

// Get cursor position: prefer in-memory cache (fast), fallback to localStorage (cross-session)
function getCursorPosition(noteId: string): CursorPosition | null {
  // Fast path: in-memory cache for tab switches
  const cached = cursorPositionCache.get(noteId);
  if (cached) return cached;

  // Slow path: localStorage for cross-session
  const stored = getEditorPosition(noteId);
  if (stored) {
    // Warm the cache for next time
    cursorPositionCache.set(noteId, stored.cursor);
    return stored.cursor;
  }

  return null;
}

/**
 * The language the browser spellchecks the note in: the reader's own, from the
 * browser, so a writer in French gets a French dictionary. English if unknown.
 */
function writingLanguage(): string {
  return (typeof navigator !== 'undefined' && navigator.language) || 'en';
}

interface RichTextEditorProps {
  content: string;
  onChange: (content: string) => void;
  onBlur?: () => void;
  noteId?: string; // Used to reset editor when switching notes
  autoFocus?: boolean; // Focus editor at end of content on mount
  /** ArrowUp on the first line. Return true if it moved focus out of the body. */
  onArrowUpAtTop?: () => boolean;
  onEditorReady?: (editor: Editor) => void; // Callback when editor is ready
}

export function RichTextEditor({ content, onChange, onBlur, noteId, autoFocus, onArrowUpAtTop, onEditorReady }: RichTextEditorProps) {
  // Read from a ref so the memoized extension always calls the latest handler.
  const onArrowUpAtTopRef = useRef(onArrowUpAtTop);
  useEffect(() => {
    onArrowUpAtTopRef.current = onArrowUpAtTop;
  }, [onArrowUpAtTop]);
  // Track previous noteId to detect actual note switches
  const prevNoteIdRef = useRef<string | undefined>(noteId);
  // Track if we've set up selection listener for this editor instance
  const selectionListenerSetupRef = useRef(false);
  // Throttled localStorage save (created once per noteId)
  const throttledPersistRef = useRef<ThrottledSave | null>(null);
  const flushPendingCursorSave = useCallback(() => {
    throttledPersistRef.current?.flush();
  }, []);
  // Store pending cursor save data (captured at selection time, not timer execution time)
  // This prevents saving wrong data if note switches before timer fires
  const pendingCursorSaveRef = useRef<{ noteId: string; cursor: CursorPosition } | null>(null);
  // Track the active note ID synchronously (updated during render, not in effects)
  // This allows selection handlers to detect stale closures during DOM reflow
  const activeNoteIdRef = useRef(noteId);
  activeNoteIdRef.current = noteId; // Update synchronously on every render

  // Memoize extensions to prevent recreation on every render
  const extensions = useMemo(() => [
    StarterKit.configure({
      link: { openOnClick: false },
      heading: {
        levels: [1, 2, 3],
      },
    }),
    Placeholder.configure({
      placeholder: ' ', // Use space to maintain styling; actual placeholder rendered as React component
      showOnlyWhenEditable: true,
      showOnlyCurrent: true,
    }),
    TextAlign.configure({
      types: ['heading', 'paragraph'],
    }),
    Highlight.configure({
      multicolor: false,
    }),
    TaskList,
    TaskItem.configure({
      nested: true,
    }),
    SmartTypography,
    FindReplace,
    CurrentBlock,
    SlashCommand,
    // Low priority, so an open slash menu still gets ArrowUp first.
    Extension.create({
      name: 'arrowUpToTitle',
      priority: 1,
      addKeyboardShortcuts() {
        return {
          ArrowUp: ({ editor: instance }) => {
            if (!isCaretOnFirstLine(instance.view)) return false;
            return onArrowUpAtTopRef.current?.() ?? false;
          },
        };
      },
    }),
  ], []);

  const editor = useEditor({
    extensions,
    content,
    onUpdate: ({ editor }) => {
      onChange(editor.getHTML());
    },
    onBlur: () => {
      onBlur?.();
    },
    editorProps: {
      attributes: {
        // Tiptap gives the editing surface role="textbox", so it needs a name.
        'aria-label': 'Note body',
        'aria-multiline': 'true',
        // The browser's own spellcheck, on the device: right-click offers one-click
        // fixes. Never a dictionary service or network check, since notes are
        // end-to-end encrypted (roadmap item 112).
        spellcheck: 'true',
        lang: writingLanguage(),
      },
      handlePaste,
    },
  });

  // Animated placeholder state — subscribe to editor transactions so note switches
  // (which use setContent with emitUpdate: false) refresh emptiness immediately.
  const [placeholderIndex, setPlaceholderIndex] = useState(0);
  const isEditorEmpty = useEditorState({
    editor,
    selector: ({ editor: instance }) => instance?.isEmpty ?? true,
  }) ?? true;

  // Rotate placeholder message every 30 seconds when editor is empty
  useEffect(() => {
    if (!isEditorEmpty) return;

    const interval = setInterval(() => {
      setPlaceholderIndex((prev) => (prev + 1) % PLACEHOLDER_MESSAGES.length);
    }, PLACEHOLDER_ROTATION_MS);

    return () => clearInterval(interval);
  }, [isEditorEmpty]);

  // Save cursor position whenever selection changes
  // This allows restoring position when editor remounts (e.g., after tab switch)
  // Also persists to localStorage (throttled) for cross-session restoration
  const saveCursorPosition = useEffectEvent(() => {
    // Ignore selection events from stale handlers during DOM reflow
    // The activeNoteIdRef is updated synchronously during render, before effects cleanup
    if (noteId !== activeNoteIdRef.current) return;

    if (editor && noteId && !editor.isDestroyed) {
      try {
        const { from, to } = editor.state.selection;
        // Always update in-memory cache (fast)
        cursorPositionCache.set(noteId, { from, to });

        // Capture noteId and cursor NOW at selection time
        // This prevents saving wrong data if note switches before timer fires
        pendingCursorSaveRef.current = {
          noteId,
          cursor: { from, to },
        };

        // Throttled persist to localStorage (slower but cross-session)
        if (!throttledPersistRef.current) {
          throttledPersistRef.current = createThrottledSave(() => {
            // Read from ref (captured at selection time) instead of closure
            const pending = pendingCursorSaveRef.current;
            if (pending) {
              persistCursorPosition(pending.noteId, pending.cursor);
            }
          }, CURSOR_SAVE_THROTTLE_MS);
        }
        throttledPersistRef.current.save();
      } catch {
        // Ignore errors if editor state is not accessible
      }
    }
  });

  // Set up selection change listener to continuously save cursor position
  useEffect(() => {
    if (!editor || !noteId || selectionListenerSetupRef.current) return;

    selectionListenerSetupRef.current = true;
    editor.on('selectionUpdate', saveCursorPosition);

    return () => {
      editor.off('selectionUpdate', saveCursorPosition);
      selectionListenerSetupRef.current = false;
    };
  }, [editor, noteId]);

  // Notify parent when editor is ready
  useEffect(() => {
    if (editor && onEditorReady) {
      onEditorReady(editor);
    }
  }, [editor, onEditorReady]);

  // Update content only when switching to a different note
  // Compare with previous noteId to avoid resetting on re-renders or real-time updates
  useEffect(() => {
    if (editor && noteId && prevNoteIdRef.current !== noteId) {
      // Flush any pending cursor save for the previous note
      flushPendingCursorSave();

      // Load the new note without emitting an update, then replace the ProseMirror
      // state so undo/redo history from the previous note cannot bleed into this one.
      replaceContentWithFreshHistory(editor, content);
      // Clear initial focus flag for previous note so it will focus at end when reopened
      if (prevNoteIdRef.current) {
        initialFocusApplied.delete(prevNoteIdRef.current);
        // Don't clear cursor position cache - keep it for when user returns
      }
      // Reset throttled persist and pending data for new note
      throttledPersistRef.current = null;
      pendingCursorSaveRef.current = null;
    }
    prevNoteIdRef.current = noteId;
  // content and flushPendingCursorSave included for exhaustive-deps; the prevNoteIdRef
  // guard ensures setContent only fires on actual note switches, not on content changes.
  }, [noteId, editor, content, flushPendingCursorSave]);

  // Flush any pending cursor save on unmount
  useEffect(() => {
    return flushPendingCursorSave;
  }, [flushPendingCursorSave]);

  // Restore cursor position or focus at end for new notes
  useEffect(() => {
    if (!editor || !noteId || !autoFocus) return;

    // Get position from memory (fast) or localStorage (cross-session)
    const savedPosition = getCursorPosition(noteId);
    const hasHadInitialFocus = initialFocusApplied.has(noteId);

    // Use requestAnimationFrame to ensure editor view is ready
    requestAnimationFrame(() => {
      if (!editor || editor.isDestroyed) return;
      // Never take focus from the title, a dialog or another field. This also
      // covers a remount while the writer is typing in the title.
      if (focusIsElsewhere(editor.view.dom)) return;

      try {
        if (savedPosition) {
          // Restore saved cursor position
          const docLength = editor.state.doc.content.size;
          // Ensure position is valid within document bounds
          const safeFrom = Math.min(savedPosition.from, docLength);
          const safeTo = Math.min(savedPosition.to, docLength);
          editor.commands.setTextSelection({ from: safeFrom, to: safeTo });
          editor.commands.focus();
        } else if (!hasHadInitialFocus) {
          // First time opening this note - focus at end
          initialFocusApplied.add(noteId);
          editor.commands.focus('end');
        }
        // If hasHadInitialFocus but no saved position, do nothing - let user click to focus
      } catch {
        // Fallback: just focus without position if something goes wrong
        try {
          editor.commands.focus();
        } catch {
          // Editor not ready, ignore
        }
      }
    });
  }, [editor, autoFocus, noteId]);

  if (!editor) {
    return null;
  }

  return (
    <div className="rich-text-editor" data-testid="rich-text-editor" style={{ position: 'relative' }}>
      <EditorContent editor={editor} />
      {/* Animated placeholder overlay */}
      {isEditorEmpty && (
        <div
          className="animated-placeholder"
          aria-hidden="true"
          style={{
            position: 'absolute',
            top: 0,
            left: 0,
            pointerEvents: 'none',
            fontFamily: 'var(--font-display)',
            fontSize: '1.4rem',
            fontWeight: 400,
            fontStyle: 'italic',
            // Full strength: the placeholder token already reads 4.5:1 in both themes.
            color: 'var(--color-text-placeholder)',
          }}
        >
          {PLACEHOLDER_MESSAGES[placeholderIndex]}
        </div>
      )}
    </div>
  );
}
