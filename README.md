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
  - `player.lua` & `playersheet.lua` — Full-screen Vita video player UI with auto-hiding OSD, ±10s seek, **+85s Skip Intro**, server/quality/subtitle quick sheet, keep-awake, and resume timestamps.
- **Native Engine (`engine/`)**: Extends `lpp-vita` with `Player.*` (`ffmpeg-vita` + `SceVideodec` hardware H.264 + `SceAudiodec` AAC + OpenSSL TLS 1.3 + custom HTTP headers) and `CryptoNative.*` (OpenSSL EVP AES/MD5/SHA-256/RC4).

## Development & Verification

```sh
python3 tools/check_syntax.py
python3 tools/tests/test_system_sandbox.py
python3 tools/run_lua.py tools/tests/test_hls.lua tools/tests/test_subtitles.lua tools/tests/test_extractors.lua
python3 tools/gen_assets.py
python3 tools/build_vpk.py --name Anikio-0.1.0-alpha.vpk
```

## License

**GPLv3** ([LICENSE](LICENSE)), inherited from Otakio / NOBORU / `lpp-vita`. Full third-party notices in [NOTICE.md](NOTICE.md).
