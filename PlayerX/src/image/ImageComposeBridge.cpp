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
#include <QVector>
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
                                  int labelMode,
                                  bool tight) const {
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
    // gap 只允许 >= 0：重叠会互相遮盖像素，分析工具里不可接受；
    // "靠近"的极限是 gap=0 配合 tight（紧贴），不再提供更进一步的重叠。
    if (gap < 0) gap = 0;

    // 实际使用的行列：按图片数收缩，避免出现整行/整列空白
    const int n = imgs.size();
    const int useCols = std::min(cols, n);
    const int useRows = std::min(rows, (n + useCols - 1) / useCols);
    if (useCols <= 0 || useRows <= 0) return {};

    // 列宽 / 行高：
    //   · 默认（统一单元格）：全部取最大宽 / 最大高，各图在单元格内居中，
    //     尺寸不一致时会留下大块背景留白；
    //   · tight（紧贴）：每列取该列图片的最大宽、每行取该行图片的最大高，
    //     图片左上角对齐、单元格内不居中，行列之间只留 gap —— 像常见拼图
    //     一样紧密贴合。两种模式都不缩放、不裁剪、不改源图像素。
    QVector<int> colW(useCols, 0), rowH(useRows, 0);
    int maxW = 0, maxH = 0;
    for (int i = 0; i < n; ++i) {
        const int r = i / useCols;
        const int c = i % useCols;
        if (r >= useRows) break;
        const QImage& im = imgs[i];
        colW[c] = std::max(colW[c], im.width());
        rowH[r] = std::max(rowH[r], im.height());
        maxW = std::max(maxW, im.width());
        maxH = std::max(maxH, im.height());
    }
    if (maxW <= 0 || maxH <= 0) return {};
    if (!tight) {
        colW.fill(maxW);
        rowH.fill(maxH);
    }
    // 空行/空列（图片数不足整行整列）用已有最大尺寸兜底，避免 0 尺寸
    for (int c = 0; c < useCols; ++c) if (colW[c] <= 0) colW[c] = maxW;
    for (int r = 0; r < useRows; ++r) if (rowH[r] <= 0) rowH[r] = maxH;

    // 每个单元格的左上角坐标（累加该行/列之前的尺寸 + gap，gap 可为负）
    QVector<int> colX(useCols, 0), rowY(useRows, 0);
    int acc = 0;
    for (int c = 0; c < useCols; ++c) { colX[c] = acc; acc += colW[c] + gap; }
    int sumW = 0;
    for (int c = 0; c < useCols; ++c) sumW += colW[c];
    const int totalW = sumW + (useCols - 1) * gap;
    acc = 0;
    for (int r = 0; r < useRows; ++r) { rowY[r] = acc; acc += rowH[r] + gap; }
    int sumH = 0;
    for (int r = 0; r < useRows; ++r) sumH += rowH[r];
    const int totalH = sumH + (useRows - 1) * gap;
    if (totalW <= 0 || totalH <= 0) return {};

    QImage out(totalW, totalH, QImage::Format_ARGB32);
    out.fill(bgColor.isValid() ? bgColor : QColor(10, 10, 14));

    QPainter p(&out);
    p.setRenderHint(QPainter::Antialiasing, false);
    p.setRenderHint(QPainter::SmoothPixmapTransform, false);

    const int count = std::min(n, useRows * useCols);
    for (int i = 0; i < count; ++i) {
        const int r = i / useCols;
        const int c = i % useCols;
        const QImage& im = imgs[i];

        // 紧贴：左上角对齐（不居中）；默认：单元格内居中。均不缩放、不裁剪。
        const int dx = colX[c] + (tight ? 0 : (colW[c] - im.width()) / 2);
        const int dy = rowY[r] + (tight ? 0 : (rowH[r] - im.height()) / 2);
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
