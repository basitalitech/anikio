# Anikio

**Anime player & streaming client for the PlayStation Vita** — built on the [Otakio](https://github.com/Garryth69/otakio) LuaJIT + `lpp-vita` architecture, inspired by Aniyomi.

## Legal Notice

- Anikio is **only a player and library manager**. It does **not host, distribute, or include** any anime or video streams.
- Release VPKs ship with **zero content sources**. Extensions come strictly from user-added sandboxed Lua extension repositories (`index.json` with SHA-256 pinning) or manual extensions in `ux0:data/anikio/extensions/manual/`.
- Support official releases and studios.

## Architecture (Option A)

- **Frontend (LuaJIT)**: Adapted from Otakio's navigation rail, library, categories, themes, sandboxed extensions, backup/restore, and in-app updater (`ANIK00001` / updater `ANIK00002`, data in `ux0:data/anikio/`).
- **Anime Streaming Pipeline**:
  - `hls.lua` — HLS `.m3u8` master/media playlist parser with automatic Vita-safe H.264 variant selection (≤720p default).
  - `subtitles.lua` — Lightweight WebVTT (`.vtt`) and SubRip (`.srt`) parser & cue lookup rendered via `vita2d` fonts.
  - `extractors.lua` — Shared video host extractor utilities (P.A.C.K.E.R. JS unpacker, stream candidate scoring, `CryptoNative` / pure-Lua fallbacks).
  - `player.lua` & `playersheet.lua` — Full-screen Vita video player UI with auto-hiding OSD, ±10s seek, **+85s Skip Intro**, server/quality/subtitle quick sheet, keep-awake, sleep/wake & Wi-Fi drop recovery, and resume timestamps.
  - `servers.lua` — Built-in **Jellyfin / Emby / HTTP / WebDAV** self-hosted media server connector with Vita-safe H.264/AAC transcode profiles and watch-progress sync.
  - `trackers.lua` — **AniList** (GraphQL) & **MyAnimeList** (API v2) watch-progress tracking with Vita-friendly token-file import (`tools/tracker_auth.py`), offline sync queue, and link-only backup/restore.
  - `appupdate.lua` & `source/updater/` — In-app VPK self-updater (`ANIK00002`) backed by GitHub Releases.
- **Native Engine (`engine/`)**: Extends `lpp-vita` with `Player.*` (`ffmpeg-vita` + `SceVideodec` hardware H.264 + `SceAudiodec` AAC + OpenSSL TLS 1.3 + custom HTTP headers + Vita power suspend/resume callbacks), `CryptoNative.*` (OpenSSL EVP AES/MD5/SHA-256/RC4), and `PUT`/`PATCH` HTTP methods.

## Development & Verification

```sh
python3 tools/check_syntax.py
python3 tools/tests/test_system_sandbox.py
python3 tools/run_lua.py \
  tools/tests/test_hls.lua \
  tools/tests/test_subtitles.lua \
  tools/tests/test_extractors.lua \
  tools/tests/test_player.lua \
  tools/tests/test_anime_pipeline.lua \
  tools/tests/test_import_video.lua \
  tools/tests/test_epsaver.lua \
  tools/tests/test_servers.lua \
  tools/tests/test_trackers.lua \
  tools/tests/test_appupdate.lua
python3 tools/gen_assets.py
python3 tools/build_vpk.py
```

## License

**GPLv3** ([LICENSE](LICENSE)), inherited from Otakio / NOBORU / `lpp-vita`. Full third-party notices in [NOTICE.md](NOTICE.md).
