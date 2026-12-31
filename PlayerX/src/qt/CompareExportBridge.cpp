// CompareExportBridge.cpp — 播放对比「导出对比视频」实现
//
// 导出方式（QML「播放对比 ▸ 导出对比视频」菜单）：
//   · 高保真 mp4 / 完整还原：主视频网格 xstack 并排（默认）
//   · 滑动导出：2 路 blend 分割线往复
//   · 含参考图：参考图侧栏的静帧作为左侧一列，与主视频网格一起 xstack，
//     输出「整个播放窗口」的画幅；主观还原即可，不追求逐像素无损。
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
QString makeOutPath(const QString& dir, bool slideMode, bool withRefs) {
    const QString stamp = QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss"));
    const QString prefix = slideMode ? QStringLiteral("compare_slide_")
                         : withRefs ? QStringLiteral("compare_with_refs_")
                         : QStringLiteral("compare_");
    QString p = QDir(dir).filePath(prefix + stamp + QStringLiteral(".mp4"));
    for (int i = 2; QFileInfo::exists(p) && i < 100; ++i)
        p = QDir(dir).filePath(prefix + stamp + QStringLiteral("_%1.mp4").arg(i));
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
                                      double duration, bool lossless,
                                      bool slideMode, double slideSpeed,
                                      const QStringList& refImages) {
    if (m_exporting) return false;              // 一次只允许一个导出进程
    if (paths.isEmpty() || rows < 1 || cols < 1) return false;

    // 滑动模式只对恰好两路有意义：与界面"滑动对比（仅 2 路）"保持一致。
    // 非 2 路时静默退回普通的 xstack 并排导出，不报错打断用户。
    if (slideMode && paths.size() != 2) slideMode = false;

    // 「含参考图」是并排布局的扩展，与滑动模式互斥；有参考图时强制走高保真，
    // 因为静帧输入 + xstack 缩放本就做数学无损没有意义（用户要求主观还原即可）。
    QStringList refs;
    for (const QString& r : refImages)
        if (QFileInfo::exists(r)) refs << r;
    const bool withRefs = !refs.isEmpty() && !slideMode;
    if (withRefs) lossless = false;

    static const QStringList kImageExts = {
        "png", "jpg", "jpeg", "bmp", "webp", "tiff", "tif",
        "gif", "svg", "heic", "heif", "avif"
    };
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
                                            "color_transfer,color_space,color_range,codec_name"),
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
            // 取第一路显式声明的色彩标记作为整份输出标记；静态图片按 sRGB/BT.709 处理，
            // 不让 PNG 的 gbr .pm 之类标记污染 H.264 输出。
            if (probeCount == 0 && !kImageExts.contains(QFileInfo(p).suffix().toLower())) {
                colorPrimaries = kv.value(QStringLiteral("color_primaries"));
                colorTransfer  = kv.value(QStringLiteral("color_transfer"));
                colorSpace     = kv.value(QStringLiteral("color_space"));
                colorRange     = kv.value(QStringLiteral("color_range"));
            }
            ++probeCount;
        }
        if (maxW > 0 && maxH > 0) { cellW = maxW; cellH = maxH; }
    }
    auto validColor = [](const QString& v) -> bool {
        return !v.isEmpty() && v != QStringLiteral("unknown")
            && v != QStringLiteral("gbr") && v != QStringLiteral("smpte170m")
            && v != QStringLiteral("smpte240m") && v != QStringLiteral("bt470bg");
    };
    if (!validColor(colorPrimaries)) colorPrimaries = QStringLiteral("bt709");
    if (!validColor(colorTransfer))  colorTransfer  = QStringLiteral("bt709");
    if (!validColor(colorSpace))     colorSpace     = QStringLiteral("bt709");
    if (colorRange.isEmpty() || colorRange == QStringLiteral("unknown")
        || colorRange == QStringLiteral("gbr"))
        colorRange = QStringLiteral("tv");
    // 编码尺寸要求偶数（yuv420p），向上取偶
    cellW += (cellW & 1);
    cellH += (cellH & 1);

    QStringList args;
    args << QStringLiteral("-hide_banner") << QStringLiteral("-loglevel") << QStringLiteral("error")
         << QStringLiteral("-y")
         // 让 ffmpeg 定时把 out_time_ms 写到 stdout，QML 侧据此显示真实进度条。
         // 不加 -nostats：progress 与 stats 是两套独立输出，互不干扰。
         << QStringLiteral("-progress") << QStringLiteral("pipe:1");
    // 对比通道本身可能是图片：与参考图一样按 -loop 1 静帧输入，
    // 保证持续整个导出时长，不会只出一帧。
    for (const QString& p : paths) {
        if (kImageExts.contains(QFileInfo(p).suffix().toLower()))
            args << QStringLiteral("-loop") << QStringLiteral("1")
                 << QStringLiteral("-framerate") << QStringLiteral("30");
        args << QStringLiteral("-i") << p;
    }
    // 「含参考图」：参考图作为静帧输入接在所有视频之后（视频索引不变，
    // xstack 的 layout 只按 label 顺序摆位，与输入先后无关）。
    // -loop 1 让单张图片持续整个时长，避免只出现一帧。
    if (withRefs) {
        for (const QString& r : refs)
            args << QStringLiteral("-loop") << QStringLiteral("1")
                 << QStringLiteral("-framerate") << QStringLiteral("30")
                 << QStringLiteral("-i") << r;
    }

    // ── filtergraph：能不做转换就不做 ────────────────────────────────────
    // 同尺寸 + 同 pix_fmt（本项目对比场景的常态）→ 每路只做 setsar=1，
    // 直接喂给 xstack，像素值完全不变。只有尺寸不一致才补 scale/pad。
    // 滑动模式：两路各自铺满同一画面，用 blend 按"随时间来回扫的分割线"
    // 取左路/右路，中间画一条 2px 白线 —— 与界面 SliderCompareItem 的语义
    // 一致（左半取左路、右半取右路、分割线 1 物理像素白线）。
    //   · 「含参考图」：参考图静帧各占一个 cellW×cellH 纵向堆叠成左侧一列，
    //     视频网格整体右移一列，用同一个 xstack 拼出「整个播放窗口」画幅。
    //     静帧必然要 scale/pad，故不追求逐像素无损（用户要求主观还原即可）。
    QStringList chains;
    QStringList labels;
    // 「含参考图」时所有输入统一 scale/pad 到 cellW×cellH，保证 xstack 各输入
    // 尺寸/像素格式一致；否则（同尺寸同 pix_fmt 的常态）只做 setsar=1 不动像素。
    // 含参考图、或对比通道混有静态图片时，统一 scale/pad 到 cellW×cellH，
    // 保证 xstack / overlay 各输入尺寸与像素格式一致。
    bool hasImageChannel = false;
    for (const QString& p : paths)
        if (kImageExts.contains(QFileInfo(p).suffix().toLower())) { hasImageChannel = true; break; }
    const bool forceScale = withRefs || hasImageChannel;
    for (int i = 0; i < n; ++i) {
        const QString lab = QStringLiteral("v%1").arg(i);
        labels << QStringLiteral("[%1]").arg(lab);
        if (!forceScale && allSameSize && allSamePixFmt) {
            chains << QStringLiteral("[%1:v]setsar=1[%2]").arg(i).arg(lab);
        } else {
            chains << QStringLiteral("[%1:v]format=yuv420p,"
                                     "scale=%2:%3:force_original_aspect_ratio=decrease,"
                                     "pad=%2:%3:(ow-iw)/2:(oh-ih)/2:color=black,"
                                     "setsar=1[%4]")
                      .arg(i).arg(cellW).arg(cellH).arg(lab);
        }
    }
    // 参考图静帧输入：索引从 n 开始（视频输入之后）。
    // 参考列按「侧栏比例」单独定尺寸：宽度取半个视频 cell（约为竖图宽度），
    // 高度 = 视频网格总高 / 参考图张数，N 张纵向正好铺满整列、不留大片黑边，
    // 贴近屏幕上参考图侧栏的观感（主观还原，非逐像素）。
    int refW = 0, refH = 0;
    if (withRefs) {
        refW = (cellW / 2 + 1) & ~1;                 // 偶数
        const int gridH = rows * cellH;
        refH = qMax(2, (gridH / refs.size() + 1) & ~1);
        for (int k = 0; k < refs.size(); ++k) {
            const QString lab = QStringLiteral("r%1").arg(k);
            labels << QStringLiteral("[%1]").arg(lab);
            chains << QStringLiteral("[%1:v]format=yuv420p,"
                                     "scale=%2:%3:force_original_aspect_ratio=decrease,"
                                     "pad=%2:%3:(ow-iw)/2:(oh-ih)/2:color=black,"
                                     "setsar=1[%4]")
                      .arg(n + k).arg(refW).arg(refH).arg(lab);
        }
    }
    if (slideMode) {
        // 滑动导出加速：不使用逐像素 blend 表达式（每帧每个像素都要算三角波 +
        // 多层 if，1080p 下非常慢，10 秒片段实测约 20 秒）。
        // 改为 overlay + drawbox：
        //   · 主输入 B 全幅铺底；
        //   · 输入 A 作为 overlay 按三角波横向移动，x=0 时几乎全 B，x=W 时全 A；
        //   · drawbox 在分割线位置画 5px 黑描边 + 3px 白线。
        // 分割线轨迹与界面滑动对比一致（T=0 在 x=0、T=S 到 x=W、T=2S 回到 0），
        // 但只有矩形合成与画线，CPU 开销大幅下降，10 秒实测约 1.6 秒。
        const double S = slideSpeed > 0 ? slideSpeed : 2.0;
        const QString P = QString::number(2.0 * S, 'f', 3);
        // 注意：overlay/drawbox 表达式的时间变量是小写 t（旧 blend 用大写 T）；
        // drawbox 若直接串在动态 overlay 后面，其时间变量不会再随主视频推进，
        // 会导致白线停在固定位置。这里把分割线做成独立的小图层，再用同一个
        // 动态 overlay 移动它；矩形合成仍是矩形级操作，10 秒实测约 1.6 秒。
        const QString splitX = QStringLiteral("(trunc(%1*(1-abs(2*mod(t,%2)/%2-1))/2)*2)")
                                   .arg(cellW).arg(P);
        const QString splitXBlack = QStringLiteral("(%1-1)").arg(splitX);
        chains << QStringLiteral("%1%2overlay=x='%3':y=0:format=auto[slideBase]")
                  .arg(labels.value(1), labels.value(0), splitX);
        // 5px 黑描边 + 3px 白线（与旧版观感一致），作为独立可移动图层
        chains << QStringLiteral("color=c=black:s=5x%1:r=30,drawbox=x=1:y=0:w=3:h=ih:color=white:t=fill[slideLine]")
                  .arg(cellH);
        chains << QStringLiteral("[slideBase][slideLine]overlay=x='%1':y=0:shortest=1[v]")
                  .arg(splitXBlack);
    } else {
        // xstack 布局：视频网格按行列从左到右、从上到下；「含参考图」时
        // 参考图静帧纵向堆叠在最左一列，视频网格整体右移 cellW。
        QStringList layout;
        const int xOffset = withRefs ? refW : 0;
        for (int i = 0; i < n; ++i) {
            const int r = i / cols, c = i % cols;
            layout << QStringLiteral("%1_%2").arg(xOffset + c * cellW).arg(r * cellH);
        }
        if (withRefs) {
            for (int k = 0; k < refs.size(); ++k)
                layout << QStringLiteral("0_%1").arg(k * refH);
        }
        chains << QStringLiteral("%1xstack=inputs=%2:layout=%3:fill=black[v]")
                  .arg(labels.join(QString()), QString::number(labels.size()),
                       layout.join(QStringLiteral("|")));
    }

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
        // 滑动模式输出单路尺寸；并排模式输出整个网格；「含参考图」再补上
        // 参考列（宽度 1 个 cell、高度 max(参考张数, 网格行数) 个 cell）。
        double areaScale = slideMode ? 1.0 : double(rows) * double(cols);
        if (withRefs)
            areaScale += double(refW) * double(refH) * double(refs.size())
                       / double(cellW) / double(cellH);
        const double outPixels = double(cellW) * double(cellH) * areaScale;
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

    m_outPath = makeOutPath(downloadsDir(), slideMode, withRefs);
    args << m_outPath;

    m_targetDuration = duration > 0 ? duration : 0.0;
    m_progress = 0.0;
    m_progressBuf.clear();
    emit progressChanged();

    m_proc = new QProcess(this);
    QProcess* proc = m_proc;
    // ffmpeg -progress pipe:1 每 ~0.5s 输出一段 key=value，其中 out_time_ms
    // 是已编码到的微秒数。按目标时长换算成 0~1 的进度，驱动弹窗进度条。
    connect(proc, &QProcess::readyReadStandardOutput, this, [this, proc]() {
        m_progressBuf += QString::fromLocal8Bit(proc->readAllStandardOutput());
        int nl;
        while ((nl = m_progressBuf.indexOf(QLatin1Char('\n'))) >= 0) {
            const QString line = m_progressBuf.left(nl).trimmed();
            m_progressBuf.remove(0, nl + 1);
            if (!line.startsWith(QLatin1String("out_time_ms="))) continue;
            bool ok = false;
            const qint64 us = line.mid(12).toLongLong(&ok);
            if (!ok || m_targetDuration <= 0) continue;
            const double p = qBound(0.0, double(us) / 1e6 / m_targetDuration, 1.0);
            if (p > m_progress) { m_progress = p; emit progressChanged(); }
        }
    });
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

void CompareExportBridge::notifyExternalFinished(bool ok, const QString& path) {
    emit exportFinished(ok, path);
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
    m_progress = 0.0;
    emit progressChanged();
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
    m_progress = ok ? 1.0 : 0.0;
    emit progressChanged();
    emit exportingChanged();
    emit exportFinished(ok, msg);
}

