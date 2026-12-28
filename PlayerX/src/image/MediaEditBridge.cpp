#include "MediaEditBridge.h"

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
// 预览最多缓存的帧数：解码快于播放时丢弃多出的帧，避免越积越多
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
    args << QStringLiteral("-f") << QStringLiteral("image2pipe")
         << QStringLiteral("-vcodec") << QStringLiteral("png") << QStringLiteral("-");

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

void MediaEditBridge::requestThumb(const QString& path, int size)
{
    size = std::clamp(size, 64, 1024);
    // 同一文件、同一尺寸的请求只处理一次
    const QString key = QStringLiteral("%1|%2").arg(path).arg(size);
    if (m_thumbProc && m_thumbProc->property("pxThumbKey").toString() == key) return;
    for (const auto& q : m_thumbQueue)
        if (q.path == path && q.size == size) return;
    m_thumbQueue.append({ path, size, false });
    pumpThumbs();
}

QImage MediaEditBridge::thumbImage(const QString& path) const
{
    return m_thumbCache.value(path);
}

// 依次处理排队的缩略图请求：同一时刻只启动一个取帧进程，避免一次拉起太多
void MediaEditBridge::pumpThumbs()
{
    if (m_thumbProc || m_thumbQueue.isEmpty()) return;
    const ThumbReq req = m_thumbQueue.takeFirst();
    const QString ffmpeg = ffmpegPath();
    if (ffmpeg.isEmpty()) return;

    // 从 0.4 秒处取一帧（片头常常是黑场）；取不到时再从开头取一次
    QStringList args { QStringLiteral("-hide_banner"), QStringLiteral("-loglevel"), QStringLiteral("error") };
    if (!req.fromStart)
        args << QStringLiteral("-ss") << QStringLiteral("0.4");
    args << QStringLiteral("-i") << req.path
         << QStringLiteral("-frames:v") << QStringLiteral("1")
         << QStringLiteral("-vf")
         << QStringLiteral("scale=%1:%2:force_original_aspect_ratio=decrease")
                .arg(req.size).arg(req.size)
         << QStringLiteral("-f") << QStringLiteral("image2pipe")
         << QStringLiteral("-vcodec") << QStringLiteral("png") << QStringLiteral("-");

    QProcess* proc = new QProcess(this);
    proc->setProperty("pxThumbKey", QStringLiteral("%1|%2").arg(req.path).arg(req.size));
    m_thumbProc = proc;
    connect(proc, &QProcess::finished, this, [this, proc, req](int code, QProcess::ExitStatus) {
        // 期间被取消：结果作废
        if (m_thumbProc != proc) { proc->deleteLater(); return; }
        QImage img;
        if (code == 0) img = QImage::fromData(proc->readAllStandardOutput());
        proc->deleteLater();
        m_thumbProc = nullptr;
        if (img.isNull() && !req.fromStart) {
            m_thumbQueue.prepend({ req.path, req.size, true });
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
                                   double speed, int frameW, int frameH)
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
    m_previewClock.start(kPreviewInterval);
}

void MediaEditBridge::stopPreview()
{
    m_previewClock.stop();
    m_previewQueue.clear();
    m_previewBuf.clear();
    m_previewEnding = false;
    if (!m_previewProc) return;
    QProcess* proc = m_previewProc;
    m_previewProc = nullptr;
    proc->disconnect(this);
    proc->kill();
    proc->deleteLater();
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
        // 缓存已满时直接丢弃多出的帧，保证播放不落后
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
    QStringList concatV;
    QStringList concatA;
    bool anyAudio = false;

    // 第一遍：加入各片段的输入，并生成每段画面的处理链
    for (int i = 0; i < clips.size(); ++i) {
        const QVariantMap c = clips.at(i).toMap();
        const bool isVideo = c.value("isVideo").toBool();
        QString path = c.value("path").toString();
        // AVIF、HEIC、SVG 这类图片视频工具不一定能读：把界面传来的解码结果存成临时 PNG
        if (!isVideo && ffmpegUnreadableImage(path)) {
            const QImage img = c.value("image").value<QImage>();
            if (!img.isNull()) {
                const QString tmp = QDir::temp().filePath(
                    QStringLiteral("playerx_edit_%1.png").arg(i));
                if (img.save(tmp, "PNG")) m_exportTempFiles.append(tmp);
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

        if (isVideo) {
            args << QStringLiteral("-ss") << timeArg(tin)
                 << QStringLiteral("-t") << timeArg(srcDur)
                 << QStringLiteral("-i") << path;
        } else {
            // 图片：循环显示 disp 秒
            args << QStringLiteral("-loop") << QStringLiteral("1")
                 << QStringLiteral("-framerate") << QString::number(fps)
                 << QStringLiteral("-t") << timeArg(disp)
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
        // 再按 scale 缩放（取偶数像素，保证后续处理正常），最后居中放到导出画面上，
        // 并按 posX / posY（相对画面宽高）偏移；超出画面的部分被裁掉。
        const double scale = std::max(0.05, c.value("scale", 1.0).toDouble());
        const double offX  = std::clamp(c.value("posX", 0.0).toDouble(), -2.0, 2.0) * width;
        const double offY  = std::clamp(c.value("posY", 0.0).toDouble(), -2.0, 2.0) * height;
        QString padX = QStringLiteral("(ow-iw)/2"), padY = QStringLiteral("(oh-ih)/2");
        QString scaleFilter;
        if (std::abs(scale - 1.0) > 0.001)
            scaleFilter = QStringLiteral("scale=trunc(iw*%1/2)*2:trunc(ih*%1/2)*2,")
                              .arg(scale, 0, 'f', 4);
        // 裁剪：把画面边缘裁掉，保留的部分大小和位置都不变，空出的地方露出背景色
        //（与剪辑工作区预览一致）。做法：画面缩放之后，从它上面裁出保留的区域，
        // 再放回一张与缩放后画面同样大小的画布上原来的位置，空出的地方填成背景色。
        // 裁剪框按画面自身的方向记录（cropL/T/R/B 是从左、上、右、下裁掉的比例）；
        // 上面的旋转、翻转已经作用在画面上，所以先换算成此刻画面的方向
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
                    const int pw = static_cast<int>(std::trunc(fw * scale / 2.0)) * 2;
                    const int ph = static_cast<int>(std::trunc(fh * scale / 2.0)) * 2;
                    // 保留区域：位置与大小都取偶数像素，避免后续处理出现半像素错位
                    const int kx = static_cast<int>(std::trunc(pw * cl / 2.0)) * 2;
                    const int ky = static_cast<int>(std::trunc(ph * ct / 2.0)) * 2;
                    const int kw = std::max(2, static_cast<int>(std::trunc(pw * std::max(0.05, 1.0 - cl - cr) / 2.0)) * 2);
                    const int kh = std::max(2, static_cast<int>(std::trunc(ph * std::max(0.05, 1.0 - ct - cb) / 2.0)) * 2);
                    // pad 的宽高必须写成具体数值：crop 之后的 iw / ih 是裁剪后的小画面，不是原画面
                    cropFilter = QStringLiteral("crop=%1:%2:%3:%4,pad=%5:%6:%3:%4:color=%7,")
                                     .arg(kw).arg(kh).arg(kx).arg(ky).arg(pw).arg(ph).arg(bgColor);
                }
            }
        }
        if (std::abs(offX) > 0.01 || std::abs(offY) > 0.01) {
            padX += QStringLiteral("%1%2").arg(offX >= 0 ? QStringLiteral("+") : QString())
                                        .arg(offX, 0, 'f', 1);
            padY += QStringLiteral("%1%2").arg(offY >= 0 ? QStringLiteral("+") : QString())
                                        .arg(offY, 0, 'f', 1);
        }
        // 统一帧率与尺寸：等比缩放后补边，保证各段可以首尾相接
        vf += QStringLiteral("fps=%1,scale=%2:%3:force_original_aspect_ratio=decrease,")
                  .arg(fps).arg(width).arg(height);
        vf += scaleFilter;
        vf += cropFilter;
        // 参数依次替换编号最小的占位符，所以这里按 1、2、3… 的顺序写
        vf += QStringLiteral("pad=%1:%2:%3:%4:%5,setsar=1,format=yuv420p,")
                  .arg(width).arg(height).arg(padX).arg(padY).arg(bgColor);
        if (fadeIn > 0.01)
            vf += QStringLiteral("fade=t=in:st=0:d=%1,").arg(fadeIn, 0, 'f', 3);
        if (fadeOut > 0.01)
            vf += QStringLiteral("fade=t=out:st=%1:d=%2,")
                      .arg(std::max(0.0, disp - fadeOut), 0, 'f', 3).arg(fadeOut, 0, 'f', 3);
        vf.chop(1);     // 去掉末尾的逗号
        filters << QStringLiteral("[%1:v]%2[v%1]").arg(i).arg(vf);
        concatV << QStringLiteral("[v%1]").arg(i);
        m_exportTotal += disp;
    }

    // 第二遍：音频。视频片段用自己的音轨（裁剪、变速）；没有音轨的片段用静音补齐，
    // 这样所有片段才能拼成一条完整的音轨。静音源统一追加在片段输入之后。
    int silentInput = clips.size();
    for (int i = 0; i < clips.size(); ++i) {
        const QVariantMap c = clips.at(i).toMap();
        const bool isVideo = c.value("isVideo").toBool();
        if (isVideo && !c.value("hasAudio").toBool()) continue;   // 视频本身没有声音：不补静音
        // 音量为 0 表示静音：不参与音轨
        if (c.value("volume", 1.0).toDouble() <= 0.001) continue;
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

    QString graph = filters.join(QLatin1Char(';'))
        + QLatin1Char(';') + concatV.join(QString())
        + QStringLiteral("concat=n=%1:v=1:a=0[vout]").arg(clips.size());

    // ── 文字叠加 ──
    // 每条文字是一张与导出画面同尺寸的透明图片（由界面按同样的排版渲染），
    // 在它的时间范围内整幅盖到画面上，位置和大小与预览一致。
    const int textFilterStart = filters.size();
    QString lastVideo = QStringLiteral("[vout]");
    int overlayIndex = 0;
    const QVariantList texts = options.value("texts").toList();
    for (const QVariant& v : texts) {
        const QVariantMap t = v.toMap();
        const QString png = t.value("path").toString();
        const double start = t.value("start").toDouble();
        const double end = t.value("end").toDouble();
        if (png.isEmpty() || !QFileInfo::exists(png) || end <= start) continue;
        // 输入序号 = 目前已经加入的输入个数
        const int inputIndex = static_cast<int>(args.count(QStringLiteral("-i")));
        // 图片循环显示到成片结束，再由 enable 决定哪些时刻盖上去
        args << QStringLiteral("-loop") << QStringLiteral("1")
             << QStringLiteral("-framerate") << QString::number(fps)
             << QStringLiteral("-t") << timeArg(m_exportTotal)
             << QStringLiteral("-i") << png;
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
    }

    args << QStringLiteral("-filter_complex") << graph
         << QStringLiteral("-map") << lastVideo;
    if (anyAudio) {
        args << QStringLiteral("-map") << QStringLiteral("[aout]")
             << QStringLiteral("-c:a") << QStringLiteral("aac")
             << QStringLiteral("-b:a") << QStringLiteral("160k");
    }
    args << QStringLiteral("-c:v") << QStringLiteral("libx264")
         << QStringLiteral("-preset") << QStringLiteral("veryfast")
         << QStringLiteral("-crf") << QStringLiteral("20")
         << QStringLiteral("-pix_fmt") << QStringLiteral("yuv420p")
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
