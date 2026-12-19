import { useRef, useState, useEffect, useCallback, useLayoutEffect, type CSSProperties } from 'react';
import type { Tag } from '../types';
import { TagPill } from './TagPill';
import { AllNotesPill, AddTagPill } from './TagFilterPills';

interface TagFilterBarProps {
  tags: Tag[];
  selectedTagIds: string[];
  onTagToggle: (tagId: string) => void;
  onClearFilter: () => void;
  onAddTag: () => void;
  onEditTag: (tag: Tag) => void;
}

/** Rows the bar shows before it collapses, on every width (issue #27). */
export const COLLAPSED_ROWS = 2;

/**
 * Out of the row, out of sight, out of the tab order and the accessibility tree, but
 * still laid out, so its width can be measured. Absolute children take no part in
 * flex wrapping.
 */
const OUT_OF_ROW: CSSProperties = {
  position: 'absolute',
  top: 0,
  left: 0,
  visibility: 'hidden',
  pointerEvents: 'none',
};

/** Sub-pixel widths can round either way; a row that fits by less is treated as full. */
const FIT_TOLERANCE_PX = 0.5;

/** Rows that items of these widths take when they wrap, as `flex-wrap` places them. */
export function countRows(widths: number[], gap: number, available: number): number {
  let rows = 1;
  let x = -1;
  for (const width of widths) {
    if (x < 0) {
      x = width;
    } else if (x + gap + width > available - FIT_TOLERANCE_PX) {
      rows += 1;
      x = width;
    } else {
      x += gap + width;
    }
  }
  return rows;
}

function outerWidth(el: HTMLElement): number {
  const style = getComputedStyle(el);
  return el.getBoundingClientRect().width + (parseFloat(style.marginLeft) || 0) + (parseFloat(style.marginRight) || 0);
}

export function TagFilterBar({
  tags,
  selectedTagIds,
  onTagToggle,
  onClearFilter,
  onAddTag,
  onEditTag,
}: TagFilterBarProps) {
  const isAllNotesActive = selectedTagIds.length === 0;
  const contentRef = useRef<HTMLDivElement>(null);
  const [isExpanded, setIsExpanded] = useState(false);
  // How many tags, in order, fit in the collapsed rows beside "All notes", "+ Tag" and
  // the "+N" control. null until measured, and when nothing can be measured: then
  // every tag shows.
  const [fitCount, setFitCount] = useState<number | null>(null);

  // The collapse is computed, not clipped. A clip at a fixed height hid the "+N"
  // control itself, because it is the last item in the wrapping row, and it cut a row
  // in half once rows changed height. Tags left in a clipped box also kept keyboard
  // focus. Measuring each item and placing them as flex-wrap does avoids all three,
  // and the control always ends the last visible row.
  const measure = useCallback(() => {
    const content = contentRef.current;
    if (!content) return;
    const items = Array.from(content.children) as HTMLElement[];
    // "All notes", each tag, "+ Tag", the control.
    if (items.length !== tags.length + 3) return;

    const style = getComputedStyle(content);
    const available =
      content.clientWidth - (parseFloat(style.paddingLeft) || 0) - (parseFloat(style.paddingRight) || 0);
    if (available <= 0) {
      setFitCount(null);
      return;
    }
    const gap = parseFloat(style.columnGap) || 0;
    const widths = items.map(outerWidth);
    const allWidth = widths[0];
    const tagWidths = widths.slice(1, tags.length + 1);
    const addWidth = widths[tags.length + 1];
    const controlWidth = widths[tags.length + 2];
    const fits = (row: number[]) => countRows(row, gap, available) <= COLLAPSED_ROWS;

    if (fits([allWidth, ...tagWidths, addWidth])) {
      setFitCount(tags.length);
      return;
    }
    // A selected tag always shows, so it takes room wherever it falls in the order.
    const selected = new Set(selectedTagIds);
    let count = tags.length - 1;
    for (; count > 0; count--) {
      const shown = tagWidths.filter((_, i) => i < count || selected.has(tags[i].id));
      if (fits([allWidth, ...shown, addWidth, controlWidth])) break;
    }
    setFitCount(count);
  }, [tags, selectedTagIds]);

  useLayoutEffect(() => {
    measure();
  }, [measure, isExpanded]);

  // Widths change with the window, a font arriving, a rename, or the edit control
  // opening beside a selected tag on a phone.
  useEffect(() => {
    const content = contentRef.current;
    if (!content) return;
    let cancelled = false;
    const observer = typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(() => measure());
    if (observer) {
      observer.observe(content);
      for (const child of Array.from(content.children)) observer.observe(child);
    }
    void document.fonts?.ready.then(() => {
      if (!cancelled) measure();
    });
    return () => {
      cancelled = true;
      observer?.disconnect();
    };
  }, [measure]);

  const selected = new Set(selectedTagIds);
  const pastFit = (index: number, tag: Tag) =>
    fitCount !== null && index >= fitCount && !selected.has(tag.id);
  const hiddenCount = tags.filter((tag, i) => pastFit(i, tag)).length;
  // The control stays in the row in both states, so focus stays on it when pressed.
  // It leaves the row only when collapsing would hide nothing.
  const showControl = hiddenCount > 0;
  const isCollapsed = showControl && !isExpanded;

  return (
    <div
      className="relative z-20"
      style={{ background: 'var(--page-background)' }}
    >
      <div
        ref={contentRef}
        className="
          relative
          px-4 sm:px-12
          py-2 sm:py-3
          flex flex-wrap
          items-center
          gap-x-3 sm:gap-x-2 gap-y-1
        "
      >
        {/* All notes */}
        <AllNotesPill
          isActive={isAllNotesActive}
          onClick={onClearFilter}
        />

        {/* Tags. Collapsed, those past the rows leave it; a selected one stays. */}
        {tags.map((tag, index) => {
          const hidden = isCollapsed && pastFit(index, tag);
          return (
            <div
              key={tag.id}
              className="flex shrink-0"
              style={hidden ? OUT_OF_ROW : undefined}
              inert={hidden}
              data-collapsed-tag={hidden ? '' : undefined}
            >
              <TagPill
                tag={tag}
                isActive={selected.has(tag.id)}
                onClick={() => onTagToggle(tag.id)}
                onEdit={() => onEditTag(tag)}
              />
            </div>
          );
        })}

        {/* Add tag button */}
        <AddTagPill onClick={onAddTag} />

        {/* Show more, or collapse */}
        <button type="button"
          onClick={() => setIsExpanded((expanded) => !expanded)}
          className="
            min-h-11 sm:min-h-9 min-w-11
            px-1
            flex items-center justify-center gap-1
            text-xs sm:text-sm
            shrink-0
            rounded-sm
            transition-colors duration-150
            focus-ring
            hover:text-[var(--color-accent-text)]
          "
          style={{
            fontFamily: 'var(--font-body)',
            color: 'var(--color-text-tertiary)',
            ...(showControl ? {} : OUT_OF_ROW),
          }}
          inert={!showControl}
          data-tag-bar-control=""
          aria-expanded={isExpanded}
          aria-label={isExpanded ? 'Collapse tags' : `Show ${hiddenCount} more tags`}
        >
          {!isExpanded && <span aria-hidden="true">+{hiddenCount}</span>}
          <svg className="size-3" fill="none" stroke="currentColor" viewBox="0 0 24 24" aria-hidden="true">
            <path
              strokeLinecap="round"
              strokeLinejoin="round"
              strokeWidth={1.5}
              d={isExpanded ? 'M5 15l7-7 7 7' : 'M19 9l-7 7-7-7'}
            />
          </svg>
        </button>
      </div>
    </div>
  );
}
