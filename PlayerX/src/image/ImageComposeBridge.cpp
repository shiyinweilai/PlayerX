// ImageComposeBridge.cpp — 图片分析模块「拼图」QML 桥接实现
// 独立模块：只依赖 QtGui，纯几何拼接，不改源图像素内容。
#include "ImageComposeBridge.h"

#include <QPainter>
#include <QFont>
#include <QFontMetrics>
#include <QDateTime>
#include <QStandardPaths>
#include <QDir>
#include <QFileInfo>
#include <QStringList>
#include <algorithm>

ImageComposeBridge::ImageComposeBridge(QObject* parent) : QObject(parent) {}

QImage ImageComposeBridge::toArgb32(const QImage& src) {
    if (src.isNull()) return {};
    if (src.format() == QImage::Format_ARGB32) return src;
    return src.convertToFormat(QImage::Format_ARGB32);
}

QImage ImageComposeBridge::compose(const QVariantList& images,
                                  int rows, int cols,
                                  int gap,
                                  const QColor& bgColor,
                                  int labelMode) const {
    // 收集有效图片（统一到 ARGB32，保证 drawImage 时 alpha 语义正确）
    QList<QImage> imgs;
    imgs.reserve(images.size());
    for (const QVariant& v : images) {
        QImage img = toArgb32(v.value<QImage>());
        if (!img.isNull()) imgs.append(img);
    }
    if (imgs.isEmpty()) return {};
    if (rows < 1) rows = 1;
    if (cols < 1) cols = 1;
    if (gap < 0) gap = 0;

    // 单元格尺寸 = 所有图的最大宽 / 最大高（无缩放）
    int cellW = 0, cellH = 0;
    for (const QImage& im : imgs) {
        cellW = std::max(cellW, im.width());
        cellH = std::max(cellH, im.height());
    }
    if (cellW <= 0 || cellH <= 0) return {};

    // 实际使用的行列：按图片数收缩，避免出现整行/整列空白
    const int n = imgs.size();
    const int useCols = std::min(cols, n);
    const int useRows = std::min(rows, (n + useCols - 1) / useCols);
    if (useCols <= 0 || useRows <= 0) return {};

    const int totalW = useCols * cellW + (useCols - 1) * gap;
    const int totalH = useRows * cellH + (useRows - 1) * gap;

    QImage out(totalW, totalH, QImage::Format_ARGB32);
    out.fill(bgColor.isValid() ? bgColor : QColor(10, 10, 14));

    QPainter p(&out);
    p.setRenderHint(QPainter::Antialiasing, false);
    p.setRenderHint(QPainter::SmoothPixmapTransform, false);

    const int count = std::min(n, useRows * useCols);
    for (int i = 0; i < count; ++i) {
        const int r = i / useCols;
        const int c = i % useCols;
        const int cellX = c * (cellW + gap);
        const int cellY = r * (cellH + gap);
        const QImage& im = imgs[i];

        // 单元格内居中（无缩放、无裁剪）
        const int dx = cellX + (cellW - im.width()) / 2;
        const int dy = cellY + (cellH - im.height()) / 2;
        p.drawImage(dx, dy, im);

        // 小号内嵌通道编号：左上角、半透明底、不占额外空间
        if (labelMode == 1) {
            const QString tag = QString::number(i + 1);
            QFont f; f.setPixelSize(11); f.setBold(true);
            p.setFont(f);
            QFontMetrics fm(f);
            const int tw = fm.horizontalAdvance(tag) + 8;
            const int th = fm.height() + 2;
            p.fillRect(dx + 2, dy + 2, tw, th, QColor(0, 0, 0, 170));
            p.setPen(QColor(255, 255, 255, 230));
            p.drawText(dx + 2 + 4, dy + 2 + fm.ascent(), tag);
        }
    }
    p.end();
    return out;
}

QString ImageComposeBridge::exportToDownloads(const QImage& image,
                                             const QString& format) const {
    if (image.isNull()) return {};

    // 白名单：只放行 Qt 常见无损/有损静态图格式，避免任意字符串透传
    static const QStringList kAllowed = { "png", "jpg", "jpeg", "bmp", "webp", "tiff" };
    QString fmt = format.toLower();
    if (!kAllowed.contains(fmt)) fmt = "png";
    // 文件后缀与 Qt 格式名统一（jpeg → jpg）
    const QString ext = (fmt == "jpeg") ? "jpg" : fmt;
    const QByteArray qtFormat = (ext == "jpg") ? QByteArray("JPEG") : ext.toUpper().toUtf8();

    QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    if (dir.isEmpty()) dir = QDir::homePath() + "/Downloads";
    QDir().mkpath(dir);

    const QString stamp = QDateTime::currentDateTime().toString("yyyyMMdd_HHmmss");
    QString path = QDir(dir).filePath(stamp + "." + ext);
    // 同秒重复导出时追加序号，避免覆盖
    for (int i = 2; QFileInfo::exists(path) && i < 100; ++i)
        path = QDir(dir).filePath(QString("%1_%2.%3").arg(stamp).arg(i).arg(ext));

    // JPEG 无 alpha 通道：先铺背景色转成不透明 RGB，避免透明区变黑块
    QImage toSave = image;
    if (qtFormat == "JPEG" && image.hasAlphaChannel()) {
        QImage flat(image.width(), image.height(), QImage::Format_RGB32);
        flat.fill(QColor(10, 10, 14));
        QPainter fp(&flat);
        fp.setRenderHint(QPainter::Antialiasing, false);
        fp.setRenderHint(QPainter::SmoothPixmapTransform, false);
        fp.drawImage(0, 0, image);
        fp.end();
        toSave = flat;
    }

    if (!toSave.save(path, qtFormat.constData())) return {};
    return path;
}
