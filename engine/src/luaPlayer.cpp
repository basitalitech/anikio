/*
 * Anikio Native Video Player Module (Player.*) for lpp-vita
 * 3-Thread Architecture for smooth 720p/1080p PS Vita HLS/MP4 playback:
 *   - Thread 1 (anikio_demux): Network/HLS av_read_frame into bounded video & audio packet queues (~4s pre-buffer)
 *   - Thread 2 (anikio_video): Hardware h264_vita -> 16-bit BGR565LE (half RAM bandwidth of RGBA8888),
 *                              paced to audio master clock, uploaded to double-buffered GPU-scaled textures
 *   - Thread 3 (anikio_audio): Hardware aac_vita -> 48kHz stereo SceAudioOut (updates master audio clock)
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
#include <psp2/power.h>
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
static const int AUDIO_FRAME_SHORTS = AUDIO_SAMPLES * 2;
static const size_t MAX_VIDEO_PKTS = 240; // ~4s at 60fps, ~10s at 24fps anime
static const size_t MAX_AUDIO_PKTS = 240; // ~5s of AAC audio
static const size_t PREBUF_VIDEO_PKTS = 36;

struct QueuedPacket {
    AVPacket *pkt;
    int serial;
    int64_t pktPtsUs;
};

struct PacketQueue {
    std::mutex mu;
    std::deque<QueuedPacket> q;

    void push(AVPacket *pkt, int serial, int64_t pktPtsUs = AV_NOPTS_VALUE) {
        std::lock_guard<std::mutex> lk(mu);
        q.push_back({pkt, serial, pktPtsUs});
    }
    bool pop(QueuedPacket &out) {
        std::lock_guard<std::mutex> lk(mu);
        if (q.empty()) return false;
        out = q.front();
        q.pop_front();
        return true;
    }
    size_t size() {
        std::lock_guard<std::mutex> lk(mu);
        return q.size();
    }
    void clear() {
        std::lock_guard<std::mutex> lk(mu);
        while (!q.empty()) {
            av_packet_free(&q.front().pkt);
            q.pop_front();
        }
    }
};

struct PlayerContext {
    std::mutex mu;
    std::atomic<PlayerState> state{PlayerState::IDLE};
    std::atomic<bool> stopRequested{false};
    std::atomic<bool> paused{false};
    std::atomic<bool> demuxEof{false};
    std::atomic<bool> audioThreadRunning{false};
    std::atomic<bool> resumedFromSleep{false};
    std::atomic<int> seekSerial{0};
    std::atomic<int64_t> seekTargetMs{-1};
    std::atomic<int64_t> positionMs{0};
    std::atomic<int64_t> durationMs{0};
    std::atomic<int64_t> bufferedMs{0};
    std::atomic<int64_t> startTimeUs{AV_NOPTS_VALUE};
    std::atomic<bool> hasVideoPts{false};
    std::atomic<uint64_t> lastPowerTickUs{0};
    std::atomic<int> volume{100};
    std::atomic<int> decodedFps{0};

    // Audio master clock (microseconds of stream PTS + wall timestamp when updated)
    std::atomic<bool> hasAudioClock{false};
    std::atomic<int64_t> audioPtsUs{0};
    std::atomic<int64_t> audioWallUs{0};

    std::string url;
    std::string headersRaw;
    std::string userAgent;
    std::string lastError;
    std::string vCodecName;
    std::string aCodecName;
    int64_t startMs = 0;
    int64_t hintDurationMs = 0;
    bool hwAccel = true;

    // Decoders & stream timebases shared with video/audio worker threads (lifetime managed by demuxThread)
    AVCodecContext *vCtx = nullptr;
    AVCodecContext *aCtx = nullptr;
    double vTimeBase = 0.0;
    double aTimeBase = 0.0;
    double vFrameDurationUs = 41666.67;

    PacketQueue videoPkts;
    PacketQueue audioPkts;

    // Double-buffered GPU textures (16-bit RGB565 when HW RGB565, else 32-bit RGBA)
    std::atomic<int> reqW{0};
    std::atomic<int> reqH{0};
    std::atomic<bool> reqRgb565{true};
    int texW = 0;
    int texH = 0;
    bool texRgb565 = true;
    vita2d_texture *tex[2] = {nullptr, nullptr};
    std::atomic<int> frontIdx{0};
    std::atomic<bool> texReady{false};
    std::atomic<bool> hasFrame{false};
    std::mutex texMu;

    SceUID demuxThread = -1;
    SceUID videoThread = -1;
    SceUID audioThread = -1;
};

static PlayerContext g_player;
static SceUID g_powerCbId = -1;

static int powerCallback(int /*notifyId*/, int /*notifyCount*/, int powerInfo, void * /*common*/) {
    if (powerInfo & SCE_POWER_CB_APP_SUSPEND) {
        PlayerState st = g_player.state.load();
        if (st == PlayerState::PLAYING || st == PlayerState::BUFFERING) {
            g_player.paused = true;
            g_player.state = PlayerState::PAUSED;
        }
    } else if (powerInfo & SCE_POWER_CB_APP_RESUMING) {
        PlayerState st = g_player.state.load();
        if (st != PlayerState::IDLE && st != PlayerState::ENDED) {
            g_player.resumedFromSleep = true;
        }
    }
    return 0;
}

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

// Cancel all Vita idle timers (auto-suspend, OLED dimming, OLED off) while playback is active.
static void tickPowerKeepAwakeIfActive() {
    PlayerState st = g_player.state.load();
    if (g_player.paused.load() ||
        (st != PlayerState::OPENING && st != PlayerState::BUFFERING && st != PlayerState::PLAYING)) {
        return;
    }
    uint64_t nowUs = sceKernelGetProcessTimeWide();
    uint64_t prevUs = g_player.lastPowerTickUs.load();
    if (nowUs >= prevUs && (nowUs - prevUs) >= 2000000ULL) {
        if (g_player.lastPowerTickUs.compare_exchange_strong(prevUs, nowUs)) {
            sceKernelPowerTick(SCE_KERNEL_POWER_TICK_DEFAULT);
        }
    }
}

static int64_t normalizePtsToMs(int64_t ptsUs) {
    if (ptsUs == AV_NOPTS_VALUE) return -1;
    int64_t stUs = g_player.startTimeUs.load();
    if (stUs == AV_NOPTS_VALUE) {
        int64_t expected = AV_NOPTS_VALUE;
        if (g_player.startTimeUs.compare_exchange_strong(expected, ptsUs)) {
            stUs = ptsUs;
        } else {
            stUs = expected;
        }
    }
    int64_t relUs = ptsUs - stUs;
    if (relUs < 0) relUs = 0;
    return relUs / 1000;
}

static int64_t getMasterClockUs() {
    if (g_player.hasAudioClock.load()) {
        int64_t nowUs = static_cast<int64_t>(sceKernelGetProcessTimeWide());
        int64_t delta = nowUs - g_player.audioWallUs.load();
        if (delta < 0) delta = 0;
        if (delta > 200000) delta = 200000;
        return g_player.audioPtsUs.load() + delta;
    }
    return -1;
}

static int audioDecodeWorker(SceSize /*args*/, void * /*argp*/) {
    AVCodecContext *aCtx = g_player.aCtx;
    if (!aCtx) return 0;

    int port = sceAudioOutOpenPort(SCE_AUDIO_OUT_PORT_TYPE_BGM, AUDIO_SAMPLES, 48000, SCE_AUDIO_OUT_MODE_STEREO);
    if (port < 0) {
        g_player.audioThreadRunning = false;
        g_player.audioPkts.clear();
        return 0;
    }
    g_player.audioThreadRunning = true;

    SwrContext *swr = swr_alloc_set_opts(nullptr, AV_CH_LAYOUT_STEREO, AV_SAMPLE_FMT_S16, 48000,
        aCtx->channel_layout ? aCtx->channel_layout : av_get_default_channel_layout(aCtx->channels),
        aCtx->sample_fmt, aCtx->sample_rate, 0, nullptr);
    swr_init(swr);

    AVFrame *frame = av_frame_alloc();
    std::vector<int16_t> scratch(4096 * 2);
    std::vector<int16_t> accum;
    accum.reserve(AUDIO_FRAME_SHORTS * 4);
    int lastSerial = g_player.seekSerial.load();
    int appliedVol = -1;
    int64_t lastAudioPtsUs = AV_NOPTS_VALUE;

    while (!g_player.stopRequested.load()) {
        int curVol = g_player.volume.load();
        if (curVol != appliedVol) {
            int scaled = (curVol * SCE_AUDIO_OUT_MAX_VOL) / 100;
            int vols[2] = { scaled, scaled };
            sceAudioOutSetVolume(port, static_cast<SceAudioOutChannelFlag>(
                SCE_AUDIO_VOLUME_FLAG_L_CH | SCE_AUDIO_VOLUME_FLAG_R_CH), vols);
            appliedVol = curVol;
        }

        if (g_player.paused.load() || g_player.state.load() == PlayerState::BUFFERING) {
            sceKernelDelayThread(10000);
            continue;
        }

        QueuedPacket qp;
        if (!g_player.audioPkts.pop(qp)) {
            if (g_player.demuxEof.load()) break;
            sceKernelDelayThread(4000);
            continue;
        }

        if (qp.serial != lastSerial) {
            avcodec_flush_buffers(aCtx);
            accum.clear();
            g_player.hasAudioClock = false;
            lastAudioPtsUs = AV_NOPTS_VALUE;
            lastSerial = qp.serial;
        }

        if (avcodec_send_packet(aCtx, qp.pkt) == 0) {
            while (!g_player.stopRequested.load() && avcodec_receive_frame(aCtx, frame) == 0) {
                int64_t ptsUs = AV_NOPTS_VALUE;
                if (frame->pts != AV_NOPTS_VALUE && g_player.aTimeBase > 0.0) {
                    ptsUs = static_cast<int64_t>(frame->pts * g_player.aTimeBase * 1000000.0);
                } else if (frame->best_effort_timestamp != AV_NOPTS_VALUE && g_player.aTimeBase > 0.0) {
                    ptsUs = static_cast<int64_t>(frame->best_effort_timestamp * g_player.aTimeBase * 1000000.0);
                } else if (qp.pktPtsUs != AV_NOPTS_VALUE) {
                    ptsUs = qp.pktPtsUs;
                } else if (lastAudioPtsUs != AV_NOPTS_VALUE && aCtx->sample_rate > 0) {
                    ptsUs = lastAudioPtsUs + (static_cast<int64_t>(frame->nb_samples) * 1000000LL) / aCtx->sample_rate;
                }
                if (ptsUs != AV_NOPTS_VALUE) {
                    lastAudioPtsUs = ptsUs;
                    g_player.audioPtsUs = ptsUs;
                    g_player.audioWallUs = static_cast<int64_t>(sceKernelGetProcessTimeWide());
                    g_player.hasAudioClock = true;
                    if (!g_player.hasVideoPts.load()) {
                        int64_t normMs = normalizePtsToMs(ptsUs);
                        if (normMs >= 0) g_player.positionMs = normMs;
                    }
                }
                if (swr) {
                    int maxOut = av_rescale_rnd(swr_get_delay(swr, aCtx->sample_rate) + frame->nb_samples,
                                                48000, aCtx->sample_rate, AV_ROUND_UP);
                    if (maxOut * 2 > static_cast<int>(scratch.size())) {
                        scratch.resize(static_cast<size_t>(maxOut) * 2);
                    }
                    uint8_t *outPtr[1] = { reinterpret_cast<uint8_t *>(scratch.data()) };
                    int samples = swr_convert(swr, outPtr, maxOut,
                        const_cast<const uint8_t **>(frame->data), frame->nb_samples);
                    if (samples > 0) {
                        accum.insert(accum.end(), scratch.data(), scratch.data() + samples * 2);
                        while (accum.size() >= AUDIO_FRAME_SHORTS && !g_player.stopRequested.load() && !g_player.paused.load()) {
                            sceAudioOutOutput(port, accum.data());
                            accum.erase(accum.begin(), accum.begin() + AUDIO_FRAME_SHORTS);
                        }
                    }
                }
            }
        }
        av_packet_free(&qp.pkt);
    }

    av_frame_free(&frame);
    if (swr) swr_free(&swr);
    sceAudioOutReleasePort(port);
    g_player.audioThreadRunning = false;
    return 0;
}

static int videoDecodeWorker(SceSize /*args*/, void * /*argp*/) {
    AVCodecContext *vCtx = g_player.vCtx;
    if (!vCtx) return 0;

    AVFrame *frame = av_frame_alloc();
    SwsContext *sws = nullptr;
    int curSrcW = 0, curSrcH = 0, curSrcFmt = AV_PIX_FMT_NONE;
    bool usingRgb565 = true;

    int lastSerial = g_player.seekSerial.load();
    int64_t fallbackWallOrigin = -1;
    int64_t fallbackPtsOrigin = 0;
    int64_t lastVideoPtsUs = AV_NOPTS_VALUE;

    uint64_t fpsWindowStart = sceKernelGetProcessTimeWide();
    int fpsCount = 0;
    int consecutiveDrops = 0;

    while (!g_player.stopRequested.load()) {
        tickPowerKeepAwakeIfActive();
        if (g_player.paused.load() || g_player.state.load() == PlayerState::BUFFERING) {
            fallbackWallOrigin = -1;
            sceKernelDelayThread(10000);
            continue;
        }

        QueuedPacket qp;
        if (!g_player.videoPkts.pop(qp)) {
            if (g_player.demuxEof.load()) {
                g_player.state = PlayerState::ENDED;
                break;
            }
            sceKernelDelayThread(4000);
            continue;
        }

        if (qp.serial != lastSerial) {
            avcodec_flush_buffers(vCtx);
            fallbackWallOrigin = -1;
            lastVideoPtsUs = AV_NOPTS_VALUE;
            lastSerial = qp.serial;
        }

        if (avcodec_send_packet(vCtx, qp.pkt) == 0) {
            while (!g_player.stopRequested.load() && avcodec_receive_frame(vCtx, frame) == 0) {
                bool dropUpload = false;
                int64_t ptsUs = AV_NOPTS_VALUE;
                if (frame->pts != AV_NOPTS_VALUE && g_player.vTimeBase > 0.0) {
                    ptsUs = static_cast<int64_t>(frame->pts * g_player.vTimeBase * 1000000.0);
                } else if (frame->best_effort_timestamp != AV_NOPTS_VALUE && g_player.vTimeBase > 0.0) {
                    ptsUs = static_cast<int64_t>(frame->best_effort_timestamp * g_player.vTimeBase * 1000000.0);
                } else if (frame->pkt_dts != AV_NOPTS_VALUE && g_player.vTimeBase > 0.0) {
                    ptsUs = static_cast<int64_t>(frame->pkt_dts * g_player.vTimeBase * 1000000.0);
                } else if (qp.pktPtsUs != AV_NOPTS_VALUE) {
                    ptsUs = qp.pktPtsUs;
                } else {
                    int64_t mc = getMasterClockUs();
                    if (mc >= 0) {
                        ptsUs = mc;
                    } else if (lastVideoPtsUs != AV_NOPTS_VALUE) {
                        ptsUs = lastVideoPtsUs + static_cast<int64_t>(g_player.vFrameDurationUs);
                    }
                }

                if (ptsUs != AV_NOPTS_VALUE) {
                    lastVideoPtsUs = ptsUs;
                    g_player.hasVideoPts = true;
                    int64_t normMs = normalizePtsToMs(ptsUs);
                    if (normMs >= 0) {
                        g_player.positionMs = normMs;
                    }

                    int64_t masterUs = getMasterClockUs();
                    if (masterUs >= 0) {
                        int64_t diffUs = ptsUs - masterUs;
                        if (diffUs > 4000 && diffUs < 500000) {
                            sceKernelDelayThread(static_cast<SceUInt>(diffUs));
                            consecutiveDrops = 0;
                        } else if (diffUs < -80000 && g_player.hasFrame.load() && consecutiveDrops < 1) {
                            // Behind audio clock: skip at most 1 consecutive upload so video stays visible
                            dropUpload = true;
                            ++consecutiveDrops;
                        } else {
                            consecutiveDrops = 0;
                        }
                    } else {
                        int64_t curUs = static_cast<int64_t>(sceKernelGetProcessTimeWide());
                        if (fallbackWallOrigin < 0) {
                            fallbackWallOrigin = curUs;
                            fallbackPtsOrigin = ptsUs;
                        } else {
                            int64_t waitUs = (fallbackWallOrigin + (ptsUs - fallbackPtsOrigin)) - curUs;
                            if (waitUs > 2000 && waitUs < 500000) {
                                sceKernelDelayThread(static_cast<SceUInt>(waitUs));
                            } else if (waitUs < -250000) {
                                fallbackWallOrigin = curUs;
                                fallbackPtsOrigin = ptsUs;
                            }
                        }
                    }
                }

                if (!dropUpload && frame->width > 0 && frame->height > 0 && frame->format != AV_PIX_FMT_NONE) {
                    if (frame->width != curSrcW || frame->height != curSrcH || frame->format != curSrcFmt) {
                        curSrcW = frame->width;
                        curSrcH = frame->height;
                        curSrcFmt = frame->format;
                        if (sws) { sws_freeContext(sws); sws = nullptr; }

                        usingRgb565 = (curSrcFmt == AV_PIX_FMT_BGR565LE || curSrcFmt == AV_PIX_FMT_RGB565LE);
                        if (!usingRgb565 && curSrcFmt != AV_PIX_FMT_RGBA) {
                            // Software fallback: convert to 16-bit BGR565LE (half memory bandwidth!)
                            usingRgb565 = true;
                            sws = sws_getContext(curSrcW, curSrcH, static_cast<AVPixelFormat>(curSrcFmt),
                                                 curSrcW, curSrcH, AV_PIX_FMT_BGR565LE, SWS_POINT,
                                                 nullptr, nullptr, nullptr);
                        }
                        g_player.texReady = false;
                        g_player.reqRgb565 = usingRgb565;
                        g_player.reqW = curSrcW;
                        g_player.reqH = curSrcH;
                    }

                    if (g_player.texReady.load()) {
                        std::lock_guard<std::mutex> tlk(g_player.texMu);
                        int back = 1 - g_player.frontIdx.load();
                        vita2d_texture *dstTex = g_player.tex[back];
                        if (dstTex && g_player.texW == curSrcW && g_player.texH == curSrcH && g_player.texRgb565 == usingRgb565) {
                            uint8_t *dst = static_cast<uint8_t *>(vita2d_texture_get_datap(dstTex));
                            const unsigned int stride = vita2d_texture_get_stride(dstTex);
                            const size_t bpp = usingRgb565 ? 2 : 4;
                            if (!sws) {
                                const size_t rowBytes = static_cast<size_t>(curSrcW) * bpp;
                                if (static_cast<int>(stride) == frame->linesize[0]) {
                                    std::memcpy(dst, frame->data[0], static_cast<size_t>(curSrcH) * stride);
                                } else {
                                    for (int row = 0; row < curSrcH; ++row) {
                                        std::memcpy(dst + row * stride, frame->data[0] + row * frame->linesize[0], rowBytes);
                                    }
                                }
                            } else {
                                uint8_t *dstData[1] = { dst };
                                int dstLinesize[1] = { static_cast<int>(stride) };
                                sws_scale(sws, frame->data, frame->linesize, 0, curSrcH, dstData, dstLinesize);
                            }
                            g_player.frontIdx = back;
                            g_player.hasFrame = true;
                        }
                    }
                }

                ++fpsCount;
                uint64_t nowUs = sceKernelGetProcessTimeWide();
                if (nowUs - fpsWindowStart >= 1000000ULL) {
                    g_player.decodedFps = fpsCount;
                    fpsCount = 0;
                    fpsWindowStart = nowUs;
                }
            }
        }
        av_packet_free(&qp.pkt);
    }

    av_frame_free(&frame);
    if (sws) sws_freeContext(sws);
    return 0;
}

static int demuxWorker(SceSize /*args*/, void * /*argp*/) {
    g_player.state = PlayerState::OPENING;
    g_player.demuxEof = false;
    g_player.hasAudioClock = false;
    g_player.decodedFps = 0;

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
        ctx->pkt_timebase = vs->time_base;
        if (isHw) {
            // Request 16-bit hardware RGB565 output (half the RAM bandwidth of RGBA8888!)
            ctx->pix_fmt = AV_PIX_FMT_BGR565LE;
        } else {
            ctx->thread_count = 3;
            ctx->skip_loop_filter = AVDISCARD_NONREF;
        }
        if (avcodec_open2(ctx, codec, nullptr) == 0) {
            vCtx = ctx;
            std::lock_guard<std::mutex> lk(g_player.mu);
            g_player.vCodecName = codec->name ? codec->name : "video";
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
            aCtx->pkt_timebase = as->time_base;
            if (avcodec_open2(aCtx, aCodec, nullptr) == 0) {
                std::lock_guard<std::mutex> lk(g_player.mu);
                g_player.aCodecName = aCodec->name ? aCodec->name : "audio";
            } else {
                avcodec_free_context(&aCtx);
                aCtx = nullptr;
            }
        }
    }

    g_player.vCtx = vCtx;
    g_player.aCtx = aCtx;
    g_player.vTimeBase = av_q2d(vs->time_base);
    g_player.aTimeBase = (aStream >= 0) ? av_q2d(fmtCtx->streams[aStream]->time_base) : 0.0;
    g_player.hasVideoPts = false;

    AVRational fr = (vs->avg_frame_rate.num > 0 && vs->avg_frame_rate.den > 0) ? vs->avg_frame_rate : vs->r_frame_rate;
    if (fr.num > 0 && fr.den > 0) {
        double fps = av_q2d(fr);
        if (fps >= 5.0 && fps <= 120.0) {
            g_player.vFrameDurationUs = 1000000.0 / fps;
        }
    }

    if (fmtCtx->start_time != AV_NOPTS_VALUE) {
        g_player.startTimeUs = fmtCtx->start_time;
    } else if (vs->start_time != AV_NOPTS_VALUE && g_player.vTimeBase > 0.0) {
        g_player.startTimeUs = static_cast<int64_t>(vs->start_time * g_player.vTimeBase * 1000000.0);
    } else {
        g_player.startTimeUs = AV_NOPTS_VALUE;
    }

    int64_t resolvedDurMs = 0;
    if (fmtCtx->duration > 0 && fmtCtx->duration != AV_NOPTS_VALUE) {
        resolvedDurMs = fmtCtx->duration / (AV_TIME_BASE / 1000);
    } else if (vs->duration > 0 && vs->duration != AV_NOPTS_VALUE && g_player.vTimeBase > 0.0) {
        resolvedDurMs = static_cast<int64_t>(vs->duration * g_player.vTimeBase * 1000.0);
    } else if (aStream >= 0 && fmtCtx->streams[aStream]->duration > 0 &&
               fmtCtx->streams[aStream]->duration != AV_NOPTS_VALUE && g_player.aTimeBase > 0.0) {
        resolvedDurMs = static_cast<int64_t>(fmtCtx->streams[aStream]->duration * g_player.aTimeBase * 1000.0);
    } else if (g_player.hintDurationMs > 0) {
        resolvedDurMs = g_player.hintDurationMs;
    }
    g_player.durationMs = resolvedDurMs;

    if (g_player.startMs > 0) {
        int64_t baseUs = g_player.startTimeUs.load();
        int64_t seekUs = (baseUs != AV_NOPTS_VALUE ? baseUs : 0) + g_player.startMs * (AV_TIME_BASE / 1000);
        av_seek_frame(fmtCtx, -1, seekUs, AVSEEK_FLAG_BACKWARD);
        g_player.positionMs = g_player.startMs;
    }

    g_player.state = PlayerState::BUFFERING;

    g_player.audioThreadRunning = false;
    // Launch dedicated video & audio decode threads on separate Vita CPU cores
    g_player.videoThread = sceKernelCreateThread("anikio_video", videoDecodeWorker, 0x10000100, 0x40000, 0, 0, nullptr);
    if (g_player.videoThread >= 0) sceKernelStartThread(g_player.videoThread, 0, nullptr);
    if (aCtx) {
        g_player.audioThread = sceKernelCreateThread("anikio_audio", audioDecodeWorker, 0x100000F0, 0x20000, 0, 0, nullptr);
        if (g_player.audioThread >= 0) {
            g_player.audioThreadRunning = true;
            sceKernelStartThread(g_player.audioThread, 0, nullptr);
        }
    }

    int consecutiveReadErrors = 0;
    uint64_t readErrorStartUs = 0;

    while (!g_player.stopRequested.load()) {
        tickPowerKeepAwakeIfActive();

        if (g_player.durationMs.load() <= 0 && fmtCtx->duration > 0 && fmtCtx->duration != AV_NOPTS_VALUE) {
            g_player.durationMs = fmtCtx->duration / (AV_TIME_BASE / 1000);
        }

        int64_t seekMs = g_player.seekTargetMs.exchange(-1);
        if (seekMs >= 0) {
            g_player.state = PlayerState::BUFFERING;
            g_player.demuxEof = false;
            g_player.videoPkts.clear();
            g_player.audioPkts.clear();
            int64_t baseUs = g_player.startTimeUs.load();
            int64_t seekUs = (baseUs != AV_NOPTS_VALUE ? baseUs : 0) + seekMs * (AV_TIME_BASE / 1000);
            av_seek_frame(fmtCtx, -1, seekUs, AVSEEK_FLAG_BACKWARD);
            g_player.seekSerial.fetch_add(1);
            g_player.positionMs = seekMs;
        }

        // Release BUFFERING gate once pre-buffer is full (or EOF reached)
        if (g_player.state.load() == PlayerState::BUFFERING) {
            if (g_player.videoPkts.size() >= PREBUF_VIDEO_PKTS || g_player.demuxEof.load()) {
                g_player.state = g_player.paused.load() ? PlayerState::PAUSED : PlayerState::PLAYING;
            }
        } else if (g_player.paused.load() && g_player.state.load() == PlayerState::PLAYING) {
            g_player.state = PlayerState::PAUSED;
        } else if (!g_player.paused.load() && g_player.state.load() == PlayerState::PAUSED) {
            g_player.state = PlayerState::PLAYING;
        }

        // Throttle demuxing when packet queues are comfortably full
        bool audioFull = g_player.audioThreadRunning.load() && g_player.audioPkts.size() >= MAX_AUDIO_PKTS;
        if (g_player.videoPkts.size() >= MAX_VIDEO_PKTS || audioFull) {
            sceKernelDelayThread(10000);
            continue;
        }

        AVPacket *pkt = av_packet_alloc();
        ret = av_read_frame(fmtCtx, pkt);
        if (ret == AVERROR_EOF) {
            av_packet_free(&pkt);
            consecutiveReadErrors = 0;
            readErrorStartUs = 0;
            g_player.demuxEof = true;
            sceKernelDelayThread(20000);
            continue;
        }
        if (ret < 0) {
            av_packet_free(&pkt);
            if (g_player.stopRequested.load()) break;
            uint64_t nowUs = sceKernelGetProcessTimeWide();
            if (consecutiveReadErrors == 0) {
                readErrorStartUs = nowUs;
            }
            ++consecutiveReadErrors;
            if (!g_player.paused.load() && g_player.videoPkts.size() == 0 && g_player.state.load() == PlayerState::PLAYING) {
                g_player.state = PlayerState::BUFFERING;
            }
            if (consecutiveReadErrors >= 30 && (nowUs - readErrorStartUs) >= 8000000ULL) {
                char errbuf[128] = {0};
                av_strerror(ret, errbuf, sizeof(errbuf));
                std::lock_guard<std::mutex> lk(g_player.mu);
                g_player.lastError = std::string("Connection lost: ") + errbuf;
                g_player.state = PlayerState::ERROR;
                break;
            }
            sceKernelDelayThread(100000);
            continue;
        }
        consecutiveReadErrors = 0;
        readErrorStartUs = 0;

        int ser = g_player.seekSerial.load();
        if (pkt->stream_index == vStream) {
            int64_t rawTs = (pkt->pts != AV_NOPTS_VALUE) ? pkt->pts : pkt->dts;
            int64_t pktPtsUs = (rawTs != AV_NOPTS_VALUE && g_player.vTimeBase > 0.0)
                ? static_cast<int64_t>(rawTs * g_player.vTimeBase * 1000000.0)
                : AV_NOPTS_VALUE;
            if (pktPtsUs != AV_NOPTS_VALUE) {
                int64_t bufMs = normalizePtsToMs(pktPtsUs);
                if (bufMs >= 0) g_player.bufferedMs = bufMs;
            }
            g_player.videoPkts.push(pkt, ser, pktPtsUs);
        } else if (aCtx && g_player.audioThreadRunning.load() && pkt->stream_index == aStream) {
            int64_t rawTs = (pkt->pts != AV_NOPTS_VALUE) ? pkt->pts : pkt->dts;
            int64_t pktPtsUs = (rawTs != AV_NOPTS_VALUE && g_player.aTimeBase > 0.0)
                ? static_cast<int64_t>(rawTs * g_player.aTimeBase * 1000000.0)
                : AV_NOPTS_VALUE;
            g_player.audioPkts.push(pkt, ser, pktPtsUs);
        } else {
            av_packet_free(&pkt);
        }
    }

    // Join video & audio threads cleanly before freeing AVCodecContexts
    if (g_player.videoThread >= 0) {
        sceKernelWaitThreadEnd(g_player.videoThread, nullptr, nullptr);
        sceKernelDeleteThread(g_player.videoThread);
        g_player.videoThread = -1;
    }
    if (g_player.audioThread >= 0) {
        sceKernelWaitThreadEnd(g_player.audioThread, nullptr, nullptr);
        sceKernelDeleteThread(g_player.audioThread);
        g_player.audioThread = -1;
    }

    g_player.videoPkts.clear();
    g_player.audioPkts.clear();
    g_player.vCtx = nullptr;
    g_player.aCtx = nullptr;
    if (aCtx) avcodec_free_context(&aCtx);
    avcodec_free_context(&vCtx);
    avformat_close_input(&fmtCtx);
    return 0;
}

static void stopWorkerLocked() {
    g_player.stopRequested = true;
    if (g_player.demuxThread >= 0) {
        sceKernelWaitThreadEnd(g_player.demuxThread, nullptr, nullptr);
        sceKernelDeleteThread(g_player.demuxThread);
        g_player.demuxThread = -1;
    }
    {
        std::lock_guard<std::mutex> tlk(g_player.texMu);
        bool hadTex = (g_player.tex[0] != nullptr || g_player.tex[1] != nullptr);
        if (hadTex) {
            vita2d_wait_rendering_done();
        }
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
    g_player.decodedFps = 0;
    g_player.hasAudioClock = false;
    g_player.audioThreadRunning = false;
    g_player.resumedFromSleep = false;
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
    g_player.vCodecName.clear();
    g_player.aCodecName.clear();
    g_player.startMs = 0;
    g_player.hintDurationMs = 0;
    g_player.hwAccel = true;
    g_player.stopRequested = false;
    g_player.paused = false;
    g_player.seekTargetMs = -1;
    g_player.positionMs = 0;
    g_player.durationMs = 0;
    g_player.bufferedMs = 0;
    g_player.startTimeUs = AV_NOPTS_VALUE;
    g_player.hasVideoPts = false;
    g_player.lastPowerTickUs = 0;

    if (lua_istable(L, 2)) {
        lua_getfield(L, 2, "startMs");
        if (lua_isnumber(L, -1)) g_player.startMs = static_cast<int64_t>(lua_tonumber(L, -1));
        lua_pop(L, 1);

        lua_getfield(L, 2, "durationMs");
        if (lua_isnumber(L, -1)) g_player.hintDurationMs = static_cast<int64_t>(lua_tonumber(L, -1));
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

    g_player.demuxThread = sceKernelCreateThread("anikio_demux", demuxWorker, 0x10000100, 0x40000, 0, 0, nullptr);
    if (g_player.demuxThread < 0) {
        return luaL_error(L, "sceKernelCreateThread failed");
    }
    sceKernelStartThread(g_player.demuxThread, 0, nullptr);
    return 0;
}

static int lua_player_play(lua_State * /*L*/) {
    g_player.paused = false;
    g_player.hasAudioClock = false; // re-anchor audio clock cleanly on next decoded audio frame
    PlayerState expected = PlayerState::PAUSED;
    g_player.state.compare_exchange_strong(expected, PlayerState::PLAYING);
    return 0;
}

static int lua_player_pause(lua_State * /*L*/) {
    g_player.paused = true;
    PlayerState expected = PlayerState::PLAYING;
    g_player.state.compare_exchange_strong(expected, PlayerState::PAUSED);
    return 0;
}

static int lua_player_close(lua_State * /*L*/)  { stopWorkerLocked(); return 0; }

static int lua_player_keep_awake(lua_State * /*L*/) {
    sceKernelPowerTick(SCE_KERNEL_POWER_TICK_DEFAULT);
    g_player.lastPowerTickUs = sceKernelGetProcessTimeWide();
    return 0;
}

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
    sceKernelCheckCallback();
    tickPowerKeepAwakeIfActive();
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
    lua_pushinteger(L, g_player.decodedFps.load()); lua_setfield(L, -2, "fps");
    lua_pushboolean(L, g_player.resumedFromSleep.exchange(false) ? 1 : 0); lua_setfield(L, -2, "resumedFromSleep");
    std::lock_guard<std::mutex> lk(g_player.mu);
    lua_pushstring(L, g_player.vCodecName.c_str()); lua_setfield(L, -2, "vCodec");
    lua_pushstring(L, g_player.aCodecName.c_str()); lua_setfield(L, -2, "aCodec");
    lua_pushstring(L, g_player.lastError.c_str()); lua_setfield(L, -2, "error");
    return 1;
}

// Player.draw(x, y, w, h) — GPU-scales front 16-bit RGB565 (or RGBA) texture on SGX543
static int lua_player_draw(lua_State *L) {
    tickPowerKeepAwakeIfActive();
    float x = static_cast<float>(luaL_optnumber(L, 1, 0));
    float y = static_cast<float>(luaL_optnumber(L, 2, 0));
    float w = static_cast<float>(luaL_optnumber(L, 3, 960));
    float h = static_cast<float>(luaL_optnumber(L, 4, 544));

    int rw = g_player.reqW.load();
    int rh = g_player.reqH.load();
    bool rgb565 = g_player.reqRgb565.load();
    if (rw <= 0 || rh <= 0) {
        return 0;
    }

    if (!g_player.texReady.load() || g_player.texW != rw || g_player.texH != rh || g_player.texRgb565 != rgb565) {
        std::lock_guard<std::mutex> tlk(g_player.texMu);
        SceGxmTextureFormat fmt = rgb565 ? SCE_GXM_TEXTURE_FORMAT_U5U6U5_BGR : SCE_GXM_TEXTURE_FORMAT_U8U8U8U8_ABGR;
        if (g_player.tex[0] || g_player.tex[1]) {
            vita2d_wait_rendering_done();
        }
        for (int i = 0; i < 2; ++i) {
            if (g_player.tex[i]) {
                vita2d_free_texture(g_player.tex[i]);
                g_player.tex[i] = nullptr;
            }
            g_player.tex[i] = vita2d_create_empty_texture_format(rw, rh, fmt);
        }
        g_player.texW = rw;
        g_player.texH = rh;
        g_player.texRgb565 = rgb565;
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
    {"keepAwake", lua_player_keep_awake},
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
        g_powerCbId = sceKernelCreateCallback("anikio_power_cb", 0, powerCallback, nullptr);
        if (g_powerCbId >= 0) {
            scePowerRegisterCallback(g_powerCbId);
        }
        initialized = true;
    }
    lua_newtable(L);
    luaL_register(L, nullptr, Player_functions);
    lua_setglobal(L, "Player");
}
