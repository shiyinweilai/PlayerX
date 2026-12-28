#include "MediaEditAudio.h"

#include <QAudioDevice>
#include <QAudioSink>
#include <QMediaDevices>
#include <QIODevice>
#include <QDebug>
#include <algorithm>

namespace {
// 开播前先攒够的声音时长（秒）：给解码留出余量，避免开头断断续续
constexpr qreal kPrebufferSeconds = 0.30;
// 缓存上限（秒）：超过说明解码已经领先很多（正常播放时约为 0.5 秒），
// 此时丢掉最早的部分，保证声音不落后于画面。阈值要留足余量：
// 设备自身的缓冲约占 0.37 秒，阈值太小会在数据一次到达较多时误丢声音。
constexpr qreal kMaxBufferedSeconds = 2.0;
}

MediaEditAudio::MediaEditAudio(QObject* parent) : QObject(parent)
{
    m_timer.setTimerType(Qt::PreciseTimer);
    m_timer.setInterval(20);
    connect(&m_timer, &QTimer::timeout, this, &MediaEditAudio::pump);
}

MediaEditAudio::~MediaEditAudio()
{
    stop();
}

void MediaEditAudio::start()
{
    stop();
    // 输出格式与播放内核一致：44100Hz / 双声道 / 16 位
    QAudioFormat fmt;
    fmt.setSampleRate(kSampleRate);
    fmt.setChannelCount(kChannels);
    fmt.setSampleFormat(QAudioFormat::Int16);
    QAudioDevice dev = QMediaDevices::defaultAudioOutput();
    if (dev.isNull()) return;                    // 没有声音设备：保持静默，不影响画面
    m_sink = new QAudioSink(dev, fmt, this);
    m_sink->setBufferSize(64 * 1024);
    m_active = true;
    m_started = false;
    m_ended = false;
    m_playedBytes = 0;
    applyVolume();
}

void MediaEditAudio::stop()
{
    m_timer.stop();
    m_active = false;
    m_started = false;
    m_ended = false;
    m_buffer.clear();
    // 彻底停掉并释放设备，下次播放时重新打开。
    // 不能只挂起：处于挂起状态的设备再次启动后写不进数据，表现为「暂停后再播放没有声音」。
    if (m_sink) {
        m_sink->stop();
        delete m_sink;
        m_sink = nullptr;
        m_io = nullptr;
    }
}

void MediaEditAudio::append(const QByteArray& data)
{
    if (!m_active || data.isEmpty()) return;
    m_buffer += data;
    if (!m_timer.isActive()) m_timer.start();
}

void MediaEditAudio::setEnded()
{
    m_ended = true;
    if (m_active && !m_timer.isActive()) m_timer.start();
}

void MediaEditAudio::setVolume(qreal volume)
{
    m_volume = std::clamp(volume, qreal(0.0), qreal(1.5));
    applyVolume();
}

void MediaEditAudio::setMuted(bool muted)
{
    m_muted = muted;
    applyVolume();
}

qreal MediaEditAudio::bufferedSeconds() const
{
    return qreal(m_buffer.size()) / (kSampleRate * kFrameBytes);
}

void MediaEditAudio::applyVolume()
{
    if (!m_sink) return;
    const qreal v = (m_muted || !m_active) ? 0.0 : std::min(m_volume, qreal(1.0));
    m_sink->setVolume(v);
}

void MediaEditAudio::pump()
{
    if (!m_active || !m_sink) return;

    // 解码领先太多：丢掉最早的部分，让声音跟上画面
    const int maxBytes = int(kMaxBufferedSeconds * kSampleRate * kFrameBytes);
    if (m_started && m_buffer.size() > maxBytes) {
        qWarning() << "[MediaEdit] 预览声音：缓存过多，丢弃" << (m_buffer.size() - maxBytes) / 176400.0 << "秒";
        m_buffer.remove(0, m_buffer.size() - maxBytes);
    }

    // 攒够一小段再开播，避免开头断断续续（数据已全部送到时不再等）
    if (!m_started) {
        if (!m_ended && bufferedSeconds() < kPrebufferSeconds) return;
        m_started = true;
        m_io = m_sink->start();
        if (!m_io) { m_active = false; m_timer.stop(); return; }
        applyVolume();
    }

    if (!m_io) return;
    const int freeBytes = (int(m_sink->bytesFree()) / kFrameBytes) * kFrameBytes;
    if (freeBytes <= 0) return;
    const int n = std::min(freeBytes, int(m_buffer.size()) / kFrameBytes * kFrameBytes);
    if (n > 0) {
        const qint64 wrote = m_io->write(m_buffer.constData(), n);
        if (wrote > 0) { m_buffer.remove(0, int(wrote)); m_playedBytes += wrote; }
    }
}
