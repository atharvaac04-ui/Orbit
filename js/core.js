// Shared state, colours, maths and small helpers used by every part of Orbit for iPad.

// ---------- Events ----------
const listeners = {};
export function on(name, fn) { (listeners[name] ||= []).push(fn); }
export function emit(name, data) { (listeners[name] || []).forEach(fn => { try { fn(data); } catch (e) { console.error(e); } }); }

export const now = () => performance.now() / 1000;

// ---------- Settings (remembered on this iPad) ----------
const STYLE_ORDER = ['vinyl', 'constellation', 'halo', 'messages', 'ascii'];
export const STYLES = STYLE_ORDER;
export const STYLE_NAMES = {
  vinyl: 'Vinyl Deck', constellation: 'Constellation', halo: 'Halo Wave', messages: 'Messages', ascii: 'ASCII Art',
};

function loadSettings() {
  const d = { style: 'vinyl', edgeGlow: true, chatScheme: 0, vinylColor: 'album' };
  try { Object.assign(d, JSON.parse(localStorage.getItem('orbit.settings') || '{}')); } catch {}
  if (!STYLES.includes(d.style)) d.style = 'vinyl';
  return d;
}
export const settings = loadSettings();
export function setSetting(k, v) {
  settings[k] = v;
  try { localStorage.setItem('orbit.settings', JSON.stringify(settings)); } catch {}
  emit('settings', k);
}

// ---------- Player state (filled by spotify.js or the demo) ----------
export const player = {
  track: null,          // { id, name, artist, album, duration, artUrl }
  playing: false,
  basePos: 0,
  baseTime: now(),
  art: null,            // loaded HTMLImageElement (CORS-clean) or null
  artVersion: 0,
  palette: null,        // set below
  noDevice: false,      // Spotify isn't playing anywhere
  pausedSince: null,
};

export function position() {
  const p = player.playing ? player.basePos + (now() - player.baseTime) : player.basePos;
  const d = player.track?.duration || 0;
  return d > 0 ? Math.min(p, d) : p;
}
export function progress() {
  const d = player.track?.duration || 0;
  return d > 0 ? Math.max(0, Math.min(1, position() / d)) : 0;
}

// ---------- Colour helpers (colours are [r, g, b] in 0…1) ----------
export function rgb2hsv([r, g, b]) {
  const mx = Math.max(r, g, b), mn = Math.min(r, g, b), d = mx - mn;
  let h = 0;
  if (d > 0) {
    if (mx === r) h = ((g - b) / d) % 6;
    else if (mx === g) h = (b - r) / d + 2;
    else h = (r - g) / d + 4;
    h /= 6; if (h < 0) h += 1;
  }
  return [h, mx === 0 ? 0 : d / mx, mx];
}
export function hsv2rgb(h, s, v) {
  h = ((h % 1) + 1) % 1; s = Math.max(0, Math.min(1, s)); v = Math.max(0, Math.min(1, v));
  const i = Math.floor(h * 6), f = h * 6 - i;
  const p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s);
  return [[v, t, p], [q, v, p], [p, v, t], [p, q, v], [t, p, v], [v, p, q]][i % 6];
}
export const blend = (a, b, f) => [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f];
export const rgba = (c, a = 1) =>
  `rgba(${Math.round(c[0] * 255)},${Math.round(c[1] * 255)},${Math.round(c[2] * 255)},${Math.max(0, Math.min(1, a)).toFixed(3)})`;
export const luminance = c => 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];

export const FALLBACK_PALETTE = {
  glow: [0.85, 0.35, 0.15], bar: [0.96, 0.91, 0.80], accent: [0.95, 0.55, 0.3], glow2: [0.75, 0.2, 0.45],
};
player.palette = FALLBACK_PALETTE;

/** Same method as the Mac app: strongest saturated hue → glow, and a second hue ≥ 60° away. */
export function extractPalette(img) {
  try {
    const w = 32, h = 32;
    const c = document.createElement('canvas'); c.width = w; c.height = h;
    const ctx = c.getContext('2d', { willReadFrequently: true });
    ctx.drawImage(img, 0, 0, w, h);
    const px = ctx.getImageData(0, 0, w, h).data;
    const bins = 12;
    const score = new Array(bins).fill(0), sr = new Array(bins).fill(0), sg = new Array(bins).fill(0), sb = new Array(bins).fill(0);
    let ar = 0, ag = 0, ab = 0;
    for (let i = 0; i < w * h; i++) {
      const r = px[i * 4] / 255, g = px[i * 4 + 1] / 255, b = px[i * 4 + 2] / 255;
      ar += r; ag += g; ab += b;
      const [hue, sat, bri] = rgb2hsv([r, g, b]);
      const s = sat * bri * (bri > 0.22 ? 1 : 0.15);
      const k = Math.min(bins - 1, Math.floor(hue * bins));
      score[k] += s; sr[k] += r * s; sg[k] += g * s; sb[k] += b * s;
    }
    const n = w * h; ar /= n; ag /= n; ab /= n;
    let best = 0;
    for (let i = 1; i < bins; i++) if (score[i] > score[best]) best = i;
    const dominant = score[best] > n * 0.02 ? [sr[best] / score[best], sg[best] / score[best], sb[best] / score[best]] : [ar, ag, ab];
    const [hue, sat, bri] = rgb2hsv(dominant);
    const glow = hsv2rgb(hue, Math.min(1, sat * 1.15), Math.max(0.7, bri));
    const bar = hsv2rgb(hue, Math.min(0.28, sat * 0.35), 0.97);
    const accent = hsv2rgb(hue, Math.min(0.85, sat), Math.max(0.85, bri));
    let second = -1;
    for (let i = 0; i < bins; i++) {
      const dist = Math.min(Math.abs(i - best), bins - Math.abs(i - best));
      if (dist >= 2 && score[i] > score[best] * 0.12 && (second < 0 || score[i] > score[second])) second = i;
    }
    let glow2;
    if (second >= 0) {
      const [h2, s2, b2] = rgb2hsv([sr[second] / score[second], sg[second] / score[second], sb[second] / score[second]]);
      glow2 = hsv2rgb(h2, Math.min(1, Math.max(0.45, s2 * 1.15)), Math.max(0.7, b2));
    } else {
      glow2 = hsv2rgb(hue + 0.09, Math.min(1, sat * 1.1 + 0.1), Math.max(0.6, bri * 0.85));
    }
    return { glow, bar, accent, glow2 };
  } catch (e) {
    console.warn('Palette extraction failed', e);
    return FALLBACK_PALETTE;
  }
}

// ---------- Random numbers (seeded, so layouts are the same every time a song plays) ----------
export function hashString(s) {
  let h = 2166136261 >>> 0;
  for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619) >>> 0; }
  return h >>> 0;
}
export function rng(seed) {
  let a = (seed >>> 0) || 0x9e3779b9;
  const next = () => {
    a = (a + 0x6D2B79F5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  next.range = (lo, hi) => lo + (hi - lo) * next();
  next.bool = () => next() < 0.5;
  return next;
}

export const clamp = (x, a, b) => Math.max(a, Math.min(b, x));
export const easeOut3 = x => { const c = clamp(x, 0, 1); return 1 - Math.pow(1 - c, 3); };

/** Canvas sized to the screen in device pixels (capped for older iPads). */
export function fitCanvas(canvas, w, h, maxDpr = 2) {
  const dpr = Math.min(maxDpr, window.devicePixelRatio || 1);
  const W = Math.round(w * dpr), H = Math.round(h * dpr);
  if (canvas.width !== W || canvas.height !== H) { canvas.width = W; canvas.height = H; }
  canvas.style.width = w + 'px'; canvas.style.height = h + 'px';
  return dpr;
}

export function el(tag, cls, parent) {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (parent) parent.appendChild(e);
  return e;
}
