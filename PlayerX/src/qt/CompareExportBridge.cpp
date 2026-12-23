// CompareExportBridge.cpp — 播放对比「导出对比视频」实现
#include "CompareExportBridge.h"

#include <QProcess>
#include <QStandardPaths>
#include <QDir>
#include <QFileInfo>
#include <QDateTime>
#include <QDebug>

namespace {

// 与项目其它导出一致：时间戳命名，避免覆盖
QString makeOutPath(const QString& dir) {
    const QString stamp = QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmss"));
    QString p = QDir(dir).filePath(QStringLiteral("compare_%1.mp4").arg(stamp));
    for (int i = 2; QFileInfo::exists(p) && i < 100; ++i)
        p = QDir(dir).filePath(QStringLiteral("compare_%1_%2.mp4").arg(stamp).arg(i));
    return p;
}

QString encoderArgs(QStringList& args) {
    // macOS 优先硬件 H.264，其它平台（Windows）回落到 mpeg4，
    // 两者都是该 ffmpeg 构建内置、无需外部动态库。
#ifdef Q_OS_MACOS
    args << QStringLiteral("-c:v") << QStringLiteral("h264_videotoolbox")
         << QStringLiteral("-b:v") << QStringLiteral("8M");
    return QStringLiteral("h264_videotoolbox");
#else
    args << QStringLiteral("-c:v") << QStringLiteral("mpeg4")
         << QStringLiteral("-q:v") << QStringLiteral("3");
    return QStringLiteral("mpeg4");
#endif
}

} // namespace

CompareExportBridge::CompareExportBridge(QObject* parent) : QObject(parent) {}

CompareExportBridge::~CompareExportBridge() {
    cancelExport();
}

QString CompareExportBridge::findFfmpeg() {
    // 1) 项目自带的 ffmpeg 包（本机开发环境的实际位置）
    QStringList candidates;
    const QString home = QDir::homePath();
    candidates << home + QStringLiteral("/Documents/file/package/ffmpeg/ffmpeg");
    // 2) 环境变量显式指定
    const QString env = QString::fromLocal8Bit(qgetenv("PLAYERX_FFMPEG"));
    if (!env.isEmpty()) candidates.prepend(env);
    // 3) PATH 中查找
    candidates << QStringLiteral("ffmpeg");
#ifdef Q_OS_WIN
    candidates << QStringLiteral("ffmpeg.exe");
#endif
    for (const QString& c : candidates) {
        if (c == QStringLiteral("ffmpeg") || c == QStringLiteral("ffmpeg.exe")) {
            // 交给 QProcess 按 PATH 解析，用 QStandardPaths 做存在性判断
            const QString found = QStandardPaths::findExecutable(c);
            if (!found.isEmpty()) return found;
        } else if (QFileInfo::exists(c)) {
            return c;
        }
    }
    return {};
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
                                      double duration) {
    if (m_exporting) return false;              // 一次只允许一个导出进程
    if (paths.isEmpty() || rows < 1 || cols < 1) return false;

    const QString ffmpeg = findFfmpeg();
    if (ffmpeg.isEmpty()) {
        emit exportFinished(false, QStringLiteral("未找到 ffmpeg，无法导出"));
        return false;
    }

    const int n = paths.size();
    // 用 ffprobe 取各路原始尺寸，决定统一单元格尺寸（最大宽×最大高）。
    // 取不到时给一个安全默认值，scale+pad 仍可正常工作。
    int cellW = 640, cellH = 360;
    {
        const QString probe = QFileInfo(ffmpeg).absolutePath() + QStringLiteral("/ffprobe");
        if (QFileInfo::exists(probe)) {
            int maxW = 0, maxH = 0;
            for (const QString& p : paths) {
                QProcess pp;
                pp.start(probe, { QStringLiteral("-v"), QStringLiteral("error"),
                                  QStringLiteral("-select_streams"), QStringLiteral("v:0"),
                                  QStringLiteral("-show_entries"),
                                  QStringLiteral("stream=width,height"),
                                  QStringLiteral("-of"), QStringLiteral("csv=s=x:p=0"), p });
                pp.waitForFinished(3000);
                const QString out = QString::fromLocal8Bit(pp.readAllStandardOutput()).trimmed();
                const QStringList wh = out.split(QLatin1Char('x'));
                if (wh.size() >= 2) {
                    const int w = wh.at(0).toInt(), h = wh.at(1).toInt();
                    if (w > 0 && h > 0) { maxW = qMax(maxW, w); maxH = qMax(maxH, h); }
                }
            }
            if (maxW > 0 && maxH > 0) { cellW = maxW; cellH = maxH; }
        }
    }
    // 编码尺寸要求偶数（yuv420p），向上取偶
    cellW += (cellW & 1);
    cellH += (cellH & 1);

    QStringList args;
    args << QStringLiteral("-hide_banner") << QStringLiteral("-loglevel") << QStringLiteral("error")
         << QStringLiteral("-y");
    for (const QString& p : paths)
        args << QStringLiteral("-i") << p;

    // 每路统一到单元格尺寸：等比缩放到能放下，再居中补黑边；并统一帧率与像素格式
    QStringList chains;
    QStringList labels;
    for (int i = 0; i < n; ++i) {
        const QString lab = QStringLiteral("v%1").arg(i);
        labels << QStringLiteral("[%1]").arg(lab);
        chains << QStringLiteral("[%1:v]fps=30,scale=%2:%3:force_original_aspect_ratio=decrease,"
                                 "pad=%2:%3:(ow-iw)/2:(oh-ih)/2:color=black,"
                                 "setsar=1,format=yuv420p[%4]")
                  .arg(i).arg(cellW).arg(cellH).arg(lab);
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
    encoderArgs(args);
    args << QStringLiteral("-movflags") << QStringLiteral("+faststart");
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

