# Orbit v2 — a desktop music visualizer for Mac + Spotify

> **What's new in v2:** ASCII Art and Messages visualizers, a glow that travels around the screen edges, Constellation and Vinyl Deck improvements, a display picker for external monitors, much better lyrics (smarter matching, your own .lrc files, per-song sync, fast/rap songs), ambient mode, and Keep Screen On While Music Plays.

A Weyv-style "living wallpaper" for macOS. While Spotify plays, your desktop shows:

- **The visualizer.** The album cover sits in a circle with a ring of bars around it that move with the real audio. A glow takes its colour from the cover. There are 4 styles: Sunburst, Halo Wave, Stardust and Pixel Blocks.
- **Kinetic lyrics.** Big words beside the cover appear one at a time, in time with the song. Small words like "I", "it" and "for" are drawn smaller and the important words bigger, as in *I DID IT FOR LOVE*.
- **Now-playing card.** A spinning record, the song title and artist, play/pause/skip buttons, a progress bar you can click, and the "Up Next" queue.
- **Desktop clock** in the top-right corner.
- **Vinyl Deck** style. A large amber record sits on the edge of the screen, half on and half off. The song's cover is printed on the label. The record spins at 33⅓ rpm with real inertia: it spins up when you press play and coasts down when you pause. The tonearm drops onto the record, moves inward as the song plays, and lifts back to its rest when you pause.
- **Constellation** style. Lyrics land one word at a time, in time with the song, as gold stars joined into a constellation. A red comet star marks the current word, and each new verse chunk starts a fresh star map.
- **Messages** style. The song plays out as an iMessage-style chat: lyric lines arrive as bubbles that type in word by word, with a "typing…" bubble in the pauses, the song as a shared card, and read receipts. Choose classic iMessage colours or colours from the album.
- **ASCII Art** style. The album cover redrawn as live text art across the whole screen, in the cover's own colours. Strokes follow the cover's shapes, a ring of light pulses out from the brightest spot on every beat, and the background wiggles and ripples with the bass. On a song change, the old cover scrambles away and the new one decodes in. No lyrics.
- **Keep screen on.** Menu bar → Keep Screen On While Music Plays. Your Mac won't dim, start the screen saver or auto-lock while Spotify plays.
- **Screen edge glow.** Streaks of light in the album's colour travel around the edges of the screen, faster with the bass. Turn it on or off from ◉ → Screen Edge Glow.
- **Full-screen mode** (⌃⌥F). Shows just your wallpaper and Orbit, with desktop icons, the Dock, the menu bar and windows all hidden. Press B to switch to a blurred-cover background.
- **Ambient mode.** If you step away while music plays, Orbit goes full screen like a screen saver. Any key, click or mouse movement brings you back.

The widgets sit on your wallpaper, behind all your windows, on every desktop Space. They don't appear in ⌘-Tab or the Dock. Orbit itself lives in the menu bar (◉).

## Install (one command)

1. Unzip `Orbit.zip`, for example into Downloads.
2. Open **Terminal** and run:

   ```bash
   cd ~/Downloads/Orbit && bash install.sh
   ```

   If Apple's Command Line Tools aren't installed yet, a window pops up. Click **Install**, wait for it to finish, then run the same command again.
3. Answer two permission prompts the first time:
   - **"Orbit wants to control Spotify"** → **OK**. This lets Orbit read the current song and send play, pause and skip.
   - **Screen & System Audio Recording** → turn Orbit on in System Settings, then click ◉ → **Restart Orbit**. This is how it hears the music. Audio is analysed in memory and never recorded or uploaded.

   Until you allow audio, the visualizer still moves, using a built-in animation instead of your music.

Requirements: macOS 13 Ventura or later, and the Spotify desktop app. Spotify Free works too.

## Using it

| Do this | How |
|---|---|
| Move widgets | Menu bar ◉ → *Unlock to Move Widgets* (or ⌃⌥L), drag them, then lock again |
| Resize | Settings → size sliders |
| Change visualizer | ⌃⌥V, or ◉ → Visualizer (includes **Vinyl Deck**) |
| Vinyl side / size / colour | Settings → Vinyl Deck |
| Full screen | ⌃⌥F · Space play/pause · ←/→ skip · V style · C colours · L lyrics · Esc exit |
| Hide everything | ⌃⌥M |
| Play/pause, skip from anywhere | ⌃⌥P, ⌃⌥←, ⌃⌥→ |
| Lyrics early or late? | Settings → Lyrics → timing offset |
| Start with your Mac | Settings → General → *Open Orbit at login* |

Lyrics come from [LRCLIB](https://lrclib.net), a free community database. Songs without synced lyrics show their title instead.

## Lyrics tips

- **Out of sync for one song?** Press ⌃⌥[ (earlier) or ⌃⌥] (later). Orbit remembers it for that song.
- **Missing or wrong lyrics?** Put a `.lrc` file named `Artist - Title.lrc` in `~/Music/Orbit Lyrics`, then Settings → Lyrics → **Search again**. Your files always win.
- **No lyrics at all?** Constellation drops a star on each beat, and Messages and the ring styles still react to the music.

## More than one display

Settings → **Display**, or ◉ → **Show On Display**, or press ⌃⌥D. If that monitor is unplugged, Orbit moves to your MacBook and comes back when you reconnect.

## Optional: the "Up Next" queue

Spotify's desktop app doesn't share its queue, so this one feature uses Spotify's Web API. Spotify now requires a **Premium** account to create a developer app.

1. Go to <https://developer.spotify.com/dashboard> and click **Create app**. Use any name and description.
2. For **Redirect URI**, paste exactly: `http://127.0.0.1:8974/callback`
3. Tick **Web API** and save. Then copy the **Client ID**. You don't need the secret.
4. Open Orbit **Settings** → Spotify, paste the Client ID, and click **Connect Spotify**. Then approve access in your browser.

Everything else works without this.

## Troubleshooting

- **The card says to allow Orbit under Automation.** Go to System Settings → Privacy & Security → Automation → Orbit, and turn on **Spotify**.
- **The visualizer isn't following the music.** Go to System Settings → Privacy & Security → Screen & System Audio Recording, turn on Orbit, then quit and reopen it. After a rebuild, macOS may ask again, because each build is a "new" app to macOS.
- **Rebuild or update.** Run `bash install.sh` again. Your settings are kept. After a rebuild, macOS may ask once more for audio access, and for the Keychain entry that holds your Spotify sign-in. Click **Always Allow**.
- **Uninstall.** Quit Orbit from the menu bar and delete `Orbit.app` from Applications.
