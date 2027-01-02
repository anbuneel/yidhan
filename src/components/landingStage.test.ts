import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { startLandingStage, type LandingStage } from './landingStage';

/** The elements the stage moves, with the sizes jsdom does not work out. */
function page() {
  const el = (name: string, parent: Element) => {
    const node = document.createElement('div');
    node.className = name.split(' ').map((n) => `landing-${n}`).join(' ');
    return parent.appendChild(node);
  };
  const root = document.body.appendChild(document.createElement('div'));
  const track = el('track', root);
  const stage = el('stage', track);
  const sheet = el('sheet', stage);
  for (const name of ['headline', 'note', 'offer', 'glow', 'island', 'chrome', 'date']) el(name, sheet);
  for (const name of ['sun', 'base', 'caption', 'caption', 'find', 'typed', 'find-hint', 'other', 'other']) el(name, stage);
  const fact = el('fact', el('facts', root));
  const ground = el('ground', root);
  ground.style.setProperty('--color-brand-leaf-deep', 'rgb(1, 2, 3)');
  stage.style.setProperty('--color-bg-primary', 'rgb(4, 5, 6)');
  root.querySelector('.landing-note')!.textContent = 'A letter.';
  (root.querySelector('.landing-note') as HTMLElement).tabIndex = 0;

  let top = 0;
  Object.defineProperty(track, 'offsetHeight', { value: 5000 });
  Object.defineProperty(stage, 'offsetHeight', { value: 1000 });
  Object.defineProperty(stage, 'clientWidth', { value: 390 });
  track.getBoundingClientRect = () => ({ top: -top }) as DOMRect;
  fact.getBoundingClientRect = () => ({ top: 5000 - top, height: 50 }) as DOMRect;
  ground.getBoundingClientRect = () => ({ top: 6000 - top }) as DOMRect;
  /** Scroll to a share of the track, or past it. */
  const scrollTo = (share: number) => {
    top = share * 4000;
    window.dispatchEvent(new Event('scroll'));
  };
  return { root, stage, sheet, scrollTo, find: (name: string) => root.querySelector<HTMLElement>(`.landing-${name}`)! };
}

describe('landingStage', () => {
  let stage: LandingStage | undefined;
  const onFlip = vi.fn();
  const start = (root: HTMLElement) => {
    stage = startLandingStage(root, { onFlip, getWord: () => ({ text: 'Letter', at: 2 }) });
  };

  beforeEach(() => {
    onFlip.mockClear();
    vi.stubGlobal('requestAnimationFrame', (run: FrameRequestCallback) => { run(0); return 0; });
  });
  afterEach(() => {
    stage?.stop();
    stage = undefined;
    document.body.innerHTML = '';
    vi.unstubAllGlobals();
  });

  it('sets nothing on the sheet at the top of the page, so CSS alone lays out the first screen', () => {
    const { root, sheet, find } = page();
    start(root);
    for (const el of [sheet, find('headline'), find('note'), find('offer')]) expect(el.getAttribute('style')).toBeNull();
    expect(onFlip).not.toHaveBeenCalled();
  });

  it('puts the sheet back when the reader scrolls back up', () => {
    const { root, sheet, stage: el, scrollTo } = page();
    start(root);
    scrollTo(0.3);
    expect(sheet.style.width).not.toBe('');
    expect(el).toHaveClass('landing-moving', 'landing-past');
    scrollTo(0);
    expect(sheet.getAttribute('style')).toBeNull();
    expect(el).not.toHaveClass('landing-moving');
  });

  it('turns the scene to the other theme on the device, and back in the library', () => {
    const { root, scrollTo } = page();
    start(root);
    scrollTo(0.3);
    expect(onFlip.mock.calls).toEqual([[true]]);
    scrollTo(0.6);
    expect(onFlip.mock.calls).toEqual([[true], [false]]);
  });

  it('types the word once the library is there, and not before', () => {
    const { root, scrollTo, find } = page();
    start(root);
    scrollTo(0.5);
    expect(find('typed')).toHaveTextContent(/^$/);
    scrollTo(0.67);
    expect(find('typed')).toHaveTextContent(/^letter$/);
    expect(find('find-hint').hidden).toBe(true);
  });

  it('takes the caret out of the note when it becomes a card, and not on the device', () => {
    const { root, scrollTo, find } = page();
    start(root);
    find('note').focus();
    scrollTo(0.3);
    expect(find('note')).toHaveFocus();
    scrollTo(0.6);
    expect(find('note')).not.toHaveFocus();
  });

  it('fades the facts only once the reader reaches them', () => {
    const { root, scrollTo, find } = page();
    start(root);
    scrollTo(0.5);
    expect(root).not.toHaveClass('landing-reading');
    scrollTo(1.25);
    expect(root).toHaveClass('landing-reading');
    expect(find('fact')).toHaveClass('landing-current');
  });

  it('colours the page edges with the scene, and leaves nothing behind for the app', () => {
    const { root, scrollTo } = page();
    start(root);
    const edges = () => [document.documentElement, document.body].map((el) => el.style.backgroundColor);
    expect(edges()).toEqual(['', '']);
    scrollTo(0.3);
    stage!.refresh();
    expect(edges()).toEqual(['rgb(4, 5, 6)', 'rgb(4, 5, 6)']);
    scrollTo(1.5);
    expect(edges()).toEqual(['rgb(1, 2, 3)', 'rgb(1, 2, 3)']);

    stage!.stop();
    expect(edges()).toEqual(['', '']);
    scrollTo(0.3);
    expect(edges()).toEqual(['', '']);
  });

  it('jumps between places under reduced motion', () => {
    vi.spyOn(window, 'matchMedia').mockReturnValue({ matches: true } as MediaQueryList);
    const { root, scrollTo, find } = page();
    start(root);
    scrollTo(0.14);
    expect(root.querySelector('.landing-stage')).not.toHaveClass('landing-moving');
    scrollTo(0.16);
    expect(find('caption').style.opacity).toBe('1');
    vi.mocked(window.matchMedia).mockRestore();
  });
});
