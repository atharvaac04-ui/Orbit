# Orbit — a living-wallpaper music visualizer for Mac + Spotify

A Weyv-style visualizer for macOS. While Spotify plays, Orbit turns your desktop (or the whole screen) into something that moves with the music. It lives in the menu bar (◉): no Dock icon, not in ⌘-Tab.

## Visualizers

Pick one from ◉ → Visualizer, Settings → Visualizers, **⌃⌥1–9** from anywhere, or **1–9 / Tab** in full screen.

| # | Visualizer | What it is |
|---|---|---|
| 1–4 | **Sunburst, Halo Wave, Stardust, Pixel Blocks** | The album cover in a ring of bars that move with the real audio, with kinetic lyrics beside it |
| 5 | **Vinyl Deck** | A big record on the screen edge with the cover as its label. It spins up and coasts down like a real one, and the tonearm moves across the song |
| 6 | **Constellation** | Lyrics land word by word as stars joined into a constellation |
| 7 | **Messages** | The song plays out as an iMessage-style chat (classic or album colours) |
| 8 | **ASCII Art** | The album cover redrawn as live text art: strokes follow its shapes, flat areas are shaded with a brightness ramp, corners get `< > ^ v`, and the background ripples with the bass |
| 9 | **Music Video (ASCII)** | The song's official music video from YouTube, redrawn as live ASCII in sync with Spotify. Needs a free YouTube API key (see below) |

Also: a now-playing card with the Up Next queue, a desktop clock, a glow that travels around the screen edges, full screen (⌃⌥F), ambient mode (goes full screen when you step away), and Keep Screen On While Music Plays.

## Install

1. Get the code: download it from GitHub (Code → Download ZIP) and unzip it, or clone it.
2. In **Terminal**:
   ```bash
   cd path/to/Orbit && bash install.sh
   ```
   If Apple's Command Line Tools aren't installed, a window pops up: click **Install**, wait, then run the command again.
3. The first time:
   - **"Orbit wants to control Spotify"** → **OK** (reads the current song, play/pause/skip).
   - **Screen & System Audio Recording** → turn Orbit on, then quit and reopen it. This is how it hears the music; audio is analysed in memory and never recorded.
   - The install script creates a one-time **"Orbit Local Signing"** certificate, so macOS keeps these permissions when you update. macOS may ask for your Mac password once: type it and click **Always Allow**.

Requirements: macOS 13 Ventura or later and the Spotify desktop app (Free works).

To update later, replace the code and run `bash install.sh` again. Your settings are kept.

## Keyboard shortcuts

Press **?** in full screen, **⌃⌥/** anywhere, or ◉ → Keyboard Shortcuts… for the full list.

| Anywhere | | In full screen | |
|---|---|---|---|
| ⌃⌥F | Full screen | Space | Play / pause |
| ⌃⌥1–9 | Pick a visualizer | ← / → | Previous / next track |
| ⌃⌥V | Next visualizer | 1–9, Tab | Pick a visualizer |
| ⌃⌥P | Play / pause | C | Colours |
| ⌃⌥← / → | Previous / next track | L | Lyrics on / off |
| ⌃⌥M | Hide / show Orbit | B | Wallpaper or blurred cover |
| ⌃⌥L | Unlock widgets to move them | H | Music Video: small preview |
| ⌃⌥D | Next display | ? | Shortcuts |
| ⌃⌥[ / ] | Lyrics or video earlier / later | Esc | Leave full screen |

## Settings

| Tab | What's there |
|---|---|
| General | Audio permission, open at login, keep the screen on, shortcuts |
| Visualizers | Pick a visualizer; only its own options are shown, plus colours and sensitivity |
| Music Video | YouTube key, video source (Brave or built-in), preview, sync, diagnostics |
| Lyrics | This song's lyrics status and sync, global offset, karaoke, your own `.lrc` files |
| Displays | Orbit's main screen, **a different visualizer on each other screen**, widgets, full screen, ambient mode |
| Spotify | Spotify app status and the optional Up Next queue |

## Several screens

- **Main screen:** Settings → Displays, ◉ → Displays, or ⌃⌥D. If that monitor is unplugged, Orbit moves to your MacBook and comes back when you reconnect.
- **A different visualizer on each screen:** Settings → Displays → Other screens (or ◉ → Displays → Also on …). For example, Vinyl Deck on the MacBook and Music Video on the monitor. Each visualizer can be on one screen at a time, and ASCII Art and Music Video count as one.

## Lyrics

- Synced lyrics come from [LRCLIB](https://lrclib.net), a free community database. Songs with only plain lyrics get estimated timing.
- **Out of sync for one song?** ⌃⌥[ earlier, ⌃⌥] later. Orbit remembers it per song.
- **Missing or wrong?** Put `Artist - Title.lrc` in `~/Music/Orbit Lyrics`, then Settings → Lyrics → **Search again**. Your files always win.

## Music Video setup (free, about 3 minutes)

1. Go to console.cloud.google.com and sign in with any Google account.
2. Create a project, open **APIs & Services → Library**, search **YouTube Data API v3** and click **Enable**.
3. Open **APIs & Services → Credentials → Create credentials → API key**. Under API restrictions choose **YouTube Data API v3**; application restrictions: **None**.
4. Orbit → Settings → **Music Video** → paste the key.

How it picks the video: it searches for the official music video (or, for film songs, the "video song" with the film's name), then scores each result. It requires the song's title and one of its artists (or the film), prefers official, label or artist channels, checks the length against the song, and rules out lyric videos, audio uploads, remixes, covers, Shorts and re-uploads. Each new song uses one search (about 100 new songs a day on the free allowance); Orbit remembers the choice. Wrong video? **Try the next one**. Out of sync? **Video sync** or ⌃⌥[ / ].

**Video source.** **Brave** (default if installed) plays the video in a separate, private Brave window just for Orbit, with its own profile in `~/Library/Application Support/Orbit/BraveWindow`, so it never touches your own Brave. It opens in the bottom-left; move or cover it as you like, and Orbit never moves it. Brave Shields block most ads, and both sources skip or fast-forward any ad that gets through. Orbit's Brave doesn't take your keyboard's play/pause key. **Built-in player** uses YouTube's embedded player inside Orbit.

## Optional: the Up Next queue

Spotify's app doesn't share its queue, so this one feature uses Spotify's Web API (a Spotify developer app needs **Premium**).

1. <https://developer.spotify.com/dashboard> → **Create app**. Redirect URI: `http://127.0.0.1:8974/callback`. Tick **Web API**.
2. Copy the **Client ID** into Orbit → Settings → Spotify, then click **Connect Spotify**.

## Troubleshooting

- **Allow Orbit under Automation.** System Settings → Privacy & Security → Automation → Orbit → turn on **Spotify**.
- **Visuals aren't following the music.** System Settings → Privacy & Security → Screen & System Audio Recording → Orbit on, then quit and reopen Orbit.
- **Permissions or password prompts after every update.** Check the install output says *Signed with "Orbit Local Signing"*. If it says *ad-hoc*, the certificate step failed. Run the install again, and accept the password prompt.
- **Uninstall.** Quit Orbit from the menu bar and delete `Orbit.app` from Applications.
