# Rebuilding the Anikio Native Engine (`lpp-vita` + `FFmpeg-vita`)

Anikio's engine binary (`source/eboot.bin`) is built on Otakio's modernized `lpp-vita` engine (`Garryth69/lpp-vita`, branch `otakio`) extended with two native C++ modules in `engine/src/`:

1. **`engine/src/luaPlayer.cpp` (`Player.*`)** — 3-thread non-blocking video player (`anikio_demux`, `anikio_video`, `anikio_audio`) backed by `FFmpeg-vita`:
   - Hardware H.264 decoding (`h264_vita` via `SceVideodec`) into 16-bit `BGR565LE` double-buffered GPU-scaled `vita2d` textures.
   - Hardware AAC/MP3 audio decoding (`aac_vita` / `mp3_vita` via `SceAudiodec`) outputting 48 kHz stereo to `SceAudioOut` as the master A/V sync clock.
   - OpenSSL 1.1.1+ TLS 1.3, HLS (`.m3u8`) / MP4 / MKV / MPEG-TS demuxing, custom HTTP headers (`Referer`, `User-Agent`, `Authorization`), and Vita power suspend/resume callbacks.
2. **`engine/src/luaCrypto.cpp` (`CryptoNative.*`)** — Native OpenSSL EVP bindings (`aesDecrypt` CBC/CTR/ECB, `md5`, `sha256`, `base64Decode`, `rc4`) used by sandboxed extensions.

## Prerequisites

- [VitaSDK](https://vitasdk.org/) installed with `VITASDK` set in your environment (defaults to `/usr/local/vitasdk`) and `arm-vita-eabi-gcc` available in `PATH`.
- `git`, `make`, `cmake`, `pkg-config`, and standard build tools.
- `libvita2d` (with `engine/patches/libvita2d-otakio.patch`) and `libcurl` built against OpenSSL 1.1.1+.

## Staging & Building

1. Fetch `FFmpeg-vita`, `lpp-vita` (`otakio` branch), and stage Anikio's native C++ modules into `engine/_build/`:

```sh
chmod +x engine/build_engine.sh engine/build_ffmpeg_vita.sh
./engine/build_engine.sh
```

2. Cross-compile `FFmpeg-vita` into `engine/_build/prefix`:

```sh
./engine/build_ffmpeg_vita.sh
```

3. Wire `luaPlayer_init(L)` and `luaCrypto_init(L)` into `engine/_build/lpp-vita/source/main.cpp`, link against the built FFmpeg libraries (`-lavformat -lavcodec -lswscale -lswresample -lavutil`), compile, and copy the resulting binary:

```sh
make -C engine/_build/lpp-vita -j"$(nproc)"
cp engine/_build/lpp-vita/eboot_unsafe.bin source/eboot.bin
```

4. Pack a VPK with the rebuilt engine:

```sh
python3 tools/build_vpk.py
```

## Hardware Verification Checklist

After rebuilding `source/eboot.bin`, verify on a PS Vita:

1. Local 720p H.264 `.mp4` playback at smooth 24/30 fps with accurate seeking and A/V sync.
2. HTTPS (TLS 1.3) HLS `.m3u8` streaming with a custom `Referer` header.
3. External `.vtt` and `.srt` subtitle rendering without frame drops.
4. Back-to-back playback across multiple episodes and sleep/wake recovery, checking `ux0:data/anikio/log.txt` for errors or memory leaks.
