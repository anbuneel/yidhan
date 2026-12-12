import {
  CHAPTER_BASIS_LABELS,
  CHAPTER_BASIS_VALUES,
  NOTE_SORT_LABELS,
  NOTE_SORT_VALUES,
  type ChapterArrangement,
  type ChapterBasis,
  type NoteSortKey,
} from '../utils/temporalGrouping';
import { LIBRARY_VIEW_LABELS, LIBRARY_VIEW_VALUES, type LibraryView } from '../utils/libraryView';

interface ArrangeGroupProps<T extends string> {
  /** Visible label, kept to two words so the row stays quiet */
  label: string;
  /**
   * Spoken label for the group, which the visible one is too terse to serve as, and the
   * prefix each option is announced with. Both groups offer an "Edited" and a "Written",
   * so the option text alone would name two different buttons the same thing.
   */
  description: string;
  values: readonly T[];
  labels: Record<T, string>;
  active: T;
  onChange: (value: T) => void;
}

function ArrangeGroup<T extends string>({
  label,
  description,
  values,
  labels,
  active,
  onChange,
}: ArrangeGroupProps<T>) {
  return (
    <div role="group" aria-label={description} className="flex items-center gap-1">
      <span
        className="text-xs mr-1"
        style={{ fontFamily: 'var(--font-body)', color: 'var(--color-text-tertiary)' }}
      >
        {label}
      </span>
      {values.map((value) => {
        const isActive = value === active;
        return (
          <button
            key={value}
            type="button"
            onClick={() => onChange(value)}
            aria-label={`${description} ${labels[value].toLowerCase()}`}
            aria-pressed={isActive}
            className="
              px-1.5 py-1.5
              text-[13px] font-medium
              underline-offset-[6px] decoration-1
              transition-colors duration-200
              focus-ring
              rounded-sm
              shrink-0
              touch-press
            "
            style={{
              fontFamily: 'var(--font-body)',
              // Plain text, like the tag filter: the active option is underlined, not
              // filled or outlined.
              color: isActive ? 'var(--color-accent-text)' : 'var(--color-text-tertiary)',
              textDecorationLine: isActive ? 'underline' : 'none',
            }}
          >
            {labels[value]}
          </button>
        );
      })}
    </div>
  );
}

export interface LibraryArrangeBarProps {
  arrangement: ChapterArrangement;
  /** Supply both to offer "Chapters by" and "Notes by". */
  onBasisChange?: (basis: ChapterBasis) => void;
  onSortChange?: (sort: NoteSortKey) => void;
  view?: LibraryView;
  /** Supply to offer "View": cards or list. */
  onViewChange?: (view: LibraryView) => void;
}

/**
 * The reader's choice of how the library is arranged: which timestamp decides a
 * chapter, how notes are ordered inside one, and whether they show as cards or as a
 * list. Each group shows only when its handlers are supplied.
 *
 * It scrolls away with the notes rather than following the reader down the page — a
 * setting consulted rarely does not need to be permanently in view.
 */
export function LibraryArrangeBar({
  arrangement,
  onBasisChange,
  onSortChange,
  view = 'cards',
  onViewChange,
}: LibraryArrangeBarProps) {
  return (
    <div className="px-4 md:px-12 pb-3 flex flex-wrap items-center justify-end gap-x-5 gap-y-2">
      {onBasisChange && onSortChange && (
        <>
          <ArrangeGroup
            label="Chapters by"
            description="Group chapters by"
            values={CHAPTER_BASIS_VALUES}
            labels={CHAPTER_BASIS_LABELS}
            active={arrangement.basis}
            onChange={onBasisChange}
          />
          <ArrangeGroup
            label="Notes by"
            description="Order notes by"
            values={NOTE_SORT_VALUES}
            labels={NOTE_SORT_LABELS}
            active={arrangement.sort}
            onChange={onSortChange}
          />
        </>
      )}
      {onViewChange && (
        <ArrangeGroup
          label="View"
          description="Show notes as"
          values={LIBRARY_VIEW_VALUES}
          labels={LIBRARY_VIEW_LABELS}
          active={view}
          onChange={onViewChange}
        />
      )}
    </div>
  );
}
