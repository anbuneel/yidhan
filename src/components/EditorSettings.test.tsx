import { Editor } from '@tiptap/core';
import StarterKit from '@tiptap/starter-kit';
import { fireEvent, render, screen, within } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { SmartTypography } from '../editor/SmartTypography';
import { applyStoredTextSize, loadTextSize } from '../editor/textSize';
import { applyStoredEditorWidth, loadEditorWidth } from '../editor/editorWidth';
import { applyStoredWritingFont, loadWritingFont } from '../editor/writingFont';
import { EditorSettings } from './EditorSettings';

beforeEach(() => {
  localStorage.clear();
  delete document.documentElement.dataset.textSize;
  delete document.documentElement.dataset.editorWidth;
  delete document.documentElement.dataset.writingFont;
});

afterEach(() => {
  delete document.documentElement.dataset.textSize;
  delete document.documentElement.dataset.editorWidth;
  delete document.documentElement.dataset.writingFont;
});

const sizes = () => within(screen.getByRole('radiogroup', { name: 'Text size' }));
const widths = () => within(screen.getByRole('radiogroup', { name: 'Page width' }));

describe('EditorSettings', () => {
  it('starts at the default size with no attribute on <html>', () => {
    render(<EditorSettings />);
    expect(sizes().getByRole('radio', { name: 'Default' })).toHaveAttribute('aria-checked', 'true');
    expect(document.documentElement.dataset.textSize).toBeUndefined();
  });

  it('applies a chosen size at once and restores it after a reload', () => {
    render(<EditorSettings />);
    fireEvent.click(sizes().getByRole('radio', { name: 'Large' }));
    expect(sizes().getByRole('radio', { name: 'Large' })).toHaveAttribute('aria-checked', 'true');
    expect(document.documentElement.dataset.textSize).toBe('large');

    // A reload: the attribute is gone until startup applies the stored choice.
    delete document.documentElement.dataset.textSize;
    applyStoredTextSize();
    expect(document.documentElement.dataset.textSize).toBe('large');

    fireEvent.click(sizes().getByRole('radio', { name: 'Default' }));
    expect(document.documentElement.dataset.textSize).toBeUndefined();
    expect(loadTextSize()).toBe('default');
  });

  it('ignores a stored value that is not one of the three sizes', () => {
    localStorage.setItem('yidhan:editor:text-size', 'huge');
    applyStoredTextSize();
    expect(document.documentElement.dataset.textSize).toBeUndefined();
    expect(loadTextSize()).toBe('default');
  });

  it('starts at the default page width with no attribute on <html>', () => {
    render(<EditorSettings />);
    expect(widths().getByRole('radio', { name: 'Default' })).toHaveAttribute('aria-checked', 'true');
    expect(widths().getAllByRole('radio')).toHaveLength(2);
    expect(document.documentElement.dataset.editorWidth).toBeUndefined();
  });

  it('applies a wide page at once, restores it after a reload, and leaves text size alone', () => {
    render(<EditorSettings />);
    fireEvent.click(widths().getByRole('radio', { name: 'Wide' }));
    expect(widths().getByRole('radio', { name: 'Wide' })).toHaveAttribute('aria-checked', 'true');
    expect(document.documentElement.dataset.editorWidth).toBe('wide');
    expect(document.documentElement.dataset.textSize).toBeUndefined();
    expect(sizes().getByRole('radio', { name: 'Default' })).toHaveAttribute('aria-checked', 'true');

    delete document.documentElement.dataset.editorWidth;
  delete document.documentElement.dataset.writingFont;
    applyStoredEditorWidth();
    expect(document.documentElement.dataset.editorWidth).toBe('wide');

    fireEvent.click(widths().getByRole('radio', { name: 'Default' }));
    expect(document.documentElement.dataset.editorWidth).toBeUndefined();
    expect(loadEditorWidth()).toBe('default');
  });

  it('ignores a stored page width that is not one of the choices', () => {
    localStorage.setItem('yidhan:editor:width', 'full');
    applyStoredEditorWidth();
    expect(document.documentElement.dataset.editorWidth).toBeUndefined();
    expect(loadEditorWidth()).toBe('default');
  });

  it('still applies a page width for this visit when storage throws', () => {
    const original = Storage.prototype.setItem;
    Storage.prototype.setItem = () => { throw new Error('blocked'); };
    try {
      render(<EditorSettings />);
      fireEvent.click(widths().getByRole('radio', { name: 'Wide' }));
      expect(document.documentElement.dataset.editorWidth).toBe('wide');
    } finally {
      Storage.prototype.setItem = original;
    }
  });

  it('turns smart typography off in an editor that is already open', () => {
    const editor = new Editor({ extensions: [StarterKit, SmartTypography], content: '<p></p>' });
    try {
      render(<EditorSettings />);
      const toggle = screen.getByRole('switch', { name: 'Smart typography' });
      expect(toggle).toHaveAttribute('aria-checked', 'true');

      fireEvent.click(toggle);
      expect(toggle).toHaveAttribute('aria-checked', 'false');
      expect(editor.storage.smartTypography.enabled).toBe(false);
      expect(localStorage.getItem('yidhan:editor:smart-typography')).toBe('false');

      fireEvent.click(toggle);
      expect(editor.storage.smartTypography.enabled).toBe(true);
    } finally {
      editor.destroy();
    }
  });

  it('stops following the setting once the editor is destroyed', () => {
    const editor = new Editor({ extensions: [StarterKit, SmartTypography], content: '<p></p>' });
    // Tiptap clears editor.storage on destroy, so keep the extension's own object.
    const storage = editor.storage.smartTypography;
    editor.destroy();
    render(<EditorSettings />);
    fireEvent.click(screen.getByRole('switch', { name: 'Smart typography' }));
    expect(storage.enabled).toBe(true);
  });

  it('applies a chosen writing font, restores it after a reload and ignores a bad value', () => {
    render(<EditorSettings />);
    const fonts = within(screen.getByRole('radiogroup', { name: 'Writing font' }));
    expect(fonts.getByRole('radio', { name: 'Piazzolla' })).toHaveAttribute('aria-checked', 'true');
    expect(document.documentElement.dataset.writingFont).toBeUndefined();

    fireEvent.click(fonts.getByRole('radio', { name: 'Courier Prime' }));
    expect(document.documentElement.dataset.writingFont).toBe('mono');
    delete document.documentElement.dataset.writingFont;
    applyStoredWritingFont();
    expect(document.documentElement.dataset.writingFont).toBe('mono');

    fireEvent.click(fonts.getByRole('radio', { name: 'Literata' }));
    expect(document.documentElement.dataset.writingFont).toBe('literata');

    localStorage.setItem('yidhan:editor:writing-font', 'comic');
    applyStoredWritingFont();
    expect(document.documentElement.dataset.writingFont).toBeUndefined();
    expect(loadWritingFont()).toBe('serif');
  });

  it('keeps a stored serif choice working: it is Piazzolla now, and sets no override', () => {
    // Saved while the option had its old name. The value never named the face.
    localStorage.setItem('yidhan:editor:writing-font', 'serif');
    document.documentElement.dataset.writingFont = 'mono';
    applyStoredWritingFont();
    expect(document.documentElement.dataset.writingFont).toBeUndefined();

    render(<EditorSettings />);
    const fonts = within(screen.getByRole('radiogroup', { name: 'Writing font' }));
    expect(fonts.getByRole('radio', { name: 'Piazzolla' })).toHaveAttribute('aria-checked', 'true');
    expect(fonts.getAllByRole('radio').map((radio) => radio.textContent)).toEqual(['Piazzolla', 'Literata', 'Courier Prime']);
  });
});
