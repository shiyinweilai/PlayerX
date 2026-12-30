#include "MediaEditBridge.h"
#include "MediaEditAudio.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QHash>
#include <QProcess>
#include <QSettings>
#include <QStandardPaths>
#include <algorithm>

namespace {

// 预览播放的抽帧节奏：每秒 15 帧足够看清剪辑效果，解码负担也小
const int    kPreviewFps      = 15;
const int    kPreviewInterval = 1000 / kPreviewFps;
// 预览最多缓存的帧数。取帧进程按正常播放速度出帧（见 startPreview 里的读取速度参数），
// 所以缓存平时不会满；片段速度大于 1 倍时进程出帧比预览节奏快，多出的帧被丢弃，
// 正好得到加快后的画面。注意不能让进程全速解码再「满了就丢」：解码每秒几百帧，
// 绝大多数帧都会被跳过，视频几秒钟就播完。
const int    kPreviewQueueMax = 40;

// 视频文件的扩展名（小写）
bool isVideoExt(const QString& suffix)
{
    static const QStringList exts = {
        "mp4", "mov", "mkv", "avi", "webm", "m4v", "ts", "mts", "m2ts",
        "flv", "wmv", "3gp", "mpg", "mpeg", "vob", "ogv"
    };
    return exts.contains(suffix.toLower());
}

// "30000/1001" 或 "30" 形式的帧率字串转成数值
double parseRate(const QString& text)
{
    const QStringList parts = text.split('/');
    const double a = parts.value(0).toDouble();
    if (parts.size() < 2) return a;
    const double b = parts.value(1).toDouble();
    return b != 0.0 ? a / b : 0.0;
}

// ── 视频工具的能力查询（结果缓存，每种能力只查一次）───────────────────────
// 随包分发的视频工具在各平台的编译选项不同：Windows 版没有带压缩库 zlib，
// 因此没有 PNG 编解码器，也没有 libx264；macOS 版两者都有。
// 用到某个编码器 / 解码器之前先查一次，再决定用什么格式，不按平台写死。
// list 取 "encoders"（编码器）或 "decoders"（解码器）。
bool toolSupports(const QString& ffmpeg, const char* list, const char* name)
{
    static QHash<QString, bool> cache;     // 只在主线程调用
    const QString key = QStringLiteral("%1|%2").arg(QString::fromLatin1(list), QString::fromLatin1(name));
    const auto it = cache.constFind(key);
    if (it != cache.constEnd()) return it.value();

    bool ok = false;
    QProcess p;
    // 参数名前面要带横杠（-encoders / -decoders）。漏掉时视频工具会把它当成
    // 输入文件名，启动后立刻报错退出，检测结果被误判为「不支持」。
    p.start(ffmpeg, { QStringLiteral("-hide_banner"),
                      QLatin1Char('-') + QString::fromLatin1(list) });
    if (p.waitForFinished(5000)) {
        // 每行形如 " V....D libx264  libx264 H.264 ..."：第一段是能力标志，第二段是名称
        const QList<QByteArray> lines = p.readAllStandardOutput().split('\n');
        for (const QByteArray& line : lines) {
            const QList<QByteArray> fields = line.simplified().split(' ');
            if (fields.size() >= 2 && fields.at(1) == QByteArray(name)) { ok = true; break; }
        }
    } else {
        qWarning() << "[MediaEdit] 查询视频工具能力失败：" << list << name << p.errorString();
    }
    cache.insert(key, ok);
    qDebug() << "[MediaEdit] 视频工具能力" << list << name << ok;
    return ok;
}

// 让视频工具把一帧画面写到标准输出的参数。
// 输出 BMP 而不是 PNG：BMP 编码器不依赖压缩库，各平台的视频工具都自带
//（Windows 版没有 PNG 编码器，要求输出 PNG 会直接失败，缩略图和预览画面全黑）。
// BMP 不做压缩，画质与 PNG 相同，而且省掉了 PNG 的压缩开销。
void appendStillFrameOutput(QStringList& args)
{
    args << QStringLiteral("-f") << QStringLiteral("image2pipe")
         << QStringLiteral("-vcodec") << QStringLiteral("bmp") << QStringLiteral("-");
}

} // namespace

MediaEditBridge::MediaEditBridge(QObject* parent) : QObject(parent)
{
    m_previewClock.setTimerType(Qt::PreciseTimer);
    connect(&m_previewClock, &QTimer::timeout, this, &MediaEditBridge::onPreviewClock);
}

// ── 工具定位 ────────────────────────────────────────────────────────────
// 与应用内已有的导出功能一致：优先用随应用分发的工具，其次环境变量，最后 PATH。
QString MediaEditBridge::bundledToolDir()
{
#ifdef Q_OS_MACOS
    // applicationDirPath() 在 macOS 应用包里指向 Contents/MacOS
    return QDir(QCoreApplication::applicationDirPath()).absoluteFilePath(
        QStringLiteral("../Resources/ffmpeg"));
#else
    return QDir(QCoreApplication::applicationDirPath()).absoluteFilePath(
        QStringLiteral("ffmpeg"));
#endif
}

QString MediaEditBridge::ffmpegPath()
{
    QStringList candidates;
    const QString env = QString::fromLocal8Bit(qgetenv("PLAYERX_FFMPEG"));
    if (!env.isEmpty()) candidates << env;
#ifdef Q_OS_WIN
    candidates << QDir(bundledToolDir()).filePath(QStringLiteral("ffmpeg.exe"));
#else
    candidates << QDir(bundledToolDir()).filePath(QStringLiteral("ffmpeg"));
#endif
    for (const QString& c : candidates) {
        if (QFileInfo::exists(c)) return c;
    }
    return QStandardPaths::findExecutable(QStringLiteral("ffmpeg"));
}

QString MediaEditBridge::ffprobePath()
{
#ifdef Q_OS_WIN
    const QString name = QStringLiteral("ffprobe.exe");
#else
    const QString name = QStringLiteral("ffprobe");
#endif
    const QString bundled = QDir(bundledToolDir()).filePath(name);
    if (QFileInfo::exists(bundled)) return bundled;
    const QString ffmpeg = ffmpegPath();
    if (!ffmpeg.isEmpty()) {
        const QString sibling = QFileInfo(ffmpeg).absolutePath() + QLatin1Char('/') + name;
        if (QFileInfo::exists(sibling)) return sibling;
    }
    return QStandardPaths::findExecutable(name);
}

QString MediaEditBridge::atempoFilter(double speed)
{
    // atempo 单次只接受 0.5 ~ 4 倍；超出时用多级串接逼近
    QStringList parts;
    double s = std::max(0.25, speed);
    while (s > 4.0)  { parts << QStringLiteral("atempo=4");   s /= 4.0; }
    while (s < 0.5)  { parts << QStringLiteral("atempo=0.5"); s *= 2.0; }
    if (std::abs(s - 1.0) > 1e-3 || parts.isEmpty())
        parts << QStringLiteral("atempo=%1").arg(s, 0, 'f', 4);
    return parts.join(',');
}

QString MediaEditBridge::timeArg(double seconds)
{
    return QString::number(std::max(0.0, seconds), 'f', 3);
}

QString MediaEditBridge::downloadsDir() const
{
    QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    if (dir.isEmpty()) dir = QDir::homePath() + QStringLiteral("/Downloads");
    return dir;
}

// ── 剪辑工程 ────────────────────────────────────────────────────────────
// 与图片模块的其它设置分开存放：这里是剪辑工作区自己的时间线与草稿参数
QString MediaEditBridge::loadProject() const
{
    QSettings s(QStringLiteral("PlayerX"), QStringLiteral("MediaEdit"));
    return s.value(QStringLiteral("project")).toString();
}

void MediaEditBridge::saveProject(const QString& json)
{
    QSettings s(QStringLiteral("PlayerX"), QStringLiteral("MediaEdit"));
    s.setValue(QStringLiteral("project"), json);
    s.sync();
}

void MediaEditBridge::clearProject()
{
    QSettings s(QStringLiteral("PlayerX"), QStringLiteral("MediaEdit"));
    s.remove(QStringLiteral("project"));
    s.sync();
}

bool MediaEditBridge::isVideoFile(const QString& path) const
{
    return isVideoExt(QFileInfo(path).suffix());
}

// ── 探测 ────────────────────────────────────────────────────────────────
QVariantMap MediaEditBridge::probe(const QString& path)
{
    QVariantMap out;
    out["ok"] = false;
    out["isVideo"] = isVideoFile(path);
    out["duration"] = 0.0;
    out["width"] = 0;
    out["height"] = 0;
    out["fps"] = 0.0;
    out["hasAudio"] = false;
    out["error"] = "";
    if (!QFileInfo::exists(path)) { out["error"] = "文件不存在"; return out; }

    const QString ffprobe = ffprobePath();
    if (ffprobe.isEmpty()) { out["error"] = "未找到自带的视频探测工具"; return out; }

    QProcess p;
    p.start(ffprobe, { QStringLiteral("-v"), QStringLiteral("error"),
                       QStringLiteral("-print_format"), QStringLiteral("json"),
                       QStringLiteral("-show_format"), QStringLiteral("-show_streams"), path });
    if (!p.waitForFinished(8000)) { p.kill(); out["error"] = "探测超时"; return out; }

    const QJsonDocument doc = QJsonDocument::fromJson(p.readAllStandardOutput());
    if (!doc.isObject()) { out["error"] = "无法识别的文件"; return out; }

    const QJsonObject root = doc.object();
    double duration = root.value("format").toObject().value("duration").toString().toDouble();
    const QJsonArray streams = root.value("streams").toArray();
    for (const QJsonValue& v : streams) {
        const QJsonObject s = v.toObject();
        const QString type = s.value("codec_type").toString();
        if (type == QStringLiteral("video")) {
            // 封面图等内嵌图片也是视频流，跳过
            if (s.value("disposition").toObject().value("attached_pic").toInt() == 1) continue;
            if (out.value("width").toInt() <= 0) {
                out["width"] = s.value("width").toInt();
                out["height"] = s.value("height").toInt();
                const double fps = parseRate(s.value("avg_frame_rate").toString());
                out["fps"] = fps > 0 ? fps : parseRate(s.value("r_frame_rate").toString());
            }
            if (duration <= 0.0)
                duration = s.value("duration").toString().toDouble();
        } else if (type == QStringLiteral("audio")) {
            out["hasAudio"] = true;
        }
    }
    out["duration"] = duration;
    // 图片只要能读出尺寸即视为可用；视频必须有时长
    out["ok"] = out["isVideo"].toBool() ? duration > 0.0
                                        : out["width"].toInt() > 0;
    if (!out["ok"].toBool()) out["error"] = "无法识别的文件";
    return out;
}

// ── 取单帧（时间线拖动时预览）───────────────────────────────────────────
void MediaEditBridge::requestFrame(int requestId, const QString& path, double time,
                                   int boxW, int boxH, bool pad)
{
    cancelFrame();
    const QString ffmpeg = ffmpegPath();
    if (ffmpeg.isEmpty()) { emit frameReady(requestId, QImage()); return; }

    m_frameReq = requestId;
    QProcess* proc = new QProcess(this);
    m_frameProc = proc;

    QStringList args { QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error") };
    if (isVideoFile(path) && time > 0.0)
        args << QStringLiteral("-ss") << timeArg(time);
    args << QStringLiteral("-i") << path << QStringLiteral("-frames:v") << QStringLiteral("1");
    if (boxW > 0 && boxH > 0) {
        // 等比缩小；需要时补黑边到指定大小，画面与预览框一一对应
        QString vf = QStringLiteral("scale=%1:%2:force_original_aspect_ratio=decrease")
                         .arg(boxW).arg(boxH);
        if (pad)
            vf += QStringLiteral(",pad=%1:%2:(ow-iw)/2:(oh-ih)/2:black").arg(boxW).arg(boxH);
        args << QStringLiteral("-vf") << vf;
    }
    appendStillFrameOutput(args);

    connect(proc, &QProcess::finished, this, [this, proc, requestId, args](int code, QProcess::ExitStatus) {
        // 期间又被新的请求取代：这次结果作废
        if (m_frameProc != proc || m_frameReq != requestId) { proc->deleteLater(); return; }
        m_frameProc = nullptr;
        m_frameReq = 0;
        QImage img;
        const QByteArray out = proc->readAllStandardOutput();
        if (code == 0) img = QImage::fromData(out);
        // 取不到画面时记下原因，便于排查（文件损坏、格式不支持等）
        if (img.isNull())
            qDebug() << "[MediaEdit] frame failed: code" << code << "bytes" << out.size()
                     << "err" << proc->readAllStandardError() << "args" << args;
        proc->deleteLater();
        emit frameReady(requestId, img);
    });
    proc->start(ffmpeg, args);
}

void MediaEditBridge::cancelFrame()
{
    if (!m_frameProc) return;
    QProcess* proc = m_frameProc;
    m_frameProc = nullptr;
    m_frameReq = 0;
    proc->disconnect(this);
    proc->kill();
    proc->deleteLater();
}

// ── 上层轨道（画中画）的预览画面 ─────────────────────────────────────────
// 与取单帧（requestFrame）类似，但按 key 区分：每个上层片段用自己的 key 取画面，
// 互不打断；同一 key 只保留最新的一次请求（拖动播放位置时旧请求作废）。
void MediaEditBridge::requestOverlayFrame(const QString& key, const QString& path, double time,
                                          int boxW, int boxH)
{
    if (QProcess* old = m_overlayProcs.value(key, nullptr)) {
        m_overlayProcs.remove(key);
        old->disconnect(this);
        old->kill();
        old->deleteLater();
    }
    const QString ffmpeg = ffmpegPath();
    if (ffmpeg.isEmpty()) { emit overlayFrameReady(key, QImage()); return; }

    QStringList args { QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error") };
    if (isVideoFile(path) && time > 0.0)
        args << QStringLiteral("-ss") << timeArg(time);
    args << QStringLiteral("-i") << path << QStringLiteral("-frames:v") << QStringLiteral("1");
    if (boxW > 0 && boxH > 0)
        args << QStringLiteral("-vf")
             << QStringLiteral("scale=%1:%2:force_original_aspect_ratio=decrease").arg(boxW).arg(boxH);
    appendStillFrameOutput(args);

    QProcess* proc = new QProcess(this);
    m_overlayProcs.insert(key, proc);
    connect(proc, &QProcess::finished, this, [this, proc, key](int code, QProcess::ExitStatus) {
        // 已被同一 key 的新请求取代：这次结果作废
        if (m_overlayProcs.value(key, nullptr) != proc) { proc->deleteLater(); return; }
        m_overlayProcs.remove(key);
        QImage img;
        const QByteArray out = proc->readAllStandardOutput();
        if (code == 0) img = QImage::fromData(out);
        proc->deleteLater();
        emit overlayFrameReady(key, img);
    });
    proc->start(ffmpeg, args);
}

void MediaEditBridge::cancelOverlayFrames()
{
    const QHash<QString, QProcess*> procs = m_overlayProcs;
    m_overlayProcs.clear();
    for (QProcess* proc : procs) {
        proc->disconnect(this);
        proc->kill();
        proc->deleteLater();
    }
}

void MediaEditBridge::requestThumb(const QString& path, int size)
{
    size = std::clamp(size, 64, 1024);
    // 同一文件、同一尺寸的请求只处理一次
    const QString key = QStringLiteral("%1|%2").arg(path).arg(size);
    if (m_thumbProc && m_thumbProc->property("pxThumbKey").toString() == key) return;
    for (const auto& q : m_thumbQueue)
        if (q.path == path && q.size == size && q.time < 0) return;
    m_thumbQueue.append({ path, size, false, -1 });
    pumpThumbs();
}

QImage MediaEditBridge::thumbImage(const QString& path) const
{
    return m_thumbCache.value(path);
}

namespace {
// 按时间点取的缩略图的缓存键：文件 + 时间 + 尺寸
QString frameThumbKey(const QString& path, double time, int size)
{
    return QStringLiteral("%1|%2|%3").arg(path).arg(qRound(time * 1000)).arg(size);
}
}

void MediaEditBridge::requestFrameThumb(const QString& path, double time, int size)
{
    size = std::clamp(size, 64, 1024);
    // 同一文件、同一时刻、同一尺寸的请求只处理一次
    const QString key = frameThumbKey(path, time, size);
    if (m_frameThumbCache.contains(key)) return;
    if (m_thumbProc && m_thumbProc->property("pxThumbKey").toString() == key) return;
    for (const auto& q : m_thumbQueue)
        if (q.time >= 0 && frameThumbKey(q.path, q.time, q.size) == key) return;
    m_thumbQueue.append({ path, size, false, std::max(0.0, time) });
    pumpThumbs();
}

QImage MediaEditBridge::frameThumbImage(const QString& path, double time) const
{
    return m_frameThumbCache.value(frameThumbKey(path, time, 240));
}

// 依次处理排队的缩略图请求：同一时刻只启动一个取帧进程，避免一次拉起太多
void MediaEditBridge::pumpThumbs()
{
    if (m_thumbProc || m_thumbQueue.isEmpty()) return;
    const ThumbReq req = m_thumbQueue.takeFirst();
    const QString ffmpeg = ffmpegPath();
    if (ffmpeg.isEmpty()) return;

    // 默认从 0.4 秒处取一帧（片头常常是黑场）；取不到时再从开头取一次。
    // 指定了时间点的请求直接从那个时刻取
    QStringList args { QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error") };
    if (req.time >= 0)
        args << QStringLiteral("-ss") << timeArg(req.time);
    else if (!req.fromStart)
        args << QStringLiteral("-ss") << QStringLiteral("0.4");
    args << QStringLiteral("-i") << req.path
         << QStringLiteral("-frames:v") << QStringLiteral("1")
         << QStringLiteral("-vf")
         << QStringLiteral("scale=%1:%2:force_original_aspect_ratio=decrease")
                .arg(req.size).arg(req.size);
    appendStillFrameOutput(args);

    QProcess* proc = new QProcess(this);
    proc->setProperty("pxThumbKey", req.time >= 0 ? frameThumbKey(req.path, req.time, req.size)
                                                  : QStringLiteral("%1|%2").arg(req.path).arg(req.size));
    m_thumbProc = proc;
    connect(proc, &QProcess::finished, this, [this, proc, req, args](int code, QProcess::ExitStatus) {
        // 期间被取消：结果作废
        if (m_thumbProc != proc) { proc->deleteLater(); return; }
        QImage img;
        const QByteArray out = proc->readAllStandardOutput();
        if (code == 0) img = QImage::fromData(out);
        // 取不到画面时记下原因，便于排查（文件损坏、格式不支持、工具缺少编码器等）
        if (img.isNull())
            qDebug() << "[MediaEdit] thumb failed: code" << code << "bytes" << out.size()
                     << "err" << proc->readAllStandardError() << "args" << args;
        proc->deleteLater();
        m_thumbProc = nullptr;
        // 指定了时间点的请求：结果按时间点缓存；取不到时往前挪一点再试一次
        if (req.time >= 0) {
            if (img.isNull() && req.time > 0.05) {
                m_thumbQueue.prepend({ req.path, req.size, false, 0.0 });
                pumpThumbs();
                return;
            }
            if (!img.isNull()) m_frameThumbCache.insert(frameThumbKey(req.path, req.time, req.size), img);
            emit frameThumbReady(req.path, req.time, img);
            pumpThumbs();
            return;
        }
        if (img.isNull() && !req.fromStart) {
            m_thumbQueue.prepend({ req.path, req.size, true, -1 });
            pumpThumbs();
            return;
        }
        if (!img.isNull()) m_thumbCache.insert(req.path, img);
        emit thumbReady(req.path, img);
        pumpThumbs();
    });
    proc->start(ffmpeg, args);
}

// 删除导出过程中生成的临时图片
void MediaEditBridge::clearExportTempFiles()
{
    for (const QString& f : m_exportTempFiles) QFile::remove(f);
    m_exportTempFiles.clear();
}

// 应用退出或工作区销毁时结束取缩略图的进程
void MediaEditBridge::stopThumbs()
{
    m_thumbQueue.clear();
    if (!m_thumbProc) return;
    QProcess* proc = m_thumbProc;
    m_thumbProc = nullptr;
    proc->disconnect(this);
    proc->kill();
    proc->deleteLater();
}

// ── 预览播放 ────────────────────────────────────────────────────────────
void MediaEditBridge::startPreview(const QString& path, double start, double end,
                                   double speed, int frameW, int frameH,
                                   bool withAudio, qreal volume, bool muted)
{
    stopPreview();
    const QString ffmpeg = ffmpegPath();
    if (ffmpeg.isEmpty()) { emit previewEnded(); return; }

    m_previewW = std::max(2, frameW);
    m_previewH = std::max(2, frameH);
    m_previewFrameBytes = m_previewW * m_previewH * 3;
    m_previewEnding = false;

    QProcess* proc = new QProcess(this);
    m_previewProc = proc;
    // 缩放到调用方给定的精确尺寸。逐帧读取时每帧的字节数按这个尺寸计算，
    // 所以不能让视频工具「按比例自动缩小」（那样实际尺寸会随取整变化）；
    // 调用方按素材宽高比算好等比尺寸后再传入，画面不会被拉伸。
    const QString vf = QStringLiteral("setpts=PTS/%1,fps=%2,scale=%3:%4")
                           .arg(std::max(0.25, speed), 0, 'f', 4)
                           .arg(kPreviewFps).arg(m_previewW).arg(m_previewH);
    const QStringList args {
        QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
        QStringLiteral("-ss"), timeArg(start),
        QStringLiteral("-t"), timeArg(std::max(0.0, end - start)),
        // 按片段速度对应的播放速度读取视频（先快速读入 0.5 秒的数据用于预缓冲），
        // 这样进程出帧的速度与预览节奏一致。不加这两项时进程会全速解码，
        // 几秒内就把整段视频解完。
        QStringLiteral("-readrate"), QString::number(std::max(0.25, speed), 'f', 4),
        QStringLiteral("-readrate_initial_burst"), QStringLiteral("0.5"),
        QStringLiteral("-i"), path,
        QStringLiteral("-vf"), vf,
        QStringLiteral("-f"), QStringLiteral("rawvideo"),
        QStringLiteral("-pix_fmt"), QStringLiteral("rgb24"), QStringLiteral("-")
    };
    connect(proc, &QProcess::readyRead, this, &MediaEditBridge::onPreviewBytes);
    connect(proc, &QProcess::finished, this, [this, proc](int, QProcess::ExitStatus) {
        if (m_previewProc != proc) return;
        onPreviewBytes();          // 把剩余的数据读完
        m_previewEnding = true;    // 缓存播完后由时钟收尾
    });
    proc->start(ffmpeg, args);
    if (withAudio) startPreviewAudio(path, start, end, speed, volume, muted);
    m_previewClock.start(kPreviewInterval);
}

// 预览声音：让视频工具解出同一时间段的声音（按 speed 变速），交给声音输出按正常速度播放
void MediaEditBridge::startPreviewAudio(const QString& path, double start, double end,
                                        double speed, qreal volume, bool muted)
{
    if (!m_previewAudio) m_previewAudio = new MediaEditAudio(this);
    m_previewAudio->setVolume(volume);
    m_previewAudio->setMuted(muted);
    m_previewAudio->start();

    const QString ffmpeg = ffmpegPath();
    // 输出 44100Hz / 双声道 / 16 位的声音数据。按播放速度读取，和画面进程一致，
    // 这样声音到达的速度与播放节奏相同，不需要在这里再做同步。
    const QStringList args {
        QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error"),
        QStringLiteral("-ss"), timeArg(start),
        QStringLiteral("-t"), timeArg(std::max(0.0, end - start)),
        QStringLiteral("-readrate"), QString::number(std::max(0.25, speed), 'f', 4),
        QStringLiteral("-readrate_initial_burst"), QStringLiteral("0.5"),
        QStringLiteral("-i"), path,
        QStringLiteral("-vn"),
        QStringLiteral("-af"), atempoFilter(speed) + QStringLiteral(",aresample=async=1"),
        QStringLiteral("-ar"), QString::number(44100),
        QStringLiteral("-ac"), QString::number(2),
        QStringLiteral("-f"), QStringLiteral("s16le"),
        QStringLiteral("-")
    };
    QProcess* proc = new QProcess(this);
    m_previewAudioProc = proc;
    connect(proc, &QProcess::readyRead, this, &MediaEditBridge::onPreviewAudioBytes);
    connect(proc, &QProcess::finished, this, [this, proc](int, QProcess::ExitStatus) {
        if (m_previewAudioProc != proc) return;
        onPreviewAudioBytes();
        if (m_previewAudio) m_previewAudio->setEnded();
    });
    proc->start(ffmpeg, args);
}

void MediaEditBridge::stopPreviewAudio()
{
    if (m_previewAudio) m_previewAudio->stop();
    if (!m_previewAudioProc) return;
    QProcess* proc = m_previewAudioProc;
    m_previewAudioProc = nullptr;
    proc->disconnect(this);
    // 终止后等进程真正结束再销毁对象（直接销毁会在进程还没退出时打印警告）
    connect(proc, &QProcess::finished, proc, &QObject::deleteLater);
    proc->kill();
}

void MediaEditBridge::onPreviewAudioBytes()
{
    if (!m_previewAudioProc || !m_previewAudio) return;
    m_previewAudio->append(m_previewAudioProc->readAllStandardOutput());
}

void MediaEditBridge::setPreviewVolume(qreal volume, bool muted)
{
    if (m_previewAudio) {
        m_previewAudio->setVolume(volume);
        m_previewAudio->setMuted(muted);
    }
}

void MediaEditBridge::stopPreview()
{
    m_previewClock.stop();
    m_previewQueue.clear();
    m_previewBuf.clear();
    m_previewEnding = false;
    stopPreviewAudio();
    if (!m_previewProc) return;
    QProcess* proc = m_previewProc;
    m_previewProc = nullptr;
    proc->disconnect(this);
    // 终止后等进程真正结束再销毁对象（直接销毁会在进程还没退出时打印警告）
    connect(proc, &QProcess::finished, proc, &QObject::deleteLater);
    proc->kill();
}

void MediaEditBridge::onPreviewBytes()
{
    if (!m_previewProc) return;
    m_previewBuf += m_previewProc->readAllStandardOutput();
    // 每帧是固定大小的 RGB 数据：宽 × 高 × 3 字节
    while (m_previewBuf.size() >= m_previewFrameBytes) {
        if (m_previewQueue.size() < kPreviewQueueMax) {
            const uchar* p = reinterpret_cast<const uchar*>(m_previewBuf.constData());
            QImage frame(p, m_previewW, m_previewH, QImage::Format_RGB888);
            m_previewQueue.append(frame.copy());
        }
        // 缓存已满时丢弃多出的帧（只会出现在片段速度大于 1 倍时）
        m_previewBuf.remove(0, m_previewFrameBytes);
    }
}

void MediaEditBridge::onPreviewClock()
{
    if (!m_previewQueue.isEmpty()) {
        emit previewFrame(m_previewQueue.takeFirst());
        return;
    }
    if (m_previewEnding) finishPreview();
}

void MediaEditBridge::finishPreview()
{
    stopPreview();
    emit previewEnded();
}

// ── 导出 ────────────────────────────────────────────────────────────────
// 视频工具读取不了的图片格式：需要先转成 PNG
bool MediaEditBridge::ffmpegUnreadableImage(const QString& path)
{
    static const QStringList exts = { "avif", "heic", "heif", "hif", "jxl", "svg" };
    return exts.contains(QFileInfo(path).suffix().toLower());
}

void MediaEditBridge::exportTimeline(const QVariantList& clips, const QVariantMap& options)
{
    cancelExport();
    const QString ffmpeg = ffmpegPath();
    if (ffmpeg.isEmpty()) { emit exportFinished(false, QString(), "未找到自带的视频处理工具"); return; }
    if (clips.isEmpty())    { emit exportFinished(false, QString(), "时间线上没有片段"); return; }

    // 视频编码器：优先 libx264（H.264，兼容性最好）。视频工具没有带 libx264 时
    //（Windows 版）退回内置的 mpeg4 编码器，并固定用高质量档位
    //（mpeg4 默认码率只有 200 kbps，不指定画质画面会糊成一团）。
    bool encodeWithMpeg4 = false;
    if (!toolSupports(ffmpeg, "encoders", "libx264")) {
        if (!toolSupports(ffmpeg, "encoders", "mpeg4")) {
            emit exportFinished(false, QString(), "导出失败：自带的视频工具不支持视频编码");
            return;
        }
        encodeWithMpeg4 = true;
        qInfo() << "[MediaEdit] 视频工具没有 libx264，导出改用 mpeg4 编码";
    }

    int width  = options.value("width", 0).toInt();
    int height = options.value("height", 0).toInt();
    const int fps = std::clamp(options.value("fps", 30).toInt(), 10, 60);
    // 画面比例与导出尺寸不一致时补边的颜色：黑色（默认）或白色
    const QString bgColor = options.value("bgColor").toString() == QStringLiteral("white")
                                ? QStringLiteral("white") : QStringLiteral("black");
    // 没有指定尺寸时，跟随第一个视频片段的分辨率（取偶数）
    if (width <= 0 || height <= 0) {
        for (const QVariant& v : clips) {
            const QVariantMap c = v.toMap();
            if (!c.value("isVideo").toBool()) continue;
            const QVariantMap info = probe(c.value("path").toString());
            width = info.value("width").toInt();
            height = info.value("height").toInt();
            if (width > 0 && height > 0) break;
        }
        if (width <= 0 || height <= 0) { width = 1280; height = 720; }
    }
    width  = std::max(2, width - (width % 2));
    height = std::max(2, height - (height % 2));

    // 输出文件：下载文件夹 / PlayerX_edit_日期_时间.mp4
    QDir().mkpath(downloadsDir());
    m_exportPath = QDir(downloadsDir()).filePath(
        QStringLiteral("PlayerX_edit_%1.mp4")
            .arg(QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss"))));
    m_exportTotal = 0.0;

    QStringList args;
    QStringList filters;
    QStringList concatA;
    bool anyAudio = false;
    // 最终的声音输出（成片没有声音时为空）
    QString audioOut;
    // 画面叠加的当前结果（最后叠上去的那一段的输出标签），文字接着叠在它上面
    QString lastVideo;
    // 每个片段（含主轨道）的叠加信息：输入序号，以及它在成片里显示的起止时间
    struct OverlayLink { int i; double start; double end; };
    QVector<OverlayLink> links;

    // 所有片段（含主轨道）按加入时间线的先后（seq）统一叠放：后加入的盖在先加入的上面，
    // 轨道在主轨道上方还是下方不决定叠放顺序。每个片段对应一路输入，输入序号等于它在这里的序号。
    // 主轨道片段首尾相接：它的成片起点 = 在它之前的主轨道片段时长累计；
    // 主轨道之外的片段有自己的起点 start（秒）。
    QVector<int> baseIdx;
    QVector<int> order;
    double baseTotal = 0.0;      // 主轨道的总时长（也是成片时长）
    for (int i = 0; i < clips.size(); ++i) {
        const QVariantMap c = clips.at(i).toMap();
        if (c.value("track", 0).toInt() != 0) continue;
        baseIdx.append(i);
        if (c.value("isVideo").toBool())
            baseTotal += std::max(0.05, c.value("tout", 0.0).toDouble() - c.value("tin", 0.0).toDouble())
                         / std::max(0.25, c.value("speed", 1.0).toDouble());
        else
            baseTotal += std::max(0.05, c.value("tout", 3.0).toDouble());
    }
    if (baseIdx.isEmpty()) { emit exportFinished(false, QString(), "时间线上没有片段"); return; }
    order = baseIdx;
    // 起点已经在成片末尾之后的主轨道之外的片段不显示，也不必加入
    for (int i = 0; i < clips.size(); ++i) {
        const QVariantMap c = clips.at(i).toMap();
        if (c.value("track", 0).toInt() == 0) continue;
        if (c.value("start", 0.0).toDouble() >= baseTotal) continue;
        order.append(i);
    }
    std::sort(order.begin(), order.end(), [&clips](int a, int b) {
        // 加入时间线的先后：没有记录（旧版界面传来的片段）时按传入的先后
        const double sa = clips.at(a).toMap().value("seq", a).toDouble();
        const double sb = clips.at(b).toMap().value("seq", b).toDouble();
        if (sa != sb) return sa < sb;
        return a < b;
    });
    // 每个片段在成片里的显示起点：主轨道片段按主轨道内的先后累计；主轨道之外的片段用 start
    QHash<int, double> starts;
    double acc = 0.0;
    for (int i : baseIdx) {
        const QVariantMap c = clips.at(i).toMap();
        starts.insert(i, acc);
        if (c.value("isVideo").toBool())
            acc += std::max(0.05, c.value("tout", 0.0).toDouble() - c.value("tin", 0.0).toDouble())
                   / std::max(0.25, c.value("speed", 1.0).toDouble());
        else
            acc += std::max(0.05, c.value("tout", 3.0).toDouble());
    }
    for (int i : order) {
        const QVariantMap c = clips.at(i).toMap();
        if (c.value("track", 0).toInt() != 0)
            starts.insert(i, std::max(0.0, c.value("start", 0.0).toDouble()));
    }
    m_exportTotal = baseTotal;   // 进度条与成片时长都以主轨道总长为准

    // 第一遍：加入各片段的输入，并生成每段画面的处理链
    for (int i = 0; i < order.size(); ++i) {
        const QVariantMap c = clips.at(order.at(i)).toMap();
        const bool isVideo = c.value("isVideo").toBool();
        // 这一路输入是否在主轨道上
        const bool onBase = c.value("track", 0).toInt() == 0;
        // 片段的起点（成片里的时间，秒）：主轨道片段按主轨道内的先后累计，主轨道之外的片段用 start
        const double start = starts.value(order.at(i), 0.0);
        // 裁剪让出的地方：主轨道片段填背景色（与预览里主轨的裁剪遮罩一致）；
        // 主轨道之外的片段必须透明，下层的画面才能透出来
        const QString padColor = onBase ? bgColor : QStringLiteral("black@0.0");
        const QString outFormat = QStringLiteral("yuva420p");
        QString path = c.value("path").toString();
        // AVIF、HEIC、SVG 这类图片视频工具不一定能读：把界面传来的解码结果存成临时文件。
        // 视频工具能读 PNG 时存成 PNG；不能时（Windows 版没有 PNG 解码器）存成 BMP，
        // BMP 编解码器不依赖压缩库，各平台的视频工具都自带。
        if (!isVideo && ffmpegUnreadableImage(path)) {
            const QImage img = c.value("image").value<QImage>();
            if (!img.isNull()) {
                static const bool pngReadable = toolSupports(ffmpeg, "decoders", "png");
                const QString tmp = QDir::temp().filePath(pngReadable
                    ? QStringLiteral("playerx_edit_%1.png").arg(i)
                    : QStringLiteral("playerx_edit_%1.bmp").arg(i));
                if (img.save(tmp, pngReadable ? "PNG" : "BMP")) m_exportTempFiles.append(tmp);
                if (QFileInfo::exists(tmp)) path = tmp;
            }
        }
        const double speed = isVideo ? std::max(0.25, c.value("speed", 1.0).toDouble()) : 1.0;
        const double tin = isVideo ? c.value("tin", 0.0).toDouble() : 0.0;
        const double tout = isVideo ? c.value("tout", 0.0).toDouble()
                                    : std::max(0.2, c.value("tout", 3.0).toDouble());
        // 成片里的时长，以及为此需要读取的源时长
        double disp = std::max(0.05, tout - tin);
        if (isVideo) disp /= speed;
        const double srcDur = isVideo ? disp * speed : disp;

        // 画中画片段只读取到成片末尾为止：它的画面流如果比成片长，叠加滤镜会等它结束，
        // 把成片拖长（多出的部分是定格画面）。主轨道片段首尾相接，按完整时长读取
        const double take = onBase ? disp : std::min(disp, m_exportTotal - start);
        if (isVideo) {
            args << QStringLiteral("-ss") << timeArg(tin)
                 << QStringLiteral("-t") << timeArg(srcDur * take / disp)
                 << QStringLiteral("-i") << path;
        } else {
            // 图片：循环显示 take 秒（主轨道片段 take 即 disp 秒）
            args << QStringLiteral("-loop") << QStringLiteral("1")
                 << QStringLiteral("-framerate") << QString::number(fps)
                 << QStringLiteral("-t") << timeArg(take)
                 << QStringLiteral("-i") << path;
        }

        // 淡入淡出时长（不超过片段的一半）
        const double fadeIn  = std::min(c.value("fadeIn", 0.0).toDouble(), disp / 2.0);
        const double fadeOut = std::min(c.value("fadeOut", 0.0).toDouble(), disp / 2.0);
        // 画面方向：先旋转、翻转，再统一帧率与尺寸
        QString vf;
        const int rotation = ((c.value("rotation", 0).toInt() % 360) + 360) % 360;
        if (rotation == 90)       vf += QStringLiteral("transpose=1,");
        else if (rotation == 180) vf += QStringLiteral("transpose=1,transpose=1,");
        else if (rotation == 270) vf += QStringLiteral("transpose=2,");
        if (c.value("flipH", false).toBool()) vf += QStringLiteral("hflip,");
        if (c.value("flipV", false).toBool()) vf += QStringLiteral("vflip,");
        if (isVideo) vf += QStringLiteral("setpts=PTS/%1,").arg(speed, 0, 'f', 4);
        // 画面缩放与位置偏移（与剪辑工作区预览一致）：画面先等比适配到导出尺寸，
        // 再按 scale 缩放（取偶数像素），居中放到导出画面上后按 posX / posY 偏移。
        // 锚定缩放时预览会把未拖动边的位移算进 posX / posY，因此导出无需额外字段。
        const double baseScale = std::max(0.05, c.value("scale", 1.0).toDouble());
        const double scaleX = std::max(0.05, c.value("scaleX", baseScale).toDouble());
        const double scaleY = std::max(0.05, c.value("scaleY", baseScale).toDouble());
        const double offX  = std::clamp(c.value("posX", 0.0).toDouble(), -2.0, 2.0) * width;
        const double offY  = std::clamp(c.value("posY", 0.0).toDouble(), -2.0, 2.0) * height;
        QString posX = QStringLiteral("(main_w-overlay_w)/2"), posY = QStringLiteral("(main_h-overlay_h)/2");
        QString scaleFilter;
        // 独立宽高缩放：边手柄只改一个方向；角手柄等比。用 force_original_aspect_ratio=disable 允许非等比。
        if (std::abs(scaleX - 1.0) > 0.001 || std::abs(scaleY - 1.0) > 0.001)
            scaleFilter = QStringLiteral("scale=trunc(iw*%1/2)*2:trunc(ih*%2/2)*2:flags=lanczos,")
                              .arg(scaleX, 0, 'f', 4).arg(scaleY, 0, 'f', 4);
        // 裁剪：画面缩放后裁出保留区域，再放回原位置的同尺寸画布上，让裁掉的部分露出下层。
        // 主轨道片段填背景色；画中画片段填透明，主轨道和其它图层的画面才能透出来。
        // 裁剪框按画面自身方向记录（cropL/T/R/B），先按上面的旋转、翻转换算到此刻画面方向
        //（与界面的 ImageEd.js cropOnScreen 相同）。
        QString cropFilter;
        {
            double cl = std::clamp(c.value("cropL", 0.0).toDouble(), 0.0, 0.95);
            double ct = std::clamp(c.value("cropT", 0.0).toDouble(), 0.0, 0.95);
            double cr = std::clamp(c.value("cropR", 0.0).toDouble(), 0.0, 0.95);
            double cb = std::clamp(c.value("cropB", 0.0).toDouble(), 0.0, 0.95);
            const int rot = ((c.value("rotation", 0).toInt() % 360) + 360) % 360;
            if (rot == 90)       { const double o[4] = { cb, cl, ct, cr }; cl = o[0]; ct = o[1]; cr = o[2]; cb = o[3]; }
            else if (rot == 180) { const double o[4] = { cr, cb, cl, ct }; cl = o[0]; ct = o[1]; cr = o[2]; cb = o[3]; }
            else if (rot == 270) { const double o[4] = { ct, cr, cb, cl }; cl = o[0]; ct = o[1]; cr = o[2]; cb = o[3]; }
            if (c.value("flipH", false).toBool()) std::swap(cl, cr);
            if (c.value("flipV", false).toBool()) std::swap(ct, cb);
            if (cl > 0.0005 || ct > 0.0005 || cr > 0.0005 || cb > 0.0005) {
                // 缩放后画面的尺寸：素材先按旋转后的宽高等比适配到导出尺寸，再按 scale 缩放。
                // 与上面滤镜的实际结果保持一致（scale 滤镜的结果取偶数像素）
                const double srcW = c.value("width", 0.0).toDouble();
                const double srcH = c.value("height", 0.0).toDouble();
                // 素材宽高未知时（旧工程里恢复的片段可能没有），不裁剪：
                // 位置算不准，裁错了比不裁更糟
                if (srcW < 1.0 || srcH < 1.0) {
                    qWarning() << "[MediaEdit] 裁剪：片段缺少素材宽高，已跳过" << c.value("path").toString();
                } else {
                    double sw = srcW, sh = srcH;
                    if (rot == 90 || rot == 270) std::swap(sw, sh);
                    const double fit = std::min(static_cast<double>(width) / sw, static_cast<double>(height) / sh);
                    const int fw = static_cast<int>(std::floor(sw * fit / 2.0)) * 2;
                    const int fh = static_cast<int>(std::floor(sh * fit / 2.0)) * 2;
                    const int pw = static_cast<int>(std::trunc(fw * scaleX / 2.0)) * 2;
                    const int ph = static_cast<int>(std::trunc(fh * scaleY / 2.0)) * 2;
                    // 保留区域：位置与大小都取偶数像素，避免后续处理出现半像素错位
                    const int kx = static_cast<int>(std::trunc(pw * cl / 2.0)) * 2;
                    const int ky = static_cast<int>(std::trunc(ph * ct / 2.0)) * 2;
                    const int kw = std::max(2, static_cast<int>(std::trunc(pw * std::max(0.05, 1.0 - cl - cr) / 2.0)) * 2);
                    const int kh = std::max(2, static_cast<int>(std::trunc(ph * std::max(0.05, 1.0 - ct - cb) / 2.0)) * 2);
                    // pad 的宽高必须写成具体数值：crop 之后的 iw / ih 是裁剪后的小画面，不是原画面
                    // 主轨道裁掉的地方填背景色；画中画裁掉的地方必须透明，下层画面才能透出来
                    const QString cropPadColor = onBase ? bgColor : QStringLiteral("black@0.0");
                    cropFilter = QStringLiteral("crop=%1:%2:%3:%4,pad=%5:%6:%3:%4:color=%7,")
                                     .arg(kw).arg(kh).arg(kx).arg(ky).arg(pw).arg(ph).arg(cropPadColor);
                }
            }
        }
        if (std::abs(offX) > 0.01 || std::abs(offY) > 0.01) {
            posX += QStringLiteral("%1%2").arg(offX >= 0 ? QStringLiteral("+") : QString())
                                        .arg(offX, 0, 'f', 1);
            posY += QStringLiteral("%1%2").arg(offY >= 0 ? QStringLiteral("+") : QString())
                                        .arg(offY, 0, 'f', 1);
        }
        // 统一帧率与尺寸：等比缩放，再按 scale 缩放、裁剪（见上）。这里不补边：
        // 画面连同它的位置在下面叠到一张导出尺寸的画布上，放大或偏移到画布之外的部分自动被裁掉
        vf += QStringLiteral("fps=%1,scale=%2:%3:force_original_aspect_ratio=decrease,")
                  .arg(fps).arg(width).arg(height);
        vf += scaleFilter;
        vf += cropFilter;
        vf += QStringLiteral("setsar=1,format=%1,").arg(outFormat);
        // 淡入淡出是透明度渐变（从不透明淡入、淡出到全透明），作用在画面本身上；
        // 主轨道与画中画片段行为一致，渐变时透出垫底的背景色画布
        if (fadeIn > 0.01)
            vf += QStringLiteral("fade=t=in:st=0:d=%1:alpha=1,").arg(fadeIn, 0, 'f', 3);
        if (fadeOut > 0.01)
            vf += QStringLiteral("fade=t=out:st=%1:d=%2:alpha=1,")
                      .arg(std::max(0.0, disp - fadeOut), 0, 'f', 3).arg(fadeOut, 0, 'f', 3);
        vf.chop(1);     // 去掉末尾的逗号

        // 画布：导出尺寸、透明底，持续这个片段显示的时长。裁剪让出的地方按上面的 padColor 填色
        //（主轨道片段填背景色，画中画片段透明），四周留白保持透明，下层的画面能透出来
        // 透明合成要用能保留透明通道的像素格式（默认格式会把透明部分变成不透明的黑色）
        const QString composeFormat = QStringLiteral(":format=yuv444");
        // 合成之后还有一道时间平移：先输出到临时标签
        const QString outTag = QStringLiteral("[c%1]").arg(i);
        filters << QStringLiteral("[%1:v]%2[p%1]").arg(i).arg(vf)
                << QStringLiteral("color=c=black@0.0:s=%2x%3:r=%4:d=%5[b%6]")
                       .arg(width).arg(height).arg(fps)
                       .arg(take, 0, 'f', 3).arg(i)
                << (QStringLiteral("[b%1][p%1]overlay=x=%2:y=%3%4").arg(i).arg(posX).arg(posY).arg(composeFormat)
                    + outTag);

        // 合成结果的时间戳整体平移到它的起点。它与其它画面的叠加关系在循环之后
        // 按加入时间线的先后统一生成（见下面「叠加」部分）
        filters << QStringLiteral("[c%1]setpts=PTS+%2/TB[ov%1]").arg(i).arg(start, 0, 'f', 3);
        links.append({ i, start, std::min(baseTotal, start + disp) });
    }

    // ── 叠加 ──
    // 垫底是一块与成片等长的背景色画布（所有片段的留白与透明处透出的就是它）；
    // 所有片段（含主轨道）按加入时间线的先后（links 的顺序，seq 升序）
    // 从下往上依次盖上去，每一段只在自己的时间范围内盖上去，结束后露出下面的画面；
    // 之后（在下面）再盖文字
    const int bgInput = static_cast<int>(args.count(QStringLiteral("-i")));
    args << QStringLiteral("-f") << QStringLiteral("lavfi")
         << QStringLiteral("-t") << timeArg(baseTotal)
         << QStringLiteral("-i")
         << QStringLiteral("color=c=%1:s=%2x%3:r=%4").arg(bgColor).arg(width).arg(height).arg(fps);
    filters << QStringLiteral("[%1:v]format=yuv420p[bg]").arg(bgInput);
    QStringList stack;
    lastVideo = QStringLiteral("[bg]");
    for (const OverlayLink& link : links) {
        const QString next = QStringLiteral("[vov%1]").arg(link.i);
        stack << QStringLiteral("%1[ov%2]overlay=0:0:enable='between(t,%3,%4)'%5")
                     .arg(lastVideo).arg(link.i)
                     .arg(link.start, 0, 'f', 3).arg(link.end, 0, 'f', 3).arg(next);
        lastVideo = next;
    }

    // 第二遍：音频。视频片段用自己的音轨（裁剪、变速）；没有音轨的片段用静音补齐，
    // 这样所有片段才能拼成一条完整的音轨。静音源统一追加在片段输入之后。
    // 混音滤镜是否支持 normalize 选项：支持时指定 normalize=0，不按路数压低各路音量
    bool amixNormalize = false;
    {
        QProcess p;
        p.start(ffmpeg, { QStringLiteral("-hide_banner"), QStringLiteral("-h"),
                          QStringLiteral("filter=amix") });
        amixNormalize = p.waitForFinished(5000) && p.readAllStandardOutput().contains("normalize");
    }
    // 上层轨道片段的声音：裁剪、变速、音量、淡入淡出与主轨道片段相同，再按起点延后，
    // 与已有的声音混合。主轨道没有声音时，先补一段与成片等长的静音作为底。
    auto mixOverlayAudio = [&](const QVariantMap& c, int i, double start) {
        const double speed = std::max(0.25, c.value("speed", 1.0).toDouble());
        const double disp = std::max(0.05, (c.value("tout", 0.0).toDouble()
                                            - c.value("tin", 0.0).toDouble()) / speed);
        const double volume = c.value("volume", 1.0).toDouble();
        const double fadeIn  = std::min(c.value("fadeIn", 0.0).toDouble(), disp / 2.0);
        const double fadeOut = std::min(c.value("fadeOut", 0.0).toDouble(), disp / 2.0);
        QString af = atempoFilter(speed) + QLatin1Char(',');
        if (std::abs(volume - 1.0) > 0.001)
            af += QStringLiteral("volume=%1,").arg(std::max(0.0, volume), 0, 'f', 3);
        if (fadeIn > 0.01)
            af += QStringLiteral("afade=t=in:st=0:d=%1,").arg(fadeIn, 0, 'f', 3);
        if (fadeOut > 0.01)
            af += QStringLiteral("afade=t=out:st=%1:d=%2,")
                      .arg(std::max(0.0, disp - fadeOut), 0, 'f', 3).arg(fadeOut, 0, 'f', 3);
        af += QStringLiteral("aformat=sample_rates=44100:channel_layouts=stereo,asetpts=PTS-STARTPTS,");
        // 左右两个声道都延后同样的时间（写成「毫秒|毫秒」，各版本的视频工具都支持）
        const int ms = static_cast<int>(start * 1000.0);
        af += QStringLiteral("adelay=%1|%1").arg(ms);
        const QString tag = QStringLiteral("aov%1").arg(i);
        filters << QStringLiteral("[%1:a]%2[%3]").arg(i).arg(af).arg(tag);

        QString base = QStringLiteral("[aout]");
        if (!anyAudio) {
            // 主轨道没有声音：补一段与成片等长的静音作为底
            const int sil = static_cast<int>(args.count(QStringLiteral("-i")));
            args << QStringLiteral("-f") << QStringLiteral("lavfi")
                 << QStringLiteral("-t") << timeArg(m_exportTotal)
                 << QStringLiteral("-i")
                 << QStringLiteral("anullsrc=channel_layout=stereo:sample_rate=44100");
            base = QStringLiteral("[asil]");
            filters << QStringLiteral("[%1:a]aformat=sample_rates=44100:channel_layouts=stereo,"
                                      "asetpts=PTS-STARTPTS[asil]").arg(sil);
        }
        audioOut = QStringLiteral("[amix%1]").arg(i);
        filters << QStringLiteral("%1[%2]amix=inputs=2:duration=first%3%4")
                       .arg(base).arg(tag)
                       .arg(amixNormalize ? QStringLiteral(":normalize=0") : QString())
                       .arg(audioOut);
    };

    // 静音源是动态追加的输入：序号按当前已有的输入个数起算。
    // 垫底画布等额外输入也会占用输入序号，不能按片段个数静态推算，否则会撞号
    int silentInput = static_cast<int>(args.count(QStringLiteral("-i")));
    for (int i = 0; i < order.size(); ++i) {
        const QVariantMap c = clips.at(order.at(i)).toMap();
        const bool isVideo = c.value("isVideo").toBool();
        if (isVideo && !c.value("hasAudio").toBool()) continue;   // 视频本身没有声音：不补静音
        // 音量为 0 表示静音：不参与音轨
        if (c.value("volume", 1.0).toDouble() <= 0.001) continue;
        if (c.value("track", 0).toInt() != 0) {
            // 主轨道之外：只有视频片段有声音；它的声音延后到起点后与已有声音混合
            if (isVideo) mixOverlayAudio(c, i, starts.value(order.at(i), 0.0));
            continue;
        }
        anyAudio = true;
        double disp = c.value("tout", 3.0).toDouble();
        if (isVideo) disp = (disp - c.value("tin", 0.0).toDouble())
                           / std::max(0.25, c.value("speed", 1.0).toDouble());
        disp = std::max(0.05, disp);

        QString af;
        int aIn = i;
        if (isVideo) {
            af = atempoFilter(std::max(0.25, c.value("speed", 1.0).toDouble())) + QLatin1Char(',');
        } else {
            aIn = silentInput++;
            args << QStringLiteral("-f") << QStringLiteral("lavfi")
                 << QStringLiteral("-t") << timeArg(disp)
                 << QStringLiteral("-i")
                 << QStringLiteral("anullsrc=channel_layout=stereo:sample_rate=44100");
        }
        // 音量与淡入淡出（与画面同步）
        const double volume = c.value("volume", 1.0).toDouble();
        if (std::abs(volume - 1.0) > 0.001)
            af += QStringLiteral("volume=%1,").arg(std::max(0.0, volume), 0, 'f', 3);
        const double fadeIn  = std::min(c.value("fadeIn", 0.0).toDouble(), disp / 2.0);
        const double fadeOut = std::min(c.value("fadeOut", 0.0).toDouble(), disp / 2.0);
        if (fadeIn > 0.01)
            af += QStringLiteral("afade=t=in:st=0:d=%1,").arg(fadeIn, 0, 'f', 3);
        if (fadeOut > 0.01)
            af += QStringLiteral("afade=t=out:st=%1:d=%2,")
                      .arg(std::max(0.0, disp - fadeOut), 0, 'f', 3).arg(fadeOut, 0, 'f', 3);
        filters << QStringLiteral("[%1:a]%2aformat=sample_rates=44100:channel_layouts=stereo,"
                                   "asetpts=PTS-STARTPTS[a%1]").arg(aIn).arg(af);
        concatA << QStringLiteral("[a%1]").arg(aIn);
    }

    // 画面没有 concat：所有片段（含主轨道）都按时间窗叠加到垫底画布上（见「叠加」部分）
    QString graph = filters.join(QLatin1Char(';'));
    if (!stack.isEmpty()) graph += QLatin1Char(';') + stack.join(QLatin1Char(';'));

    // ── 文字叠加 ──
    // 每条文字是一张与导出画面同尺寸的透明图片（由界面按同样的排版渲染），
    // 在它的时间范围内整幅盖到画面上，位置和大小与预览一致。
    // 图片以两种方式交给视频工具：能读 PNG 时直接用界面存好的 PNG 文件；
    // 不能时（Windows 版没有 PNG 解码器）把界面渲染的图像按原始像素写成文件，
    // 这种文件不需要任何图片解码器。
    const int textFilterStart = filters.size();
    int overlayIndex = 0;
    const QVariantList texts = options.value("texts").toList();
    const bool textPngReadable = !texts.isEmpty() && toolSupports(ffmpeg, "decoders", "png");
    for (const QVariant& v : texts) {
        const QVariantMap t = v.toMap();
        const QString png = t.value("path").toString();
        const QImage textImage = t.value("image").value<QImage>();
        const double start = t.value("start").toDouble();
        const double end = t.value("end").toDouble();
        if (end <= start) continue;
        // 输入序号 = 目前已经加入的输入个数
        const int inputIndex = static_cast<int>(args.count(QStringLiteral("-i")));
        if (textPngReadable && !png.isEmpty() && QFileInfo::exists(png)) {
            // 图片循环显示到成片结束，再由 enable 决定哪些时刻盖上去
            args << QStringLiteral("-loop") << QStringLiteral("1")
                 << QStringLiteral("-framerate") << QString::number(fps)
                 << QStringLiteral("-t") << timeArg(m_exportTotal)
                 << QStringLiteral("-i") << png;
        } else {
            // 原始像素文件：宽 × 高 × 4 字节，每个像素依次是 R、G、B、A（A 不预乘）。
            // 只有一帧；叠加滤镜在第二路画面结束后会沿用最后一帧，文字一直盖到成片结束。
            if (textImage.isNull()) continue;
            const QImage rgba = textImage.convertToFormat(QImage::Format_RGBA8888);
            const QString raw = QDir::temp().filePath(
                QStringLiteral("playerx_edit_text_%1.rgba").arg(overlayIndex));
            QFile f(raw);
            if (!f.open(QIODevice::WriteOnly)) continue;
            for (int y = 0; y < rgba.height(); ++y)
                f.write(reinterpret_cast<const char*>(rgba.constScanLine(y)), rgba.width() * 4);
            f.close();
            m_exportTempFiles.append(raw);
            args << QStringLiteral("-f") << QStringLiteral("rawvideo")
                 << QStringLiteral("-pix_fmt") << QStringLiteral("rgba")
                 << QStringLiteral("-s") << QStringLiteral("%1x%2").arg(rgba.width()).arg(rgba.height())
                 << QStringLiteral("-i") << raw;
        }
        const QString tag = QStringLiteral("tx%1").arg(overlayIndex);
        const QString next = QStringLiteral("[vtx%1]").arg(overlayIndex);
        // 文字图片按屏幕像素渲染，可能比导出画面大：先缩放到导出画面的尺寸，再整幅叠加
        filters << QStringLiteral("[%1:v]scale=%2:%3,format=rgba[%4]")
                       .arg(inputIndex).arg(width).arg(height).arg(tag)
                << QStringLiteral("%1[%2]overlay=0:0:enable='between(t,%3,%4)'%5")
                       .arg(lastVideo).arg(tag)
                       .arg(start, 0, 'f', 3).arg(end, 0, 'f', 3).arg(next);
        lastVideo = next;
        ++overlayIndex;
    }
    if (overlayIndex > 0)
        graph += QLatin1Char(';') + filters.mid(textFilterStart).join(QLatin1Char(';'));

    if (anyAudio) {
        graph += QLatin1Char(';') + concatA.join(QString())
               + QStringLiteral("concat=n=%1:v=0:a=1[aout]").arg(concatA.size());
        // 与上层轨道的声音混合后，主轨道的声音已经成为混音的一路输入，最终输出是混音的结果
        if (audioOut.isEmpty()) audioOut = QStringLiteral("[aout]");
    }

    args << QStringLiteral("-filter_complex") << graph
         << QStringLiteral("-map") << lastVideo;
    // 成片长度固定为主轨道的长度（任何一段画面都不应把它拖长）
    args << QStringLiteral("-t") << timeArg(baseTotal);
    if (!audioOut.isEmpty()) {
        args << QStringLiteral("-map") << audioOut
             << QStringLiteral("-c:a") << QStringLiteral("aac")
             << QStringLiteral("-b:a") << QStringLiteral("160k");
    }
    if (encodeWithMpeg4)
        args << QStringLiteral("-c:v") << QStringLiteral("mpeg4")
             << QStringLiteral("-q:v") << QStringLiteral("2");
    else
        args << QStringLiteral("-c:v") << QStringLiteral("libx264")
             << QStringLiteral("-preset") << QStringLiteral("veryfast")
             << QStringLiteral("-crf") << QStringLiteral("20");
    args << QStringLiteral("-pix_fmt") << QStringLiteral("yuv420p")
         << QStringLiteral("-movflags") << QStringLiteral("+faststart")
         << QStringLiteral("-progress") << QStringLiteral("pipe:1")
         << QStringLiteral("-nostats")
         << QStringLiteral("-y") << m_exportPath;

    m_exportFailed = false;
    m_exportError.clear();
    qDebug() << "[MediaEdit] export:" << ffmpeg << args;
    QProcess* proc = new QProcess(this);
    m_exportProc = proc;
    connect(proc, &QProcess::readyRead, this, &MediaEditBridge::onExportBytes);
    connect(proc, &QProcess::finished, this, &MediaEditBridge::onExportFinished);
    proc->start(ffmpeg, args);
}

void MediaEditBridge::cancelExport()
{
    clearExportTempFiles();
    if (!m_exportProc) return;
    QProcess* proc = m_exportProc;
    m_exportProc = nullptr;
    proc->disconnect(this);
    proc->kill();
    proc->deleteLater();
    if (!m_exportPath.isEmpty()) QFile::remove(m_exportPath);
    m_exportPath.clear();
}

void MediaEditBridge::onExportBytes()
{
    if (!m_exportProc || m_exportTotal <= 0.0) return;
    // ffmpeg 以「键=值」逐行报告进度；out_time 是成片已经处理到的位置
    const QList<QByteArray> lines = m_exportProc->readAllStandardOutput().split('\n');
    for (const QByteArray& line : lines) {
        if (!line.startsWith("out_time=")) continue;
        const QList<QByteArray> parts = line.mid(9).trimmed().split(':');
        if (parts.size() != 3) continue;
        bool ok = false;
        const double h = parts[0].toDouble(&ok);
        if (!ok) continue;
        const double t = h * 3600.0 + parts[1].toDouble() * 60.0 + parts[2].toDouble();
        emit exportProgress(std::min(1.0, t / m_exportTotal));
    }
    // 出错信息在标准错误里，记下第一行原因
    const QByteArray err = m_exportProc->readAllStandardError();
    if (!m_exportFailed) {
        for (const QByteArray& line : err.split('\n')) {
            const QByteArray t = line.trimmed();
            if (t.startsWith("Error") || t.contains("Conversion failed")
                || t.contains("Invalid") || t.contains("No such filter")) {
                m_exportFailed = true;
                m_exportError = QString::fromLocal8Bit(t);
                break;
            }
        }
    }
}

void MediaEditBridge::onExportFinished()
{
    if (!m_exportProc) return;          // 已被取消
    QProcess* proc = m_exportProc;
    m_exportProc = nullptr;
    const int code = proc->exitCode();
    const QString path = m_exportPath;
    m_exportPath.clear();
    clearExportTempFiles();
    // 结束前最后一段输出里可能才有出错原因
    const QByteArray rest = proc->readAllStandardError();
    proc->deleteLater();
    if (!m_exportFailed) {
        for (const QByteArray& line : rest.split('\n')) {
            const QByteArray t = line.trimmed();
            if (t.startsWith("Error") || t.contains("Conversion failed")
                || t.contains("Invalid") || t.contains("No such filter")) {
                m_exportFailed = true;
                m_exportError = QString::fromLocal8Bit(t);
                break;
            }
        }
    }

    const bool ok = code == 0 && QFileInfo::exists(path) && !m_exportFailed;
    if (ok) {
        emit exportProgress(1.0);
        emit exportFinished(true, path, QString());
    } else {
        QFile::remove(path);
        QString reason = m_exportError;
        if (reason.isEmpty()) {
            // 没有明确的原因时，给出退出码与最后一行输出
            const QList<QByteArray> lines = rest.split('\n');
            for (int i = lines.size() - 1; i >= 0; --i) {
                const QByteArray t = lines.at(i).trimmed();
                if (!t.isEmpty()) { reason = QString::fromLocal8Bit(t); break; }
            }
            reason = QStringLiteral("视频工具异常退出（代码 %1）").arg(code)
                     + (reason.isEmpty() ? QString() : QStringLiteral("：") + reason);
        }
        if (reason.size() > 200) reason = reason.left(200) + QStringLiteral("…");
        emit exportFinished(false, QString(), QStringLiteral("导出失败：") + reason);
    }
}
