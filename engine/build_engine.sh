#!/usr/bin/env bash
# Reproducible VitaSDK build helper for Anikio's custom lpp-vita engine (Option A).
# Requires: VITASDK installed (e.g. /home/basitali/vitasdk), git, make, pkg-config.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${WORK:-$ROOT/engine/_build}"
VITASDK="${VITASDK:-/usr/local/vitasdk}"
export PATH="$VITASDK/bin:$PATH"

echo "[1/4] Checking VitaSDK toolchain at $VITASDK"
command -v arm-vita-eabi-gcc >/dev/null || { echo "arm-vita-eabi-gcc not found in PATH"; exit 1; }

mkdir -p "$WORK"

echo "[2/4] Fetching FFmpeg-vita (SceVideodec H.264 HW + OpenSSL TLS 1.3 + HLS)"
if [ ! -d "$WORK/FFmpeg-vita" ]; then
  git clone --depth 1 https://github.com/fish47/FFmpeg-vita.git "$WORK/FFmpeg-vita"
fi

echo "[3/4] Fetching lpp-vita (otakio branch base)"
if [ ! -d "$WORK/lpp-vita" ]; then
  git clone --depth 1 -b otakio https://github.com/Garryth69/lpp-vita.git "$WORK/lpp-vita"
fi

echo "[4/4] Staging Anikio native modules (luaPlayer.cpp, luaCrypto.cpp)"
cp "$ROOT/engine/src/luaPlayer.cpp" "$WORK/lpp-vita/source/luaAnikioPlayer.cpp"
cp "$ROOT/engine/src/luaCrypto.cpp" "$WORK/lpp-vita/source/luaCrypto.cpp"

cat <<'EOF'
Staged successfully in engine/_build/!
Next steps to compile source/eboot.bin:
  1. Build & install FFmpeg-vita into $VITASDK/arm-vita-eabi with --enable-vita --enable-openssl --enable-demuxer=hls,mov,matroska,mpegts
  2. Wire luaPlayer_init(L) and luaCrypto_init(L) in lpp-vita/source/main.cpp and add -lavformat -lavcodec -lswscale -lswresample -lavutil to Makefile
  3. Run: make -C engine/_build/lpp-vita -j$(nproc)
  4. Copy engine/_build/lpp-vita/eboot_unsafe.bin -> source/eboot.bin
EOF
