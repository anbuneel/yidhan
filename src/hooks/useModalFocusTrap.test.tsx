import { StrictMode, useState, type ReactNode } from 'react';
import { describe, it, expect, vi, afterEach } from 'vitest';
import { render, screen, fireEvent, cleanup } from '@testing-library/react';
import { useModalFocusTrap } from './useModalFocusTrap';

// fireEvent returns false when a handler called preventDefault.
const pressTab = (target: Element | Document = document.activeElement ?? document, shiftKey = false) =>
  fireEvent.keyDown(target, { key: 'Tab', shiftKey });
const pressEscape = (target: Element | Document = document.activeElement ?? document) =>
  fireEvent.keyDown(target, { key: 'Escape' });

function expectNothingInert() {
  expect(document.querySelector('[inert]')).toBeNull();
  expect(document.querySelector('[aria-hidden]')).toBeNull();
}

interface ModalProps {
  label: string;
  isOpen?: boolean;
  onClose?: () => void;
  children?: ReactNode;
}

// Uses the hook the way real modals do: hook first, then return null when closed.
function Modal({ label, isOpen = true, onClose, children }: ModalProps) {
  const dialogRef = useModalFocusTrap<HTMLDivElement>({ isOpen, onClose });
  if (!isOpen) return null;
  return (
    <div ref={dialogRef} role="dialog" aria-modal="true" aria-label={label}>
      {children}
    </div>
  );
}

// A page with an opener button and one other page control.
function Page({
  renderModal,
  showOpener = true,
}: {
  renderModal: (close: () => void) => ReactNode;
  showOpener?: boolean;
}) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <main>
        {showOpener && (
          <button type="button" onClick={() => setOpen(true)}>
            Open
          </button>
        )}
        <button type="button">Page control</button>
      </main>
      {open && renderModal(() => setOpen(false))}
    </>
  );
}

function openFrom(name: string) {
  const opener = screen.getByRole('button', { name });
  opener.focus();
  fireEvent.click(opener);
  return opener;
}

afterEach(() => {
  // Unmount first so the hook's module-level stack is empty for the next test.
  cleanup();
  document.body.innerHTML = '';
});

describe('useModalFocusTrap with nothing to focus inside', () => {
  it('focuses the dialog itself when it has no focusable child', () => {
    render(<Page renderModal={(close) => <Modal label="Empty" onClose={close}><p>Just text</p></Modal>} />);
    openFrom('Open');

    const dialog = screen.getByRole('dialog', { name: 'Empty' });
    expect(document.activeElement).toBe(dialog);
    expect(dialog).toHaveAttribute('tabindex', '-1');
  });

  it('keeps focus on the empty dialog on Tab and Shift+Tab', () => {
    render(<Page renderModal={(close) => <Modal label="Empty" onClose={close}><p>Just text</p></Modal>} />);
    openFrom('Open');
    const dialog = screen.getByRole('dialog', { name: 'Empty' });

    expect(pressTab(dialog)).toBe(false);
    expect(document.activeElement).toBe(dialog);
    expect(pressTab(dialog, true)).toBe(false);
    expect(document.activeElement).toBe(dialog);
  });

  it('treats a dialog whose only button is disabled as empty', () => {
    render(
      <Page
        renderModal={(close) => (
          <Modal label="Disabled only" onClose={close}>
            <button type="button" disabled>
              Cannot press
            </button>
          </Modal>
        )}
      />
    );
    openFrom('Open');
    const dialog = screen.getByRole('dialog', { name: 'Disabled only' });

    expect(document.activeElement).toBe(dialog);
    expect(pressTab(dialog)).toBe(false);
    expect(document.activeElement).toBe(dialog);
    expect(pressTab(dialog, true)).toBe(false);
    expect(document.activeElement).toBe(dialog);
  });
});

describe('useModalFocusTrap when the opener is gone', () => {
  function PageWithRemovableOpener() {
    const [open, setOpen] = useState(false);
    const [showOpener, setShowOpener] = useState(true);
    return (
      <>
        <main>
          {showOpener && (
            <button type="button" onClick={() => setOpen(true)}>
              Open
            </button>
          )}
          <button type="button">Page control</button>
        </main>
        {open && (
          <Modal label="Dialog" onClose={() => setOpen(false)}>
            <button type="button" onClick={() => setShowOpener(false)}>
              Remove opener
            </button>
          </Modal>
        )}
      </>
    );
  }

  it('closes without throwing and focuses the first page control', () => {
    render(<PageWithRemovableOpener />);
    const opener = openFrom('Open');
    fireEvent.click(screen.getByRole('button', { name: 'Remove opener' }));
    expect(opener.isConnected).toBe(false);

    expect(() => pressEscape()).not.toThrow();

    expect(screen.queryByRole('dialog')).toBeNull();
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Page control' }));
  });

  it('leaves no inert or aria-hidden behind after closing', () => {
    render(<PageWithRemovableOpener />);
    openFrom('Open');
    expect(document.querySelector('main')).toHaveAttribute('inert');
    expect(document.querySelector('main')).toHaveAttribute('aria-hidden', 'true');

    fireEvent.click(screen.getByRole('button', { name: 'Remove opener' }));
    pressEscape();

    expectNothingInert();
  });

  it('leaves focus on the body when nothing on the page can take it', () => {
    function Bare() {
      const [open, setOpen] = useState(true);
      return open ? (
        <Modal label="Dialog" onClose={() => setOpen(false)}>
          <button type="button">Inside</button>
        </Modal>
      ) : (
        <p>Nothing to focus</p>
      );
    }
    render(<Bare />);
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Inside' }));

    expect(() => pressEscape()).not.toThrow();
    expect(document.activeElement).toBe(document.body);
    expectNothingInert();
  });

  it('keeps a page aria-hidden value that was set before the modal opened', () => {
    function PreHidden() {
      const [open, setOpen] = useState(false);
      return (
        <>
          <div aria-hidden="false" data-testid="side">
            <button type="button" onClick={() => setOpen(true)}>
              Open
            </button>
          </div>
          {open && (
            <Modal label="Dialog" onClose={() => setOpen(false)}>
              <button type="button">Inside</button>
            </Modal>
          )}
        </>
      );
    }
    render(<PreHidden />);
    openFrom('Open');
    expect(screen.getByTestId('side')).toHaveAttribute('aria-hidden', 'true');

    pressEscape();
    expect(screen.getByTestId('side')).toHaveAttribute('aria-hidden', 'false');
    expect(screen.getByTestId('side')).not.toHaveAttribute('inert');
  });
});

describe('useModalFocusTrap should not fire when no modal is open', () => {
  function expectKeysPassThrough(target: Element) {
    expect(pressTab(target)).toBe(true);
    expect(pressTab(target, true)).toBe(true);
    expect(pressEscape(target)).toBe(true);
  }

  it('does not intercept Tab or Escape on a page that never opened a modal', () => {
    render(<Page renderModal={(close) => <Modal label="Dialog" onClose={close} />} />);
    const control = screen.getByRole('button', { name: 'Page control' });
    control.focus();

    expectKeysPassThrough(control);
    expectNothingInert();
  });

  it('does not intercept Tab or Escape inside a contenteditable', () => {
    render(
      <>
        <div contentEditable="true" suppressContentEditableWarning data-testid="editor">
          Draft
        </div>
        <Modal label="Closed" isOpen={false} />
      </>
    );
    const editor = screen.getByTestId('editor');
    editor.focus();

    expectKeysPassThrough(editor);
  });

  it('does nothing while mounted with isOpen false', () => {
    const onClose = vi.fn();
    render(
      <>
        <button type="button">Page control</button>
        <Modal label="Closed" isOpen={false} onClose={onClose} />
      </>
    );
    const control = screen.getByRole('button', { name: 'Page control' });
    control.focus();

    expectKeysPassThrough(control);
    expect(onClose).not.toHaveBeenCalled();
    expectNothingInert();
  });

  it('stops intercepting Tab and Escape after a modal opens and closes', () => {
    const pageEscape = vi.fn();
    render(
      <>
        <Page
          renderModal={(close) => (
            <Modal label="Dialog" onClose={close}>
              <button type="button">Inside</button>
            </Modal>
          )}
        />
        <div contentEditable="true" suppressContentEditableWarning data-testid="editor">
          Draft
        </div>
      </>
    );
    document.addEventListener('keydown', pageEscape);
    try {
      openFrom('Open');
      pressEscape();
      expect(screen.queryByRole('dialog')).toBeNull();
      pageEscape.mockClear();

      const control = screen.getByRole('button', { name: 'Page control' });
      control.focus();
      expectKeysPassThrough(control);

      const editor = screen.getByTestId('editor');
      editor.focus();
      expectKeysPassThrough(editor);

      // The page's own listener still sees every key.
      expect(pageEscape).toHaveBeenCalledTimes(6);
      expectNothingInert();
    } finally {
      document.removeEventListener('keydown', pageEscape);
    }
  });
});

describe('useModalFocusTrap when the modal remounts while open', () => {
  function RemountPage() {
    const [open, setOpen] = useState(false);
    const [version, setVersion] = useState(0);
    return (
      <>
        <main>
          <button type="button" onClick={() => setOpen(true)}>
            Open
          </button>
          <button type="button">Page control</button>
        </main>
        {open && (
          <Modal key={version} label={`Dialog ${version}`} onClose={() => setOpen(false)}>
            <button type="button">First</button>
            <button type="button" onClick={() => setVersion((v) => v + 1)}>
              Remount
            </button>
          </Modal>
        )}
      </>
    );
  }

  it('keeps focus inside after a remount and returns it to the opener on close', () => {
    render(<RemountPage />);
    const opener = openFrom('Open');
    fireEvent.click(screen.getByRole('button', { name: 'Remount' }));

    const dialog = screen.getByRole('dialog', { name: 'Dialog 1' });
    expect(dialog.contains(document.activeElement)).toBe(true);
    expect(document.querySelector('main')).toHaveAttribute('inert');

    pressEscape();
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(document.activeElement).toBe(opener);
    expectNothingInert();
  });

  it('opens under StrictMode with focus inside and closes back to the opener', () => {
    render(
      <StrictMode>
        <RemountPage />
      </StrictMode>
    );
    const opener = openFrom('Open');

    const dialog = screen.getByRole('dialog', { name: 'Dialog 0' });
    expect(dialog.contains(document.activeElement)).toBe(true);

    pressEscape();
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(document.activeElement).toBe(opener);
    expectNothingInert();
  });

  it('survives a remount under StrictMode and still returns focus to the opener', () => {
    render(
      <StrictMode>
        <RemountPage />
      </StrictMode>
    );
    const opener = openFrom('Open');
    fireEvent.click(screen.getByRole('button', { name: 'Remount' }));
    fireEvent.click(screen.getByRole('button', { name: 'Remount' }));

    const dialog = screen.getByRole('dialog', { name: 'Dialog 2' });
    expect(dialog.contains(document.activeElement)).toBe(true);

    // Escape is handled once, not once per StrictMode effect run.
    pressEscape();
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(document.activeElement).toBe(opener);
    expectNothingInert();
  });
});

describe('useModalFocusTrap with stacked modals', () => {
  function StackPage({ onCloseA, onCloseB }: { onCloseA: () => void; onCloseB: () => void }) {
    const [openA, setOpenA] = useState(false);
    const [openB, setOpenB] = useState(false);
    return (
      <>
        <main>
          <button type="button" onClick={() => setOpenA(true)}>
            Open A
          </button>
        </main>
        {openA && (
          <Modal
            label="A"
            onClose={() => {
              onCloseA();
              setOpenA(false);
            }}
          >
            <button type="button">A first</button>
            <button type="button" onClick={() => setOpenB(true)}>
              Open B
            </button>
          </Modal>
        )}
        {openB && (
          <Modal
            label="B"
            onClose={() => {
              onCloseB();
              setOpenB(false);
            }}
          >
            <button type="button">B first</button>
            <button type="button">B last</button>
          </Modal>
        )}
      </>
    );
  }

  it('lets only the top modal handle Tab', () => {
    render(<StackPage onCloseA={vi.fn()} onCloseB={vi.fn()} />);
    openFrom('Open A');
    openFrom('Open B');

    // Name lookup skips aria-hidden nodes, so find A by its label attribute.
    const dialogA = document.querySelector<HTMLElement>('[aria-label="A"]')!;
    expect(dialogA).toHaveAttribute('inert');
    expect(dialogA).not.toHaveAttribute('aria-modal');
    expect(screen.getByRole('dialog', { name: 'B' })).toHaveAttribute('aria-modal', 'true');

    // Tab wraps inside B, never into A.
    screen.getByRole('button', { name: 'B last' }).focus();
    pressTab();
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'B first' }));

    // Focus forced onto A is pulled back into B.
    screen.getByText('A first').focus();
    expect(pressTab()).toBe(false);
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'B first' }));
  });

  it('closes one level per Escape and returns focus down the stack', () => {
    const onCloseA = vi.fn();
    const onCloseB = vi.fn();
    render(<StackPage onCloseA={onCloseA} onCloseB={onCloseB} />);
    const openerA = openFrom('Open A');
    const openerB = openFrom('Open B');

    pressEscape();
    expect(onCloseB).toHaveBeenCalledTimes(1);
    expect(onCloseA).not.toHaveBeenCalled();
    expect(screen.queryByRole('dialog', { name: 'B' })).toBeNull();
    const dialogA = screen.getByRole('dialog', { name: 'A' });
    expect(dialogA).not.toHaveAttribute('inert');
    expect(dialogA).toHaveAttribute('aria-modal', 'true');
    expect(document.activeElement).toBe(openerB);

    pressEscape();
    expect(onCloseA).toHaveBeenCalledTimes(1);
    expect(onCloseB).toHaveBeenCalledTimes(1);
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(document.activeElement).toBe(openerA);
    expectNothingInert();
  });

  it('consumes Escape on a top modal without onClose and leaves both open', () => {
    const onCloseA = vi.fn();
    function MandatoryOnTop() {
      return (
        <>
          <Modal label="A" onClose={onCloseA}>
            <button type="button">A first</button>
          </Modal>
          <Modal label="Mandatory">
            <button type="button">Must answer</button>
          </Modal>
        </>
      );
    }
    render(<MandatoryOnTop />);

    expect(pressEscape()).toBe(false);
    expect(onCloseA).not.toHaveBeenCalled();
    expect(screen.getByRole('dialog', { name: 'Mandatory' })).toBeInTheDocument();
  });
});

describe('useModalFocusTrap Tab wrapping', () => {
  function Form() {
    return (
      <Page
        renderModal={(close) => (
          <Modal label="Form" onClose={close}>
            <input aria-label="Name" />
            <button type="button" disabled>
              Disabled
            </button>
            <a href="#help">Help</a>
            <button type="button">Save</button>
            <input type="hidden" />
          </Modal>
        )}
      />
    );
  }

  it('wraps Tab from the last control to the first', () => {
    render(<Form />);
    openFrom('Open');
    expect(document.activeElement).toBe(screen.getByRole('textbox', { name: 'Name' }));

    screen.getByRole('button', { name: 'Save' }).focus();
    expect(pressTab()).toBe(false);
    expect(document.activeElement).toBe(screen.getByRole('textbox', { name: 'Name' }));
  });

  it('wraps Shift+Tab from the first control to the last', () => {
    render(<Form />);
    openFrom('Open');

    screen.getByRole('textbox', { name: 'Name' }).focus();
    expect(pressTab(document.activeElement!, true)).toBe(false);
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Save' }));
  });

  it('wraps Shift+Tab from the dialog element itself to the last control', () => {
    render(<Form />);
    openFrom('Open');
    const dialog = screen.getByRole('dialog', { name: 'Form' });
    dialog.setAttribute('tabindex', '-1');
    dialog.focus();

    expect(pressTab(dialog, true)).toBe(false);
    expect(document.activeElement).toBe(screen.getByRole('button', { name: 'Save' }));
  });

  it('leaves Tab between middle controls to the browser', () => {
    render(<Form />);
    openFrom('Open');

    screen.getByRole('textbox', { name: 'Name' }).focus();
    expect(pressTab()).toBe(true);
    screen.getByRole('link', { name: 'Help' }).focus();
    expect(pressTab(document.activeElement!, true)).toBe(true);
    expect(pressTab()).toBe(true);
  });
});
