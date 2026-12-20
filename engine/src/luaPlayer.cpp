/*
 * Anikio Native Video Player Module (Player.*) for lpp-vita
 * Uses FFmpeg-vita (SceVideodec hardware H.264 -> RGBA + OpenSSL TLS 1.3 + HLS .m3u8 + custom headers)
 * with double-buffered GPU-scaled vita2d textures (zero CPU scaling) and a dedicated SceAudioOut thread.
 */

#include <atomic>
#include <cstring>
#include <deque>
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

static const int AUDIO_SAMPLES = 1024;
static const int AUDIO_FRAME_SHORTS = AUDIO_SAMPLES * 2; // stereo S16
static const size_t AUDIO_MAX_QUEUED_FRAMES = 24;        // ~0.5s max audio buffer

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

    // Double-buffered GPU textures (allocated on main thread, written to back buffer by worker)
    std::atomic<int> reqW{0};
    std::atomic<int> reqH{0};
    int texW = 0;
    int texH = 0;
    vita2d_texture *tex[2] = {nullptr, nullptr};
    std::atomic<int> frontIdx{0};
    std::atomic<bool> texReady{false};
    std::atomic<bool> hasFrame{false};
    std::mutex texMu; // guards texture allocation/destruction only

    // Dedicated audio queue + thread (prevents sceAudioOutOutput from blocking video decode)
    std::mutex audioMu;
    std::deque<std::vector<int16_t>> audioQueue;
    std::vector<int16_t> audioAccum;
    SceUID audioThread = -1;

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

static int audioWorker(SceSize /*args*/, void * /*argp*/) {
    int port = sceAudioOutOpenPort(SCE_AUDIO_OUT_PORT_TYPE_BGM, AUDIO_SAMPLES, 48000, SCE_AUDIO_OUT_MODE_STEREO);
    if (port < 0) return 0;

    std::vector<int16_t> silence(AUDIO_FRAME_SHORTS, 0);
    while (!g_player.stopRequested.load()) {
        if (g_player.paused.load()) {
            sceKernelDelayThread(12000);
            continue;
        }
        std::vector<int16_t> chunk;
        {
            std::lock_guard<std::mutex> lk(g_player.audioMu);
            if (!g_player.audioQueue.empty()) {
                chunk = std::move(g_player.audioQueue.front());
                g_player.audioQueue.pop_front();
            }
        }
        if (!chunk.empty()) {
            sceAudioOutOutput(port, chunk.data());
        } else {
            sceKernelDelayThread(6000);
        }
    }
    sceAudioOutReleasePort(port);
    return 0;
}

static void pushAudioSamples(const int16_t *pcm, int numSamplesStereo) {
    if (numSamplesStereo <= 0) return;
    std::lock_guard<std::mutex> lk(g_player.audioMu);
    const size_t nShorts = static_cast<size_t>(numSamplesStereo) * 2;
    g_player.audioAccum.insert(g_player.audioAccum.end(), pcm, pcm + nShorts);
    while (g_player.audioAccum.size() >= AUDIO_FRAME_SHORTS) {
        if (g_player.audioQueue.size() >= AUDIO_MAX_QUEUED_FRAMES) {
            g_player.audioQueue.pop_front();
        }
        std::vector<int16_t> block(g_player.audioAccum.begin(), g_player.audioAccum.begin() + AUDIO_FRAME_SHORTS);
        g_player.audioQueue.push_back(std::move(block));
        g_player.audioAccum.erase(g_player.audioAccum.begin(), g_player.audioAccum.begin() + AUDIO_FRAME_SHORTS);
    }
}

static void clearAudioQueue() {
    std::lock_guard<std::mutex> lk(g_player.audioMu);
    g_player.audioQueue.clear();
    g_player.audioAccum.clear();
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
            // Hardware SceVideodec YUV->RGBA8888 conversion (zero CPU sws_scale!)
            ctx->pix_fmt = AV_PIX_FMT_RGBA;
        } else {
            ctx->thread_count = 3;
            ctx->skip_loop_filter = AVDISCARD_NONREF;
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
    if (aStream >= 0) {
        AVStream *as = fmtCtx->streams[aStream];
        const AVCodec *aCodec = nullptr;
        if (as->codecpar->codec_id == AV_CODEC_ID_AAC) {
            aCodec = avcodec_find_decoder_by_name("aac_vita");
        }
        if (!aCodec) {
            aCodec = avcodec_find_decoder(as->codecpar->codec_id);
        }
        if (aCodec) {
            aCtx = avcodec_alloc_context3(aCodec);
            avcodec_parameters_to_context(aCtx, as->codecpar);
            if (avcodec_open2(aCtx, aCodec, nullptr) == 0) {
                swr = swr_alloc_set_opts(nullptr, AV_CH_LAYOUT_STEREO, AV_SAMPLE_FMT_S16, 48000,
                    aCtx->channel_layout ? aCtx->channel_layout : av_get_default_channel_layout(aCtx->channels),
                    aCtx->sample_fmt, aCtx->sample_rate, 0, nullptr);
                swr_init(swr);
                g_player.audioThread = sceKernelCreateThread("anikio_audio", audioWorker, 0x100000F0, 0x20000, 0, 0, nullptr);
                if (g_player.audioThread >= 0) {
                    sceKernelStartThread(g_player.audioThread, 0, nullptr);
                }
            } else {
                avcodec_free_context(&aCtx);
                aCtx = nullptr;
            }
        }
    }

    if (fmtCtx->duration > 0) {
        g_player.durationMs = fmtCtx->duration / (AV_TIME_BASE / 1000);
    }
    if (g_player.startMs > 0) {
        av_seek_frame(fmtCtx, -1, g_player.startMs * (AV_TIME_BASE / 1000), AVSEEK_FLAG_BACKWARD);
    }

    // Only allocate sws if decoder outputs non-RGBA (software fallback). Never CPU-scale!
    SwsContext *sws = nullptr;
    int curSrcW = 0, curSrcH = 0, curSrcFmt = AV_PIX_FMT_NONE;

    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    std::vector<int16_t> pcmScratch(4096 * 2);

    int64_t clockOriginUs = -1;
    int64_t ptsOriginUs = 0;
    uint64_t lastPowerTickUs = sceKernelGetProcessTimeWide();

    g_player.state = PlayerState::PLAYING;

    while (!g_player.stopRequested.load()) {
        uint64_t nowUs = sceKernelGetProcessTimeWide();
        if (!g_player.paused.load() && (nowUs - lastPowerTickUs) >= 10000000ULL) {
            sceKernelPowerTick(SCE_KERNEL_POWER_TICK_DISABLE_AUTO_SUSPEND);
            lastPowerTickUs = nowUs;
        }

        int64_t seekMs = g_player.seekTargetMs.exchange(-1);
        if (seekMs >= 0) {
            g_player.state = PlayerState::BUFFERING;
            clearAudioQueue();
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
            sceKernelDelayThread(5000);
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
                            if (sws) { sws_freeContext(sws); sws = nullptr; }
                            if (curSrcFmt != AV_PIX_FMT_RGBA) {
                                sws = sws_getContext(curSrcW, curSrcH, static_cast<AVPixelFormat>(curSrcFmt),
                                                     curSrcW, curSrcH, AV_PIX_FMT_RGBA, SWS_POINT,
                                                     nullptr, nullptr, nullptr);
                            }
                            g_player.texReady = false;
                            g_player.reqW = curSrcW;
                            g_player.reqH = curSrcH;
                        }

                        // Wait briefly for main thread to allocate double-buffered GPU textures
                        if (g_player.texReady.load()) {
                            std::lock_guard<std::mutex> tlk(g_player.texMu);
                            int back = 1 - g_player.frontIdx.load();
                            vita2d_texture *dstTex = g_player.tex[back];
                            if (dstTex && g_player.texW == curSrcW && g_player.texH == curSrcH) {
                                uint8_t *dst = static_cast<uint8_t *>(vita2d_texture_get_datap(dstTex));
                                const unsigned int stride = vita2d_texture_get_stride(dstTex);
                                if (curSrcFmt == AV_PIX_FMT_RGBA) {
                                    const size_t rowBytes = static_cast<size_t>(curSrcW) * 4;
                                    if (static_cast<int>(stride) == frame->linesize[0]) {
                                        std::memcpy(dst, frame->data[0], static_cast<size_t>(curSrcH) * stride);
                                    } else {
                                        for (int row = 0; row < curSrcH; ++row) {
                                            std::memcpy(dst + row * stride, frame->data[0] + row * frame->linesize[0], rowBytes);
                                        }
                                    }
                                    g_player.frontIdx = back;
                                    g_player.hasFrame = true;
                                } else if (sws) {
                                    uint8_t *dstData[1] = { dst };
                                    int dstLinesize[1] = { static_cast<int>(stride) };
                                    sws_scale(sws, frame->data, frame->linesize, 0, curSrcH, dstData, dstLinesize);
                                    g_player.frontIdx = back;
                                    g_player.hasFrame = true;
                                }
                            }
                        }
                    }
                }
            }
        } else if (aCtx && pkt->stream_index == aStream) {
            if (avcodec_send_packet(aCtx, pkt) == 0) {
                while (avcodec_receive_frame(aCtx, frame) == 0) {
                    if (swr) {
                        int maxOut = av_rescale_rnd(swr_get_delay(swr, aCtx->sample_rate) + frame->nb_samples,
                                                    48000, aCtx->sample_rate, AV_ROUND_UP);
                        if (maxOut * 2 > static_cast<int>(pcmScratch.size())) {
                            pcmScratch.resize(static_cast<size_t>(maxOut) * 2);
                        }
                        uint8_t *outPtr[1] = { reinterpret_cast<uint8_t *>(pcmScratch.data()) };
                        int samples = swr_convert(swr, outPtr, maxOut,
                            const_cast<const uint8_t **>(frame->data), frame->nb_samples);
                        if (samples > 0) {
                            pushAudioSamples(pcmScratch.data(), samples);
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
    if (g_player.audioThread >= 0) {
        sceKernelWaitThreadEnd(g_player.audioThread, nullptr, nullptr);
        sceKernelDeleteThread(g_player.audioThread);
        g_player.audioThread = -1;
    }
    clearAudioQueue();
    {
        std::lock_guard<std::mutex> tlk(g_player.texMu);
        for (int i = 0; i < 2; ++i) {
            if (g_player.tex[i]) {
                vita2d_free_texture(g_player.tex[i]);
                g_player.tex[i] = nullptr;
            }
        }
        g_player.texW = 0;
        g_player.texH = 0;
        g_player.reqW = 0;
        g_player.reqH = 0;
        g_player.texReady = false;
        g_player.hasFrame = false;
    }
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
    lua_pushinteger(L, g_player.reqW.load()); lua_setfield(L, -2, "width");
    lua_pushinteger(L, g_player.reqH.load()); lua_setfield(L, -2, "height");
    std::lock_guard<std::mutex> lk(g_player.mu);
    lua_pushstring(L, g_player.lastError.c_str()); lua_setfield(L, -2, "error");
    return 1;
}

// Player.draw(x, y, w, h) — GPU-scales the front texture directly on SGX543 (zero CPU scaling)
static int lua_player_draw(lua_State *L) {
    float x = static_cast<float>(luaL_optnumber(L, 1, 0));
    float y = static_cast<float>(luaL_optnumber(L, 2, 0));
    float w = static_cast<float>(luaL_optnumber(L, 3, 960));
    float h = static_cast<float>(luaL_optnumber(L, 4, 544));

    int rw = g_player.reqW.load();
    int rh = g_player.reqH.load();
    if (rw <= 0 || rh <= 0) {
        return 0;
    }

    // Allocate double-buffered textures once on main thread when dimensions change
    if (!g_player.texReady.load() || g_player.texW != rw || g_player.texH != rh) {
        std::lock_guard<std::mutex> tlk(g_player.texMu);
        for (int i = 0; i < 2; ++i) {
            if (g_player.tex[i]) {
                vita2d_free_texture(g_player.tex[i]);
                g_player.tex[i] = nullptr;
            }
            g_player.tex[i] = vita2d_create_empty_texture_format(
                rw, rh, SCE_GXM_TEXTURE_FORMAT_U8U8U8U8_ABGR);
        }
        g_player.texW = rw;
        g_player.texH = rh;
        g_player.texReady = (g_player.tex[0] != nullptr && g_player.tex[1] != nullptr);
    }

    if (g_player.hasFrame.load() && g_player.texReady.load()) {
        vita2d_texture *front = g_player.tex[g_player.frontIdx.load()];
        if (front) {
            float sx = w / static_cast<float>(g_player.texW);
            float sy = h / static_cast<float>(g_player.texH);
            vita2d_draw_texture_scale(front, x, y, sx, sy);
        }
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
