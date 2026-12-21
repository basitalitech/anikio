<h1 align="center">Anikio</h1>

<p align="center">
  <strong>Anime player and streaming client for the PlayStation Vita</strong><br>
  Based on <a href="https://github.com/Garryth69/otakio">Otakio</a> (forked from <a href="https://github.com/Creckeryop/NOBORU">NOBORU</a>), inspired by Aniyomi.
</p>

<p align="center">
  <a href="https://github.com/basitalitech/anikio/releases/latest"><img src="https://img.shields.io/github/v/release/basitalitech/anikio?style=flat-square" alt="Latest Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPLv3-blue?style=flat-square" alt="GPLv3 License"></a>
  <img src="https://img.shields.io/badge/platform-PS%20Vita-003791?style=flat-square" alt="Platform: PS Vita">
</p>

<p align="center">
  <img src="docs/screenshots/livearea.jpg" alt="Anikio — Anime player for PS Vita" width="720">
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#installation">Installation</a> ·
  <a href="#adding-extensions">Extensions</a> ·
  <a href="#player-controls">Controls</a> ·
  <a href="#building">Building</a> ·
  <a href="#disclaimer">Disclaimer</a>
</p>

---

## Features

- **Library & Categories** — Organize your anime with custom categories, sorting, filters, watch history, and episode resume timestamps.
- **Hardware Video Player** — Smooth playback up to 720p H.264 / AAC on PS Vita with HLS (`.m3u8`) and direct streams, `.vtt` / `.srt` subtitles, Skip Intro (+85s), server & quality switching, touch scrubber, auto-next countdown, and sleep/wake recovery.
- **Offline Downloads** — Save episodes (MP4 or HLS) and subtitles to `ux0:` or `uma0:` for offline watching.
- **Self-Hosted Media Servers** — Connect to **Jellyfin**, **Emby**, **HTTP**, or **WebDAV** servers with Vita-safe transcoding and watch-progress sync.
- **Local Video Playback** — Play `.mp4`, `.mkv`, `.m4v`, `.ts`, `.webm`, and `.m3u8` files from `ux0:data/anikio/import/` (or `uma0:data/anikio/import/`) with automatic sidecar subtitle matching.
- **Watch-Progress Trackers** — Sync watched episodes with **AniList** and **MyAnimeList**, with an offline retry queue and a PC helper script (`tools/tracker_auth.py`).
- **Lua Source Extensions** — Content sources are small sandboxed Lua scripts installed from user-added repositories (such as `basitalitech/anikio-extensions`).
- **Themes & Languages** — 9 built-in themes and 16 interface languages (English, Portuguese (Brazil), Spanish, French, German, Italian, Russian, Japanese, Chinese (Simplified & Traditional), Korean, Indonesian, Vietnamese, Thai, Turkish, and Polish).
- **Backups & In-App Updates** — Back up and restore your library, watch progress, settings, servers, and tracker links, and update Anikio directly from the app.
- **Zero Telemetry** — No analytics, tracking, or user data is collected or sent anywhere.

---

## Installation

1. Download the latest `.vpk` file from the [Releases](https://github.com/basitalitech/anikio/releases/latest) page (you can verify it against `SHA256SUMS.txt`).
2. Install the `.vpk` using **VitaShell** on a PS Vita running **HENkaku / Ensō**.
3. Open Anikio and complete the short first-launch setup (language, active source languages, adult content filter, preferred video quality, confirm button, and theme).
4. On the final setup screen, choose **Install recommended sources** to add the companion extension repository, or skip it to configure extensions or a media server later.

> [!NOTE]
> Your library, settings, and backups are stored in `ux0:data/anikio/` and remain intact when updating over an older install.

---

## Adding Extensions

Anikio ships with **no built-in content sources**. Sources come from extension repositories containing an `index.json` and `.lua` files (such as `basitalitech/anikio-extensions`), or manual `.lua` files copied to `ux0:data/anikio/extensions/manual/`.

To add a repository on your PS Vita:

1. Open **Extensions** and press <kbd>Select</kbd>, or go to **More → Extensions → Repositories**.
2. Select **Add repository** and enter `user/repository` (e.g. `basitalitech/anikio-extensions`) or a direct URL to an `index.json` file.
3. Open the **Available** tab (<kbd>□</kbd>), filter languages with <kbd>Start</kbd>, and install sources with <kbd>✕</kbd>.

Want to write your own extension? See [docs/ANIME_EXTENSIONS.md](docs/ANIME_EXTENSIONS.md).

---

## Media Servers, Local Videos & Trackers

- **Media Servers:** Open **More → Media Servers** to add a Jellyfin, Emby, HTTP directory, or WebDAV server. Added servers appear alongside your other sources in **Browse**.
- **Local Videos:** Copy video files (alongside matching `.srt`, `.vtt`, or `.ass` subtitles) into `ux0:data/anikio/import/` or `uma0:data/anikio/import/` via VitaShell FTP/USB, then open the **Import** tab.
- **AniList & MyAnimeList:** Configure in **More → Trackers**, or run `python3 tools/tracker_auth.py` on a PC to generate a token file (`anilist_token.txt` / `mal_token.txt`) and copy it to `ux0:data/anikio/`.

---

## Player Controls

| Input | Action |
|---|---|
| <kbd>✕</kbd> / <kbd>Start</kbd> | Play / Pause |
| <kbd>○</kbd> | Close player (or cancel Auto-Next) |
| <kbd>←</kbd> / <kbd>→</kbd> | Seek ±10s (hold to accelerate) |
| <kbd>↑</kbd> / <kbd>↓</kbd> | Volume ±5% |
| <kbd>□</kbd> | Skip intro (+85s) |
| <kbd>△</kbd> | Player options (server, quality, subtitles, aspect ratio, episodes) |
| <kbd>L</kbd> / <kbd>R</kbd> | Previous / Next episode |
| **Touch** | Tap to toggle overlay · drag scrubber to seek · double-tap edges to seek |

---

## Building

Packing a release `.vpk` from `source/` requires Python 3 (with `pillow` for asset scripts) and LuaJIT for running tests:

```sh
python3 tools/check_syntax.py
python3 tools/tests/test_system_sandbox.py
python3 tools/build_vpk.py
```

The custom engine binary (`source/eboot.bin`) builds on Otakio's `lpp-vita` engine extended with `FFmpeg-vita` (`SceVideodec` H.264, `SceAudiodec` AAC, OpenSSL TLS 1.3) and Anikio's native C++ modules in `engine/src/`. See [docs/ENGINE_REBUILD.md](docs/ENGINE_REBUILD.md) for full rebuild instructions.

---

## Disclaimer

> [!IMPORTANT]
> Anikio is strictly a video player and library manager. It does **not** host, distribute, or include any anime, video streams, or content sources. This project has no affiliation with any website, studio, or third-party extension repository. Users are responsible for the content they access through the app. Please support the studios and buy official releases.

---

## Credits & License

- **Based on:** [Otakio](https://github.com/Garryth69/otakio) by Garryth69 and [NOBORU](https://github.com/Creckeryop/NOBORU) by Creckeryop.
- **Engine & Libraries:** `lpp-vita`, `FFmpeg-vita`, VitaSDK, `libvita2d`, LuaJIT, curl, OpenSSL, libpng, libjpeg, libwebp, libavif, dav1d, and `stb_image`. See [NOTICE.md](NOTICE.md) for complete third-party credits and licenses.
- **License:** Licensed under the **GNU General Public License v3.0 (GPLv3)** (see [LICENSE](LICENSE)), inherited from Otakio, NOBORU, and `lpp-vita`. Anyone distributing modified versions or VPKs must also make the corresponding source code available, including any engine changes.
