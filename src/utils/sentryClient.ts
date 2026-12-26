/**
 * Sentry's initialisation. Loaded only by `startMonitoring` in ./monitoring, with a
 * dynamic import after the window `load` event (item 61, step 2), so nothing here is
 * in the entry path. There is no Session Replay (shell-size plan D2) and no tracing
 * (A7).
 *
 * E2EE: every event and every breadcrumb passes through the scrubbers below before
 * it is sent, including the ones queued before init.
 */
import {
  addBreadcrumb,
  breadcrumbsIntegration,
  captureException,
  captureMessage,
  init,
  type Breadcrumb,
  type BrowserOptions,
  type ErrorEvent,
} from '@sentry/react';
import { scrubSensitiveData, scrubShareSecrets } from './sentryScrubber';
import type { Reporter } from './monitoring';

/** Strip note title/content, share tokens and URL fragments from an error report. */
export function scrubEvent(event: ErrorEvent): ErrorEvent {
  if (event.extra) {
    event.extra = scrubSensitiveData(event.extra) as Record<string, unknown>;
  }
  if (event.contexts) {
    event.contexts = scrubSensitiveData(event.contexts) as typeof event.contexts;
  }
  // URL fragments may hold share decryption keys; /s/<token> is a capability credential.
  if (event.request?.url) {
    event.request.url = scrubShareSecrets(event.request.url);
  }
  // Defence in depth: the same for exception values and stack frame filenames.
  event.exception?.values?.forEach((ex) => {
    if (ex.value) ex.value = scrubShareSecrets(ex.value);
    ex.stacktrace?.frames?.forEach((frame) => {
      if (frame.filename) frame.filename = scrubShareSecrets(frame.filename);
      if (frame.abs_path) frame.abs_path = scrubShareSecrets(frame.abs_path);
    });
  });
  if (event.breadcrumbs) {
    event.breadcrumbs = event.breadcrumbs
      .map(scrubBreadcrumb)
      .filter((breadcrumb): breadcrumb is Breadcrumb => breadcrumb !== null);
  }
  return event;
}

/**
 * Breadcrumbs that are never sent, whatever they hold. A `ui.click` message includes the
 * element's aria-label, which for a note card is its title or first line. A `console` one
 * holds whatever was logged, such as database error text that names a tag. Neither has a
 * key to match on, so the scrubbers cannot clean them.
 */
const DROPPED_BREADCRUMB_CATEGORY = /^(ui|console)(\.|$)/;

/** Drop a breadcrumb that can hold note text; strip note fields and share secrets from the rest. */
export function scrubBreadcrumb(breadcrumb: Breadcrumb): Breadcrumb | null {
  if (breadcrumb.category && DROPPED_BREADCRUMB_CATEGORY.test(breadcrumb.category)) return null;
  if (breadcrumb.message) breadcrumb.message = scrubShareSecrets(breadcrumb.message);
  if (breadcrumb.data) {
    breadcrumb.data = scrubSensitiveData(breadcrumb.data) as Record<string, unknown>;
  }
  return breadcrumb;
}

interface SentryConfig {
  dsn: string;
  environment: string;
}

export function sentryOptions({ dsn, environment }: SentryConfig): BrowserOptions {
  return {
    dsn,
    environment,
    // Errors only. No performance tracing (shell-size plan A7): no integration and no
    // tracesSampleRate, so no spans are made or sent. This list is added to Sentry's
    // defaults, so the breadcrumb recorder has to be named here to turn parts of it off.
    integrations: [breadcrumbsIntegration({ dom: false, console: false })],
    beforeSend: scrubEvent,
    beforeBreadcrumb: scrubBreadcrumb,
  };
}

export function startSentry(config: SentryConfig): Reporter {
  init(sentryOptions(config));
  return { captureException, captureMessage, addBreadcrumb };
}
