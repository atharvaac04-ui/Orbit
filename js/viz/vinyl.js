// Vinyl Deck: a big record half off the left edge, spin-up / coast-down physics, a tonearm that
// tracks through the song, the album art as the label, and kinetic lyrics beside it.
// Port of Vinyl.swift (amber vinyl, glow-under-record off — same as the Mac defaults).
import { player, settings, progress, position, rng, easeOut3, fitCanvas, el, rgb2hsv, hsv2rgb } from '../core.js';
import { createKinetic } from '../kinetic.js';

const RPM33 = 200;              // 33⅓ rpm = 200°/s
const ECC = 0.0009;             // records are never perfectly centred
const AMBER = [[0.34, 0.15, 0.01, 0.96], [0.76, 0.43, 0.07, 0.92], [0.96, 0.63, 0.18, 0.95]];

/** Record colours, same four choices as the Mac app (VinylArt.colors). */
function vinylColors(tint, glow) {
  if (tint === 'picture') return [[0, 0, 0, 0.18], [0, 0, 0, 0.12], [0, 0, 0, 0.38]];
  if (tint === 'black') return [[0.02, 0.02, 0.025, 1], [0.055, 0.055, 0.065, 1], [0.1, 0.1, 0.11, 1]];
  if (tint === 'album') {
    const [h, s] = rgb2hsv(glow);
    return [[...hsv2rgb(h, s, 0.26), 0.96], [...hsv2rgb(h, s * 0.95, 0.6), 0.93], [...hsv2rgb(h, s * 0.85, 0.86), 0.95]];
  }
  return AMBER;
}
const c4 = ([r, g, b, a]) => `rgba(${r * 255 | 0},${g * 255 | 0},${b * 255 | 0},${a})`;
const gray = (w, a = 1) => `rgba(${Math.round(w * 255)},${Math.round(w * 255)},${Math.round(w * 255)},${a})`;

function geometry(W, H) {
  const portrait = H > W;
  const left = true, sx = 1;
  let R, center, lyrics;
  if (portrait) {
    // Portrait: the record sits lower on the left edge and the lyrics get the full width above it.
    R = Math.min(W * 0.56, H * 0.34);
    center = { x: 0, y: H * 0.66 };
    const top = Math.max(96, H * 0.07), bottom = center.y - R * 1.02;
    lyrics = { show: true, width: W - 80, height: Math.max(160, bottom - top), cx: W / 2, cy: (top + Math.max(top + 160, bottom)) / 2,
      fontSize: Math.min(W * 0.078, 64) };
  } else {
    R = Math.min(H * 0.58, W * 0.42);
    center = { x: 0, y: H * 0.5 };
    const width = Math.max(0, W - 1.32 * R - 150);
    lyrics = { show: width > 220, width, height: H * 0.55, cx: 1.32 * R + 40 + width / 2, cy: H * 0.5, fontSize: Math.min(H * 0.058, 64) };
  }
  return {
    W, H, R, left, sx, center, lyrics,
    labelRadius: R * 0.34,
    pivot: { x: center.x + sx * 1.08 * R, y: center.y - 0.62 * R },
    armBox: { x: center.x + 0.2 * R, y: center.y - 1.0 * R, w: 1.22 * R, h: 1.9 * R },
  };
}

// ---------- Record artwork (rendered once per song) ----------
const discCache = new Map();
function disc(px, cols) {
  const key = px + '|' + cols.flat().map(v => v.toFixed(3)).join(',');
  if (discCache.has(key)) return discCache.get(key);
  const cv = document.createElement('canvas'); cv.width = cv.height = px;
  const ctx = cv.getContext('2d');
  const S = px, R = S / 2, c = R;
  const g = rng(0x0B1733A5);
  const ring = r => { ctx.beginPath(); ctx.arc(c, c, r, 0, Math.PI * 2); };
  ctx.save();
  ring(R); ctx.clip();
  const grad = ctx.createRadialGradient(c, c, 0, c, c, R);
  grad.addColorStop(0, c4(cols[0])); grad.addColorStop(0.62, c4(cols[1])); grad.addColorStop(1, c4(cols[2]));
  ctx.fillStyle = grad; ctx.fillRect(0, 0, S, S);
  const step = Math.max(1.1, S / 1100);
  ctx.lineWidth = step * 0.6;
  for (let r = R * 0.36; r < R * 0.965; r += step) {          // fine grooves
    const a = g.range(0.02, 0.075);
    ctx.strokeStyle = g.bool() ? gray(1, a) : gray(0, a * 1.5);
    ring(r); ctx.stroke();
  }
  for (const f of [0.47, 0.56, 0.66, 0.75, 0.85]) {          // glossy gaps between tracks
    ctx.lineWidth = step * 3.5; ctx.strokeStyle = c4([...cols[1].slice(0, 3), 0.85]); ring(R * f); ctx.stroke();
    ctx.lineWidth = step * 0.8; ctx.strokeStyle = gray(1, 0.14); ring(R * f - step); ctx.stroke();
  }
  ctx.lineWidth = R * 0.02; ctx.strokeStyle = c4([...cols[2].slice(0, 3), 0.5]); ring(R * 0.977); ctx.stroke();
  for (let i = 0; i < 110; i++) {                              // pressing irregularities: make the spin visible
    const rr = R * g.range(0.37, 0.96), a0 = g.range(0, Math.PI * 2), span = g.range(0.08, 0.9);
    ctx.lineWidth = step * g.range(0.8, 4.5);
    const white = g.bool();
    ctx.strokeStyle = gray(white ? 1 : 0, g.range(0.03, 0.12));
    ctx.beginPath(); ctx.arc(c, c, rr, a0, a0 + span); ctx.stroke();
  }
  ctx.lineWidth = step; ctx.strokeStyle = gray(0, 0.25); ring(R * 0.355); ctx.stroke();
  ctx.restore();
  ctx.strokeStyle = gray(1, 0.38); ctx.lineWidth = Math.max(1, S * 0.0025); ring(R - S * 0.0025); ctx.stroke();
  discCache.set(key, cv);
  if (discCache.size > 3) discCache.delete(discCache.keys().next().value);
  return cv;
}

const FONT = '-apple-system, "SF Pro Display", system-ui, "Helvetica Neue", sans-serif';

function drawArc(ctx, s, cx, cy, r, size) {
  if (!s || r <= 0) return;
  let fontSize = size, widths, total;
  do {
    ctx.font = `900 ${fontSize}px ${FONT}`;
    const kern = fontSize * 0.08;
    widths = [...s].map(ch => ctx.measureText(ch).width + kern);
    total = widths.reduce((a, b) => a + b, 0);
    fontSize *= 0.9;
  } while (total / r > Math.PI * 0.85 && fontSize > size * 0.4);
  // Letters along the top of the label, reading left to right (angles measured upwards).
  const start = Math.PI / 2 + total / r / 2;
  let acc = 0;
  ctx.textBaseline = 'alphabetic'; ctx.textAlign = 'center';
  [...s].forEach((ch, i) => {
    const w = widths[i];
    const th = start - (acc + w / 2) / r;
    ctx.save();
    ctx.translate(cx + Math.cos(th) * r, cy - Math.sin(th) * r);
    ctx.rotate(Math.PI / 2 - th);
    ctx.fillText(ch, 0, 0);
    ctx.restore();
    acc += w;
  });
}

function drawText(ctx, s, size, weight, cx, baselineY, maxWidth) {
  if (!s) return;
  let fs = size, w;
  do { ctx.font = `${weight} ${fs}px ${FONT}`; w = ctx.measureText(s).width; fs *= 0.9; } while (w > maxWidth && fs > size * 0.45);
  ctx.textAlign = 'center'; ctx.textBaseline = 'alphabetic';
  ctx.fillText(s, cx, baselineY);
}

function makeRecord(px, art, title, artist, tint, glow) {
  const base = disc(px, vinylColors(tint, glow));
  const cv = document.createElement('canvas'); cv.width = cv.height = px;
  const ctx = cv.getContext('2d');
  const R = px / 2, c = R, lr = R * 0.34;
  if (tint === 'picture' && art) {          // picture disc: the cover printed across the whole record
    ctx.save();
    ctx.beginPath(); ctx.arc(c, c, R, 0, Math.PI * 2); ctx.clip();
    const aw = art.naturalWidth || art.width, ah = art.naturalHeight || art.height, sc = Math.max(px / aw, px / ah);
    ctx.drawImage(art, c - aw * sc / 2, c - ah * sc / 2, aw * sc, ah * sc);
    ctx.restore();
  }
  ctx.drawImage(base, 0, 0);
  ctx.save();
  ctx.beginPath(); ctx.arc(c, c, lr, 0, Math.PI * 2); ctx.clip();
  if (art) {
    const aw = art.naturalWidth || art.width, ah = art.naturalHeight || art.height;
    const sc = Math.max(2 * lr / aw, 2 * lr / ah);
    ctx.imageSmoothingQuality = 'high';
    ctx.drawImage(art, c - aw * sc / 2, c - ah * sc / 2, aw * sc, ah * sc);
  } else { ctx.fillStyle = 'rgb(242,230,209)'; ctx.fillRect(0, 0, px, px); }
  ctx.strokeStyle = gray(0, 0.28); ctx.lineWidth = lr * 0.05;
  ctx.beginPath(); ctx.arc(c, c, lr, 0, Math.PI * 2); ctx.stroke();
  ctx.strokeStyle = gray(1, 0.3); ctx.lineWidth = Math.max(1, px * 0.0012);
  ctx.beginPath(); ctx.arc(c, c, lr * 0.86, 0, Math.PI * 2); ctx.stroke();
  ctx.shadowColor = 'rgba(0,0,0,0.85)'; ctx.shadowBlur = lr * 0.035 * 2;
  ctx.fillStyle = 'rgba(255,255,255,1)';
  drawArc(ctx, title.toUpperCase(), c, c, lr * 0.74, lr * 0.11);
  ctx.fillStyle = 'rgba(255,255,255,0.85)';
  drawText(ctx, artist.toUpperCase(), lr * 0.08, 600, c, c + lr * 0.62, lr * 1.0);
  ctx.restore();
  ctx.fillStyle = gray(0, 0.85);
  ctx.beginPath(); ctx.arc(c, c, R * 0.03, 0, Math.PI * 2); ctx.fill();
  return cv;
}

// ---------- Tonearm ----------
function armDirection(geo, reach) {
  const P = geo.pivot, c = geo.center, L = geo.R;
  const dx = c.x - P.x, dy = c.y - P.y;
  const d = Math.hypot(dx, dy);
  const alpha = Math.atan2(dy, dx);
  const cosPsi = Math.max(-1, Math.min(1, (d * d + L * L - reach * reach) / (2 * d * L)));
  const u = alpha - geo.sx * Math.acos(cosPsi);
  return { x: Math.cos(u), y: Math.sin(u) };
}

function roundRectPath(ctx, x, y, w, h, r) {
  ctx.beginPath();
  ctx.moveTo(x + r, y); ctx.lineTo(x + w - r, y); ctx.quadraticCurveTo(x + w, y, x + w, y + r);
  ctx.lineTo(x + w, y + h - r); ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h);
  ctx.lineTo(x + r, y + h); ctx.quadraticCurveTo(x, y + h, x, y + h - r);
  ctx.lineTo(x, y + r); ctx.quadraticCurveTo(x, y, x + r, y); ctx.closePath();
}
const circle = (ctx, x, y, r) => { ctx.beginPath(); ctx.arc(x, y, r, 0, Math.PI * 2); };
const line = (ctx, a, b) => { ctx.beginPath(); ctx.moveTo(a.x, a.y); ctx.lineTo(b.x, b.y); };

function drawArm(ctx, P, joint, dir, R, sx, shadow) {
  const black = '#000';
  // Plinth
  if (shadow) ctx.fillStyle = black;
  else { const g = ctx.createRadialGradient(P.x, P.y, 0, P.x, P.y, R * 0.11); g.addColorStop(0, gray(0.22)); g.addColorStop(1, gray(0.06)); ctx.fillStyle = g; }
  circle(ctx, P.x, P.y, R * 0.11); ctx.fill();
  if (!shadow) {
    ctx.strokeStyle = gray(0.35); ctx.lineWidth = R * 0.004; circle(ctx, P.x, P.y, R * 0.11); ctx.stroke();
    ctx.strokeStyle = gray(0, 0.6); ctx.lineWidth = R * 0.006; circle(ctx, P.x, P.y, R * 0.075); ctx.stroke();
  }
  // Counterweight behind the pivot
  const back = { x: P.x - dir.x * R * 0.2, y: P.y - dir.y * R * 0.2 };
  const cwStart = { x: P.x - dir.x * R * 0.07, y: P.y - dir.y * R * 0.07 };
  const normal = { x: -dir.y, y: dir.x };
  if (shadow) ctx.strokeStyle = black;
  else {
    const g = ctx.createLinearGradient(back.x + normal.x * R * 0.04, back.y + normal.y * R * 0.04, back.x - normal.x * R * 0.04, back.y - normal.y * R * 0.04);
    g.addColorStop(0, gray(0.4)); g.addColorStop(1, gray(0.1)); ctx.strokeStyle = g;
  }
  ctx.lineWidth = R * 0.075; ctx.lineCap = 'butt'; line(ctx, cwStart, back); ctx.stroke();
  // Tube
  const w = R * 0.022;
  ctx.strokeStyle = shadow ? black : gray(0.72); ctx.lineWidth = w; ctx.lineCap = 'round';
  line(ctx, cwStart, joint); ctx.stroke();
  if (!shadow) {
    const off = { x: normal.x * w * 0.22, y: normal.y * w * 0.22 };
    ctx.lineWidth = w * 0.3;
    ctx.strokeStyle = gray(1, 0.85); line(ctx, { x: P.x + off.x, y: P.y + off.y }, { x: joint.x + off.x, y: joint.y + off.y }); ctx.stroke();
    ctx.strokeStyle = gray(0, 0.35); line(ctx, { x: P.x - off.x, y: P.y - off.y }, { x: joint.x - off.x, y: joint.y - off.y }); ctx.stroke();
  }
  // Pivot cap
  if (shadow) ctx.fillStyle = black;
  else {
    const cx = P.x - R * 0.012, cy = P.y - R * 0.012;
    const g = ctx.createRadialGradient(cx, cy, 0, cx, cy, R * 0.05); g.addColorStop(0, gray(0.96)); g.addColorStop(1, gray(0.5)); ctx.fillStyle = g;
  }
  circle(ctx, P.x, P.y, R * 0.04); ctx.fill();
  // Headshell + cartridge, angled like a real one
  const ang = Math.atan2(dir.y, dir.x) - sx * 0.3;
  ctx.save();
  ctx.translate(joint.x, joint.y); ctx.rotate(ang);
  roundRectPath(ctx, -R * 0.01, -R * 0.032, R * 0.18, R * 0.064, R * 0.012);
  ctx.fillStyle = shadow ? black : gray(0.09); ctx.fill();
  if (!shadow) {
    ctx.strokeStyle = gray(1, 0.14); ctx.lineWidth = 1; ctx.stroke();
    roundRectPath(ctx, R * 0.1, -R * 0.026, R * 0.075, R * 0.052, R * 0.006);
    ctx.fillStyle = gray(0.72); ctx.fill();
    ctx.strokeStyle = gray(0, 0.4); ctx.lineWidth = 1; ctx.stroke();
    ctx.strokeStyle = gray(0.12); ctx.lineWidth = R * 0.009; ctx.lineCap = 'round';
    line(ctx, { x: R * 0.03, y: sx * R * 0.032 }, { x: R * 0.065, y: sx * R * 0.08 }); ctx.stroke();
  }
  ctx.restore();
}

// ---------- The deck ----------
export function createVinyl(root) {
  const layer = el('div', 'viz-layer', root);
  const canvas = el('canvas', 'viz-canvas', layer);
  const ctx = canvas.getContext('2d');
  const kinetic = createKinetic(layer);
  const armOff = document.createElement('canvas');
  const armCtx = armOff.getContext('2d');
  let geo = null, dpr = 1, under = null, over = null;

  // Turntable physics (port of VinylMotion)
  const m = { omega: 0, arm: 0, groove: progress(), lastID: '', lastPos: 0, liftUntil: 0, angle: 0 };
  // Record content + slide-out/in on song change
  let record = null, recordKey = '', pending = null, slideStart = -1, swapped = true;

  function resize(W, H) {
    dpr = fitCanvas(canvas, W, H);
    geo = geometry(W, H);
    const { R, center } = geo;
    // Static layers drawn once: contact shadow underneath; reflections + spindle on top.
    const bw = R * 1.2, bh = R * 2.4;
    const make = () => { const c = document.createElement('canvas'); c.width = Math.ceil(bw * dpr); c.height = Math.ceil(bh * dpr); const x = c.getContext('2d'); x.scale(dpr, dpr); x.translate(0, -(center.y - R * 1.2)); return [c, x]; };
    let x;
    [under, x] = make();
    {
      const cx = center.x + R * 0.02, cy = center.y + R * 0.035;
      const g = x.createRadialGradient(cx, cy, R * 0.92, cx, cy, R * 1.07);
      g.addColorStop(0, 'rgba(0,0,0,0.5)'); g.addColorStop(1, 'rgba(0,0,0,0)');
      x.fillStyle = g; circle(x, cx, cy, R * 1.07); x.fill();
    }
    [over, x] = make();
    {
      const c = center;
      x.save();
      circle(x, c.x, c.y, R * 0.985); x.clip();
      x.globalCompositeOperation = 'screen';
      const stops = [[0, 0], [0.07, 0.34], [0.15, 0], [0.47, 0], [0.55, 0.2], [0.63, 0], [1, 0]];
      let conic;
      if (x.createConicGradient) conic = x.createConicGradient((-40) * Math.PI / 180, c.x, c.y);
      else conic = x.createLinearGradient(c.x, c.y - R, c.x + R, c.y + R);      // iPadOS < 16.1
      stops.forEach(([p, a]) => conic.addColorStop(p, `rgba(255,255,255,${a})`));
      x.beginPath(); x.arc(c.x, c.y, R * 0.985, 0, Math.PI * 2); x.arc(c.x, c.y, geo.labelRadius * 1.02, 0, Math.PI * 2);
      x.fillStyle = conic; x.fill('evenodd');
      const hs = { x: c.x + R * 0.5, y: c.y - R * 0.42 };
      const hot = x.createRadialGradient(hs.x, hs.y, 0, hs.x, hs.y, R * 0.55);
      hot.addColorStop(0, 'rgba(255,255,255,0.16)'); hot.addColorStop(1, 'rgba(255,255,255,0)');
      x.fillStyle = hot; circle(x, hs.x, hs.y, R * 0.55); x.fill();
      x.restore();
      const r = R * 0.024;
      x.fillStyle = 'rgba(0,0,0,0.35)'; circle(x, c.x, c.y, r * 1.7); x.fill();
      const mg = x.createRadialGradient(c.x - r * 0.3, c.y - r * 0.3, 0, c.x - r * 0.3, c.y - r * 0.3, r * 1.2);
      mg.addColorStop(0, gray(0.97)); mg.addColorStop(0.5, gray(0.55)); mg.addColorStop(1, gray(0.22));
      x.fillStyle = mg; circle(x, c.x, c.y, r); x.fill();
    }
    armOff.width = Math.ceil(geo.armBox.w * dpr) + 4; armOff.height = Math.ceil(geo.armBox.h * dpr) + 4;
    recordKey = '';                                   // re-render the record at the new size
    const L = geo.lyrics;
    kinetic.show(L.show);
    if (L.show) kinetic.setBox({ fontSize: L.fontSize, width: L.width, height: L.height, alignment: 'left', cx: L.cx, cy: L.cy });
  }

  function ensureRecord(t) {
    const tr = player.track;
    const px = Math.round(Math.min(2048, Math.max(256, geo.R * 2 * dpr)));
    const tint = settings.vinylColor;
    const key = `${px}|${tr?.id || ''}|${player.artVersion}|${tint}`;
    if (key === recordKey) return;
    recordKey = key;
    const img = makeRecord(px, player.art, tr?.name || '', tr?.artist || '', tint, player.palette.glow);
    if (!record) { record = img; return; }
    if (record.width !== img.width) { record = img; return; }   // resize: swap without sliding
    pending = img; slideStart = t; swapped = false;
  }

  function tick(t, dt, f) {
    const playing = f.playing, pos = position(), id = player.track?.id || '';
    if (id !== m.lastID) { if (m.lastID) m.liftUntil = t + 1.4; m.lastID = id; }
    else if (pos < m.lastPos - 2.5) m.omega = -320;              // skipped back: DJ-style rewind
    m.lastPos = pos;
    const target = playing ? RPM33 : 0, k = playing ? 2.6 : 0.85;
    m.omega += (target - m.omega) * (1 - Math.exp(-k * dt));
    if (!playing && m.omega < 0.4) m.omega = 0;
    if (playing && Math.abs(m.omega - target) < 0.05) m.omega = target;
    const armTarget = (playing && m.omega > RPM33 * 0.55 && t > m.liftUntil) ? 1 : 0;
    m.arm += (armTarget - m.arm) * (1 - Math.exp(-2.2 * dt));
    m.groove += (Math.min(1, Math.max(0, progress())) - m.groove) * (1 - Math.exp(-2.5 * dt));
    m.angle = (m.angle + m.omega * dt * Math.PI / 180) % (Math.PI * 2);   // clockwise
  }

  function frame(f) {
    if (!geo) return;
    const { t, dt } = f;
    tick(t, dt, f);
    ensureRecord(t);
    const { R, center } = geo;
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    const top = center.y - R * 1.2;
    ctx.drawImage(under, 0, top, under.width / dpr, under.height / dpr);

    // Slide the old record off the edge, swap, slide the new one back in.
    let dx = 0;
    const dist = -R * 1.25;
    if (slideStart >= 0) {
      const e = t - slideStart;
      if (e < 0.45) dx = dist * Math.pow(e / 0.45, 2);                       // ease in
      else {
        if (!swapped) { record = pending; pending = null; swapped = true; }
        const p = (e - 0.45) / 0.6;
        if (p >= 1) { slideStart = -1; dx = 0; } else dx = dist * (1 - easeOut3(p));
      }
    }
    if (record) {
      const D = R * 2;
      ctx.save();
      ctx.translate(center.x + ECC * D + dx, center.y);
      ctx.rotate(m.angle);
      ctx.drawImage(record, -(0.5 + ECC) * D, -D / 2, D, D);
      ctx.restore();
    }
    ctx.drawImage(over, 0, top, over.width / dpr, over.height / dpr);
    drawTonearm();
    kinetic.frame(f.pos);
  }

  function drawTonearm() {
    const { R, pivot: P, sx } = geo;
    const restReach = R * 1.13;
    const grooveReach = R * (0.955 - 0.5 * Math.min(1, Math.max(0, m.groove)));
    const reach = restReach + (grooveReach - restReach) * m.arm;
    const dir = armDirection(geo, reach);
    const stylus = { x: P.x + dir.x * R, y: P.y + dir.y * R };
    const headLen = R * 0.17;
    const joint = { x: stylus.x - dir.x * headLen, y: stylus.y - dir.y * headLen };
    const lift = 1 - m.arm;
    // Arm rest post
    const rd = armDirection(geo, restReach);
    const post = { x: P.x + rd.x * R * 0.62, y: P.y + rd.y * R * 0.62 };
    ctx.fillStyle = gray(0.08); circle(ctx, post.x, post.y, R * 0.03); ctx.fill();
    ctx.fillStyle = gray(0.45); circle(ctx, post.x, post.y, R * 0.016); ctx.fill();
    // Shadow: the arm in black, blurred and offset (further away while raised)
    const box = geo.armBox;
    armCtx.setTransform(1, 0, 0, 1, 0, 0);
    armCtx.clearRect(0, 0, armOff.width, armOff.height);
    armCtx.setTransform(dpr, 0, 0, dpr, -box.x * dpr + 2, -box.y * dpr + 2);
    drawArm(armCtx, P, joint, dir, R, sx, true);
    const FAR = 20000;
    ctx.save();
    ctx.shadowColor = 'rgba(0,0,0,0.45)';
    ctx.shadowBlur = (R * 0.01 + lift * R * 0.01) * 2 * dpr;
    ctx.shadowOffsetX = (FAR + sx * R * (0.012 + 0.02 * lift)) * dpr;
    ctx.shadowOffsetY = R * (0.035 + 0.045 * lift) * dpr;
    ctx.drawImage(armOff, box.x - 2 / dpr - FAR, box.y - 2 / dpr, armOff.width / dpr, armOff.height / dpr);
    ctx.restore();
    drawArm(ctx, P, joint, dir, R, sx, false);
  }

  return {
    layer, resize, frame, titleSide: 'right',
    destroy() { layer.remove(); },
  };
}
