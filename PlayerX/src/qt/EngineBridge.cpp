/**
 * EngineBridge.cpp — RBPlayerEngine 的 Qt/QML 包装实现
 */

#include "EngineBridge.h"
#include "../player/rb_player_engine.h"
#include "../player/rb_video_player.h"

#include <QFile>
#include <QDir>
#include <QFileInfo>
#include <QTextStream>
#include <QUrl>
#include <QVariantMap>
#include <algorithm>

namespace rbqt {

EngineBridge::EngineBridge(QObject* parent)
    : QObject(parent)
    , m_engine(std::make_unique<rb::RBPlayerEngine>())
{
    // 音量：有上次记录则恢复上次大小，否则用默认 10%。
    // QSettings 与仓库内其它 Bridge 同款（"PlayerX" 组织 / "EngineBridge" 应用）。
    QSettings s(QStringLiteral("PlayerX"), QStringLiteral("EngineBridge"));
    const QVariant savedVol = s.value(QString::fromLatin1(kAudioVolumeKey));
    if (savedVol.isValid()) {
        bool ok = false;
        double v = savedVol.toDouble(&ok);
        if (ok) m_audioVolume = std::clamp(v, 0.0, 1.0);
    }
    // 默认静音：构造时引擎尚无 player，rbSetAudioMuted 是空循环；
    // 真正生效靠每个新建 player 的内核初始静音（rb_audio_player.cpp）。
    // 这里仍下发一次，保证语义一致且后续路径统一。
    if (m_engine) {
        m_engine->rbSetAudioMuted(m_audioMuted);
        m_engine->rbSetAudioVolume(m_audioVolume);
    }

    // ~60Hz tick：推进主时钟 + 通知所有 provider 重绘
    m_timer.setInterval(16);
    connect(&m_timer, &QTimer::timeout, this, &EngineBridge::onTick);
    m_timer.start();
}

EngineBridge::~EngineBridge() {
    m_timer.stop();
}

rb::RBVideoPlayer* EngineBridge::playerAt(int idx) const {
    if (!m_engine) return nullptr;
    return m_engine->rbAt(idx);
}

std::shared_ptr<rb::RBVideoPlayer> EngineBridge::playerAtShared(int idx) const {
    if (!m_engine) return nullptr;
    return m_engine->rbAtShared(idx);
}

int EngineBridge::fileCount() const {
    return m_engine ? m_engine->rbCount() : 0;
}

QStringList EngineBridge::titles() const {
    QStringList out;
    if (!m_engine) return out;
    int n = m_engine->rbCount();
    for (int i = 0; i < n; ++i) {
        out << QFileInfo(QString::fromStdString(m_engine->rbPathAt(i))).fileName();
    }
    return out;
}

void EngineBridge::setActiveIndex(int v) {
    int maxIdx = std::max(0, fileCount() - 1);
    v = std::clamp(v, 0, maxIdx);
    if (v != m_activeIndex) {
        m_activeIndex = v;
        emit activeIndexChanged();
    }
}

void EngineBridge::setLayoutMode(int v) {
    if (v != m_layoutMode) {
        m_layoutMode = v;
        emit layoutModeChanged();
    }
}

bool EngineBridge::loopEnabled() const {
    return m_engine ? m_engine->rbLoopEnabled() : true;
}

void EngineBridge::setLoopEnabled(bool on) {
    if (!m_engine) return;
    if (m_engine->rbLoopEnabled() == on) return;
    m_engine->rbSetLoopEnabled(on);
    emit loopEnabledChanged();
}

// ─── 音频（最小可用版本）──────────────────────────────────────────
void EngineBridge::setAudioMuted(bool on) {
    if (m_audioMuted == on) return;
    m_audioMuted = on;
    emit audioMutedChanged();
    // 只切输出静音；音频解码仍跟随主时钟（授权不变），取消静音后不滞后。
    if (m_engine) m_engine->rbSetAudioMuted(on);
}

void EngineBridge::setAudioVolume(double v) {
    double nv = std::clamp(v, 0.0, 1.0);
    if (std::abs(nv - m_audioVolume) < 1e-6) return;
    m_audioVolume = nv;
    // 记住用户本次设置的音量，下次启动恢复（默认静音不变）
    QSettings s(QStringLiteral("PlayerX"), QStringLiteral("EngineBridge"));
    s.setValue(QString::fromLatin1(kAudioVolumeKey), nv);
    if (m_engine) m_engine->rbSetAudioVolume(nv);
    emit audioVolumeChanged();
}

bool EngineBridge::audioAvailable() const {
    if (auto sp = playerAtShared(m_activeIndex)) return sp->rbHasAudio();
    return false;
}

// ════════════════════════════════════════════════════════════════════════
// 文件管理
// ════════════════════════════════════════════════════════════════════════

// 静态图片扩展名（与 FsUtils::kImageExts / VideoFrameProvider 对齐）。
// 图片在播放对比中作为独立通道时，用 RBVideoPlayer 仅承载路径元数据，
// 不启动解复用/解码线程；渲染由 VideoFrameProvider 直接 QImage 高质量缩放。
static bool isStaticImagePath(const QString& path) {
    static const QStringList kImageExts = {
        "png", "jpg", "jpeg", "bmp", "webp", "tiff", "tif",
        "gif", "svg", "heic", "heif", "avif"
    };
    return kImageExts.contains(QFileInfo(path).suffix().toLower());
}

bool EngineBridge::openFiles(const QList<QUrl>& urls) {
    fprintf(stderr, "[EB-OPEN] entry: urls.size=%d\n", (int)urls.size());
    std::vector<std::string> files;
    files.reserve(urls.size());
    for (const auto& u : urls) {
        QString p = u.isLocalFile() ? u.toLocalFile() : u.toString();
        if (!p.isEmpty()) files.push_back(p.toStdString());
    }
    bool ok = m_engine->rbOpenFiles(files);
    setActiveIndex(0);

    // 立即触发一次状态广播
    emit fileCountChanged();
    emit filesChanged();
    emit positionChanged();
    emit durationChanged();
    emit playingChanged();
    emit requestRepaint();

    // 暂停态下让首帧立刻可见
    int n = m_engine->rbCount();
    for (int i = 0; i < n; ++i) {
        // ₠️ 用 shared_ptr 保活：汤中 openFiles 本身不会被其它线程调用 closeAll，
        // 但为了统一防御风格，这里同样走 shared_ptr 路径。
        if (auto sp = m_engine->rbAtShared(i)) sp->rbRefreshPausedFrame(200);
    }
    return ok;
}

bool EngineBridge::addFile(const QUrl& url) {
    QString p = url.isLocalFile() ? url.toLocalFile() : url.toString();
    if (p.isEmpty()) return false;
    int idx = m_engine->rbAddFile(p.toStdString());
    if (idx < 0) return false;

    emit fileCountChanged();
    emit filesChanged();
    emit requestRepaint();
    if (auto sp = m_engine->rbAtShared(idx)) sp->rbRefreshPausedFrame(200);
    return true;
}

bool EngineBridge::replaceAt(int idx, const QUrl& url) {
    fprintf(stderr, "[EB-REPLACEAT] entry: idx=%d\n", idx);
    QString p = url.isLocalFile() ? url.toLocalFile() : url.toString();
    if (p.isEmpty()) return false;
    if (!m_engine->rbReplaceAt(idx, p.toStdString())) return false;

    // 索引数量不变，但文件名/时长/位置都变了 → 通知 QML 刷新文件名条与悬浮控制条。
    emit filesChanged();
    emit positionChanged();
    emit durationChanged();
    emit playingChanged();
    emit requestRepaint();
    // 暂停态下让首帧立刻可见，避免画面残留为旧帧
    if (auto sp = m_engine->rbAtShared(idx)) sp->rbRefreshPausedFrame(200);
    return true;
}

void EngineBridge::closeAt(int idx) {
    int n = fileCount();
    if (idx < 0 || idx >= n) return;
    m_engine->rbCloseAt(idx);
    if (m_activeIndex >= fileCount()) {
        setActiveIndex(std::max(0, fileCount() - 1));
    }
    emit fileCountChanged();
    emit filesChanged();
    emit positionChanged();
    emit durationChanged();
    emit playingChanged();
    emit requestRepaint();
}

void EngineBridge::closeAll() {
    fprintf(stderr, "[EB-CLOSEALL] entry\n");
    m_engine->rbCloseAll();
    setActiveIndex(0);
    emit fileCountChanged();
    emit filesChanged();
    emit positionChanged();
    emit durationChanged();
    emit playingChanged();
    emit requestRepaint();
}

// ════════════════════════════════════════════════════════════════════════
// 全局控制
// ════════════════════════════════════════════════════════════════════════

void EngineBridge::play()        {
    if (!m_engine) return;
    m_engine->rbPlay();
    // rbPlay 内部检测到全部 Ended 时会自动把主时钟锚点复位到 0；这里立刻
    // 同步 m_lastPosition 并广播 position/playing，让 QML 顶部进度条 + 单路
    // cellSlider 立刻从末尾回退到 0，否则要等 onTick 才能感知到。
    double pos = m_engine->rbPosition();
    if (std::abs(pos - m_lastPosition) > 1e-6) m_lastPosition = pos;
    emit positionChanged();
    emit playingChanged();
    emit requestRepaint();
}
void EngineBridge::pause()       {
    if (!m_engine) return;
    m_engine->rbPause();
    emit playingChanged();
    emit requestRepaint();
}
void EngineBridge::togglePause() {
    if (!m_engine) return;
    m_engine->rbTogglePause();
    // 末尾态点击 ▶ 时引擎走 replay 分支，主时钟锚点被复位到 0，立刻广播
    // position/playing 让 QML 进度条从末尾回退到 0；非末尾态广播也无副作用。
    double pos = m_engine->rbPosition();
    if (std::abs(pos - m_lastPosition) > 1e-6) m_lastPosition = pos;
    emit positionChanged();
    emit playingChanged();
    emit requestRepaint();
}

// seek/stepFrame 之后必须立刻同步 m_lastPosition 并 emit positionChanged，
// 否则：① 暂停态下 onTick 里主时钟不推进，rbPosition() 与 m_lastPosition 差值
// 检测不到变化，顶部进度条/时间标签完全不动；② 即便能检测到，也要等到下一次
// 16ms tick 才更新，存在视觉滞后。这里同步刷新即可与单路滑块一致地立刻贴到新位置。
void EngineBridge::seek(double s){
    if (!m_engine) return;
    m_engine->rbSeek(s);
    double pos = m_engine->rbPosition();
    if (std::abs(pos - m_lastPosition) > 1e-6) {
        m_lastPosition = pos;
        emit positionChanged();
    } else {
        // 即便引擎层报告位置未变（个别极端边界），也强制让 QML 端重新求值，
        // 单路 cellSlider 绑定 positionAt(idx)，依赖 positionChanged 触发重算。
        emit positionChanged();
    }
    emit requestRepaint();
}
void EngineBridge::seekRelative(double delta) {
    if (!m_engine) return;
    m_engine->rbSeekRelative(delta);
    // 与 seek() 一致：立刻同步 m_lastPosition 并广播 positionChanged，
    // 让顶部进度条 + 单路 cellSlider（绑定 positionAt(idx)）立刻贴到新位置。
    double pos = m_engine->rbPosition();
    if (std::abs(pos - m_lastPosition) > 1e-6) m_lastPosition = pos;
    emit positionChanged();
    emit requestRepaint();
}
void EngineBridge::stepFrame(int n) {
    if (!m_engine) return;
    m_engine->rbStepFrame(n);
    double pos = m_engine->rbPosition();
    m_lastPosition = pos;
    // 帧步进后全局一定是暂停态，需要同步状态让 QML 播放按钮
    // 图标切回 ▶（togglePause 之外的路径不会自动 emit playingChanged）。
    bool pl = m_engine->rbIsPlaying();
    if (pl != m_lastPlaying) {
        m_lastPlaying = pl;
        emit playingChanged();
    }
    emit positionChanged();
    emit requestRepaint();
}

// 倍速控制
void EngineBridge::adjustSpeed(int delta) {
    if (!m_engine) return;
    m_engine->rbAdjustSpeedLevel(delta);
    double s = m_engine->rbSpeed();
    if (std::abs(s - m_lastSpeed) > 1e-9) {
        m_lastSpeed = s;
        emit speedChanged();
    }
}
void EngineBridge::resetSpeed() {
    if (!m_engine) return;
    m_engine->rbResetSpeed();
    double s = m_engine->rbSpeed();
    if (std::abs(s - m_lastSpeed) > 1e-9) {
        m_lastSpeed = s;
        emit speedChanged();
    }
}

void EngineBridge::setSpeed(double speed) {
    if (!m_engine) return;
    // 保护性裁剪：与引擎内部级别范围 ±42 级近似对齐（1/128 ~ 128）。
    if (!(speed > 0.0)) return;
    if (speed < 1.0/128.0) speed = 1.0/128.0;
    if (speed > 128.0)    speed = 128.0;
    m_engine->rbSetSpeed(speed);
    double s = m_engine->rbSpeed();
    if (std::abs(s - m_lastSpeed) > 1e-9) {
        m_lastSpeed = s;
        emit speedChanged();
    }
}

// ═════════════════════════════════════════════════════════════════════
// 全局视图变换（缩放 / 平移）
// 存在 EngineBridge 中一份，所有 cell / 滑动对比视图同步读同一组状态。
// 画质策略：zoom == 1 且 pan == 0 时走原有快路径，按位不动；
// 只要任一项偏移，才走 srcRect→dstRect 采样路径（详 VideoFrameProvider::paint）。
// ═════════════════════════════════════════════════════════════════════
void EngineBridge::rbClampViewPan() {
    // pan 可活动范围：zoom 越大，允许越大的 |pan|，以保证画面不被拖出完全可见范围。
    // zoom > 1：srcW = areaW/zoom，src 中心偏移 pan*areaW 后需保证 src 区间仍在 [0,areaW] 内
    //   → maxPan = (1 - 1/zoom) / 2。
    // zoom == 1：画面铺满，pan 偏移会露出黑边；允许最大 ±0.5（即画面完全移出一侧），
    //   实际使用中用户只会小幅拖拽，不会拖到极端位置。
    // zoom < 1（理论上不会出现，kZoomMin>=1）：强制归零。
    double maxPan;
    if (m_viewZoom >= 1.0 - 1e-9) {
        maxPan = (m_viewZoom > 1.0 + 1e-9)
                 ? (1.0 - 1.0 / m_viewZoom) * 0.5
                 : 0.5;  // zoom==1 时允许最大半屏偏移
    } else {
        m_viewPanX = 0.0;
        m_viewPanY = 0.0;
        return;
    }
    if (m_viewPanX >  maxPan) m_viewPanX =  maxPan;
    if (m_viewPanX < -maxPan) m_viewPanX = -maxPan;
    if (m_viewPanY >  maxPan) m_viewPanY =  maxPan;
    if (m_viewPanY < -maxPan) m_viewPanY = -maxPan;
}

void EngineBridge::zoomBy(double factor, double anchorNX, double anchorNY) {
    if (!(factor > 0.0)) return;
    const double oldZoom = m_viewZoom;
    double newZoom = oldZoom * factor;
    if (newZoom < kZoomMin) newZoom = kZoomMin;
    if (newZoom > kZoomMax) newZoom = kZoomMax;
    if (std::abs(newZoom - oldZoom) < 1e-9 &&
        std::abs(m_viewPanX) < 1e-9 && std::abs(m_viewPanY) < 1e-9) {
        return;
    }
    // 以 anchor 为中心缩放：保持 anchor 在屏幕上对应的"视频内容点"不动。
    // 在归一化坐标下：
    //   src_old(anchor) = (anchor - 0.5)/oldZoom + 0.5 + panOld
    //   src_new(anchor) = (anchor - 0.5)/newZoom + 0.5 + panNew
    //   令 src_new == src_old → panNew = panOld + (anchor - 0.5)*(1/oldZoom - 1/newZoom)
    const double ax = (anchorNX - 0.5);
    const double ay = (anchorNY - 0.5);
    m_viewPanX += ax * (1.0/oldZoom - 1.0/newZoom);
    m_viewPanY += ay * (1.0/oldZoom - 1.0/newZoom);
    m_viewZoom  = newZoom;
    rbClampViewPan();
    emit viewTransformChanged();
    emit requestRepaint();
}

void EngineBridge::zoomTo(double absZoom, double anchorNX, double anchorNY) {
    if (!(absZoom > 0.0)) return;
    if (m_viewZoom <= 0.0) return;
    zoomBy(absZoom / m_viewZoom, anchorNX, anchorNY);
}

void EngineBridge::panBy(double dxN, double dyN) {
    // zoom==1 时也允许平移（画面会偏移露出黑边，用于多路对比时同步移动视角）。
    // 画面跟随鼠标方向：鼠标向右拖，dxN > 0 → 看到的内容向左移动一个鼠标偏移量，
    // 即 src 区间在归一化坐标上向左偏移 → pan -= d / zoom。
    const double zoomFactor = (m_viewZoom > 1.0 + 1e-9) ? m_viewZoom : 1.0;
    m_viewPanX -= dxN / zoomFactor;
    m_viewPanY -= dyN / zoomFactor;
    rbClampViewPan();
    emit viewTransformChanged();
    emit requestRepaint();
}

void EngineBridge::resetViewTransform() {
    if (std::abs(m_viewZoom - 1.0) < 1e-9 &&
        std::abs(m_viewPanX) < 1e-9 &&
        std::abs(m_viewPanY) < 1e-9) {
        return;
    }
    m_viewZoom = 1.0;
    m_viewPanX = 0.0;
    m_viewPanY = 0.0;
    emit viewTransformChanged();
    emit requestRepaint();
}

// 单路
void EngineBridge::togglePauseAt(int idx) {
    if (!m_engine) return;
    m_engine->rbTogglePauseAt(idx);
    // 单路播放状态变化后必须立刻广播：
    // QML 端单路按钮文本 `cell._playing() ? "⏸" : "▶"` 依赖
    // `function _playing(){ Engine.playing; return Engine.playingAt(idx) }`，
    // 它只在 playingChanged 触发时重算。若不 emit，图标不会随单路状态切换。
    // （全局 m_playing 在多路场景下未必变化，所以 onTick 的差异检测不一定触发。）
    emit playingChanged();
    // 末尾点击 ▶ 时单路会自动 replay（rbVideoPlayer 内部 seek 回 0），该路时间
    // 从 duration 突变到 0，cellSlider 绑定 Engine.positionAt(idx) 需要
    // positionChanged 触发重算，否则该路单路进度条仍卡在末尾。
    emit positionChanged();
    emit requestRepaint();
}
void EngineBridge::seekAt(int idx, double s) {
    if (!m_engine) return;
    m_engine->rbSeekAt(idx, s);
    // 单路 seek 也可能让全局 rbPosition()（多路下通常是 active/主路）变化；
    // 即便不变，也要 emit positionChanged 触发 QML 端 positionAt(idx) 重算，
    // 这样该路的 cellSlider/time 标签能立即贴到新位置（暂停态尤其重要）。
    double pos = m_engine->rbPosition();
    if (std::abs(pos - m_lastPosition) > 1e-6) m_lastPosition = pos;
    emit positionChanged();
    emit requestRepaint();
}
void EngineBridge::stepFrameAt(int idx, int n) {
    if (!m_engine) return;
    m_engine->rbStepFrameAt(idx, n);
    double pos = m_engine->rbPosition();
    if (std::abs(pos - m_lastPosition) > 1e-6) m_lastPosition = pos;
    emit positionChanged();
    // 单路帧步进会让该路进入暂停态，但 togglePause 之外的路径不会自动
    // emit playingChanged——QML 里 cellPlayBtn.text = cell._playing() ? "⏸" : "▶"
    // 依赖 playingChanged 重算，不 emit 会导致按一下 > / < 后图标仍是 ⏸。
    emit playingChanged();
    emit requestRepaint();
}

// 工具
QString EngineBridge::fileNameAt(int idx) const {
    if (!m_engine) return {};
    if (idx < 0 || idx >= m_engine->rbCount()) return {};
    return QFileInfo(QString::fromStdString(m_engine->rbPathAt(idx))).fileName();
}
QString EngineBridge::filePathAt(int idx) const {
    if (!m_engine) return {};
    if (idx < 0 || idx >= m_engine->rbCount()) return {};
    return QString::fromStdString(m_engine->rbPathAt(idx));
}
double EngineBridge::positionAt(int idx) const {
    if (auto sp = playerAtShared(idx)) return sp->rbCurrentTime();
    return 0.0;
}
double EngineBridge::durationAt(int idx) const {
    if (auto sp = playerAtShared(idx)) return sp->rbDuration();
    return 0.0;
}
bool EngineBridge::playingAt(int idx) const {
    if (auto sp = playerAtShared(idx)) return sp->rbIsPlaying();
    return false;
}

// 全局单帧时长：直接复用引擎侧的"多路最小值"实现（同一口径与 rbStepFrame 对齐）。
// 之所以选最小值而非当前 activeIndex 那一路：多路对比时任意一路先到末帧就应该
// 视为"到达末帧"，与全局帧步进的推进上限一致，防止 QML 按钮和实际帧步进语义脱节。
double EngineBridge::frameDuration() const {
    if (!m_engine) return 0.0;
    return m_engine->rbFrameDuration();
}

double EngineBridge::frameDurationAt(int idx) const {
    if (auto sp = playerAtShared(idx)) return sp->rbFrameDuration();
    return 0.0;
}

QVariantMap EngineBridge::videoInfoAt(int idx) const {
    QVariantMap info;
    auto sp = playerAtShared(idx);
    rb::RBVideoPlayer* p = sp.get();
    if (!p) return info;
    info["codec"]      = QString::fromStdString(p->rbCodecName());
    info["codecTag"]   = QString::fromStdString(p->rbCodecTag());
    info["decoder"]    = QString::fromStdString(p->rbDecoderName());
    info["width"]      = p->rbWidth();
    info["height"]     = p->rbHeight();
    info["fps"]        = p->rbFps();
    info["frameNum"]   = static_cast<qlonglong>(p->rbCurrentFrameNum());
    info["frameType"]  = QString(QChar(p->rbCurrentFrameType()));
    info["pts"]        = p->rbCurrentTime();
    info["pixFmt"]     = QString::fromStdString(p->rbPixelFormatName());
    info["colorSpace"] = QString::fromStdString(p->rbColorSpaceName());
    info["colorRange"] = QString::fromStdString(p->rbColorRangeName());
    info["hwAccel"]    = p->rbHwAccelActive();
    return info;
}

QVariantMap EngineBridge::audioInfoAt(int idx) const {
    QVariantMap info;
    if (auto sp = playerAtShared(idx)) {
        rb::RBVideoPlayer* p = sp.get();
        info["hasAudio"]   = p->rbHasAudio();
        info["codec"]      = QString::fromStdString(p->rbAudioCodecName());
        info["sampleRate"] = p->rbAudioSampleRate();
        info["channels"]   = p->rbAudioChannels();
    } else {
        info["hasAudio"]   = false;
        info["codec"]      = QString();
        info["sampleRate"] = 0;
        info["channels"]   = 0;
    }
    return info;
}

// ════════════════════════════════════════════════════════════════════════
// Tick
// ════════════════════════════════════════════════════════════════════════

void EngineBridge::onTick() {
    if (!m_engine) return;
    m_engine->rbTick();

    // 状态变更广播
    int    cnt = m_engine->rbCount();
    bool   pl  = m_engine->rbIsPlaying();
    double pos = m_engine->rbPosition();
    double dur = m_engine->rbDuration();

    // ── 音频授权：只放"激活路 + 播放中"的那一路 ──────────────────────
    // 静音不在这里断开授权：静音期间音频解码仍需跟随主时钟（只关输出），
    // 否则取消静音后会滞后一大截。用本地静态缓存避免每帧重复下发。
    {
        static int s_lastAudioIdx = -2;   // -2 表示尚未计算过
        int want = (pl && audioAvailable()) ? m_activeIndex : -1;
        if (want != s_lastAudioIdx) {
            s_lastAudioIdx = want;
            m_engine->rbSetAudioActiveIndex(want);
        }
    }
    // 每帧把视频主时钟下发给音频解码线程，音频按 packet PTS 做节流/丢弃，
    // 使音画偏差稳定在百毫秒量级（不引入任何阻塞视频的重计算）。
    if (pl) m_engine->rbSetAudioClock(pos);

    if (cnt != m_lastFileCount) {
        m_lastFileCount = cnt;
        // 新建的 player 在 rbInit 里用的是内核默认静音/音量，这里补下发
        // Bridge 当前状态（含 QSettings 恢复的上次音量），覆盖所有文件管理
        // 入口（openFiles / addFile / replaceAt），保证默认值一致。
        if (cnt > 0 && m_engine) {
            m_engine->rbSetAudioMuted(m_audioMuted);
            m_engine->rbSetAudioVolume(m_audioVolume);
        }
        emit fileCountChanged();
        emit filesChanged();
    }
    if (pl != m_lastPlaying) {
        m_lastPlaying = pl;
        emit playingChanged();
    }

    // ── 任一路在独立播放（不走主时钟）也算播放中 ────────────────────────
    // 单路 ▶（rbTogglePauseAt）会让该路 enableMasterClock(false) 并独立播放，
    // 此时全局 m_playing 仍为 false，rbPosition() 返回固定 m_pausedPts，
    // 下面 |pos - m_lastPosition| 检测永远不过阈值 → positionChanged 永不
    // 触发 → 顶部进度条 + 单路 cellSlider（依赖 positionAt(idx) 重算）全部
    // 僵死。这里改为：只要有任一路实际在播放，就每帧强制 emit 让 QML 重算
    // 各 cell._pos() / Engine.position。
    bool anyPlaying = pl;
    if (!anyPlaying) {
        for (int i = 0; i < cnt; ++i) {
            // ₠️ use-after-free 防御：onTick 与 closeAll 主线程同源，本不会并发，
            // 但为了统一风格且跳过任何未来可能引入的异步销毁，走 shared_ptr。
            if (auto sp = m_engine->rbAtShared(i)) {
                if (sp->rbIsPlaying()) { anyPlaying = true; break; }
            }
        }
    }

    // 检测"任一路播放"状态的下降沿：单路独立播放走到末尾时，全局 m_playing
    // 始终为 false（pl != m_lastPlaying 不成立，不会 emit），但单路按钮的
    // cell._playing() 求值依赖 playingChanged 信号触发重算。这里在 anyPlaying
    // 由 true → false 时主动 emit 一次，让单路 ▶/⏸ 图标立刻刷新到末尾态。
    if (m_lastAnyPlaying && !anyPlaying) {
        emit playingChanged();
    }
    m_lastAnyPlaying = anyPlaying;

    // position 每帧广播给 QML（让进度条丝滑）
    bool needPosEmit = std::abs(pos - m_lastPosition) > 1e-3;
    if (needPosEmit) m_lastPosition = pos;
    // 单路独立播放场景：rbPosition() 不变，但 positionAt(idx) 在变。
    // 强制 emit 触发 QML 端 positionAt(idx) 重新求值。
    if (needPosEmit || anyPlaying) {
        emit positionChanged();
    }

    if (std::abs(dur - m_lastDuration) > 1e-3) {
        m_lastDuration = dur;
        emit durationChanged();
    }

    // 倍速同步（外部可能因 rbOpenFiles 复位为 1.0）
    double sp = m_engine->rbSpeed();
    if (std::abs(sp - m_lastSpeed) > 1e-9) {
        m_lastSpeed = sp;
        emit speedChanged();
    }

    // 通知 VideoFrameProvider 重绘
    emit requestRepaint();
}

bool EngineBridge::writeTextFile(const QString& path, const QString& content)
{
    QFile f(path);
    // 确保父目录存在
    QFileInfo fi(path);
    QDir().mkpath(fi.absolutePath());
    if (!f.open(QIODevice::WriteOnly | QIODevice::Text | QIODevice::Truncate))
        return false;
    QTextStream out(&f);
    out.setEncoding(QStringConverter::Utf8);
    out << content;
    return true;
}

} // namespace rbqt

