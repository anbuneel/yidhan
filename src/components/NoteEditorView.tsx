import { Suspense, type ComponentType, type ReactNode } from 'react';
import type { Note, NoteDeleteHandler, Tag, Theme } from '../types';
import type { OpenDraftState } from '../hooks/useReleasedDraft';
import type { DerivedKeys } from '../lib/encryption';
import { ErrorBoundary } from './ErrorBoundary';
import { LoadingFallback } from './LoadingFallback';
import { lazyWithRetry } from '../utils/lazyWithRetry';
import { loadEditorComponent } from '../utils/editorLoader';

const LazyEditor = lazyWithRetry(loadEditorComponent);

export interface NoteEditorViewProps {
  note: Note;
  tags: Tag[];
  userId: string;
  theme: Theme;
  onBack: () => void;
  onRequestSearch: () => void;
  /** Start a new note (item 44); the editor saves this one first. */
  onNewNote?: () => void;
  onUpdate: (note: Note) => Promise<void>;
  onDelete: NoteDeleteHandler;
  onToggleTag: (noteId: string, tagId: string) => void;
  onCreateTag: () => void;
  onThemeToggle: () => void;
  onSettingsClick: () => void;
  /** The note was released on another device while this screen held unsaved words. */
  releasedElsewhere?: boolean;
  /** The released draft was kept as this new note. */
  onKeptReleasedDraft?: (note: Note) => void;
  /** The writer's words that "Load changes" replaced were kept as this new note. */
  onKeptReplacedDraft?: (note: Note) => void;
  /** Vault keys, for writing a released draft into a new note. */
  vaultKeys?: DerivedKeys | null;
  /** The writer chose to let the words of a released note go. */
  onLetGoReleasedDraft?: () => void;
  /** Reports whether the editor holds words the stored note does not. */
  onDraftStateChange?: (state: OpenDraftState | null) => void;
  /**
   * The already-resolved editor chunk, when there is one. Rendering it directly skips
   * the Suspense boundary, so opening a warmed note shows no loading screen.
   */
  loadedEditor: ComponentType<React.ComponentProps<typeof LazyEditor>> | null;
  /** Optional status banner above the editor (e.g. client update notice). */
  banner?: ReactNode;
  /** Modals that belong to this screen. */
  modals?: ReactNode;
}

export function NoteEditorView({ loadedEditor, banner, modals, ...editorProps }: NoteEditorViewProps) {
  const Editor = loadedEditor;
  const props = { ...editorProps, noteSyncStatus: editorProps.note.syncStatus };
  // One Editor per note (issue #288): a switch unmounts the old one, which saves its
  // own words under its own id, and mounts a fresh one. Never drop this key.
  const key = editorProps.note.id;

  return (
    <>
      <a href="#main-content" className="skip-to-content">
        Skip to content
      </a>
      {banner}
      <ErrorBoundary>
        {Editor ? (
          <Editor key={key} {...props} />
        ) : (
          <Suspense fallback={<LoadingFallback message="Loading editor..." />}>
            <LazyEditor key={key} {...props} />
          </Suspense>
        )}
      </ErrorBoundary>
      {modals}
    </>
  );
}
