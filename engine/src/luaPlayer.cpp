/*
 * Anikio Native Video Player Module (Player.*) for lpp-vita
 * Uses FFmpeg-vita (SceVideodec hardware H.264 + OpenSSL TLS 1.3 + HLS .m3u8 + custom headers)
 * with double-buffered vita2d RGBA texture blitting and SceAudioOut playback.
 *
 * Build requirement: Link against ffmpeg-vita (libavformat, libavcodec, libswscale, libswresample,
 * libavutil) built with OpenSSL 1.1.1+ and Vita hardware H.264 (h264_vita), plus vita2d & SceAudio.
 */

#include <atomic>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include <psp2/audioout.h>
#include <psp2/kernel/processmgr.h>
#include <psp2/kernel/threadmgr.h>
#include <psp2/sysmodule.h>
#include <vita2d.h>

extern "C" {
#include <lua.h>
#include <lauxlib.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

namespace {

enum class PlayerState {
    IDLE,
    OPENING,
    BUFFERING,
    PLAYING,
    PAUSED,
    ENDED,
    ERROR
};

struct PlayerContext {
    std::mutex mu;
    std::atomic<PlayerState> state{PlayerState::IDLE};
    std::atomic<bool> stopRequested{false};
    std::atomic<bool> paused{false};
    std::atomic<int64_t> seekTargetMs{-1};
    std::atomic<int64_t> positionMs{0};
    std::atomic<int64_t> durationMs{0};
    std::atomic<int64_t> bufferedMs{0};
    std::atomic<int> volume{100};

    std::string url;
    std::string headersRaw;
    std::string userAgent;
    std::string lastError;
    int64_t startMs = 0;
    bool hwAccel = true;

    int videoW = 0;
    int videoH = 0;
    vita2d_texture *tex = nullptr;
    std::vector<uint8_t> stagingRgba;
    bool frameDirty = false;

    SceUID workerThread = -1;
};

static PlayerContext g_player;

static const char *stateToString(PlayerState st) {
    switch (st) {
        case PlayerState::IDLE:      return "idle";
        case PlayerState::OPENING:   return "opening";
        case PlayerState::BUFFERING: return "buffering";
        case PlayerState::PLAYING:   return "playing";
        case PlayerState::PAUSED:    return "paused";
        case PlayerState::ENDED:     return "ended";
        case PlayerState::ERROR:     return "error";
    }
    return "idle";
}

static int interruptCallback(void *opaque) {
    auto *ctx = static_cast<PlayerContext *>(opaque);
    return ctx->stopRequested.load() ? 1 : 0;
}

static int playerWorker(SceSize /*args*/, void * /*argp*/) {
    g_player.state = PlayerState::OPENING;

    AVFormatContext *fmtCtx = avformat_alloc_context();
    fmtCtx->interrupt_callback.callback = interruptCallback;
    fmtCtx->interrupt_callback.opaque = &g_player;

    AVDictionary *opts = nullptr;
    if (!g_player.headersRaw.empty()) {
        av_dict_set(&opts, "headers", g_player.headersRaw.c_str(), 0);
    }
    if (!g_player.userAgent.empty()) {
        av_dict_set(&opts, "user_agent", g_player.userAgent.c_str(), 0);
    }
    av_dict_set(&opts, "reconnect", "1", 0);
    av_dict_set(&opts, "reconnect_streamed", "1", 0);
    av_dict_set(&opts, "reconnect_delay_max", "5", 0);
    av_dict_set(&opts, "rw_timeout", "15000000", 0);
    av_dict_set(&opts, "tls_verify", "0", 0);
    av_dict_set(&opts, "http_persistent", "1", 0);

    int ret = avformat_open_input(&fmtCtx, g_player.url.c_str(), nullptr, &opts);
    av_dict_free(&opts);
    if (ret < 0) {
        char errbuf[128] = {0};
        av_strerror(ret, errbuf, sizeof(errbuf));
        std::lock_guard<std::mutex> lk(g_player.mu);
        g_player.lastError = std::string("open failed: ") + errbuf;
        g_player.state = PlayerState::ERROR;
        return 0;
    }

    if (avformat_find_stream_info(fmtCtx, nullptr) < 0) {
        std::lock_guard<std::mutex> lk(g_player.mu);
        g_player.lastError = "find_stream_info failed";
        g_player.state = PlayerState::ERROR;
        avformat_close_input(&fmtCtx);
        return 0;
    }

    int vStream = av_find_best_stream(fmtCtx, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
    int aStream = av_find_best_stream(fmtCtx, AVMEDIA_TYPE_AUDIO, -1, vStream, nullptr, 0);
    if (vStream < 0) {
        std::lock_guard<std::mutex> lk(g_player.mu);
        g_player.lastError = "no video stream found";
        g_player.state = PlayerState::ERROR;
        avformat_close_input(&fmtCtx);
        return 0;
    }

    AVStream *vs = fmtCtx->streams[vStream];
    AVCodecContext *vCtx = nullptr;
    auto openVideoDecoder = [&](const AVCodec *codec, bool isHw) -> bool {
        if (!codec) return false;
        AVCodecContext *ctx = avcodec_alloc_context3(codec);
        if (!ctx) return false;
        avcodec_parameters_to_context(ctx, vs->codecpar);
        if (isHw) {
            // Request hardware YUV->RGBA conversion directly from SceVideodec
            ctx->pix_fmt = AV_PIX_FMT_RGBA;
        } else {
            ctx->thread_count = 2;
        }
        if (avcodec_open2(ctx, codec, nullptr) == 0) {
            vCtx = ctx;
            return true;
        }
        avcodec_free_context(&ctx);
        return false;
    };

    bool openedV = false;
    if (g_player.hwAccel && vs->codecpar->codec_id == AV_CODEC_ID_H264) {
        openedV = openVideoDecoder(avcodec_find_decoder_by_name("h264_vita"), true);
    }
    if (!openedV) {
        openedV = openVideoDecoder(avcodec_find_decoder(vs->codecpar->codec_id), false);
    }
    if (!openedV || !vCtx) {
        std::lock_guard<std::mutex> lk(g_player.mu);
        g_player.lastError = "video decoder open failed";
        g_player.state = PlayerState::ERROR;
        avformat_close_input(&fmtCtx);
        return 0;
    }

    AVCodecContext *aCtx = nullptr;
    SwrContext *swr = nullptr;
    int audioPort = -1;
    if (aStream >= 0) {
        AVStream *as = fmtCtx->streams[aStream];
        const AVCodec *aCodec = avcodec_find_decoder(as->codecpar->codec_id);
        if (aCodec) {
            aCtx = avcodec_alloc_context3(aCodec);
            avcodec_parameters_to_context(aCtx, as->codecpar);
            if (avcodec_open2(aCtx, aCodec, nullptr) == 0) {
                audioPort = sceAudioOutOpenPort(SCE_AUDIO_OUT_PORT_TYPE_BGM, 1024, 48000, SCE_AUDIO_OUT_MODE_STEREO);
                swr = swr_alloc_set_opts(nullptr, AV_CH_LAYOUT_STEREO, AV_SAMPLE_FMT_S16, 48000,
                    aCtx->channel_layout ? aCtx->channel_layout : av_get_default_channel_layout(aCtx->channels),
                    aCtx->sample_fmt, aCtx->sample_rate, 0, nullptr);
                swr_init(swr);
            }
        }
    }

    if (fmtCtx->duration > 0) {
        g_player.durationMs = fmtCtx->duration / (AV_TIME_BASE / 1000);
    }
    if (g_player.startMs > 0) {
        av_seek_frame(fmtCtx, -1, g_player.startMs * (AV_TIME_BASE / 1000), AVSEEK_FLAG_BACKWARD);
    }

    // Lazily initialize scaler & staging buffer on the first decoded frame (HLS pix_fmt/dims may be unknown before decode)
    SwsContext *sws = nullptr;
    int curSrcW = 0, curSrcH = 0, curSrcFmt = AV_PIX_FMT_NONE;
    int outW = 0, outH = 0;

    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    std::vector<int16_t> pcmBuf(1024 * 2);

    int64_t clockOriginUs = -1;
    int64_t ptsOriginUs = 0;
    uint64_t lastPowerTickUs = sceKernelGetProcessTimeWide();

    g_player.state = PlayerState::PLAYING;

    while (!g_player.stopRequested.load()) {
        // Keep Vita display awake during active playback
        uint64_t nowUs = sceKernelGetProcessTimeWide();
        if (!g_player.paused.load() && (nowUs - lastPowerTickUs) >= 10000000ULL) {
            sceKernelPowerTick(SCE_KERNEL_POWER_TICK_DISABLE_AUTO_SUSPEND);
            lastPowerTickUs = nowUs;
        }

        int64_t seekMs = g_player.seekTargetMs.exchange(-1);
        if (seekMs >= 0) {
            g_player.state = PlayerState::BUFFERING;
            av_seek_frame(fmtCtx, -1, seekMs * (AV_TIME_BASE / 1000), AVSEEK_FLAG_BACKWARD);
            avcodec_flush_buffers(vCtx);
            if (aCtx) avcodec_flush_buffers(aCtx);
            g_player.positionMs = seekMs;
            clockOriginUs = -1;
            g_player.state = g_player.paused.load() ? PlayerState::PAUSED : PlayerState::PLAYING;
        }

        if (g_player.paused.load()) {
            g_player.state = PlayerState::PAUSED;
            clockOriginUs = -1;
            sceKernelDelayThread(16000);
            continue;
        }

        ret = av_read_frame(fmtCtx, pkt);
        if (ret == AVERROR_EOF) {
            g_player.state = PlayerState::ENDED;
            break;
        }
        if (ret < 0) {
            sceKernelDelayThread(10000);
            continue;
        }

        if (pkt->stream_index == vStream) {
            if (avcodec_send_packet(vCtx, pkt) == 0) {
                while (avcodec_receive_frame(vCtx, frame) == 0) {
                    if (frame->pts != AV_NOPTS_VALUE) {
                        int64_t ptsUs = static_cast<int64_t>(frame->pts * av_q2d(vs->time_base) * 1000000.0);
                        g_player.positionMs = ptsUs / 1000;
                        int64_t curUs = static_cast<int64_t>(sceKernelGetProcessTimeWide());
                        if (clockOriginUs < 0) {
                            clockOriginUs = curUs;
                            ptsOriginUs = ptsUs;
                        } else {
                            int64_t targetUs = clockOriginUs + (ptsUs - ptsOriginUs);
                            int64_t waitUs = targetUs - curUs;
                            if (waitUs > 2000 && waitUs < 500000) {
                                sceKernelDelayThread(static_cast<SceUInt>(waitUs));
                            } else if (waitUs < -250000) {
                                // Resync clock if decoder fell behind after buffering
                                clockOriginUs = curUs;
                                ptsOriginUs = ptsUs;
                            }
                        }
                    }
                    if (frame->width > 0 && frame->height > 0 && frame->format != AV_PIX_FMT_NONE) {
                        if (frame->width != curSrcW || frame->height != curSrcH || frame->format != curSrcFmt) {
                            curSrcW = frame->width;
                            curSrcH = frame->height;
                            curSrcFmt = frame->format;
                            outW = curSrcW > 960 ? 960 : curSrcW;
                            outH = curSrcH > 544 ? 544 : curSrcH;
                            if (sws) { sws_freeContext(sws); sws = nullptr; }
                            if (!(curSrcFmt == AV_PIX_FMT_RGBA && outW == curSrcW && outH == curSrcH)) {
                                sws = sws_getContext(curSrcW, curSrcH, static_cast<AVPixelFormat>(curSrcFmt),
                                                     outW, outH, AV_PIX_FMT_RGBA, SWS_FAST_BILINEAR,
                                                     nullptr, nullptr, nullptr);
                            }
                            std::lock_guard<std::mutex> lk(g_player.mu);
                            g_player.videoW = outW;
                            g_player.videoH = outH;
                            g_player.stagingRgba.assign(static_cast<size_t>(outW) * outH * 4, 0);
                        }
                        std::lock_guard<std::mutex> lk(g_player.mu);
                        if (curSrcFmt == AV_PIX_FMT_RGBA && outW == curSrcW && outH == curSrcH) {
                            const size_t rowBytes = static_cast<size_t>(outW) * 4;
                            for (int row = 0; row < outH; ++row) {
                                std::memcpy(g_player.stagingRgba.data() + row * rowBytes,
                                            frame->data[0] + row * frame->linesize[0], rowBytes);
                            }
                            g_player.frameDirty = true;
                        } else if (sws) {
                            uint8_t *dstData[1] = { g_player.stagingRgba.data() };
                            int dstLinesize[1] = { outW * 4 };
                            sws_scale(sws, frame->data, frame->linesize, 0, curSrcH, dstData, dstLinesize);
                            g_player.frameDirty = true;
                        }
                    }
                }
            }
        } else if (aCtx && pkt->stream_index == aStream) {
            if (avcodec_send_packet(aCtx, pkt) == 0) {
                while (avcodec_receive_frame(aCtx, frame) == 0) {
                    if (swr && audioPort >= 0) {
                        uint8_t *outPtr[1] = { reinterpret_cast<uint8_t *>(pcmBuf.data()) };
                        int samples = swr_convert(swr, outPtr, 1024,
                            const_cast<const uint8_t **>(frame->data), frame->nb_samples);
                        if (samples > 0) {
                            sceAudioOutOutput(audioPort, pcmBuf.data());
                        }
                    }
                }
            }
        }
        av_packet_unref(pkt);
    }

    av_frame_free(&frame);
    av_packet_free(&pkt);
    if (sws) sws_freeContext(sws);
    if (swr) swr_free(&swr);
    if (audioPort >= 0) sceAudioOutReleasePort(audioPort);
    if (aCtx) avcodec_free_context(&aCtx);
    avcodec_free_context(&vCtx);
    avformat_close_input(&fmtCtx);
    return 0;
}

static void stopWorkerLocked() {
    g_player.stopRequested = true;
    if (g_player.workerThread >= 0) {
        sceKernelWaitThreadEnd(g_player.workerThread, nullptr, nullptr);
        sceKernelDeleteThread(g_player.workerThread);
        g_player.workerThread = -1;
    }
    if (g_player.tex) {
        vita2d_free_texture(g_player.tex);
        g_player.tex = nullptr;
    }
    g_player.frameDirty = false;
    g_player.state = PlayerState::IDLE;
}

// Player.open(url [, optsTable])
static int lua_player_open(lua_State *L) {
    const char *url = luaL_checkstring(L, 1);
    stopWorkerLocked();

    g_player.url = url;
    g_player.headersRaw.clear();
    g_player.userAgent.clear();
    g_player.lastError.clear();
    g_player.startMs = 0;
    g_player.hwAccel = true;
    g_player.stopRequested = false;
    g_player.paused = false;
    g_player.seekTargetMs = -1;
    g_player.positionMs = 0;
    g_player.durationMs = 0;

    if (lua_istable(L, 2)) {
        lua_getfield(L, 2, "startMs");
        if (lua_isnumber(L, -1)) g_player.startMs = static_cast<int64_t>(lua_tonumber(L, -1));
        lua_pop(L, 1);

        lua_getfield(L, 2, "hwAccel");
        if (lua_isboolean(L, -1)) g_player.hwAccel = lua_toboolean(L, -1) != 0;
        lua_pop(L, 1);

        lua_getfield(L, 2, "headers");
        if (lua_istable(L, -1)) {
            lua_pushnil(L);
            while (lua_next(L, -2) != 0) {
                if (lua_isstring(L, -2) && lua_isstring(L, -1)) {
                    std::string k = lua_tostring(L, -2);
                    std::string v = lua_tostring(L, -1);
                    if (k == "User-Agent" || k == "user-agent") {
                        g_player.userAgent = v;
                    } else {
                        g_player.headersRaw += k + ": " + v + "\r\n";
                    }
                }
                lua_pop(L, 1);
            }
        }
        lua_pop(L, 1);
    }

    g_player.workerThread = sceKernelCreateThread("anikio_player", playerWorker, 0x10000100, 0x40000, 0, 0, nullptr);
    if (g_player.workerThread < 0) {
        return luaL_error(L, "sceKernelCreateThread failed");
    }
    sceKernelStartThread(g_player.workerThread, 0, nullptr);
    return 0;
}

static int lua_player_play(lua_State * /*L*/)   { g_player.paused = false; return 0; }
static int lua_player_pause(lua_State * /*L*/)  { g_player.paused = true;  return 0; }
static int lua_player_close(lua_State * /*L*/)  { stopWorkerLocked();      return 0; }

static int lua_player_seek(lua_State *L) {
    int64_t ms = static_cast<int64_t>(luaL_checknumber(L, 1));
    g_player.seekTargetMs = ms < 0 ? 0 : ms;
    return 0;
}

static int lua_player_set_volume(lua_State *L) {
    int vol = static_cast<int>(luaL_checkinteger(L, 1));
    if (vol < 0) vol = 0;
    if (vol > 100) vol = 100;
    g_player.volume = vol;
    return 0;
}

static int lua_player_get_state(lua_State *L) {
    lua_pushstring(L, stateToString(g_player.state.load()));
    return 1;
}

static int lua_player_get_info(lua_State *L) {
    lua_newtable(L);
    lua_pushnumber(L, static_cast<double>(g_player.positionMs.load())); lua_setfield(L, -2, "positionMs");
    lua_pushnumber(L, static_cast<double>(g_player.durationMs.load())); lua_setfield(L, -2, "durationMs");
    lua_pushnumber(L, static_cast<double>(g_player.bufferedMs.load())); lua_setfield(L, -2, "bufferedMs");
    std::lock_guard<std::mutex> lk(g_player.mu);
    lua_pushinteger(L, g_player.videoW); lua_setfield(L, -2, "width");
    lua_pushinteger(L, g_player.videoH); lua_setfield(L, -2, "height");
    lua_pushstring(L, g_player.lastError.c_str()); lua_setfield(L, -2, "error");
    return 1;
}

// Player.draw(x, y, w, h) — call inside Graphics.initBlend()..termBlend()
static int lua_player_draw(lua_State *L) {
    float x = static_cast<float>(luaL_optnumber(L, 1, 0));
    float y = static_cast<float>(luaL_optnumber(L, 2, 0));
    float w = static_cast<float>(luaL_optnumber(L, 3, 960));
    float h = static_cast<float>(luaL_optnumber(L, 4, 544));

    std::lock_guard<std::mutex> lk(g_player.mu);
    if (g_player.videoW <= 0 || g_player.videoH <= 0) {
        return 0;
    }
    if (!g_player.tex ||
        static_cast<int>(vita2d_texture_get_width(g_player.tex)) != g_player.videoW ||
        static_cast<int>(vita2d_texture_get_height(g_player.tex)) != g_player.videoH) {
        if (g_player.tex) vita2d_free_texture(g_player.tex);
        g_player.tex = vita2d_create_empty_texture_format(
            g_player.videoW, g_player.videoH, SCE_GXM_TEXTURE_FORMAT_U8U8U8U8_ABGR);
    }
    if (g_player.tex && g_player.frameDirty) {
        uint8_t *dst = static_cast<uint8_t *>(vita2d_texture_get_datap(g_player.tex));
        const unsigned int stride = vita2d_texture_get_stride(g_player.tex);
        const size_t rowBytes = static_cast<size_t>(g_player.videoW) * 4;
        for (int row = 0; row < g_player.videoH; ++row) {
            std::memcpy(dst + row * stride, g_player.stagingRgba.data() + row * rowBytes, rowBytes);
        }
        g_player.frameDirty = false;
    }
    if (g_player.tex) {
        float sx = w / static_cast<float>(g_player.videoW);
        float sy = h / static_cast<float>(g_player.videoH);
        vita2d_draw_texture_scale(g_player.tex, x, y, sx, sy);
    }
    return 0;
}

static const luaL_Reg Player_functions[] = {
    {"open",      lua_player_open},
    {"play",      lua_player_play},
    {"pause",     lua_player_pause},
    {"stop",      lua_player_close},
    {"close",     lua_player_close},
    {"seek",      lua_player_seek},
    {"setVolume", lua_player_set_volume},
    {"getState",  lua_player_get_state},
    {"getInfo",   lua_player_get_info},
    {"draw",      lua_player_draw},
    {nullptr,     nullptr}
};

} // namespace

extern "C" void luaPlayer_init(lua_State *L) {
    static bool initialized = false;
    if (!initialized) {
        sceSysmoduleLoadModule(SCE_SYSMODULE_AVCDEC);
        sceSysmoduleLoadModule(SCE_SYSMODULE_AUDIOCODEC);
        avformat_network_init();
        initialized = true;
    }
    lua_newtable(L);
    luaL_register(L, nullptr, Player_functions);
    lua_setglobal(L, "Player");
}
