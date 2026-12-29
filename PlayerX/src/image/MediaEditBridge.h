#pragma once
/**
 * MediaEditBridge.h — 图片分析模块「剪辑」工作区的底层（视频 / 图文时间线）
 *
 * 职责：为时间线剪辑提供三样能力，全部通过应用自带的 ffmpeg / ffprobe 实现，
 * 不依赖系统环境，也不触及其它模块的播放引擎：
 *   · probe          探测媒体文件（时长、分辨率、帧率、有无音频）
 *   · requestFrame   取某一时刻的一帧画面（时间线拖动时预览用，异步）
 *   · startPreview   顺序抽取一段画面用于预览播放（异步，按固定节奏送给界面）
 *   · exportTimeline 按时间线导出成视频（裁剪、变速、拼接；有音频时保留音频）
 *
 * 与 ImageCanvasBridge 的分工：画布拼图只做图片的几何排布，导出静态图；
 * 本类处理带时间维度的剪辑，导出视频。
 */

#include <QObject>
#include <QImage>
#include <QList>
#include <QSize>
#include <QString>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>

class QProcess;
class MediaEditAudio;

class MediaEditBridge : public QObject {
    Q_OBJECT

public:
    explicit MediaEditBridge(QObject* parent = nullptr);

    // 按扩展名判断是否视频文件
    Q_INVOKABLE bool isVideoFile(const QString& path) const;
    // 探测媒体文件。返回 { ok, isVideo, duration, width, height, fps, hasAudio, error }
    // duration 单位秒；图片的 duration 为 0。
    Q_INVOKABLE QVariantMap probe(const QString& path);

    // 异步取 path 在 time（秒）处的一帧，结果经 frameReady(requestId, image) 返回。
    // 画面按不超过 boxW × boxH 等比缩小（保持宽高比）。pad 为 true 时补黑边到
    // boxW × boxH（画面与预览框一一对应）；为 false 时只返回画面本身，尺寸随
    // 素材宽高比变化（缩略图、需要再做缩放 / 位移的预览用）。同一时刻只处理最新的一次请求。
    Q_INVOKABLE void requestFrame(int requestId, const QString& path, double time,
                                  int boxW, int boxH, bool pad = true);
    // 放弃尚未完成的取帧请求
    Q_INVOKABLE void cancelFrame();

    // 异步取上层轨道（画中画）片段在 time 秒处的一帧，供预览区叠加显示：
    // 画面按不超过 boxW × boxH 等比缩小（不补边），结果经 overlayFrameReady(key, image) 返回。
    // 不同 key（每个上层片段一个）互不打断；同一 key 只保留最新的一次请求。
    Q_INVOKABLE void requestOverlayFrame(const QString& key, const QString& path, double time,
                                         int boxW, int boxH);
    // 放弃所有尚未完成的上层轨道取帧请求
    Q_INVOKABLE void cancelOverlayFrames();

    // 异步取一张视频缩略图（素材库 / 时间线用）：画面最长边不超过 size，
    // 结果经 thumbReady(path, image) 返回；同一时刻只处理一个，其余排队。
    Q_INVOKABLE void requestThumb(const QString& path, int size);
    // 取已经拿到的视频缩略图；还没有时返回空的 QImage
    Q_INVOKABLE QImage thumbImage(const QString& path) const;

    // 异步取视频在 time 秒处的一帧缩略图（时间线铺满缩略图用）：
    // 画面最长边不超过 size，结果经 frameThumbReady(path, time, image) 返回。
    Q_INVOKABLE void requestFrameThumb(const QString& path, double time, int size);
    // 取已经拿到的某一时刻的缩略图；还没有时返回空的 QImage
    Q_INVOKABLE QImage frameThumbImage(const QString& path, double time) const;

    // 预览播放：从 start 到 end（均为源时间，秒），按 speed 变速，最多取到 end。
    // 画面固定为 frameW × frameH（偶数），经 previewFrame(image) 顺序送出，
    // 取完后发 previewEnded。
    // withAudio 为 true 时同时播放视频自带的声音（按 speed 变速，音量 volume，
    // muted 为静音）；播放过程中可用 setPreviewVolume 改音量与静音。
    Q_INVOKABLE void startPreview(const QString& path, double start, double end,
                                  double speed, int frameW, int frameH,
                                  bool withAudio = false, qreal volume = 1.0, bool muted = false);
    Q_INVOKABLE void stopPreview();
    // 修改正在预览的片段的声音：volume 0 ~ 1.5，muted 为静音
    Q_INVOKABLE void setPreviewVolume(qreal volume, bool muted);

    // 按时间线导出视频。clips 中 track 为 0（或不带 track）的片段在主轨道上按顺序首尾相接，每个片段：
    //   { path, isVideo, tin, tout, speed }   视频：使用源时间 [tin, tout)，按 speed 变速
    //   { path, isVideo: false, tout }        图片：显示 tout 秒
    // track 不为 0 的片段在主轨道之外的轨道（画中画）：大于 0 在主轨道上方，小于 0 在主轨道下方，
    // 带 start（起点，秒），在 [start, start + 时长) 内叠到主轨道画面上。主轨道是最底层；
    // 主轨道之外的片段按 seq（加入时间线的先后，越小越早）从先到后叠放，后加入的盖在先加入的上面，
    // 没有 seq 时按传入的先后；片段在主轨道上方还是下方的轨道上不决定叠放顺序。
    // 带声音的视频片段的声音会与主轨道混合。主轨道之外的片段从起点到成片末尾放不下时，只取到成片末尾。
    // 片段还可以带：hasAudio（是否取用自身音轨）、volume（音量，0 为静音）、
    // fadeIn / fadeOut（淡入淡出秒数）、rotation（0/90/180/270）、flipH（水平翻转）、
    // flipV（垂直翻转）、scale（画面缩放倍数，1 = 适配画面）、
    // posX / posY（画面位置偏移，取画面宽 / 高的比例，0 = 居中，范围 -1 ~ 1）。
    // 缩放与位置偏移和剪辑工作区预览里的显示一致：画面先等比适配到导出尺寸，
    // 再按 scale 缩放、按 posX / posY 偏移，超出画面的部分被裁掉。
    // options：{ width, height, fps, bgColor }，bgColor 为 black 或 white。
    // 进度经 exportProgress(ratio) 报告，结束时发 exportFinished(ok, path, message)。
    Q_INVOKABLE void exportTimeline(const QVariantList& clips, const QVariantMap& options);
    Q_INVOKABLE void cancelExport();
    // 导出视频保存的文件夹（下载文件夹）
    Q_INVOKABLE QString downloadsDir() const;

    // ── 剪辑工程（素材库以外的部分：时间线、草稿参数）─────────────────
    // 自动保存用。保存为一段 JSON 文本；没有保存过时返回空字符串。
    Q_INVOKABLE QString loadProject() const;
    Q_INVOKABLE void saveProject(const QString& json);
    Q_INVOKABLE void clearProject();

signals:
    void frameReady(int requestId, const QImage& image);
    // 上层轨道某一时刻的画面已经取到（取不到时为空图像）
    void overlayFrameReady(const QString& key, const QImage& image);
    void thumbReady(const QString& path, const QImage& image);
    // 按时间点取的缩略图已经拿到（time 为请求的时刻，秒）
    void frameThumbReady(const QString& path, double time, const QImage& image);
    void previewFrame(const QImage& image);
    void previewEnded();
    void exportProgress(qreal ratio);
    void exportFinished(bool ok, const QString& path, const QString& message);

private:
    static QString bundledToolDir();
    static QString ffmpegPath();
    static QString ffprobePath();
    // 生成变速用的音频滤镜串（atempo 单次只支持 0.5 ~ 4 倍，超出时串接多级）
    static QString atempoFilter(double speed);
    // 把秒数格式化成 ffmpeg 认可的时间字串
    static QString timeArg(double seconds);

    void onFrameFinished(int requestId);
    void pumpThumbs();
    void stopThumbs();
    // 导出用：视频工具读取不了的图片格式；以及导出过程中临时图片的清理
    static bool ffmpegUnreadableImage(const QString& path);
    void clearExportTempFiles();
    void onPreviewBytes();
    void onPreviewClock();
    void finishPreview();
    // 预览声音：启动 / 停止声音解码进程，读取解出来的声音数据
    void startPreviewAudio(const QString& path, double start, double end,
                           double speed, qreal volume, bool muted);
    void stopPreviewAudio();
    void onPreviewAudioBytes();
    void onExportBytes();
    void onExportFinished();

    QProcess* m_frameProc = nullptr;     // 取单帧
    int       m_frameReq = 0;            // 正在处理的取帧请求号
    QHash<QString, QProcess*> m_overlayProcs;   // 上层轨道取帧：key → 进程
    // 取缩略图：同一时刻只处理一个，其余排队
    struct ThumbReq { QString path; int size = 0; bool fromStart = false; double time = -1; };
    QProcess* m_thumbProc = nullptr;
    QList<ThumbReq> m_thumbQueue;
    QHash<QString, QImage> m_thumbCache;   // 已取到的缩略图
    QHash<QString, QImage> m_frameThumbCache;   // 已取到的某一时刻的缩略图（键：文件|时间|尺寸）
    QProcess* m_previewProc = nullptr;   // 预览抽帧
    QByteArray m_previewBuf;
    int        m_previewW = 0;
    int        m_previewH = 0;
    int        m_previewFrameBytes = 0;
    QList<QImage> m_previewQueue;
    QTimer    m_previewClock;
    bool       m_previewEnding = false;
    MediaEditAudio* m_previewAudio = nullptr;   // 预览声音输出（按需创建）
    QProcess* m_previewAudioProc = nullptr;     // 预览声音解码进程

    QProcess* m_exportProc = nullptr;
    QString   m_exportPath;
    qreal     m_exportTotal = 0;         // 成片总时长（秒），用于计算进度
    QStringList m_exportTempFiles;       // 导出时由界面画面转存的临时图片
    bool       m_exportFailed = false;   // 本次导出是否已报告过错误信息
    QString    m_exportError;            // 视频工具给出的失败原因（可能有）
};
