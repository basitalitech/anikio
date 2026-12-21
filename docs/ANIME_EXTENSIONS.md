# Writing an Anikio Extension

Anikio extensions are sandboxed Lua scripts (following the Otakio / Aniyomi extension model). Release VPKs ship with **zero built-in content sources** — users add extension repositories (`index.json` with SHA-256 verification) or place manual scripts in:

```
ux0:data/anikio/extensions/manual/<name>.lua
```

## Metadata Header

Every extension begins with comment metadata used by extension repositories and the Extensions screen:

```lua
-- @id anikio.example
-- @name Example Anime
-- @lang en
-- @version 1
-- @nsfw false
-- @baseUrl https://example.com
```

## Parser Contract

An extension creates a `Parser` instance, implements the anime browsing/episode/stream callbacks, and returns it:

```lua
local p = Parser:new("Example Anime", "https://example.com", "ENG", "ANIKIO_EXAMPLE", 1)

function p:getPopularAnime(page, dt)
    -- append items via CreateManga(title, link, coverUrl, p.ID, rawLink)
    -- set dt.NoPages = true on the last page
end

p.getLatestAnime = p.getPopularAnime

function p:searchAnime(query, page, dt)
    -- query arrives URL-encoded; Engines.decodeSearch(query) decodes it
end

function p:getEpisodes(anime, dt)
    -- dt.Description = "..."
    -- append oldest first: { Name = "Episode 1", Link = "/ep/1", DurationMs = 1440000, Manga = anime }
end

function p:getEpisodeStreams(episode, dt)
    -- Return EITHER direct HLS/MP4 streams:
    dt[#dt + 1] = {
        url = "https://cdn.example.com/ep1/master.m3u8",
        quality = "720p",
        format = "hls",
        server = "Main CDN",
        subOrDub = "sub",
        headers = { ["Referer"] = "https://example.com/" },
        subtitles = { { label = "English", lang = "en", url = "https://cdn.example.com/ep1/en.vtt" } }
    }
    -- OR embed URLs (resolved automatically by Anikio's shared Extractors):
    dt[#dt + 1] = { embed = "https://filemoon.sx/e/abc123", server = "Filemoon", subOrDub = "sub" }
end

return p
```

See [docs/sample_extension.lua](sample_extension.lua) for a complete runnable reference extension.

## Built-in Helpers Available in the Sandbox

- **`Http`**: `get`, `post`, `getDocument`, `getJson`, `encode`, `base64decode` (OpenSSL TLS 1.3 + cookie reuse).
- **`Html` & `Json`**: Native C HTML/CSS selector parser (`HtmlNative`) and JSON decoder (`JsonNative`).
- **`HLS`**: `parseMaster`, `pickBestVariant`, `isVitaSafeCodec` (automatically selects Vita-safe ≤720p 8-bit H.264 variants).
- **`Extractors`**:
  - Built-in host extractors: `jwpacked` (Filemoon / StreamWish / VidHide / Luluvdo / FileLions), `mp4upload`, `streamtape`.
  - Utilities: `Extractors.unpackPacker(js)`, `Extractors.extractFromHtml(html, baseUrl, opts)`, `Extractors.base64Decode(s)`, `Extractors.rc4(data, key)`, `Extractors.aesDecrypt(cipher, key, iv, mode)`.
- **`CryptoNative`**: Native OpenSSL EVP (`aesDecrypt` CBC/CTR/ECB, `md5`, `sha256`, `base64Decode`, `rc4`).

## Testing Locally on PC

```sh
python3 tools/probe_anime.py docs/sample_extension.lua
```

## Guidelines & Limits

- Never bypass CAPTCHAs, anti-bot challenges, paywalls, or DRM.
- Prefer streams ≤720p 8-bit H.264 + AAC for smooth PS Vita hardware decoding (`h264_vita` / `aac_vita`). Streams above 720p are blocked by the player to prevent Vita decode stalls.
