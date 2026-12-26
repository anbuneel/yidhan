import type { ReactNode } from 'react';
import { Logo } from './Logo';

/** A full-screen stop with one thing to try: the layout of the two account notices. */
export function AccountNotice({ testId, title, action, onAction, isBusy, children, footer }: {
  testId: string;
  title: string;
  action: string;
  onAction: () => void;
  isBusy: boolean;
  children: ReactNode;
  footer: ReactNode;
}) {
  return (
    <div
      className="min-h-screen flex flex-col items-center justify-center px-6 text-center"
      style={{ background: 'var(--page-background)', fontFamily: 'var(--font-ui)' }}
      data-testid={testId}
    >
      <Logo className="mb-12 opacity-40" />

      <h1
        className="text-3xl md:text-4xl mb-4"
        style={{ fontFamily: 'var(--font-display)', color: 'var(--color-text-primary)', fontWeight: 400 }}
      >
        {title}
      </h1>

      <div className="mb-8 max-w-md space-y-3" style={{ color: 'var(--color-text-secondary)' }}>
        {children}
      </div>

      <button
        type="button"
        onClick={onAction}
        disabled={isBusy}
        className="focus-ring bg-transparent border-none text-base cursor-pointer underline underline-offset-4 disabled:cursor-default"
        style={{ fontFamily: 'var(--font-ui)', color: 'var(--color-accent-text)', opacity: isBusy ? 0.5 : 1 }}
      >
        {isBusy ? 'Checking…' : action}
      </button>

      <div className="mt-10 text-xs max-w-md" style={{ color: 'var(--color-text-tertiary)' }}>
        {footer}
      </div>
    </div>
  );
}
