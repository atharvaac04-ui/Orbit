// Spotify: one-time login (PKCE — no password or secret is stored), then reading what's playing
// and sending play / pause / skip. Polls gently and keeps a smooth local clock in between.
import { CONFIG } from './config.js';
import { player, position, now, emit, extractPalette, FALLBACK_PALETTE } from './core.js';
import { loadLyrics } from './lyrics.js';

const AUTH = 'https://accounts.spotify.com/authorize';
const TOKEN = 'https://accounts.spotify.com/api/token';
const API = 'https://api.spotify.com/v1';
const SCOPES = 'user-read-playback-state user-modify-playback-state user-read-currently-playing';
const TK = 'orbit.tokens';

export const redirectUri = () => CONFIG.redirectUri || (location.origin + location.pathname.replace(/index\.html$/, ''));
// Two ways to log in:
//  • Shared app: the Client ID in config.js (people you add in your Spotify dashboard, max 5).
//  • Their own app: anyone with Premium makes a free Spotify developer app and pastes its
//    Client ID into Orbit. They're its owner, so no limits and no need to be added by you.
const OWN = 'orbit.clientId';
export const sharedConfigured = () => !!CONFIG.clientId && !/PASTE/i.test(CONFIG.clientId);
export const ownClientId = () => { try { return localStorage.getItem(OWN) || ''; } catch { return ''; } };
export const clientId = () => ownClientId() || (sharedConfigured() ? CONFIG.clientId : '');
export const configured = () => !!clientId();
export const usingOwnApp = () => !!ownClientId();
export const validClientId = id => /^[0-9a-f]{32}$/i.test((id || '').trim());
export function setOwnClientId(id) {
  try { if (id) localStorage.setItem(OWN, id.trim()); else localStorage.removeItem(OWN); } catch {}
}

let tokens = null;
try { tokens = JSON.parse(localStorage.getItem(TK) || 'null'); } catch {}
export const isConnected = () => !!tokens?.refresh;

function saveTokens(t) { tokens = t; try { localStorage.setItem(TK, JSON.stringify(t)); } catch {} }

const b64url = buf => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');

export async function login() {
  const bytes = crypto.getRandomValues(new Uint8Array(48));
  const verifier = b64url(bytes);
  const challenge = b64url(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier)));
  const state = b64url(crypto.getRandomValues(new Uint8Array(12)));
  const cid = clientId();
  localStorage.setItem('orbit.pkce', JSON.stringify({ verifier, state, cid }));
  const q = new URLSearchParams({
    client_id: cid, response_type: 'code', redirect_uri: redirectUri(),
    code_challenge_method: 'S256', code_challenge: challenge, scope: SCOPES, state,
  });
  location.href = `${AUTH}?${q}`;
}

/** Finishes the login when Spotify sends us back with ?code=… Returns an error string or null. */
export async function handleRedirect() {
  const q = new URLSearchParams(location.search);
  if (!q.has('code') && !q.has('error')) return null;
  history.replaceState(null, '', redirectUri());
  if (q.get('error')) return q.get('error') === 'access_denied' ? 'You cancelled the Spotify login.' : 'Spotify login failed.';
  let saved = null;
  try { saved = JSON.parse(localStorage.getItem('orbit.pkce') || 'null'); } catch {}
  localStorage.removeItem('orbit.pkce');
  if (!saved || saved.state !== q.get('state')) return 'Login expired — please tap Connect again.';
  const r = await fetch(TOKEN, {
    method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'authorization_code', code: q.get('code'), redirect_uri: redirectUri(),
      client_id: saved.cid || clientId(), code_verifier: saved.verifier,
    }),
  }).catch(() => null);
  if (!r || !r.ok) return 'Spotify login failed. Check your internet and try again.';
  const j = await r.json();
  saveTokens({ access: j.access_token, refresh: j.refresh_token, exp: Date.now() + (j.expires_in - 60) * 1000, cid: saved.cid || clientId() });
  return null;
}

let refreshing = null;
async function refresh() {
  if (refreshing) return refreshing;
  refreshing = (async () => {
    const r = await fetch(TOKEN, {
      method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams({ grant_type: 'refresh_token', refresh_token: tokens.refresh, client_id: tokens.cid || clientId() }),
    }).catch(() => null);
    if (!r) return false;                         // offline: try again later
    if (!r.ok) {
      if (r.status === 400 || r.status === 401) { disconnect(); emit('auth-lost'); }
      return false;
    }
    const j = await r.json();
    saveTokens({ access: j.access_token, refresh: j.refresh_token || tokens.refresh, exp: Date.now() + (j.expires_in - 60) * 1000, cid: tokens.cid });
    return true;
  })();
  try { return await refreshing; } finally { refreshing = null; }
}

export function disconnect() {
  tokens = null;
  try { localStorage.removeItem(TK); } catch {}
  stopPolling();
}

let backoffUntil = 0;
async function api(method, path, body) {
  if (!tokens) return { status: 0 };
  if (Date.now() < backoffUntil) return { status: 429 };
  if (Date.now() > tokens.exp && !(await refresh())) return { status: 0 };
  const go = () => fetch(API + path, {
    method,
    headers: { Authorization: `Bearer ${tokens.access}`, ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  }).catch(() => null);
  let r = await go();
  if (r && r.status === 401 && (await refresh())) r = await go();
  if (!r) return { status: 0 };
  if (r.status === 429) {
    const wait = Number(r.headers.get('Retry-After')) || 5;
    backoffUntil = Date.now() + Math.min(120, wait) * 1000;
  }
  let json = null;
  if (r.status !== 204) { try { json = await r.json(); } catch {} }
  return { status: r.status, json };
}

// ---------- Reading what's playing ----------
let timer = null, polling = false, inFlight = false;

export function startPolling() {
  polling = true;
  poll();
}
export function stopPolling() { polling = false; clearTimeout(timer); timer = null; }
function schedule(ms) {
  clearTimeout(timer);
  if (polling) timer = setTimeout(poll, ms);
}
export function pollSoon(ms = 350) { schedule(ms); }

document.addEventListener('visibilitychange', () => {
  if (!polling) return;
  if (document.hidden) clearTimeout(timer); else poll();
});

async function poll() {
  if (!polling || inFlight || document.hidden) return;
  inFlight = true;
  const started = now();
  const r = await api('GET', '/me/player?additional_types=track,episode');
  inFlight = false;
  const latency = (now() - started) / 2;
  if (r.status === 200 && r.json) apply(r.json, latency);
  else if (r.status === 204) applyNothing();
  else if (r.status === 403) emit('spotify-error', 'forbidden');
  else if (r.status === 0) emit('spotify-error', 'offline');

  // Gentle polling: every 2.5 s while playing, 5 s when paused, and right when the song should end.
  let next = player.playing ? 2500 : 5000;
  if (r.status === 429) next = Math.max(5000, backoffUntil - Date.now());
  if (r.status === 0) next = 6000;
  if (player.playing && player.track?.duration) {
    const left = (player.track.duration - position()) * 1000;
    if (left > 0 && left < next) next = left + 400;
  }
  schedule(next);
}

function applyNothing() {
  emit('spotify-error', null);
  const was = player.playing || !player.noDevice;
  player.noDevice = true;
  if (player.playing) { player.basePos = position(); player.baseTime = now(); player.playing = false; player.pausedSince = now(); }
  if (was) emit('state');
}

function apply(j, latency) {
  emit('spotify-error', null);
  player.noDevice = false;
  const it = j.item;
  if (!it) { applyNothing(); return; }
  const playing = !!j.is_playing;
  const ep = it.type === 'episode';
  const images = ep ? (it.images || it.show?.images || []) : (it.album?.images || []);
  const info = {
    id: it.id || it.uri || it.name,
    name: it.name || '',
    artist: ep ? (it.show?.name || '') : (it.artists || []).map(a => a.name).join(', '),
    album: ep ? (it.show?.name || '') : (it.album?.name || ''),
    duration: (it.duration_ms || 0) / 1000,
    artUrl: images[0]?.url || '',
  };
  let pos = (j.progress_ms || 0) / 1000;
  if (playing) pos += latency;
  const changed = info.id !== player.track?.id;
  if (changed) {
    player.track = info;
    loadArt(info.artUrl);
    loadLyrics(info);
    emit('track', info);
  }
  const predicted = position();
  if (changed || playing !== player.playing || Math.abs(predicted - pos) > 0.35) {
    player.basePos = pos; player.baseTime = now();
  }
  if (playing !== player.playing) {
    player.playing = playing;
    player.pausedSince = playing ? null : now();
    emit('state');
  }
}

let artToken = 0;
export function loadArt(url) {
  const my = ++artToken;
  if (!url) { player.art = null; player.palette = FALLBACK_PALETTE; player.artVersion++; emit('art'); return; }
  const img = new Image();
  img.crossOrigin = 'anonymous';
  img.decoding = 'async';
  img.onload = () => {
    if (my !== artToken) return;
    player.art = img;
    player.palette = extractPalette(img);
    player.artVersion++;
    emit('art');
  };
  img.onerror = () => {
    if (my !== artToken) return;
    if (img.crossOrigin) {                // image host refused colour reading: still show the cover
      img.removeAttribute('crossorigin'); img.crossOrigin = null; img.src = url; return;
    }
    player.art = null; player.palette = FALLBACK_PALETTE; player.artVersion++; emit('art');
  };
  img.src = url;
}

// ---------- Controls ----------
async function command(method, path) {
  const r = await api(method, path);
  if (r.status === 404) emit('no-device');
  else if (r.status === 403) emit('spotify-error', 'control');
  pollSoon(350);
  setTimeout(() => pollSoon(0), 1300);
}

export function playPause() {
  player.basePos = position(); player.baseTime = now();
  player.playing = !player.playing;                       // react instantly; Spotify confirms on the next poll
  player.pausedSince = player.playing ? null : now();
  emit('state');
  command('PUT', player.playing ? '/me/player/play' : '/me/player/pause');
}
export function next() { command('POST', '/me/player/next'); }
export function previous() { command('POST', '/me/player/previous'); }
export function openSpotify() { location.href = 'spotify:'; }
