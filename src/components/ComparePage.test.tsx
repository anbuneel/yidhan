import { describe, expect, it, vi } from 'vitest';
import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { COMPARISON_FEATURES, YIDHAN } from '../data/comparison';
import { OTHER_APPS } from '../data/comparisonApps';
import { ComparePage } from './ComparePage';

const props = { theme: 'light' as const, onThemeToggle: () => undefined, onSignIn: () => undefined };
const texts = (selector: string) => [...screen.getByRole('table').querySelectorAll(selector)].map((el) => el.textContent);

describe('ComparePage', () => {
  it('shows every feature against every app, Yidhan first', () => {
    render(<ComparePage {...props} />);
    const others = OTHER_APPS.map((app) => app.name).sort((a, b) => a.localeCompare(b, 'en'));
    expect(texts('thead th')).toEqual(['Feature', 'Yidhan', ...others]);
    expect(texts('tbody th')).toEqual(COMPARISON_FEATURES.map((feature) => feature.label));
    const words = { yes: 'Yes', partly: 'Partly', no: 'No', unknown: 'Not confirmed' };
    expect(texts('tbody td:nth-child(2)')).toEqual(
      COMPARISON_FEATURES.map(({ id }) => words[YIDHAN.cells[id].answer])
    );
  });

  it('gives the note and source behind an answer', () => {
    render(<ComparePage {...props} />);
    const { note, source } = YIDHAN.cells.e2ee;
    expect(screen.getByText(note!, { exact: false })).toBeInTheDocument();
    expect(screen.getByLabelText('Source for Yidhan, End-to-end encrypted')).toHaveAttribute('href', source);
  });

  it('opens Support in the app from the correction link', async () => {
    const onSupportClick = vi.fn();
    render(<ComparePage {...props} onSupportClick={onSupportClick} />);
    await userEvent.click(screen.getByText('tell us'));
    expect(onSupportClick).toHaveBeenCalledOnce();
  });
});
