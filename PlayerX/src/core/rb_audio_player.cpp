#include "rb_audio_player.h"
#include "rb_demuxer.h"

#include <QAudioSink>
#include <QMediaDevices>
#include <QAudioDevice>
#include <QTimer>
#include <QIODevice>

#include <iostream>
#include <cstring>
#include <algorithm>
#include <chrono>

extern "C" {
#include <libavutil/channel_layout.h>
#include <libavutil/opt.h>
}

namespace rb {

// ── 环形缓冲容量：约 1 秒 44100×2×2 = 176400B，取 4 倍余量 ──────────
static constexpr size_t kPcmCapacity = 1 << 19;   // 512 KiB ≈ 3 秒

RBAudioPlayer::RBAudioPlayer(QObject* parent)
    : QObject(parent), m_pcmBuf(kPcmCapacity) {}

RBAudioPlayer::~RBAudioPlayer() { rbClose(); }

bool RBAudioPlayer::rbInit(RBDemuxer* demuxer) {
    rbClose();
    if (!demuxer) return false;
    m_userVolume.store(kDefaultVolume);
    m_muted.store(true);
    m_outputEnabled.store(false);
    m_flushReq.store(false);
    m_seekInProgress.store(false);
    m_clock.store(0.0);
    m_speed.store(1.0);
    m_pacer.rbReset();

    AVCodecParameters* par = demuxer->rbAudioCodecPar();
    if (!par) return false;   // 无音频流：静默跳过，视频照常播放

    const AVCodec* codec = avcodec_find_decoder(par->codec_id);
    if (!codec) return false;

    m_codecCtx = avcodec_alloc_context3(codec);
    if (!m_codecCtx) return false;
    if (avcodec_parameters_to_context(m_codecCtx, par) < 0) {
        avcodec_free_context(&m_codecCtx);
        return false;
    }
    if (avcodec_open2(m_codecCtx, codec, nullptr) < 0) {
        avcodec_free_context(&m_codecCtx);
        return false;
    }

    // 源参数以解码器上下文为准：HE-AACv2 等含 SBR/PS 的流，解码器输出
    // 采样率/格式可能与容器声明不同，用 codecCtx 实际值建 swr 才不会变调。
    int srcRate = m_codecCtx->sample_rate > 0 ? m_codecCtx->sample_rate : par->sample_rate;
    AVSampleFormat srcFmt = (m_codecCtx->sample_fmt != AV_SAMPLE_FMT_NONE)
                          ? m_codecCtx->sample_fmt
                          : static_cast<AVSampleFormat>(par->format);
    AVChannelLayout srcLayout = m_codecCtx->ch_layout;
    if (srcLayout.nb_channels <= 0) srcLayout = par->ch_layout;
    m_srcSampleRate = srcRate;
    m_srcChannels = srcLayout.nb_channels > 0 ? srcLayout.nb_channels : 2;

    // swr：源格式/声道/采样率 → 44100Hz stereo S16 交错
    AVChannelLayout outLayout = AV_CHANNEL_LAYOUT_STEREO;
    if (swr_alloc_set_opts2(&m_swr,
                            &outLayout, AV_SAMPLE_FMT_S16, kOutSampleRate,
                            &srcLayout, srcFmt, srcRate, 0, nullptr) < 0 || !m_swr) {
        avcodec_free_context(&m_codecCtx);
        return false;
    }
    if (swr_init(m_swr) < 0) {
        swr_free(&m_swr);
        avcodec_free_context(&m_codecCtx);
        return false;
    }

    QAudioFormat fmt;
    fmt.setSampleRate(kOutSampleRate);
    fmt.setChannelCount(kOutChannels);
    fmt.setSampleFormat(QAudioFormat::Int16);
    QAudioDevice dev = QMediaDevices::defaultAudioOutput();
    if (!dev.isFormatSupported(fmt)) {
        // 极少数设备不支持 44100/stereo/S16 时，退到设备 preferred 格式
        fmt = dev.preferredFormat();
        fmt.setSampleFormat(QAudioFormat::Int16);
    }
    m_sink = new QAudioSink(dev, fmt, this);
    m_sink->setBufferSize(64 * 1024);
    // 初始音量统一走 rbApplyVolume：默认静音时设备音量置 0，
    // 直接 setVolume(kDefaultVolume) 会让新打开的 player 先漏出声音。
    rbApplyVolume();
    m_io = m_sink->start();
    if (!m_io) {
        std::cerr << "[RBAudio] QAudioSink start 失败" << std::endl;
        delete m_sink; m_sink = nullptr;
        swr_free(&m_swr);
        avcodec_free_context(&m_codecCtx);
        return false;
    }

    // 定时把环形缓冲喂给 QAudioSink（push 模式）。QAudioSink 的 QIODevice
    // 内部自带缓冲，20ms 一次足够平滑，且不阻塞解码线程。
    QTimer* pump = new QTimer(this);
    pump->setTimerType(Qt::PreciseTimer);
    // 帧字节数：S16 × 2ch = 4B；任何写入 QAudioSink 的字节数都必须是
    // 它的整数倍，否则 L/R 声道与 16bit 采样会错位 → 解出随机白噪声。
    static constexpr int kFrameBytes = kOutChannels * 2;
    QObject::connect(pump, &QTimer::timeout, this, [this]() {
        if (!m_io || !m_sink) return;
        const int freeBytes = ((int)m_sink->bytesFree() / kFrameBytes) * kFrameBytes;
        if (freeBytes <= 0) return;
        // 禁用/静音时写少量静音帧：保持 QAudioSink 处于 Active 态即够。
        // 绝不能调 reset()/stop() —— reset 会把设备打到 StoppedState，
        // 此时 bytesFree() 恒为 0，pump 再也无法写数据让设备回到 Active，
        // 表现就是「静音一次后声音再也打不开」。
        // 也不能把 bytesFree() 全部填满（4096B/次 → 64KB 设备缓冲全是静音），
        // 否则取消静音后要先播完约 0.36s 静音才出声，听感是一记顿声。
        // 只补 20ms 对应的量（44100×4B×0.02 ≈ 3528B 向下对齐），刚好跟上
        // pump 节拍、不堆积。
        if (!m_outputEnabled.load() || m_muted.load()) {
            static const QByteArray sSilence(4096, '\0');
            constexpr int kSilenceChunk = 3528;  // 20ms @44.1kHz stereo S16
            int budget = std::min(freeBytes, kSilenceChunk);
            if (budget > 0) m_io->write(sSilence.constData(), budget);
            return;
        }
        int budget = (std::min(freeBytes, 64 * 1024) / kFrameBytes) * kFrameBytes;
        {
            std::lock_guard<std::mutex> lk(m_pcmMtx);
            int w = m_pcmW.load(), r = m_pcmR.load();
            int avail = (w >= r) ? (w - r) : ((int)kPcmCapacity - r + w);
            int n = (std::min(avail, budget) / kFrameBytes) * kFrameBytes;
            // 环形缓冲最多两段（r→end、0→w），直接 write，不做逐字节拷贝
            int first = std::min(n, (int)kPcmCapacity - r);
            first = (first / kFrameBytes) * kFrameBytes;
            qint64 got = 0;
            if (first > 0) {
                got = m_io->write((const char*)&m_pcmBuf[r], first);
                if (got > 0) r += (int)got;
            }
            // 第一段写满、且数据跨环回绕时才写第二段
            if (got == first && n > first) {
                int second = ((n - first) / kFrameBytes) * kFrameBytes;
                if (second > 0) {
                    qint64 got2 = m_io->write((const char*)&m_pcmBuf[0], second);
                    if (got2 > 0) r += (int)got2;
                }
            }
            if (r >= (int)kPcmCapacity) r -= (int)kPcmCapacity;
            m_pcmR.store(r);
        }
    });
    pump->start(20);

    m_frame = av_frame_alloc();
    m_demuxer = demuxer;
    m_hasAudio = true;
    m_codecName = codec->name ? codec->name : "";
    m_running.store(true);
    m_decodeThread = std::thread(&RBAudioPlayer::rbDecodeLoop, this);
    return true;
}

void RBAudioPlayer::rbClose() {
    m_running.store(false);
    m_seekInProgress.store(false);
    m_decodeCv.notify_all();
    if (m_demuxer) {
        // 唤醒可能阻塞在 rbPop 的解码线程
        m_demuxer->rbAudioQueue().stop();
    }
    if (m_decodeThread.joinable()) m_decodeThread.join();

    if (m_sink) { m_sink->stop(); delete m_sink; m_sink = nullptr; }
    m_io = nullptr;
    if (m_frame) { av_frame_free(&m_frame); m_frame = nullptr; }
    if (m_swr) { swr_free(&m_swr); m_swr = nullptr; }
    if (m_codecCtx) { avcodec_free_context(&m_codecCtx); m_codecCtx = nullptr; }
    m_demuxer = nullptr;
    m_hasAudio = false;
    m_codecName.clear();
    m_srcSampleRate = m_srcChannels = 0;
    m_pcmW.store(0); m_pcmR.store(0);
}

uint32_t RBAudioPlayer::rbMonotonicMs() const {
    using namespace std::chrono;
    return static_cast<uint32_t>(
        duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count());
}

void RBAudioPlayer::rbWakeDecode() {
    m_decodeCv.notify_all();
}

void RBAudioPlayer::rbClearPcm() {
    std::lock_guard<std::mutex> lk(m_pcmMtx);
    m_pcmW.store(0); m_pcmR.store(0);
}

void RBAudioPlayer::rbApplyVolume() {
    if (!m_sink) return;
    // 静音/禁用时设备音量置 0，但绝不 reset()/stop() 设备状态机。
    double v = (m_muted.load() || !m_outputEnabled.load()) ? 0.0 : m_userVolume.load();
    m_sink->setVolume(std::clamp(v, qreal(0.0), qreal(1.0)));
}

void RBAudioPlayer::rbSetOutputEnabled(bool on) {
    if (m_outputEnabled.load() == on) return;
    m_outputEnabled.store(on);
    rbWakeDecode();
    rbClearPcm();   // 切态即清空残留 PCM，避免恢复时冒出旧声音
    rbApplyVolume();
}

void RBAudioPlayer::rbSetMuted(bool on) {
    if (m_muted.load() == on) return;
    m_muted.store(on);
    rbWakeDecode();
    // 只在「进入静音」时清残留。静音期间 rbWritePcm 已丢弃全部 PCM，
    // 缓冲本就是空的；取消静音时无需再清，否则会打断刚到的首个 PCM，
    // 让 pump 瞬间无数据可写 → underrun 顿一下。
    if (on) rbClearPcm();
    rbApplyVolume();         // 只改音量，设备持续 Active
}

void RBAudioPlayer::rbSetVolume(qreal v) {
    m_userVolume.store(std::clamp(v, qreal(0.0), qreal(1.0)));
    rbApplyVolume();
}

qreal RBAudioPlayer::rbVolume() const {
    return m_userVolume.load();
}

void RBAudioPlayer::rbWritePcm(const uint8_t* data, int bytes) {
    // 静音时解码仍跟随主时钟，但 PCM 不写入环形缓冲：否则静音期间 pump
    // 只写静音帧不消费，512KB 缓冲会被几秒前的陈旧 PCM 填满并截断，
    // 取消静音瞬间一股脑泄出 → 听感是「突然冒出噪声/杂音」。
    if (bytes <= 0 || !m_outputEnabled.load() || m_muted.load()) return;
    // 只接受帧对齐的字节数（S16×2ch=4B/帧），避免半帧写入让后续 pump
    // 的读指针与声道相位错位；不足一帧的尾部直接舍去。
    static constexpr int kFrameBytes = kOutChannels * 2;
    bytes = (bytes / kFrameBytes) * kFrameBytes;
    if (bytes <= 0) return;
    std::lock_guard<std::mutex> lk(m_pcmMtx);
    int w = m_pcmW.load(), r = m_pcmR.load();
    int used = (w >= r) ? (w - r) : (static_cast<int>(kPcmCapacity) - r + w);
    int freeSpace = static_cast<int>(kPcmCapacity) - used - 1;
    int n = (std::min(bytes, freeSpace) / kFrameBytes) * kFrameBytes;
    if (n <= 0) return;
    // 环形缓冲最多两段（w→end、0→...），按段 memcpy 替代逐字节取模
    int first = std::min(n, static_cast<int>(kPcmCapacity) - w);
    std::memcpy(&m_pcmBuf[w], data, first);
    if (n > first) std::memcpy(&m_pcmBuf[0], data + first, n - first);
    m_pcmW.store((w + n) % static_cast<int>(kPcmCapacity));
}

// 排空 swr 内部残留样本（flush 模式），返回本次送出的 PCM 字节数。
// 参照「剩余输出只出缓冲、不再拉输入」的做法：seek/EOF 后 swr 常滞留
// 不足一帧的样本，不排空会与下一帧拼接产生相位错位或轻微杂音。
int RBAudioPlayer::rbDrainSwr(uint8_t* outBuf, int outChunkSamples) {
    int total = 0;
    while (static_cast<size_t>(total) < kPcmCapacity) {
        int got = swr_convert(m_swr, &outBuf, outChunkSamples, nullptr, 0);
        if (got <= 0) break;
        int bytes = got * kOutChannels * av_get_bytes_per_sample(AV_SAMPLE_FMT_S16);
        rbWritePcm(outBuf, bytes);
        total += bytes;
    }
    return total;
}

void RBAudioPlayer::rbDecodeLoop() {
    constexpr int kOutChunkSamples = 2048;
    uint8_t* outBuf = nullptr;
    av_samples_alloc(&outBuf, nullptr, kOutChannels, kOutChunkSamples,
                     AV_SAMPLE_FMT_S16, 0);
    const double audioTb = av_q2d(m_demuxer->rbAudioTimeBase());

    while (m_running.load()) {
        // 输出禁用（暂停 / 非激活路）→ 挂起，不消耗音频包，保持当前位置；
        // 音频队列满时由 demuxer 的闸门丢弃，不会阻塞视频。
        // 注意：绝不能把「!m_seekInProgress」放进唤醒谓词——解除挂起的代码
        // 就在本线程 wait 之后（flush 处理里），会形成自锁死锁：rbFlush 一置位
        // 音频线程永久挂起，循环播放 replay 的 rbSeekTo(0) 后下一轮就没声音。
        // seek 期间不抢跑由下面的「flush 优先处理 + 处理完成前不 pop」保证。
        {
            std::unique_lock<std::mutex> lk(m_decodeMtx);
            m_decodeCv.wait(lk, [this]{
                return !m_running.load() || m_flushReq.load() || m_outputEnabled.load();
            });
        }
        if (!m_running.load()) break;

        // seek 后清空：flush 解码器内部缓存 + PCM 缓冲 + 节流状态。
        // 处理完毕即解除挂起；rbFlush 已把 m_clock 预置为 seek 目标，
        // 因此本轮起所有包都按新时钟裁定，不会用旧值。
        // 关键顺序：先处理 flush 再 pop，保证 restart() 之后、flush 处理前
        // 不会抢跑新位置的包并用旧主时钟裁定 → 快进瞬间错位声。
        if (m_flushReq.exchange(false)) {
            avcodec_flush_buffers(m_codecCtx);
            swr_init(m_swr);
            { std::lock_guard<std::mutex> lk(m_pcmMtx);
              m_pcmW.store(0); m_pcmR.store(0); }
            m_pacer.rbReset();
            m_seekInProgress.store(false);
        }

        m_pacer.rbLogIfNeeded(rbMonotonicMs());

        AVPacket* pkt = m_demuxer->rbAudioQueue().rbPop();
        if (!pkt) {
            if (!m_running.load()) break;
            std::this_thread::sleep_for(std::chrono::milliseconds(2));
            continue;
        }
        // ── 音画同步：由 RBAudioPacer 按主时钟裁定包去向 ────────────
        // 静音期间同样走这段节流，避免解码位置冲到 demux 前端导致取消
        // 静音后「未来」的包被立刻播放而顿声；静音只是不输出 PCM。
        if (m_outputEnabled.load()) {
            double pts = (pkt->pts != AV_NOPTS_VALUE) ? pkt->pts * audioTb
                       : m_clock.load();
            const double spd = m_speed.load();
            bool drop = false;
            // 最多重裁定若干轮：wait_for 超时后必须重新用当前时钟裁定。
            // 仅在「异常大幅领先」（快进/seek 错位包）时才丢弃；正常播放
            // 主时钟阶跃下发、音频 PTS 连续会小幅领先，多轮后直接放行，
            // 既不超时强放未来包、也不连丢包造成钝感。
            for (int round = 0; round < 8 && !drop; ++round) {
                int waitMs = 0;
                RBAudioPacer::RBVerdict v =
                    m_pacer.rbJudge(pts, m_clock.load(), &waitMs, spd);
                if (v == RBAudioPacer::RBVerdict::kProceed) break;
                if (v == RBAudioPacer::RBVerdict::kDrop) { drop = true; break; }
                // 异常大幅领先：seek 错位包，直接丢弃不强放
                if (RBAudioPacer::rbIsSeekLeading(pts, m_clock.load(), spd)) {
                    drop = true;
                    break;
                }
                // 正常小幅领先：条件变量等待主时钟追上，可被暂停 / 静音 /
                // seek 立即唤醒；超时或被唤醒后回到循环重裁定。
                std::unique_lock<std::mutex> lk(m_decodeMtx);
                m_decodeCv.wait_for(lk, std::chrono::milliseconds(waitMs), [this, pts, spd]{
                    return !m_running.load() || !m_outputEnabled.load()
                        || m_flushReq.load()
                        || !RBAudioPacer::rbIsLeading(pts, m_clock.load(), spd);
                });
            }
            if (drop) {
                av_packet_free(&pkt);
                continue;
            }
        }

        int ret = avcodec_send_packet(m_codecCtx, pkt);
        av_packet_free(&pkt);
        if (ret < 0) continue;

        while (m_running.load()) {
            ret = avcodec_receive_frame(m_codecCtx, m_frame);
            if (ret == AVERROR_EOF) {
                // 解码器耗尽：swr 仍可能滞留不足一帧的样本，排空后再退出
                rbDrainSwr(outBuf, kOutChunkSamples);
                break;
            }
            if (ret == AVERROR(EAGAIN) || ret < 0) break;
            int outSamples = swr_convert(m_swr, &outBuf, kOutChunkSamples,
                                         const_cast<const uint8_t**>(m_frame->extended_data),
                                         m_frame->nb_samples);
            if (outSamples > 0) {
                int bytes = outSamples * kOutChannels * av_get_bytes_per_sample(AV_SAMPLE_FMT_S16);
                rbWritePcm(outBuf, bytes);
            }
            av_frame_unref(m_frame);
        }
    }
    if (outBuf) av_freep(&outBuf);
}

} // namespace rb
