import { Component, type ReactNode } from 'react';

interface SafeNoticeBoundaryProps {
  children: ReactNode;
  fallback: ReactNode;
}

/**
 * Local non-reloading error boundary for lazy update and sign-out notices.
 *
 * A deploy can invalidate lazy chunk URLs on an already-open tab. Letting that
 * rejection reach the root ErrorBoundary would trigger an automatic reload and
 * discard held in-memory drafts. This catches the failure locally and renders a
 * minimal fallback that keeps the editor and held saves mounted.
 */
export class SafeNoticeBoundary extends Component<SafeNoticeBoundaryProps, { failed: boolean }> {
  state = { failed: false };

  static getDerivedStateFromError(): { failed: boolean } {
    return { failed: true };
  }

  render() {
    return this.state.failed ? this.props.fallback : this.props.children;
  }
}
