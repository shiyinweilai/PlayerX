// CompareExportBridge.cpp — 播放对比「导出对比视频」实现
#include "CompareExportBridge.h"

#include <QProcess>
#include <QCoreApplication>
#include <QStandardPaths>
#include <QDir>
#include <QFileInfo>
#include <QDateTime>
#include <QDebug>
#include <QHash>

namespace {

// 与项目其它导出一致：时间戳命名，避免覆盖
QString makeOutPath(const QString& dir) {
    const QString stamp = QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss"));
    QString p = QDir(dir).filePath(QStringLiteral("compare_%1.mp4").arg(stamp));
    for (int i = 2; QFileInfo::exists(p) && i < 100; ++i)
        p = QDir(dir).filePath(QStringLiteral("compare_%1_%2.mp4").arg(stamp).arg(i));
    return p;
}

void encoderArgs(QStringList& args, long long bps) {
    // macOS 优先硬件 H.264，其它平台（Windows）回落到 mpeg4，
    // 两者都是该 ffmpeg 构建内置、无需外部动态库。
#ifdef Q_OS_MACOS
    args << QStringLiteral("-c:v") << QStringLiteral("h264_videotoolbox")
         << QStringLiteral("-b:v") << QString::number(bps);
#else
    Q_UNUSED(bps);
    args << QStringLiteral("-c:v") << QStringLiteral("mpeg4")
         << QStringLiteral("-q:v") << QStringLiteral("2");
#endif
}

} // namespace

CompareExportBridge::CompareExportBridge(QObject* parent) : QObject(parent) {}

CompareExportBridge::~CompareExportBridge() {
    cancelExport();
}

// 导出用的 CLI 随 App 分发，位置随平台不同：
//   macOS  → <bundle>/Contents/Resources/ffmpeg/
//   Windows→ <exe 同目录>/ffmpeg/
// QCoreApplication::applicationDirPath() 在 macOS bundle 里指向 Contents/MacOS，
// 所以往上退一级再拼 Resources。
static QString bundledToolDir() {
#ifdef Q_OS_MACOS
    return QDir(QCoreApplication::applicationDirPath()).absoluteFilePath(
        QStringLiteral("../Resources/ffmpeg"));
#else
    return QDir(QCoreApplication::applicationDirPath()).absoluteFilePath(
        QStringLiteral("ffmpeg"));
#endif
}

#ifdef Q_OS_WIN
static const char* kFfmpegName = "ffmpeg.exe";
static const char* kFfprobeName = "ffprobe.exe";
#else
static const char* kFfmpegName = "ffmpeg";
static const char* kFfprobeName = "ffprobe";
#endif

QString CompareExportBridge::findFfmpeg() {
    QStringList candidates;
    // 1) App 内置（随发布包分发，用户机上的唯一可靠来源）。
    //    由 scripts/build_ffmpeg.py 产出 install/bin/ffmpeg，CMake 拷进 bundle。
    candidates << QDir(bundledToolDir()).filePath(QLatin1String(kFfmpegName));
    // 2) 环境变量显式指定
    const QString env = QString::fromLocal8Bit(qgetenv("PLAYERX_FFMPEG"));
    if (!env.isEmpty()) candidates.prepend(env);
    // 3) PATH 中查找
    candidates << QLatin1String(kFfmpegName);
    for (const QString& c : candidates) {
        if (c == QLatin1String(kFfmpegName)) {
            // 交给 QProcess 按 PATH 解析，用 QStandardPaths 做存在性判断
            const QString found = QStandardPaths::findExecutable(c);
            if (!found.isEmpty()) return found;
        } else if (QFileInfo::exists(c)) {
            return c;
        }
    }
    return {};
}

// ffprobe 与 ffmpeg 同名同目录分发；找不到时返回空（探测段会走安全默认值）。
static QString findFfprobe(const QString& ffmpeg) {
    const QString bundled = QDir(bundledToolDir()).filePath(QLatin1String(kFfprobeName));
    if (QFileInfo::exists(bundled)) return bundled;
    const QString sibling = QFileInfo(ffmpeg).absolutePath()
                            + QLatin1Char('/') + QLatin1String(kFfprobeName);
    if (QFileInfo::exists(sibling)) return sibling;
    return QStandardPaths::findExecutable(QLatin1String(kFfprobeName));
}

QString CompareExportBridge::downloadsDir() {
    QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    if (dir.isEmpty()) dir = QDir::homePath() + QStringLiteral("/Downloads");
    QDir().mkpath(dir);
    return dir;
}

bool CompareExportBridge::ffmpegAvailable() const {
    return !findFfmpeg().isEmpty();
}

bool CompareExportBridge::startExport(const QStringList& paths, int rows, int cols,
                                      double duration, bool lossless) {
    if (m_exporting) return false;              // 一次只允许一个导出进程
    if (paths.isEmpty() || rows < 1 || cols < 1) return false;

    const QString ffmpeg = findFfmpeg();
    if (ffmpeg.isEmpty()) {
        emit exportFinished(false, QStringLiteral("未找到 ffmpeg，无法导出"));
        return false;
    }

    const int n = paths.size();

    // ── 探测各路元数据：尺寸 / 像素格式 / 色彩标记 ──────────────────────
    // 完整还原的关键：尽量不要动原始像素。xstack 要求各输入尺寸一致，
    // 所以只有当尺寸真的不同时才做 scale/pad；像素格式一致时不加 format，
    // 否则 swscale 的 YUV→YUV 转换会改动像素值并可能重算色彩矩阵（实测
    // 这一步会把 PSNR 从 inf 拉到 37dB，是"色差明显"的主因）。
    int cellW = 640, cellH = 360;
    bool allSameSize = true;
    bool allSamePixFmt = true;
    QString commonPixFmt;
    QString colorPrimaries, colorTransfer, colorSpace, colorRange;
    const QString probe = findFfprobe(ffmpeg);
    if (QFileInfo::exists(probe)) {
        int maxW = 0, maxH = 0, probeCount = 0;
        for (const QString& p : paths) {
            QProcess pp;
            pp.start(probe, { QStringLiteral("-v"), QStringLiteral("error"),
                              QStringLiteral("-select_streams"), QStringLiteral("v:0"),
                              QStringLiteral("-show_entries"),
                              QStringLiteral("stream=width,height,pix_fmt,color_primaries,"
                                            "color_transfer,color_space,color_range"),
                              QStringLiteral("-of"),
                              QStringLiteral("default=noprint_wrappers=1:nokey=0"), p });
            pp.waitForFinished(3000);
            const QString out = QString::fromLocal8Bit(pp.readAllStandardOutput()).trimmed();
            QHash<QString, QString> kv;
            for (const QString& line : out.split(QLatin1Char('\n'))) {
                const int eq = line.indexOf(QLatin1Char('='));
                if (eq > 0) kv.insert(line.left(eq), line.mid(eq + 1));
            }
            const int w = kv.value(QStringLiteral("width")).toInt();
            const int h = kv.value(QStringLiteral("height")).toInt();
            if (w > 0 && h > 0) {
                maxW = qMax(maxW, w); maxH = qMax(maxH, h);
                if (probeCount == 0) { cellW = w; cellH = h; }
                else if (w != cellW || h != cellH) allSameSize = false;
            }
            const QString pf = kv.value(QStringLiteral("pix_fmt"));
            if (!pf.isEmpty()) {
                if (probeCount == 0) commonPixFmt = pf;
                else if (pf != commonPixFmt) allSamePixFmt = false;
            }
            // 取第一路显式声明的色彩标记作为整份输出标记；未标记时按 HD 惯例用 bt709/tv
            if (probeCount == 0) {
                colorPrimaries = kv.value(QStringLiteral("color_primaries"));
                colorTransfer  = kv.value(QStringLiteral("color_transfer"));
                colorSpace     = kv.value(QStringLiteral("color_space"));
                colorRange     = kv.value(QStringLiteral("color_range"));
            }
            ++probeCount;
        }
        if (maxW > 0 && maxH > 0) { cellW = maxW; cellH = maxH; }
    }
    if (colorPrimaries.isEmpty() || colorPrimaries == QStringLiteral("unknown"))
        colorPrimaries = QStringLiteral("bt709");
    if (colorTransfer.isEmpty() || colorTransfer == QStringLiteral("unknown"))
        colorTransfer = QStringLiteral("bt709");
    if (colorSpace.isEmpty() || colorSpace == QStringLiteral("unknown"))
        colorSpace = QStringLiteral("bt709");
    if (colorRange.isEmpty() || colorRange == QStringLiteral("unknown"))
        colorRange = QStringLiteral("tv");
    // 编码尺寸要求偶数（yuv420p），向上取偶
    cellW += (cellW & 1);
    cellH += (cellH & 1);

    QStringList args;
    args << QStringLiteral("-hide_banner") << QStringLiteral("-loglevel") << QStringLiteral("error")
         << QStringLiteral("-y");
    for (const QString& p : paths)
        args << QStringLiteral("-i") << p;

    // ── filtergraph：能不做转换就不做 ────────────────────────────────────
    // 同尺寸 + 同 pix_fmt（本项目对比场景的常态）→ 每路只做 setsar=1，
    // 直接喂给 xstack，像素值完全不变。只有尺寸不一致才补 scale/pad。
    QStringList chains;
    QStringList labels;
    for (int i = 0; i < n; ++i) {
        const QString lab = QStringLiteral("v%1").arg(i);
        labels << QStringLiteral("[%1]").arg(lab);
        if (allSameSize && allSamePixFmt) {
            chains << QStringLiteral("[%1:v]setsar=1[%2]").arg(i).arg(lab);
        } else {
            chains << QStringLiteral("[%1:v]scale=%2:%3:force_original_aspect_ratio=decrease,"
                                     "pad=%2:%3:(ow-iw)/2:(oh-ih)/2:color=black,"
                                     "setsar=1[%4]")
                      .arg(i).arg(cellW).arg(cellH).arg(lab);
        }
    }
    // xstack 布局：按行列顺序从左到右、从上到下排布
    QStringList layout;
    for (int i = 0; i < n; ++i) {
        const int r = i / cols, c = i % cols;
        layout << QStringLiteral("%1_%2").arg(c * cellW).arg(r * cellH);
    }
    chains << QStringLiteral("%1xstack=inputs=%2:layout=%3:fill=black[v]")
              .arg(labels.join(QString()), QString::number(n), layout.join(QStringLiteral("|")));

    args << QStringLiteral("-filter_complex") << chains.join(QStringLiteral(";"))
         << QStringLiteral("-map") << QStringLiteral("[v]");
    // 只输出完整播放一次：明确截断，不循环
    if (duration > 0)
        args << QStringLiteral("-t") << QString::number(duration, 'f', 3);

    // ── 编码：两档 ───────────────────────────────────────────────────────
    // 完整还原档：libx264 -qp 0 是 H.264 数学无损，输出 mp4。相比原来的
    // ffv1/mkv，编码与容器都是主流播放器体系原生支持的，解决"mkv 默认播不了"。
    // 注意 H.264 无损只能用 High 4:4:4 Predictive profile（x264 明确
    // --profile high 为 No lossless），这是标准限制，但仍是标准 H.264 码流。
    // 高保真档：mp4 + 硬件 H.264，码率按输出面积动态给，显式写色彩标记。
    bool useX264Lossless = false;
    if (lossless) {
        // 轻量探测该 ffmpeg 是否带 libx264（不同部署环境可能只有原版 CLI）
        QProcess cap;
        cap.start(ffmpeg, { QStringLiteral("-hide_banner"), QStringLiteral("-encoders") });
        cap.waitForFinished(3000);
        useX264Lossless = QString::fromLocal8Bit(cap.readAllStandardOutput())
                          .contains(QStringLiteral("libx264"));
        if (useX264Lossless) {
            args << QStringLiteral("-c:v") << QStringLiteral("libx264")
                 << QStringLiteral("-qp")  << QStringLiteral("0")
                 << QStringLiteral("-preset") << QStringLiteral("medium")
                 << QStringLiteral("-pix_fmt") << QStringLiteral("yuv420p")
                 << QStringLiteral("-fps_mode") << QStringLiteral("passthrough")
                 << QStringLiteral("-movflags") << QStringLiteral("+faststart");
        } else {
            // 无 libx264（如 Windows 内置 CLI）：不产用户播不了的 ffv1/mkv，
            // 改为该 ffmpeg 一定自带的高质量软件编码 mp4（视觉无损级别），
            // 容器与编码都是主流播放器体系支持的。
            args << QStringLiteral("-c:v") << QStringLiteral("mpeg4")
                 << QStringLiteral("-q:v") << QStringLiteral("2")
                 << QStringLiteral("-fps_mode") << QStringLiteral("passthrough")
                 << QStringLiteral("-movflags") << QStringLiteral("+faststart");
        }
    } else {
        const double outPixels = double(cellW) * double(cellH) * double(rows) * double(cols);
        const long long bps = qBound<long long>(8000000LL,
                                qint64(outPixels * 1.5), 80000000LL);
        encoderArgs(args, bps);
        args << QStringLiteral("-movflags") << QStringLiteral("+faststart");
    }
    // 色彩标记：只给有损 mp4 档显式写全，播放器不再靠分辨率猜矩阵（色差关键修复）。
    // 无损档绝不写：实测 -color_range tv 会让编码器对像素做色彩范围重算，
    // 把逐像素无损（PSNR inf）破坏成 37~40dB，与"完整还原"目标相悖。
    if (!lossless) {
        args << QStringLiteral("-color_primaries") << colorPrimaries
             << QStringLiteral("-color_trc")      << colorTransfer
             << QStringLiteral("-colorspace")     << colorSpace
             << QStringLiteral("-color_range")    << colorRange;
    }

    m_outPath = makeOutPath(downloadsDir());
    args << m_outPath;

    m_proc = new QProcess(this);
    QProcess* proc = m_proc;
    connect(proc, &QProcess::errorOccurred, this,
            [this](QProcess::ProcessError) {
                finish(false, QStringLiteral("ffmpeg 启动失败"));
            });
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, proc](int code, QProcess::ExitStatus) {
                const QString err = QString::fromLocal8Bit(proc->readAllStandardError()).trimmed();
                if (code == 0 && QFileInfo::exists(m_outPath))
                    finish(true, m_outPath);
                else
                    finish(false, err.isEmpty()
                           ? QStringLiteral("ffmpeg 退出码 %1").arg(code) : err);
            });

    m_exporting = true;
    emit exportingChanged();
    proc->start(ffmpeg, args);
    return true;
}

void CompareExportBridge::cancelExport() {
    if (!m_proc) return;
    QProcess* proc = m_proc;
    m_proc = nullptr;
    disconnect(proc, nullptr, this, nullptr);
    if (proc->state() != QProcess::NotRunning) {
        proc->kill();
        proc->waitForFinished(1000);
    }
    proc->deleteLater();
    if (m_exporting) {
        m_exporting = false;
        emit exportingChanged();
    }
}

void CompareExportBridge::finish(bool ok, const QString& msg) {
    if (!m_exporting && !m_proc) return;   // errorOccurred 与 finished 可能都来，去重
    if (m_proc) {
        disconnect(m_proc, nullptr, this, nullptr);
        m_proc->deleteLater();
        m_proc = nullptr;
    }
    m_exporting = false;
    emit exportingChanged();
    emit exportFinished(ok, msg);
}

