import { useState } from 'react';
import { loadSmartTypographyPreference, setSmartTypographyPreference } from '../editor/smartTypographyPreference';
import { TEXT_SIZE_LABELS, TEXT_SIZES, loadTextSize, setTextSize, type TextSize } from '../editor/textSize';
import { EDITOR_WIDTH_LABELS, EDITOR_WIDTHS, loadEditorWidth, setEditorWidth, type EditorWidth } from '../editor/editorWidth';
import { WRITING_FONT_LABELS, WRITING_FONTS, loadWritingFont, setWritingFont, type WritingFont } from '../editor/writingFont';

interface OptionGroupProps<T extends string> {
  id: string;
  heading: string;
  hint: string;
  options: readonly T[];
  labels: Record<T, string>;
  value: T;
  onChoose: (option: T) => void;
}

/** A row of radio buttons under a heading, with a rule below. */
function OptionGroup<T extends string>({ id, heading, hint, options, labels, value, onChoose }: OptionGroupProps<T>) {
  return (
    <div className="mb-6 pb-5" style={{ borderBottom: '1px solid var(--glass-border)' }}>
      <h3 id={id} className="text-sm font-medium mb-1" style={{ color: 'var(--color-text-primary)' }}>
        {heading}
      </h3>
      <p className="text-xs mb-3" style={{ color: 'var(--color-text-tertiary)' }}>
        {hint}
      </p>
      <div role="radiogroup" aria-labelledby={id} className="flex flex-wrap gap-1">
        {options.map((option) => {
          const selected = option === value;
          return (
            <button
              key={option}
              type="button"
              role="radio"
              aria-checked={selected}
              onClick={() => onChoose(option)}
              className="min-h-11 px-4 py-2 text-sm font-medium rounded-[var(--radius-button)] transition-colors duration-200 touch-press-light focus-ring"
              style={{
                color: selected ? 'var(--color-accent-text)' : 'var(--color-text-secondary)',
                background: selected ? 'var(--color-accent-glow)' : 'transparent',
                border: '1px solid var(--glass-border)',
              }}
            >
              {labels[option]}
            </button>
          );
        })}
      </div>
    </div>
  );
}

/** Settings → Editor: writing font, text size, page width and smart typography. All are saved on this device. */
export function EditorSettings() {
  const [writingFont, setWritingFontState] = useState<WritingFont>(loadWritingFont);
  const [textSize, setTextSizeState] = useState<TextSize>(loadTextSize);
  const [editorWidth, setEditorWidthState] = useState<EditorWidth>(loadEditorWidth);
  const [smartTypography, setSmartTypographyState] = useState(loadSmartTypographyPreference);

  const chooseTextSize = (size: TextSize) => {
    setTextSize(size);
    setTextSizeState(size);
  };

  const chooseEditorWidth = (width: EditorWidth) => {
    setEditorWidth(width);
    setEditorWidthState(width);
  };

  const chooseWritingFont = (font: WritingFont) => {
    setWritingFont(font);
    setWritingFontState(font);
  };

  const toggleSmartTypography = () => {
    const next = !smartTypography;
    setSmartTypographyPreference(next);
    setSmartTypographyState(next);
  };

  return (
    <div style={{ fontFamily: 'var(--font-body)' }}>
      <p className="text-sm mb-5" style={{ color: 'var(--color-text-secondary)' }}>
        These settings apply on this device.
      </p>

      <OptionGroup
        id="settings-writing-font"
        heading="Writing font"
        hint="For the words of a note."
        options={WRITING_FONTS}
        labels={WRITING_FONT_LABELS}
        value={writingFont}
        onChoose={chooseWritingFont}
      />

      <OptionGroup
        id="settings-text-size"
        heading="Text size"
        hint="For the editor and note cards."
        options={TEXT_SIZES}
        labels={TEXT_SIZE_LABELS}
        value={textSize}
        onChoose={chooseTextSize}
      />

      <OptionGroup
        id="settings-editor-width"
        heading="Page width"
        hint="How wide the editor page can grow on a large screen. Phones are the same either way."
        options={EDITOR_WIDTHS}
        labels={EDITOR_WIDTH_LABELS}
        value={editorWidth}
        onChoose={chooseEditorWidth}
      />

      <button
        type="button"
        className="flex w-full items-center justify-between text-left cursor-pointer focus-ring"
        role="switch"
        aria-checked={smartTypography}
        aria-label="Smart typography"
        onClick={toggleSmartTypography}
        style={{ color: 'var(--color-text-primary)' }}
      >
        <div>
          <span className="block text-sm">Smart typography</span>
          <span className="block text-xs mt-1" style={{ color: 'var(--color-text-tertiary)' }}>
            Curly quotes, dashes and ellipses as you type.
          </span>
        </div>
        <span
          className="relative w-12 h-6 rounded-full transition-colors duration-200 cursor-pointer shrink-0 ml-4"
          style={{ background: smartTypography ? 'var(--color-accent)' : 'var(--color-bg-tertiary)' }}
          aria-hidden="true"
        >
          <span
            className="absolute top-0.5 size-5 rounded-full shadow-[var(--shadow-sm)] transition-transform duration-200"
            style={{
              background: 'var(--color-text-primary)',
              transform: smartTypography ? 'translateX(26px)' : 'translateX(2px)',
            }}
          />
        </span>
      </button>
    </div>
  );
}
