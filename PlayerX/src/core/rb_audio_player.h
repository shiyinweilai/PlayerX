#pragma once
/**
 * rb_audio_player.h — 单路音频播放器（最小可用版本）
 *
 * 职责：从 RBDemuxer 的音频包队列取包 → FFmpeg 解码 → swr 重采样为
 *       QAudioSink 支持的交错 S16 → 写入环形缓冲 → 由 QAudioSink 输出。
 *
 * 设计要点：
 *   · 与视频解码完全解耦，独立线程解码音频包，保证 demuxer 不因音频队列
 *     满而阻塞（rb_demuxer.cpp 注释里的历史隐患由本类消除）；
 *   · 只放"当前启用"的那一路：多路对比时默认只放激活路，避免 9 路混音；
 *     由 EngineBridge 在 rbSetAudioEnabled 层控制；
 *   · 暂停/静音时不再向 QAudioSink 写数据（输出静音），恢复播放时从当前
 *     包队列位置自然续上，不做复杂 A/V 同步（先简单支持）；
 *   · 输出格式固定 44100Hz / stereo / S16，靠 swr 统一重采样，兼容
 *     HE-AACv2（解码常输出 2 倍采样率）等常见音轨。
 */

#include <string>
#include <atomic>
#include <thread>
#include <mutex>
#include <condition_variable>
#include <vector>
#include <cstdint>

#include <QObject>
#include <QAudioFormat>

class QAudioSink;
class QIODevice;

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/samplefmt.h>
#include <libswresample/swresample.h>
}

namespace rb {

class RBDemuxer;

class RBAudioPlayer : public QObject {
    Q_OBJECT
public:
    explicit RBAudioPlayer(QObject* parent = nullptr);
    ~RBAudioPlayer() override;

    // 用 demuxer 的音频流参数初始化解码器与输出设备；无音频流返回 false。
    bool rbInit(RBDemuxer* demuxer);
    void rbClose();

    // 是否启用解码跟随（由引擎按"播放中 + 激活路"设置）。
    // 关闭时解码线程挂起、不消耗音频包（暂停时保持位置）；恢复后自然对齐。
    void rbSetOutputEnabled(bool on);
    bool rbOutputEnabled() const { return m_outputEnabled.load(); }
    // 静音：只关闭输出，解码仍跟随主时钟（避免取消静音后音频滞后一大截）。
    void rbSetMuted(bool on);
    // 每帧下发视频主时钟（秒），音频按此做 PTS 节流，实现音画同步。
    void rbSetAudioClock(double t) { m_clock.store(t); }
    // seek 后请求清空解码器缓冲与 PCM 缓冲（由解码线程异步执行，不跨线程动 codecCtx）。
    void rbFlush() { m_flushReq.store(true); }

    // 音量 0.0~1.0（QAudioSink 内部线性音量）
    void rbSetVolume(qreal v);
    qreal rbVolume() const;

    // 信息面板用
    bool        rbHasAudio()   const { return m_hasAudio; }
    std::string rbCodecName()  const { return m_codecName; }
    int         rbSampleRate() const { return m_srcSampleRate; }
    int         rbChannels()   const { return m_srcChannels; }

private:
    void decodeLoop();
    void writePcm(const uint8_t* data, int bytes);
    void applyVolume();
    void clearPcm();

    RBDemuxer*              m_demuxer{nullptr};
    AVCodecContext*         m_codecCtx{nullptr};
    SwrContext*             m_swr{nullptr};
    AVFrame*                m_frame{nullptr};

    QAudioSink*             m_sink{nullptr};
    QIODevice*              m_io{nullptr};

    // 重采样后的 PCM 环形缓冲（解码线程写，音频回调线程读）
    std::vector<uint8_t>    m_pcmBuf;
    std::atomic<int>        m_pcmW{0};
    std::atomic<int>        m_pcmR{0};
    std::mutex              m_pcmMtx;

    std::thread             m_decodeThread;
    std::atomic<bool>       m_running{false};
    std::atomic<bool>       m_outputEnabled{false};
    std::atomic<bool>       m_muted{false};
    std::atomic<bool>       m_flushReq{false};
    std::atomic<double>     m_clock{0.0};   // 视频主时钟（秒）
    std::atomic<double>     m_userVolume{1.0}; // 用户音量 0~1（静音时设备音量置 0）
    std::condition_variable m_decodeCv;
    std::mutex              m_decodeMtx;

    bool                    m_hasAudio{false};
    std::string             m_codecName;
    int                     m_srcSampleRate{0};
    int                     m_srcChannels{0};

    // 输出格式固定
    static constexpr int    kOutSampleRate = 44100;
    static constexpr int    kOutChannels   = 2;
};

} // namespace rb
