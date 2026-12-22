import { beforeEach, describe, expect, it, vi } from 'vitest';
import { render, screen, within } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import { OTHER_APPS } from '../data/comparisonApps';
import { ComparePage } from './ComparePage';

const props = { theme: 'light' as const, onThemeToggle: () => undefined, onSignIn: () => undefined };

const columns = () => screen.getAllByRole('columnheader').slice(1).map((th) => th.textContent);
const app = (name: string) => screen.getByRole('checkbox', { name: new RegExp(`^${name}`) });
const need = (name: string) =>
  within(screen.getByRole('region', { name: 'What do you need?' })).getByRole('checkbox', { name });
// Not by role: a row's name is all its text, and working that out for every row takes
// seconds on CI.
const row = (label: string) => screen.queryByText(label, { selector: 'th' });

describe('ComparePage', () => {
  beforeEach(() => window.history.replaceState({ yidhanHistoryKey: 7 }, '', '/compare'));

  it('opens with Yidhan beside four well-known apps, and leaves the address alone', () => {
    render(<ComparePage {...props} />);
    expect(columns()).toEqual(['Yidhan', 'Apple Notes', 'Google Keep', 'Notion', 'Obsidian']);
    expect(window.location.hash).toBe('');
  });

  it('adds and removes apps, Yidhan included', async () => {
    render(<ComparePage {...props} />);
    await userEvent.click(app('Bear'));
    await userEvent.click(app('Yidhan'));
    expect(columns()).toEqual(['Apple Notes', 'Bear', 'Google Keep', 'Notion', 'Obsidian']);
  });

  it('keeps the choice in the address without losing the router’s history state', async () => {
    render(<ComparePage {...props} />);
    await userEvent.click(need('Tables'));
    expect(window.location.hash).toContain('need=tables');
    expect(window.history.state).toEqual({ yidhanHistoryKey: 7 });
  });

  it('opens on the comparison in the address', () => {
    window.history.replaceState(null, '', '/compare#apps=notion,yidhan&need=e2ee');
    render(<ComparePage {...props} />);
    expect([...columns()].sort()).toEqual(['Notion', 'Yidhan']);
    expect(need('End-to-end encrypted')).toBeChecked();
  });

  it('moves Yidhan down when it does not meet a need', async () => {
    render(<ComparePage {...props} />);
    await userEvent.click(need('Images'));
    expect(columns().at(-1)).toBe('Yidhan');
  });

  it('can show only the marked rows', async () => {
    render(<ComparePage {...props} />);
    await userEvent.click(need('Tables'));
    await userEvent.click(screen.getByRole('checkbox', { name: 'Only what I marked' }));
    expect(row('Tables')).toBeInTheDocument();
    expect(row('Images')).not.toBeInTheDocument();
    // Unmarking the last need must not leave an empty table behind a hidden checkbox.
    await userEvent.click(need('Tables'));
    expect(row('Images')).toBeInTheDocument();
  });

  it('asks for an app when none is picked', async () => {
    window.history.replaceState(null, '', '/compare#apps=notion');
    render(<ComparePage {...props} />);
    await userEvent.click(app('Notion'));
    expect(screen.queryByRole('table')).not.toBeInTheDocument();
    expect(screen.getByText('Pick an app above to see it here.')).toBeInTheDocument();
  });

  it('shows every app when asked to, for readers without JavaScript', () => {
    render(<ComparePage {...props} showAllApps />);
    expect(columns()).toHaveLength(OTHER_APPS.length + 1);
  });

  it('opens Support in the app from the correction link', async () => {
    const onSupportClick = vi.fn();
    render(<ComparePage {...props} onSupportClick={onSupportClick} />);
    await userEvent.click(screen.getByRole('link', { name: 'tell us' }));
    expect(onSupportClick).toHaveBeenCalledOnce();
  });
});
