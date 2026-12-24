#pragma once
/**
 * ImageComposeBridge.h — 图片分析模块「拼图」的 QML 桥接（独立、零耦合）
 *
 * 只被 ImageView.qml 使用；不修改 ImageBridge，不触达其他任何模块。
 *
 * 设计原则（对齐分析工具定位）：
 *   - 只做几何拼接，绝不对源图做隐式缩放/重采样，输出像素与源逐点一致；
 *   - 数据源为「当前已打开的 slot」（由 QML 传入 QImage 列表），不另建选择状态；
 *   - 尺寸不一致时默认用「单元格 = 最大宽 × 最大高」，各图在单元格内居中，
 *     空白由背景色填充 —— 无缩放、无裁剪、无插值；
 *   - tight（紧贴）模式改为按「每行最大高 / 每列最大宽」排布，图片左上角
 *     对齐、单元格内不居中，行列之间只留 gap，像常见拼图一样紧密贴合。
 *     仍不缩放、不裁剪，输出像素与源逐点一致；
 *   - 排列方式由 QML 指定（行列 / 单列长图 / 单行长图 / 九宫格），本类只按
 *     (rows, cols) 执行。
 *
 * 暴露给 QML：
 *   compose(images, rows, cols, gap, bgColor, labelMode, tight) → QImage
 *   exportToDownloads(image, format) → QString（实际保存路径，失败为空）
 */

#include <QObject>
#include <QImage>
#include <QVariantList>
#include <QString>
#include <QColor>

class ImageComposeBridge : public QObject {
    Q_OBJECT

public:
    explicit ImageComposeBridge(QObject* parent = nullptr);

    // 拼图：images 为 QImage 列表（QVariantList），按 rows×cols 排列。
    // gap 为单元格间距（像素），bgColor 为空白/间距背景色，
    // labelMode: 0=无标注, 1=左上角小号通道编号（内嵌、不占额外空间），
    // tight: true=紧贴（按行/列实际最大尺寸排布、左上对齐）；false=统一单元格居中。
    Q_INVOKABLE QImage compose(const QVariantList& images,
                               int rows, int cols,
                               int gap,
                               const QColor& bgColor,
                               int labelMode,
                               bool tight = false) const;

    // 直接导出到 Downloads，文件名用时间戳（yyyyMMdd_HHmmss.<ext>），返回实际路径；
    // format 为 QImageWriter 格式名（"png" / "jpg" / "bmp" / "webp" / "tiff"）。
    // 失败返回空串。不弹保存对话框、不需要用户指定路径。
    Q_INVOKABLE QString exportToDownloads(const QImage& image, const QString& format) const;

private:
    static QImage toArgb32(const QImage& src);
};
