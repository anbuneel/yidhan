import type { Editor } from '@tiptap/core';

/** The schemes the link popover stores and offers to open. */
const LINK_PROTOCOLS = ['https:', 'http:', 'mailto:', 'tel:'];

/** What the popover says when it refuses an address. The iOS editor shows the same words. */
export const LINK_ADDRESS_ERROR = 'Enter a full web address, email link, or phone link.';

/**
 * The address the link popover stores for what the writer typed, or null when it refuses
 * it. The parsed address is stored, not the raw input, so the value that was vetted is
 * the value that lands in the note. The iOS editor replays these rules
 * (`LinkAddress.swift`), checked against vectors in the note HTML corpus.
 */
export function parseLinkAddress(input: string): string | null {
  try {
    const url = new URL(input.trim());
    return LINK_PROTOCOLS.includes(url.protocol) ? url.href : null;
  } catch {
    return null;
  }
}

export interface LinkSelection {
  from: number;
  to: number;
}

/**
 * Save link: with no selection and no link at the caret, the address goes in as linked
 * text. Otherwise the selection, widened to the whole link it starts in, takes the address.
 */
export function applyLink(editor: Editor, selection: LinkSelection, hadLink: boolean, address: string): void {
  const chain = editor.chain().focus().setTextSelection(selection);
  if (selection.from === selection.to && !hadLink) {
    chain.insertContent({ type: 'text', text: address, marks: [{ type: 'link', attrs: { href: address } }] }).run();
  } else {
    chain.extendMarkRange('link').setLink({ href: address }).run();
  }
}

/** Remove link: the whole link the selection starts in loses its link mark. */
export function removeLink(editor: Editor, selection: LinkSelection): void {
  editor.chain().focus().setTextSelection(selection).extendMarkRange('link').unsetLink().run();
}
