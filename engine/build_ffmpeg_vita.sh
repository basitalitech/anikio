#!/usr/bin/env bash
# Cross-compiles FFmpeg-vita for PS Vita into engine/_build/prefix
# Enables SceVideodec (h264_vita), SceAudiodec (aac_vita, mp3_vita), OpenSSL TLS 1.3, and HLS/MP4/MKV.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VITASDK="${VITASDK:-/home/basitali/vitasdk}"
export PATH="$VITASDK/bin:$PATH"
PREFIX="$ROOT/engine/_build/prefix"
SRC="$ROOT/engine/_build/FFmpeg-vita"
BUILD="$ROOT/engine/_build/ffmpeg-obj"

mkdir -p "$PREFIX" "$BUILD"
cd "$BUILD"

"$SRC/configure" \
  --prefix="$PREFIX" \
  --target-os=vita \
  --arch=arm \
  --cpu=cortex-a9 \
  --enable-cross-compile \
  --cross-prefix="$VITASDK/bin/arm-vita-eabi-" \
  --sysroot="$VITASDK/arm-vita-eabi" \
  --extra-cflags="-O2 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard -Wno-incompatible-pointer-types -Wno-implicit-function-declaration -Wno-int-conversion -I$VITASDK/arm-vita-eabi/include" \
  --extra-ldflags="-L$VITASDK/arm-vita-eabi/lib" \
  --enable-static \
  --disable-shared \
  --disable-programs \
  --disable-doc \
  --disable-debug \
  --disable-avdevice \
  --disable-postproc \
  --disable-avfilter \
  --disable-encoders \
  --disable-muxers \
  --disable-devices \
  --disable-bsfs \
  --enable-bsf=h264_mp4toannexb,extract_extradata,aac_adtstoasc \
  --disable-protocols \
  --enable-protocol=file,http,https,tls,tcp,crypto,hls,data \
  --disable-demuxers \
  --enable-demuxer=hls,mov,matroska,mpegts,mp3,aac,ogg,flac,webvtt,srt \
  --disable-decoders \
  --enable-decoder=h264_vita,h264,aac_vita,aac,mp3_vita,mp3,opus,vorbis,flac \
  --disable-parsers \
  --enable-parser=h264,aac,mpegaudio,opus,vorbis \
  --enable-vita \
  --enable-openssl \
  --enable-zlib \
  --enable-pthreads \
  --enable-neon \
  --enable-asm

make -j"$(nproc)"
make install
echo "FFmpeg-vita installed into $PREFIX"
