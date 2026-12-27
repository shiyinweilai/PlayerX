#pragma once
/**
 * ImageBridge.h — 图片分析模块的 Qt/QML 桥接层（多 slot 版本）
 *
 * 设计目标（与 YuvBridge / RBStreamBridge 结构一致）：
 *   - 多 slot（最多 9 路），每路独立管理一张图片
 *   - 提供 Q_INVOKABLE 接口给 QML，QML 不感知 QImage 细节
 *   - 图片元信息（宽高、格式、位深、文件大小等）通过 QVariantMap 暴露
 *   - 支持 2 路滑动对比模式
 *   - 动图（AVIF 序列 / GIF / animated WebP）：解码全部帧并按帧延时播放，
 *     每帧通过 frameChanged 信号触发 QML 刷新（image() 返回当前帧）。
 *
 * 与 YuvBridge 的差异：
 *   - 不需要色度插值 / 颜色转换（直接用 QImage 加载）
 *   - 图片信息通过 QImageReader 获取（格式、尺寸、位深）
 */

#include <QObject>
#include <QImage>
#include <QString>
#include <QStringList>
#include <QVariant>
#include <QVariantMap>
#include <QSettings>
#include <QTimer>
#include <QHash>
#include <memory>

class ImageBridge : public QObject {
    Q_OBJECT
    Q_PROPERTY(int slotCount READ slotCount NOTIFY slotCountChanged)
    Q_PROPERTY(int maxSlots READ maxSlots CONSTANT)

public:
    static constexpr int MaxSlots = 9;

    explicit ImageBridge(QObject* parent = nullptr);
    ~ImageBridge() override;

    int slotCount() const { return m_slotCount; }
    int maxSlots() const { return MaxSlots; }

    // ── 多 slot 容器 ─────────────────────────────────────────────
    Q_INVOKABLE int  openFiles(const QVariantList& files);
    Q_INVOKABLE int  addFiles(const QVariantList& files);
    // 在指定位置插入一个文件（slot 取 0..slotCount），其后的通道依次后移。
    // 用于把一张被移除的图片恢复到原来的位置（如撤销删除）；返回是否成功。
    Q_INVOKABLE bool insertFile(int slot, const QString& path);
    Q_INVOKABLE void closeSlot(int slot);
    Q_INVOKABLE void closeAll();

    // ── 单 slot 基础信息 ─────────────────────────────────────────
    Q_INVOKABLE bool   hasFile(int slot) const;
    Q_INVOKABLE QString filePath(int slot) const;
    Q_INVOKABLE QString fileName(int slot) const;

    // ── 图片元信息 ───────────────────────────────────────────────
    // 返回 QVariantMap 字段：
    //   { fileName, filePath, width, height, format, formatLong,
    //     bitDepth, hasAlpha, fileSize, fileModified,
    //     colorSpace, colorType, dpiX, dpiY, frameCount }
    // format: "png" / "jpeg" / "bmp" / "webp" / ...（QImageReader::format）
    // bitDepth: 每像素位数（8/16/32/48/64 等）
    // frameCount: 动图帧数（AVIF 序列 / GIF / WEBP 动图 >1，静态图 = 1）
    Q_INVOKABLE QVariantMap imageInfo(int slot) const;

    // ── 轻量探测（setup 阶段用）──────────────────────────────────
    // 不打开 slot，只读文件头拿基本元信息。
    // 返回字段与 imageInfo() 一致。
    Q_INVOKABLE QVariantMap probeFile(const QString& path) const;

    // ── 图片数据（供 QML Image 渲染）──────────────────────────────
    // 返回当前帧 QImage（动图播放中随帧推进变化）
    Q_INVOKABLE QImage image(int slot) const;

    // ── Alpha 分离视图 ────────────────────────────────────────────
    // 把当前帧的 alpha 通道单独抽成一张不透明灰度图：
    //   R=G=B=A，A=255（白=完全不透明，黑=完全透明）。
    // 与 image() 同尺寸同帧，供 QML 侧切换 ImageDisplayItem.image 用；
    // 源图无 alpha 通道（如 Format_RGB32）时返回空 QImage，QML 侧负责禁用入口。
    Q_INVOKABLE QImage alphaImage(int slot) const;

    // ── 缩略图（剪辑工作区的素材库 / 时间线用）────────────────────
    // 按最长边不超过 maxSize 读取一张缩略图。解码与色彩管理和载入通道时一致
    //（EXIF 方向校正、统一映射到 sRGB），素材库里的缩略图和分析视图里的
    // 画面不会出现颜色不一致。结果按「路径 + 尺寸」缓存；读取失败返回一张 1 × 1 的透明图。
    Q_INVOKABLE QImage thumbnail(const QString& path, int maxSize);

    // ── 动图播放控制 ─────────────────────────────────────────────
    // 是否动图（帧数 > 1）
    Q_INVOKABLE bool isAnimation(int slot) const;
    Q_INVOKABLE int  frameCount(int slot) const;
    Q_INVOKABLE int  currentFrame(int slot) const;
    // 播放/暂停（对所有动图 slot 生效；静图无操作）
    Q_INVOKABLE void playAnimations();
    Q_INVOKABLE void pauseAnimations();
    Q_INVOKABLE bool animationsPlaying() const;
    // 单帧步进（暂停状态下翻帧）
    Q_INVOKABLE void stepFrame(int slot, int delta);

    // ── 文件列表持久化 ────────────────────────────────────────────
    Q_INVOKABLE QStringList imageFileList() const;
    Q_INVOKABLE void setImageFileList(const QVariantList& files);

    // ── "上次打开"位置持久化 ──────────────────────────────────────
    Q_INVOKABLE QString lastOpenedFolder() const;
    Q_INVOKABLE void    setLastOpenedFolder(const QString& folder);

    // ── 像素级统计（直方图 + 均值/亮度等）─────────────────────────
    // 返回 QVariantMap：
    //   { histR[], histG[], histB[], histLum[],
    //     meanR, meanG, meanB, meanLum,
    //     minR, maxR, minG, maxG, minB, maxB,
    //     stdR, stdG, stdB,
    //     alphaRatio, uniqueColorsEst }
    Q_INVOKABLE QVariantMap pixelStats(int slot) const;

signals:
    void slotCountChanged();
    void fileOpened(int slot);
    void fileClosed(int slot);
    // 动图切帧（QML 递增 globalVer 触发所有显示组件重取 image()）
    void frameChanged(int slot);
    void animationsPlayingChanged();

private:
    struct AnimFrame {
        QImage img;
        int    durationMs = 100;
    };
    struct Slot {
        bool     inUse = false;
        QString  path;
        QImage   img;                 // 当前显示帧（= animFrames[curFrame]）
        QVariantMap info;
        QVector<AnimFrame> animFrames; // 动图全部帧；空 = 静图
        int      curFrame = 0;
    };

    Slot m_slots[MaxSlots];
    int  m_slotCount{0};
    QTimer m_animTimer;
    bool   m_animPlaying{false};
    int  m_animAccum[MaxSlots] = {};   // 各动图 slot 距下一帧的累计毫秒
    QHash<QString, QImage> m_thumbCache;   // 缩略图缓存（键：路径 + 尺寸 + 文件版本）

    // 载入一个文件到指定 slot（含动图帧序列解码），成功返回 true
    bool loadIntoSlot(int slot, const QString& path);
    void clearSlot(Slot& s);
    void resetAnimTimer();
    void onAnimTick();
    void applyFrame(int slot);

    QVariantMap probePath(const QString& path) const;

    // 色彩管理：把任意 ICC Profile 的图统一映射到 sRGB，
    // 对齐 macOS ColorSync 的行为（详见 .cpp 中的说明）。
    static QImage normalizeColorSpace(const QImage& src);
};
