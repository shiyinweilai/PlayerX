#pragma once
/**
 * MediaEditAudio.h — 剪辑预览的声音输出
 *
 * 把视频工具解出来的声音（44100Hz / 双声道 / 16 位）按正常速度播放。
 * 数据从标准输入源源不断地送来，这里只负责「来了多少、按多快的节奏播出去」：
 *   · 启动后先攒一小段（约 0.3 秒）再开始播放，给解码留出余量，避免开头卡顿；
 *   · 缓存里的声音多于约 1 秒时丢弃最早的部分，保证声音不落后于画面；
 *   · 暂停时清空缓存并停止输出；音量与静音可以随时修改。
 *
 * 与播放内核的 RBAudioPlayer 分开：那一套与码流解封装、解码线程绑定，
 * 这里只需要一个简单的「先进先出 + 定时喂给声卡」的输出。
 */

#include <QAudioFormat>
#include <QByteArray>
#include <QObject>
#include <QTimer>

class QAudioSink;
class QIODevice;

class MediaEditAudio : public QObject {
    Q_OBJECT
public:
    explicit MediaEditAudio(QObject* parent = nullptr);
    ~MediaEditAudio() override;

    // 开始播放。已有内容会先清空。
    void start();
    // 停止播放并清空缓存
    void stop();
    // 是否正在播放
    bool isActive() const { return m_active; }

    // 追加声音数据（交错的双声道 16 位，采样率 44100）
    void append(const QByteArray& data);
    // 通知：这个片段的声音已经全部送到了（之后不会再有数据）
    void setEnded();
    // 音量 0.0 ~ 1.5；静音时不出声
    void setVolume(qreal volume);
    void setMuted(bool muted);

    // 当前缓存里还有多少秒声音没播
    qreal bufferedSeconds() const;
    // 已经交给声卡的声音时长（秒）
    qreal playedSeconds() const { return m_playedBytes / qreal(kSampleRate * kFrameBytes); }

private:
    void pump();
    void applyVolume();

    QAudioSink* m_sink = nullptr;
    QIODevice*  m_io = nullptr;
    QTimer      m_timer;
    QByteArray  m_buffer;
    bool        m_active = false;
    bool        m_started = false;     // 是否已经开始向声卡写数据
    bool        m_ended = false;       // 数据是否已经全部送到
    qreal       m_volume = 1.0;
    bool        m_muted = false;
    qint64      m_playedBytes = 0;      // 累计写给声卡的数据量

    static constexpr int kSampleRate = 44100;
    static constexpr int kChannels   = 2;
    // 一帧（左右声道各一个采样）的字节数：写入声卡的数据必须是它的整数倍
    static constexpr int kFrameBytes = kChannels * 2;
};
