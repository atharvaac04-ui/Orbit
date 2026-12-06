// Orbit for iPad — app shell: screens, the frame loop, controls, swipes, settings, keep-awake.
import { player, settings, setSetting, on, emit, now, position, STYLES, STYLE_NAMES, rgba } from './core.js';
import { bands, bass, beats } from './audio.js';
import * as spotify from './spotify.js';
import { createVinyl } from './viz/vinyl.js';
import { createConstellation } from './viz/constellation.js';
import { createHalo } from './viz/halo.js';
import { createMessages } from './viz/messages.js';
import { createAscii } from './viz/ascii.js';
import { createEdgeGlow } from './viz/edgeglow.js';

const $ = id => document.getElementById(id);
const params = new URLSearchParams(location.search);
const DEMO = params.has('demo');
const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const standalone = navigator.standalone === true || matchMedia('(display-mode: standalone)').matches;

const MAKERS = { vinyl: createVinyl, constellation: createConstellation, halo: createHalo, messages: createMessages, ascii: createAscii };
const PAUSE_TO_AMBIENT = 30;     // seconds paused before the calm "paused" screen

let viz = null, glow = null, running = false, lastT = 0, W = 0, H = 0;

// ---------- Screens ----------
function show(id) {
  for (const p of ['ownApp', 'welcome']) $(p).classList.toggle('hidden', p !== id);
}

async function boot() {
  if (params.has('style') && STYLES.includes(params.get('style'))) settings.style = params.get('style');
  if (DEMO) { (await import('./demo.js')).startDemo(); enterStage(); return; }
  const err = await spotify.handleRedirect();
  if (spotify.isConnected() && spotify.configured()) { enterStage(); return; }
  show('welcome');
  const wantInstall = isIOS && !standalone && !sessionStorage.getItem('orbit.skipInstall');
  $('installSteps').classList.toggle('hidden', !wantInstall);
  $('connectStep').classList.toggle('hidden', wantInstall);
  $('welcomeErr').textContent = err || '';
  if (!wantInstall) afterInstall();
}

/** After the Home Screen step: connect, or set up their own Spotify app first. */
function afterInstall() {
  if (sessionStorage.getItem('orbit.openOwnApp') || !spotify.configured()) {
    sessionStorage.removeItem('orbit.openOwnApp');
    openOwnApp();
    return;
  }
  $('ownNote').textContent = spotify.usingOwnApp() ? 'Using your own Spotify app.' : '';
  $('useOwn').textContent = spotify.usingOwnApp() ? 'Change your Spotify app' : 'Have Spotify Premium? Use your own Spotify app';
}

function openOwnApp() {
  show('ownApp');
  $('redirectShow').textContent = spotify.redirectUri();
  $('clientIdInput').value = spotify.ownClientId();
  $('ownBack').classList.toggle('hidden', !spotify.sharedConfigured() && !spotify.usingOwnApp());
  $('ownErr').textContent = '';
}
$('useOwn').onclick = openOwnApp;
$('ownBack').onclick = () => { show('welcome'); $('installSteps').classList.add('hidden'); $('connectStep').classList.remove('hidden'); afterInstall(); };
$('copyRedirect').onclick = async () => {
  try { await navigator.clipboard.writeText(spotify.redirectUri()); $('copyRedirect').textContent = 'Copied ✓'; }
  catch { const r = document.createRange(); r.selectNodeContents($('redirectShow')); getSelection().removeAllRanges(); getSelection().addRange(r); $('copyRedirect').textContent = 'Selected — tap Copy'; }
  setTimeout(() => { $('copyRedirect').textContent = 'Copy'; }, 2500);
};
$('saveOwn').onclick = () => {
  const id = $('clientIdInput').value.trim();
  if (!spotify.validClientId(id)) { $('ownErr').textContent = 'That doesn\'t look like a Client ID. It\'s 32 letters and numbers, on your app\'s Settings page.'; return; }
  spotify.setOwnClientId(id);
  spotify.disconnect();
  spotify.login();
};

$('skipInstall').onclick = () => {
  sessionStorage.setItem('orbit.skipInstall', '1');
  $('installSteps').classList.add('hidden'); $('connectStep').classList.remove('hidden');
  afterInstall();
};
$('connect').onclick = () => spotify.login();

function enterStage() {
  $('stage').classList.remove('hidden');
  show(null);
  startEverything();
}


let started = false;
function startEverything() {
  if (started) return;
  started = true;
  if (!DEMO) spotify.startPolling();
  setStyle(settings.style, false);
  glow = createEdgeGlow($('stage'));
  $('stage').insertBefore(glow.canvas, $('ui'));
  onResize();
  running = true;
  requestAnimationFrame(loop);
  if (!localStorage.getItem('orbit.swipeHint')) {
    localStorage.setItem('orbit.swipeHint', '1');
    setTimeout(() => toast('Swipe to change the visual'), 1500);
  }
}

// ---------- Visualizers ----------
function setStyle(style, announce = true) {
  if (viz && settings.style === style && viz.style === style) return;
  const old = viz;
  viz = MAKERS[style]($('viz'));
  viz.style = style;
  if (W) viz.resize(W, H);
  if (old) old.destroy();
  if (settings.style !== style) setSetting('style', style);
  applyStyleChrome();
  if (announce) toast(STYLE_NAMES[style], true);
}

function applyStyleChrome() {
  const side = viz?.titleSide || 'left';
  const title = $('title');
  title.classList.toggle('hidden', side === 'none');
  title.className = side === 'right' ? 'right' : 'left';
  if (side === 'none') title.classList.add('hidden');
  const back = !viz?.noBackdrop;
  for (const id of ['bd0', 'bd1', 'dim']) $(id).style.visibility = back ? '' : 'hidden';
  glow?.show(settings.edgeGlow && !viz?.noGlow);
}

function cycle(dir) {
  const i = STYLES.indexOf(settings.style);
  setStyle(STYLES[(i + dir + STYLES.length) % STYLES.length]);
}

// ---------- Frame loop ----------
function loop() {
  if (!running) return;
  requestAnimationFrame(loop);
  if (document.hidden) return;
  if (window.innerWidth !== W || window.innerHeight !== H) onResize();
  const t = now();
  const dt = lastT ? Math.min(0.1, Math.max(0, t - lastT)) : 0;
  lastT = t;
  const playing = player.playing;
  const b = bands(t, playing);
  const bs = bass(b);
  beats.update(bs, t);
  const f = { t, dt, pos: position(), playing, bands: b, bass: bs, pal: player.palette };
  try { viz?.frame(f); } catch (e) { console.error(e); }
  if (glow && settings.edgeGlow && !viz?.noGlow) glow.frame(f);
  backdropFrame(t, bs);
  uiFrame(t);
}

// Blurred, slowly drifting album art behind everything
let bdFront = 0, bdVersion = -1;
function backdropFrame(t, bs) {
  if (player.artVersion !== bdVersion) {
    bdVersion = player.artVersion;
    const next = $('bd' + (1 - bdFront)), cur = $('bd' + bdFront);
    if (player.art) {
      next.style.backgroundImage = `url("${player.art.src}")`;
      next.classList.add('on'); cur.classList.remove('on');
      bdFront = 1 - bdFront;
    } else { cur.classList.remove('on'); }
  }
  const s = Math.min(W / 1440, H / 900);
  const sc = 1.35 + 0.05 * Math.sin(t * 0.11) + bs * 0.02;
  const tr = `translate(${(50 * s * Math.sin(t * 0.07)).toFixed(1)}px, ${(36 * s * Math.cos(t * 0.05)).toFixed(1)}px) scale(${sc.toFixed(4)})`;
  for (const id of ['bd0', 'bd1']) { const e = $(id); e.style.transform = tr; }
}

// ---------- Overlay UI ----------
let lastTouch = now(), idle = false, uiKey = '', ambientOn = false;
function uiFrame(t) {
  const isIdle = t - lastTouch > 6;
  if (isIdle !== idle) { idle = isIdle; $('ui').classList.toggle('idle', idle); }
  const tr = player.track;
  const key = `${tr?.id}|${player.playing}|${player.noDevice}|${player.artVersion}`;
  if (key !== uiKey) {
    uiKey = key;
    $('title').querySelector('.n').textContent = tr ? tr.name : 'Nothing playing';
    $('title').querySelector('.a').textContent = tr ? tr.artist : 'Play something on Spotify';
    $('playIcon').setAttribute('d', player.playing ? 'M6.5 4.5h4v15h-4zM13.5 4.5h4v15h-4z' : 'M7 4.5v15l12.5-7.5z');
  }
  const s = Math.max(0.8, Math.min(W / 1440, H / 900) * 1.15);
  const title = $('title');
  title.querySelector('.n').style.fontSize = 22 * s + 'px';
  title.querySelector('.a').style.fontSize = 15 * s + 'px';

  // Calm screen when nothing is playing, or after a long pause
  const nothing = player.noDevice || !tr;
  const longPause = !player.playing && player.pausedSince != null && t - player.pausedSince > PAUSE_TO_AMBIENT;
  const amb = nothing || longPause;
  if (amb !== ambientOn || amb) setAmbient(amb, nothing);
  keepAwake(t);
}

let ambKey = '';
function setAmbient(on, nothing) {
  const k = `${on}|${nothing}|${player.track?.id}|${player.artVersion}`;
  if (k === ambKey) return;
  ambKey = k; ambientOn = on;
  $('ambient').classList.toggle('on', on);
  $('viz').style.opacity = on ? '0' : '1';
  if (glow) glow.canvas.style.opacity = on ? '0' : '1';
  $('title').style.opacity = on ? '0' : '1';
  if (!on) return;
  const cover = $('ambient').querySelector('.cover');
  const tr = player.track;
  cover.classList.toggle('none', !player.art);
  cover.style.backgroundImage = player.art ? `url("${player.art.src}")` : '';
  cover.textContent = player.art ? '' : '♪';
  $('ambient').querySelector('.t1').textContent = nothing ? 'Nothing playing' : tr.name;
  $('ambient').querySelector('.t2').textContent = nothing ? 'Play something in Spotify and Orbit will follow.' : tr.artist;
  $('ambient').querySelector('.t3').textContent = nothing ? '' : 'Paused';
  $('openSpotify').classList.toggle('hidden', !nothing || DEMO);
}
$('openSpotify').onclick = () => spotify.openSpotify();

// Touches: wake the controls, swipe between visuals
let down = null;
$('stage').addEventListener('pointerdown', e => {
  lastTouch = now();
  if (e.target.closest('button')) return;
  down = { x: e.clientX, y: e.clientY, t: now() };
});
$('stage').addEventListener('pointerup', e => {
  lastTouch = now();
  if (!down) return;
  const dx = e.clientX - down.x, dy = e.clientY - down.y, dtm = now() - down.t;
  down = null;
  if (Math.abs(dx) > 60 && Math.abs(dx) > Math.abs(dy) * 1.4 && dtm < 0.8) cycle(dx < 0 ? 1 : -1);
});
$('stage').addEventListener('pointercancel', () => { down = null; });

const control = fn => () => { lastTouch = now(); if (DEMO) emit('demo-' + fn); else spotify[fn](); };
$('play').onclick = control('playPause');
$('next').onclick = control('next');
$('prev').onclick = control('previous');

// ---------- Toast + banner ----------
let toastTimer = null;
function toast(text, withDots = false) {
  const t = $('toast');
  t.querySelector('.name').textContent = text;
  const dots = t.querySelector('.dots');
  dots.innerHTML = withDots ? STYLES.map(s => `<i class="${s === settings.style ? 'on' : ''}"></i>`).join('') : '';
  dots.style.display = withDots ? '' : 'none';
  t.classList.add('on');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => t.classList.remove('on'), 1700);
}

let bannerTimer = null, bannerKind = null;
function banner(text, kind, ms = 0) {
  const b = $('banner');
  clearTimeout(bannerTimer);
  bannerKind = text ? kind : null;
  b.textContent = text || '';
  b.classList.toggle('hidden', !text);
  if (text && ms) bannerTimer = setTimeout(() => { if (bannerKind === kind) banner(null); }, ms);
}
on('spotify-error', kind => {
  if (!kind) { if (bannerKind === 'forbidden' || bannerKind === 'offline') banner(null); return; }
  if (kind === 'forbidden') banner(spotify.usingOwnApp()
    ? 'Spotify refused. Check that your own Spotify app\'s account has Premium and that the Redirect URI matches.'
    : 'Spotify won\'t share playback with Orbit yet. Ask the person who shared Orbit to add your Spotify email — or tap ⋯ › Spotify app › Use my own.', 'forbidden');
  else if (kind === 'offline') banner('Can\'t reach Spotify. Check your Wi-Fi.', 'offline');
  else if (kind === 'control') banner('Spotify didn\'t accept that. Play, pause and skip need Spotify Premium.', 'control', 5000);
});
on('no-device', () => banner('Open Spotify and start a song first, then Orbit can control it.', 'nodevice', 5000));
on('auth-lost', () => { running = false; location.reload(); });

// ---------- Settings sheet ----------
function updateSheet() {
  $('swGlow').classList.toggle('on', settings.edgeGlow);
  for (const b of $('segChat').children) b.classList.toggle('on', Number(b.dataset.v) === settings.chatScheme);
  $('appSub').textContent = spotify.usingOwnApp() ? 'Your own Spotify app' : 'Shared app';
  $('changeApp').textContent = spotify.usingOwnApp() ? 'Change' : 'Use my own';
  for (const b of $('segVinyl').children) b.classList.toggle('on', b.dataset.v === settings.vinylColor);
}
$('more').onclick = () => { lastTouch = now(); updateSheet(); $('sheet').classList.add('on'); };
$('closeSheet').onclick = () => $('sheet').classList.remove('on');
$('sheet').addEventListener('click', e => { if (e.target.id === 'sheet') $('sheet').classList.remove('on'); });
setInterval(() => { if ($('sheet').classList.contains('on')) updateSheet(); }, 1000);
$('swGlow').onclick = () => { setSetting('edgeGlow', !settings.edgeGlow); applyStyleChrome(); updateSheet(); };
$('segVinyl').onclick = e => { const v = e.target.dataset?.v; if (v) { setSetting('vinylColor', v); updateSheet(); } };
$('segChat').onclick = e => { const v = e.target.dataset?.v; if (v != null) { setSetting('chatScheme', Number(v)); updateSheet(); } };
$('changeApp').onclick = () => { sessionStorage.setItem('orbit.openOwnApp', '1'); sessionStorage.setItem('orbit.skipInstall', '1'); spotify.disconnect(); location.reload(); };
let confirmDisconnect = false;
$('disconnect').onclick = () => {
  if (!confirmDisconnect) { confirmDisconnect = true; $('disconnect').textContent = 'Tap again to disconnect'; setTimeout(() => { confirmDisconnect = false; $('disconnect').textContent = 'Disconnect Spotify'; }, 4000); return; }
  spotify.disconnect();
  location.reload();
};

// ---------- Keep the screen on while music plays (+1 minute after pausing) ----------
let lock = null, wantLock = false, videoOn = false;
function keepAwake(t) {
  const want = !document.hidden && (player.playing || (player.pausedSince != null && t - player.pausedSince < 60));
  if (want === wantLock) return;
  wantLock = want;
  if (want) acquire(); else release();
}
async function acquire() {
  if ('wakeLock' in navigator) {
    try { lock = await navigator.wakeLock.request('screen'); lock.addEventListener('release', () => { lock = null; }); return; } catch {}
  }
  const v = $('keepAwake');                 // older iPadOS: a silent, invisible looping video keeps the screen on
  try { await v.play(); videoOn = true; } catch {}
}
function release() {
  lock?.release().catch(() => {}); lock = null;
  if (videoOn) { $('keepAwake').pause(); videoOn = false; }
}
document.addEventListener('visibilitychange', () => {
  if (!document.hidden) { wantLock = false; lastT = 0; }   // re-acquire on return (iPadOS drops it)
});
document.addEventListener('pointerdown', () => { if (wantLock && !lock && !videoOn) acquire(); }, { passive: true });

// ---------- Resize / rotate ----------
function onResize() {
  W = window.innerWidth; H = window.innerHeight;
  viz?.resize(W, H);
  glow?.resize(W, H);
  const s = Math.min(W / 1440, H / 900);
  for (const id of ['bd0', 'bd1']) $(id).style.filter = `blur(${Math.round(80 * s)}px)`;
}
window.addEventListener('resize', () => { clearTimeout(onResize.t); onResize.t = setTimeout(onResize, 120); });
window.addEventListener('orientationchange', () => { for (const ms of [100, 400, 900]) setTimeout(onResize, ms); });
on('settings', k => { if (k === 'style' && viz && viz.style !== settings.style) setStyle(settings.style); });

// iPadOS can briefly fire touchmove scroll/zoom gestures on the page; keep it fixed like an app.
document.addEventListener('touchmove', e => { if (!e.target.closest('#sheet .box, .panel')) e.preventDefault(); }, { passive: false });
document.addEventListener('gesturestart', e => e.preventDefault());

boot();
