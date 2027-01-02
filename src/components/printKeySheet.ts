import './RecoveryKeyKit.css';

/** Print only the `.recovery-kit-sheet` on `body`, never the app behind it. */
export function printKeySheet(): void {
  document.body.classList.add('printing-recovery-key');
  const done = () => {
    document.body.classList.remove('printing-recovery-key');
    window.removeEventListener('afterprint', done);
  };
  window.addEventListener('afterprint', done);
  window.print();
}
