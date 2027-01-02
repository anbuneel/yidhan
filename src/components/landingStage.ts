/**
 * The landing page's one continuous shot. The track is tall and the stage inside it stays
 * still, so scrolling moves one sheet: the whole window, a phone (a laptop, seen on a
 * phone), a card in the library, the card a search found, and the open note the facts
 * carry on from.
 *
 * CSS lays out the first place, `hero`, and this file reads it back, so the first screen
 * needs no script and `index.html`'s shell can match it. The other places are worked out
 * here. At the top of the page no inline style is set at all.
 *
 * Plain DOM, not React state: it writes on every scroll frame.
 */

interface Place {
  x: number; y: number; w: number; h: number;
  /** Corner radii: top left, top right, bottom right, bottom left. */
  r: number[];
  /** Title size, text size, and the gap between them. */
  t: number; b: number; g: number;
  /** Padding: sides, top, bottom. */
  px: number; pt: number; pb: number;
}

export interface LandingStageOptions {
  /** The scene takes the other theme while the note is on a device. */
  onFlip: (flipped: boolean) => void;
  /** The word the library search types, and where it sits in the note. */
  getWord: () => { text: string; at: number };
}

export interface LandingStage {
  /** Redraw after the words or the theme change. */
  refresh: () => void;
  stop: () => void;
}

/** The visitor's card comes fifth of nine, so the search has something to clear away. */
const MINE = 4;
const HIGHLIGHT = 'landing-hit';
/** Past this the text is cut to a card's height, so it cannot be edited. */
const CARD_FROM = 0.6;

const clamp = (v: number, min = 0, max = 1) => Math.min(max, Math.max(min, v));
const mix = (a: number, b: number, t: number) => a + (b - a) * t;

function blend(a: Place, b: Place, t: number): Place {
  const out = { ...b };
  for (const key of Object.keys(b) as (keyof Place)[]) {
    if (key === 'r') out.r = a.r.map((v, i) => mix(v, b.r[i], t));
    else out[key] = mix(a[key], b[key], t);
  }
  return out;
}

export function startLandingStage(root: HTMLElement, { onFlip, getWord }: LandingStageOptions): LandingStage {
  const one = (name: string) => root.querySelector<HTMLElement>(`.landing-${name}`)!;
  const all = (name: string) => [...root.querySelectorAll<HTMLElement>(`.landing-${name}`)];
  const [track, stage, sheet, title, note, offer, sun, base, find, typed, hint, date, ground] = [
    'track', 'stage', 'sheet', 'headline', 'note', 'offer', 'sun', 'base', 'find', 'typed', 'find-hint', 'date', 'ground',
  ].map(one);
  const lines = all('fact');
  const captions = all('caption');
  const others = all('other');
  const chrome = all('chrome');
  const island = one('island');
  const glow = one('glow');
  const moved = [sheet, title, note, offer, glow];
  const reduced = window.matchMedia?.('(prefers-reduced-motion: reduce)');

  let places: Record<'hero' | 'device' | 'card' | 'found' | 'open', Place>;
  let small = false;
  let bezel = 0;
  let width = 0;
  let height = 0;
  let pad = 0;
  let p = 0;
  let flipped = false;
  let marked = '';
  let frame = 0;

  function measure() {
    stage.classList.remove('landing-moving', 'landing-carded');
    for (const el of moved) el.removeAttribute('style');
    width = stage.clientWidth;
    small = width < 600;
    const wide = width >= 900;
    const px = (el: HTMLElement, name: string) => parseFloat(getComputedStyle(el).getPropertyValue(name)) || 0;

    const [x, y] = [sheet.offsetLeft, sheet.offsetTop];
    pad = px(sheet, 'padding-bottom');
    height = y + sheet.offsetHeight + x;
    const corner = px(sheet, 'border-top-right-radius');
    const hero: Place = {
      x, y, w: sheet.offsetWidth, h: sheet.offsetHeight, r: [2, corner, 2, corner],
      t: px(title, 'font-size'), b: px(note, 'font-size'), g: px(note, 'margin-top'),
      px: px(sheet, 'padding-left'), pt: px(sheet, 'padding-top'), pb: pad + offer.offsetHeight + 24,
    };

    let device: Place;
    if (small) {
      const w = width - 56;
      device = { x: 28, y: height * 0.49, w, h: w * 0.64, r: [9, 9, 3, 3], t: 25, b: 15.5, g: 8, px: 22, pt: 44, pb: 16 };
      bezel = 7;
    } else {
      const top = wide ? Math.max(100, (height - 740) / 2 + 20) : Math.max(300, height * 0.36);
      const h = Math.min(height - top - 40, 740);
      const w = Math.min(h * 0.485, width * 0.5);
      device = {
        x: width * (wide ? 0.7 : 0.54) - w / 2, y: top, w, h, r: [40, 40, 40, 40],
        t: Math.max(25, w * 0.088), b: Math.max(17, w * 0.053), g: 14, px: w * 0.075, pt: 96, pb: 70,
      };
      bezel = 9;
    }

    const gridX = wide ? width * 0.43 : small ? 16 : 32;
    const gridW = width - gridX - (wide ? Math.max(32, width * 0.04) : gridX);
    const cols = gridW > 620 ? 3 : 2;
    const gap = small ? 10 : 16;
    const gridY = wide ? Math.max(104, (height - 640) / 2 + 24) : Math.min(height * 0.37, small ? 262 : 250);
    const full = stage.clientHeight;
    const cardH = small
      ? Math.min(128, (Math.min(height, full) - gridY - 94) / 4)
      : Math.min(176, (height - gridY - 102) / 3 - gap);
    const cardW = (gridW - gap * (cols - 1)) / cols;
    const slot = (i: number) => ({
      x: gridX + (i % cols) * (cardW + gap), y: gridY + 62 + Math.floor(i / cols) * (cardH + gap), w: cardW, h: cardH,
    });
    const card = {
      // One corner at a time: a browser may shorten `border-radius` to three values.
      r: ['top-left', 'top-right', 'bottom-right', 'bottom-left'].map((at) => px(others[0], `border-${at}-radius`)),
      t: small ? 16 : 20, b: small ? 13.5 : 15.5, g: 6, px: small ? 13 : 20, pt: small ? 12 : 18, pb: 34,
    };
    places = {
      hero, device,
      card: { ...slot(MINE), ...card },
      found: { ...slot(0), ...card },
      open: {
        ...hero, h: full - y + 2, r: [2, corner, 0, 0], g: small ? 14 : 24, pb: full * 0.38,
        t: small ? 34 : clamp(width * 0.05, 40, 76), b: small ? 21 : hero.b,
      },
    };
    root.style.setProperty('--landing-clamp', String(Math.floor(clamp((cardH - (small ? 76 : 84)) / (small ? 20 : 23), 1, 3))));
    root.style.setProperty('--landing-sheet-x', `${x}px`);
    root.style.setProperty('--landing-sheet-pad', `${hero.px}px`);
    root.style.setProperty('--landing-sheet-corner', `${corner}px`);

    captions.forEach((caption, i) => {
      caption.style.left = `${small ? 20 : wide ? Math.max(20, width * 0.07) : 32}px`;
      caption.style.width = `${wide ? width * (i ? 0.31 : 0.42) : width - (small ? 40 : 64)}px`;
      caption.style.top = wide ? '50%' : '96px';
      caption.dataset.lift = wide ? '-50%' : '0px';
    });
    Object.assign(find.style, { left: `${gridX}px`, top: `${gridY}px`, width: `${Math.min(gridW, 420)}px` });
    others.forEach((other, i) => {
      const at = slot(i < MINE ? i : i + 1);
      Object.assign(other.style, { left: `${at.x}px`, top: `${at.y}px`, width: `${at.w}px`, height: `${at.h}px` });
    });
    draw();
  }

  function step(from: number, to: number) {
    const t = clamp((p - from) / (to - from));
    if (reduced?.matches) return t >= 0.5 ? 1 : 0;
    return t * t * (3 - 2 * t);
  }

  /** Mark the typed part of the word in the card, as a search does in the app. */
  function mark(at: number, length: number) {
    const key = `${at}:${length}:${note.textContent}`;
    if (key === marked || !window.Highlight || !CSS.highlights) return;
    marked = key;
    CSS.highlights.delete(HIGHLIGHT);
    const text = note.firstChild;
    if (!length || !(text instanceof Text) || at + length > text.length) return;
    const range = new Range();
    range.setStart(text, at);
    range.setEnd(text, at + length);
    CSS.highlights.set(HIGHLIGHT, new Highlight(range));
  }

  function draw() {
    const { hero, device, card, found, open } = places;
    const toDevice = step(0.03, 0.27);
    const toCard = step(0.39, 0.55);
    const toFound = step(0.68, 0.75);
    const toOpen = step(0.77, 0.9);

    stage.classList.toggle('landing-moving', toDevice > 0);
    if (toDevice > 0) {
      const at = toOpen > 0 ? blend(found, open, toOpen)
        : toFound > 0 ? blend(card, found, toFound)
        : toCard > 0 ? blend(device, card, toCard)
        : blend(hero, device, toDevice);
      const ring = bezel * step(0.16, 0.27) * (1 - step(0.39, 0.47));
      const moat = ring > 0 ? ring + 1 + (ring / bezel) * (small ? 5 : 10) : 0;
      Object.assign(sheet.style, {
        left: `${at.x}px`, top: `${at.y}px`, width: `${at.w}px`, height: `${at.h}px`,
        padding: `${at.pt}px ${at.px}px ${at.pb}px`,
        borderRadius: at.r.map((v) => `${v}px`).join(' '),
        boxShadow: `0 0 0 ${ring}px var(--landing-bezel), 0 0 0 ${ring + 1}px var(--landing-line), 0 0 0 ${moat}px var(--landing-gap)`,
      });
      Object.assign(title.style, {
        fontSize: `${at.t}px`,
        letterSpacing: `${mix(mix(-0.035, -0.015, toDevice), -0.03, toOpen)}em`,
        lineHeight: `${mix(mix(1, 1.18, toDevice), 1.04, toOpen)}`,
      });
      Object.assign(note.style, { fontSize: `${at.b}px`, marginTop: `${at.g}px` });
      const left = clamp(1 - toDevice * 6);
      Object.assign(offer.style, {
        left: `${hero.px}px`, width: `${hero.w - 2 * hero.px}px`, bottom: `${pad}px`,
        opacity: `${left}`, visibility: left ? '' : 'hidden',
      });
      glow.style.opacity = `${1 - toDevice * 0.75}`;
      base.style.cssText = `left:${at.x - 26}px;top:${at.y + at.h + ring - 1}px;width:${at.w + 52}px`;
      for (const part of chrome) part.style.paddingInline = `${at.px}px`;
      date.style.left = `${at.px}px`;
    } else {
      for (const el of moved) el.removeAttribute('style');
    }

    const onDevice = clamp((toDevice - 0.75) * 4) * clamp(1 - toCard * 5);
    for (const part of [...chrome, island]) part.style.opacity = `${onDevice}`;
    base.style.opacity = `${small ? onDevice : 0}`;
    date.style.opacity = `${clamp((toCard - 0.75) * 4) * clamp(1 - toOpen * 5)}`;

    // The sun sits under the sheet. It shows once the sheet is too small to cover it.
    const size = mix(Math.min(width, height) * 0.5, device.w * (small ? 0.42 : 0.64), toDevice);
    const sunX = mix(hero.x + size * 0.6, device.x + device.w * 0.02, toDevice) - size / 2;
    const sunY = mix(hero.y + size * 0.6, device.y + (small ? -2 : device.w * 0.05), toDevice) + toCard * height * 1.5 - size / 2;
    Object.assign(sun.style, {
      width: `${size}px`, height: `${size}px`, transform: `translate(${sunX}px,${sunY}px)`, 
      // On a phone it fades as it sets: on iOS the stage ends above the window's edge.
      opacity: `${toDevice > 0 ? clamp(1 - toCard * (small ? 3.5 : 0)) : 0}`,
    });

    const shown = [
      clamp((toDevice - 0.7) / 0.3) * clamp(1 - toCard * 3.4),
      clamp((toCard - 0.6) / 0.4) * clamp(1 - toOpen * 3),
    ];
    captions.forEach((caption, i) => {
      caption.style.opacity = `${shown[i]}`;
      caption.style.transform = `translateY(calc(${caption.dataset.lift} + ${(1 - shown[i]) * 26}px))`;
    });

    // The library: cards arrive, a word from the note is typed, and the rest leave.
    const word = getWord();
    const progress = clamp((p - 0.58) / 0.08);
    const count = Math.round((reduced?.matches ? Math.round(progress) : progress) * word.text.length);
    typed.textContent = word.text.slice(0, count).toLowerCase();
    hint.hidden = count > 0;
    find.style.opacity = `${clamp((toCard - 0.5) * 2) * clamp(1 - toOpen * 3)}`;
    mark(word.at, count);
    const leaving = 1 - step(0.63, 0.68);
    others.forEach((other, i) => {
      other.style.opacity = `${clamp((toCard - 0.45 - i * 0.03) / 0.3) * leaving}`;
      other.style.transform = `translateY(${(1 - clamp((toCard - 0.45) / 0.4)) * 40}px)`;
    });

    const carded = toCard > CARD_FROM && toOpen < 0.3;
    if (carded && document.activeElement === note) note.blur();
    stage.classList.toggle('landing-carded', carded);
    stage.classList.toggle('landing-past', toDevice > 0.16);

    const flip = p > 0.13 && p < 0.47;
    if (flip !== flipped) {
      flipped = flip;
      onFlip(flip);
    }
  }

  /** Focus mode, on the page's own paragraphs: the one being read stays at full strength. */
  function fadeFacts() {
    const view = window.innerHeight;
    const begun = lines[0].getBoundingClientRect().top < view * 0.72;
    let current: HTMLElement | undefined;
    if (begun) {
      let nearest = Infinity;
      for (const line of lines) {
        const box = line.getBoundingClientRect();
        const distance = Math.abs(box.top + box.height / 2 - view * 0.48);
        if (distance < nearest) [nearest, current] = [distance, line];
      }
    }
    root.classList.toggle('landing-reading', begun);
    for (const line of lines) line.classList.toggle('landing-current', line === current);
  }

  /**
   * The body paints the scene, not the stage: Safari colours the page behind its status bar
   * and toolbar from the body, and only while nothing covers it. `stop` clears it, so the
   * app does not inherit it.
   */
  const paint = (background: string) => {
    for (const el of [document.documentElement, document.body]) el.style.background = background;
  };
  function paintScene() {
    if (ground.getBoundingClientRect().top < window.innerHeight * 0.5) {
      paint(getComputedStyle(ground).getPropertyValue('--color-brand-leaf-deep'));
    } else if (flipped) {
      const style = getComputedStyle(stage);
      const grain = style.getPropertyValue('--paper-grain');
      paint(`${grain && `${grain} 0 0 / 180px 180px, `}${style.getPropertyValue('--color-bg-primary')}`);
    } else paint('');
  }

  function read() {
    frame = 0;
    const travel = track.offsetHeight - stage.offsetHeight;
    p = travel > 0 ? clamp(-track.getBoundingClientRect().top / travel) : 0;
    draw();
    fadeFacts();
    paintScene();
  }
  const ask = () => {
    frame ||= requestAnimationFrame(read);
  };
  const onResize = () => {
    measure();
    ask();
  };

  measure();
  read();
  window.addEventListener('scroll', ask, { passive: true });
  window.addEventListener('resize', onResize);
  let running = true;
  // The offer's height depends on the fonts.
  void document.fonts?.ready.then(() => running && onResize());

  return {
    refresh: read,
    stop() {
      running = false;
      cancelAnimationFrame(frame);
      window.removeEventListener('scroll', ask);
      window.removeEventListener('resize', onResize);
      window.CSS?.highlights?.delete(HIGHLIGHT);
      paint('');
    },
  };
}
