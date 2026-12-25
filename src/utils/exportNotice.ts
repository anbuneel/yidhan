import toast from 'react-hot-toast';

/** What the reader should know about an export just saved. An empty message shows nothing. */
export function showExportNotice(message: string): void {
  if (message) toast(message, { duration: 6000, icon: '\u26A0\uFE0F' });
}
