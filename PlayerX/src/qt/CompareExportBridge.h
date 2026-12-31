#pragma once
/**
 * CompareExportBridge.h — 播放对比「导出对比视频」的独立 QML 桥接
 *
 * 目标：把当前播放对比窗口里并排显示的 N 路视频，用 ffmpeg 离线拼成
 * 一路视频文件（xstack 网格布局），只输出完整播放一次，落到下载目录，
 * 供展示给客户，替代人工录屏。
 *
 * 设计原则（保证不影响任何现有功能）：
 *   - 完全独立：只接收 QML 传入的文件路径列表与行列数，不持有 Engine、
 *     不读播放状态、不改 loopEnabled、不触碰 rb_player_engine 任何接口；
 *   - 纯离线：QProcess 起 ffmpeg CLI 做滤镜拼接 + 编码，不占播放线程；
 *   - 单次播放：用 -t 明确截断到传入的 duration，不循环、不 shortest 抖动；
 *   - 生命周期：一次只允许一个导出进程，重复点击直接忽略。
 */

#include <QObject>
#include <QString>
#include <QStringList>

class QProcess;

class CompareExportBridge : public QObject {
    Q_OBJECT

public:
    explicit CompareExportBridge(QObject* parent = nullptr);
    ~CompareExportBridge() override;

    Q_PROPERTY(bool exporting READ exporting NOTIFY exportingChanged)
    // 导出进度 0.0~1.0（由 ffmpeg -progress 的 out_time_ms / 目标时长推算）
    Q_PROPERTY(double progress READ progress NOTIFY progressChanged)

    bool exporting() const { return m_exporting; }
    double progress() const { return m_progress; }

    // 探测 ffmpeg 可执行文件是否可用（供 QML 决定按钮是否可用）。
    Q_INVOKABLE bool ffmpegAvailable() const;

    // 启动导出。
    //   paths    ：各路视频的绝对路径（顺序与屏幕上的 lane 顺序一致）
    //   rows/cols：网格行列（与当前布局一致）
    //   duration ：导出时长（秒），即完整播放一次；<=0 时不加 -t
    //   lossless ：true=「完整还原」档，libx264 -qp 0 数学无损（mp4），
    //              逐像素与原视频一致；ffmpeg 无 libx264 时回退 mpeg4 mp4；
    //              false=高保真 mp4 档（默认，兼容性好，去掉所有无谓像素转换）
    //   slideMode：true=「滑动模式导出」，仅 2 路有效。输出单路尺寸的一路视频，
    //              分割线随时间从左到右、再滑动回来，来回往复，以体现滑动
    //              对比差异（对应界面上的"滑动对比"模式）；false=原 xstack 并排。
    //   slideSpeed：分割线单程耗时（秒），越小越快；<=0 时用默认 2.0 秒。
    //   refImages ：「含参考图」档传入的当前显示的参考图本地路径列表（可为空）。
    //              每个作为一路 -loop 1 静帧输入，纵向堆叠成左侧参考列，
    //              与主视频网格一起 xstack 拼出「整个播放窗口」画幅。
    //              仅与并排（非滑动）模式组合；主观还原即可，走高保真档。
    Q_INVOKABLE bool startExport(const QStringList& paths, int rows, int cols,
                                 double duration, bool lossless = false,
                                 bool slideMode = false, double slideSpeed = 2.0,
                                 const QStringList& refImages = {});

    // 外部（如全图片拼图）直接落盘后，用同一条 exportFinished 通知结果弹窗。
    Q_INVOKABLE void notifyExternalFinished(bool ok, const QString& path);

    // 取消进行中的导出（若用户点了返回/清空时调用，避免野进程）。
    Q_INVOKABLE void cancelExport();

signals:
    void exportingChanged();
    void progressChanged();
    // ok=true 时 path 为实际输出文件绝对路径；ok=false 时 path 为错误描述
    void exportFinished(bool ok, const QString& path);

private:
    // 按优先级查找 ffmpeg 可执行文件，找不到返回空串
    static QString findFfmpeg();
    static QString downloadsDir();
    void finish(bool ok, const QString& msg);

    QProcess* m_proc = nullptr;
    bool      m_exporting = false;
    double    m_progress = 0.0;
    double    m_targetDuration = 0.0;   // 本次导出的目标秒数，用于换算进度
    QString   m_progressBuf;            // -progress pipe:1 的行缓冲
    QString   m_outPath;
};

