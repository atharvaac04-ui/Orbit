// Kinetic lyrics: big words appear one at a time, in time with the song; small words are drawn smaller.
import { player, easeOut3, el } from './core.js';
import { lyrics, isTimed, updateChunks, chunkIndex, chunks, isMinor, subtitle } from './lyrics.js';

export function createKinetic(parent) {
  const box = el('div', 'kinetic', parent);
  const layers = [el('div', 'k-layer', box), el('div', 'k-layer', box)];
  const state = [{ key: '' }, { key: '' }];
  let fs = 46, align = 'right', boxW = 500;

  function setBox({ fontSize, width, height, alignment, cx, cy }) {
    fs = fontSize; align = alignment; boxW = width;
    Object.assign(box.style, {
      width: width + 'px', height: height + 'px', left: (cx - width / 2) + 'px', top: (cy - height / 2) + 'px',
      textShadow: `0 2px ${fs * 0.25}px rgba(0,0,0,.45)`,
    });
    for (const L of layers) L.style.alignItems = alignment === 'left' ? 'flex-start' : alignment === 'center' ? 'center' : 'flex-end';
    state[0].key = state[1].key = '';      // rebuild at the new size
  }

  /** Builds the word spans for one layer (only when the line changes). */
  function build(k, key, words, opts = {}) {
    const s = state[k];
    if (s.key === key) return s;
    s.key = key;
    const L = layers[k];
    L.textContent = '';
    const p = el('div', 'k-line', L);
    p.style.textAlign = align;
    p.style.lineHeight = fs * 0.92 + 'px';
    // Long words on a narrow (portrait) screen: shrink the line so the longest word still fits.
    const base = opts.size || fs;
    const longest = Math.max(1, ...words.filter(w => !isMinor(w)).map(w => [...w].length));
    const fit = Math.min(1, boxW / (longest * base * 0.66 * 1.38));
    s.spans = words.map(w => {
      const sp = el('span', 'k-word', p);
      sp.textContent = w.toUpperCase();
      const minor = isMinor(w);
      const size = base * fit * (minor ? 0.5 : 1);
      sp.style.fontSize = size + 'px';
      sp.style.marginRight = fs * 0.2 + 'px';
      sp.style.opacity = minor ? '0.86' : '1';
      sp.dataset.minor = minor ? '1' : '';
      return sp;
    });
    s.sub = null;
    if (opts.sub != null) {
      s.sub = el('div', 'k-sub', L);
      s.sub.textContent = opts.sub;
      Object.assign(s.sub.style, { fontSize: fs * 0.26 + 'px', letterSpacing: fs * 0.04 + 'px', marginTop: fs * 0.15 + 'px', textAlign: align });
    }
    return s;
  }

  function clear(k) { if (state[k].key !== '') { state[k].key = ''; layers[k].textContent = ''; } }

  /** One word line (port of KineticLine). */
  function animate(s, words, since, duration, exit, wordTimes, instant) {
    const n = words.length;
    const reveal = Math.min(duration * 0.55, n * 0.3);
    const times = (wordTimes && wordTimes.length === n) ? wordTimes : words.map((_, i) => n <= 1 ? 0 : reveal * i / n);
    for (let i = 0; i < n; i++) {
      const gap = i + 1 < n ? times[i + 1] - times[i] : 0.4;
      const d = Math.max(0.1, Math.min(0.32, gap * 0.9));
      const e = instant ? 1 : easeOut3((since - times[i]) / d);
      const x = exit;
      const sp = s.spans[i];
      const scale = 1.38 - 0.38 * e + x * 0.08;
      const ty = (1 - e) * fs * 0.22 - x * fs * 0.35;
      const blur = (1 - e) * 9 + x * 10;
      sp.style.transform = `translateY(${ty.toFixed(1)}px) scale(${scale.toFixed(3)})`;
      sp.style.filter = blur > 0.3 ? `blur(${blur.toFixed(1)}px)` : 'none';
      sp.style.opacity = (e * (1 - x) * (sp.dataset.minor ? 0.86 : 1)).toFixed(3);
    }
  }

  function frame(pos) {
    const t = player.track;
    updateChunks();
    const i = isTimed() ? chunkIndex(pos) : -1;
    if (i >= 0 && i < chunks.length) {
      const c = chunks[i];
      const next = i + 1 < chunks.length ? chunks[i + 1].time : c.time + 6;
      const dur = Math.min(Math.max(next - c.time, 0.6), 9);
      const since = pos - c.time;
      const exit = since > dur ? Math.min(1, (since - dur) / 0.45) : 0;
      // The previous line blurs away during the first moment of the new one.
      if (i > 0 && since < 0.35 && chunks[i - 1].words.length) {
        const pw = chunks[i - 1].words;
        const s = build(1, `${lyrics.key}#${i - 1}`, pw);
        animate(s, pw, 99, 4, Math.min(1, since / 0.35), null, false);
      } else clear(1);
      if (c.words.length) {
        const s = build(0, `${lyrics.key}#${i}`, c.words);
        animate(s, c.words, since, dur, exit, c.times, false);
      } else {
        const s = build(0, `${lyrics.key}#${i}#note`, ['♪'], { size: fs * 1.2 });
        s.spans[0].style.opacity = (0.5 * (1 - exit)).toFixed(3);
      }
    } else if (t) {
      clear(1);
      const words = t.name.split(' ').filter(Boolean);
      const sub = subtitle();
      const s = build(0, `title|${t.id}|${sub}`, words, { size: fs * 0.9, sub });
      animate(s, words, 99, 4, 0, null, true);
    } else { clear(0); clear(1); }
  }

  return { box, setBox, frame, show(v) { box.style.display = v ? '' : 'none'; } };
}
