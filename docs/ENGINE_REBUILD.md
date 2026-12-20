# Rebuilding the Anikio Native Engine (`lpp-vita` + `FFmpeg-vita`)

Anikio runs on **Option A**: Otakio's modernized `lpp-vita` engine (`Garryth69/lpp-vita`, branch `otakio`) extended with two native C++ modules located in `engine/src/`:

1. **`engine/src/luaPlayer.cpp` (`Player.*`)** — Non-blocking video playback thread backed by `FFmpeg-vita` (`h264_vita` hardware decode via `SceVideodec`, `SceAudioOut`, OpenSSL 1.1.1+ TLS 1.3, HLS `.m3u8` demuxing, custom `Referer`/`User-Agent` HTTP headers, and double-buffered `vita2d` RGBA frame upload capped at 960×544).
2. **`engine/src/luaCrypto.cpp` (`CryptoNative.*`)** — Native OpenSSL EVP bindings (`aesDecrypt` CBC/CTR/ECB, `md5`, `sha256`, `base64Decode`, `rc4`) used by sandboxed anime host extractors.

## Prerequisites

- VitaSDK (`VITASDK=/home/basitali/vitasdk` with `arm-vita-eabi-gcc`)
- `FFmpeg-vita` compiled with `--enable-vita --enable-openssl`
- `libvita2d` (Otakio's font-cached build) + `libcurl` built against OpenSSL 1.1.1+

## Staging & Building

```sh
chmod +x engine/build_engine.sh
./engine/build_engine.sh
```

## Phase 1 Real-Hardware Spike Checklist

Once `source/eboot.bin` is rebuilt and packed with `python3 tools/build_vpk.py`, verify on real PS Vita hardware:
1. Local 720p H.264 `.mp4` playback at smooth 24/30fps with accurate seek & A/V sync.
2. Direct HTTPS (TLS 1.3) HLS `.m3u8` stream requiring a custom `Referer` header.
3. External `.vtt`/`.srt` subtitle rendering via `vita2d` fonts without frame drops.
4. Play 3+ consecutive episodes and check `ux0:data/anikio/log.txt` for zero RAM/VRAM leak.
