/**
 * Save the notes as files, and tell the reader what they should know about them. Shared
 * by Settings and "Letting go". `useImport` loads this on the reader's click: a static
 * import would put it in the app shell.
 */
import toast from 'react-hot-toast';
import type { Note, Tag } from '../types';
import {
  describeOmittedNotes,
  describeSplitExport,
  downloadExportFiles,
  downloadMarkdownZip,
  exportNotesToJSONFiles,
  partitionExportableNotes,
} from './exportImport';

function showNotice(message: string): void {
  if (message) toast(message, { duration: 6000, icon: '\u26A0\uFE0F' });
}

/** An export that quietly omits notes is worse than one that says it did (item 41). */
export function reportExport(notes: Note[], fileCount: number): void {
  showNotice(describeOmittedNotes(partitionExportableNotes(notes).omittedCount));
  showNotice(describeSplitExport(fileCount));
}

/** Failing with no sign at all is the one outcome a backup must never have. */
async function save(kind: string, notes: Note[], write: () => Promise<number>): Promise<boolean> {
  try {
    reportExport(notes, await write());
    return true;
  } catch (error) {
    console.error(`${kind} export failed:`, error);
    toast.error(`Could not save the ${kind} export`);
    return false;
  }
}

/** `yidhan-backup-2026-09-07-142530.json` */
function backupFilename(now = new Date()): string {
  const date = now.toISOString().split('T')[0];
  const time = now.toTimeString().slice(0, 8).replace(/:/g, ''); // HHMMSS
  return `yidhan-backup-${date}-${time}.json`;
}

/** Resolves false when nothing was saved; the reader has been told. */
export function saveJSONExport(notes: Note[], tags: Tag[], filename = backupFilename()): Promise<boolean> {
  return save('JSON', notes, async () => {
    const files = exportNotesToJSONFiles(notes, tags);
    await downloadExportFiles(files, filename, 'application/json');
    return files.length;
  });
}

/** Resolves false when nothing was saved; the reader has been told. */
export function saveMarkdownExport(notes: Note[]): Promise<boolean> {
  return save('Markdown', notes, async () => {
    await downloadMarkdownZip(notes);
    return 1;
  });
}
