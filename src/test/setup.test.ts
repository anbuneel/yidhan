import { expect, it, vi } from 'vitest';
import { sanitizeHtml } from '../utils/sanitize';

// setup.ts drops the listeners jsdom adds to the window for a parsed document.

it('keeps every listener added outside a parse, whatever its name', () => {
  const heard = vi.fn();
  function _handleMouseEvent() {
    heard();
  }
  sanitizeHtml('<p>a</p>');
  expect(() => new DOMParser().parseFromString('<p>a</p>', 'not/a-type' as DOMParserSupportedType)).toThrow();

  window.addEventListener('click', _handleMouseEvent);
  document.body.click();
  window.removeEventListener('click', _handleMouseEvent);

  expect(heard).toHaveBeenCalledTimes(1);
});
