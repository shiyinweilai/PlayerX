// ImageCanvasBridge.cpp — 图片分析「自由画布」图层桥接实现
//
// 按 Compositor 的 LayerTransform / TransformSnap / LayerAlignment /
// LayerDistances 能力模型，用 Qt 重新实现；纯几何与数据，不依赖 macOS 框架。
#include "ImageCanvasBridge.h"

#include <QPainter>
#include <QFont>
#include <QFontMetrics>
#include <QDateTime>
#include <QStandardPaths>
#include <QDir>
#include <QFileInfo>
#include <QStringList>
#include <algorithm>
#include <cmath>
#include <QtMath>
#include <climits>

ImageCanvasBridge::ImageCanvasBridge(QObject* parent) : QObject(parent) {}

QImage ImageCanvasBridge::toArgb32(const QImage& src) {
    if (src.isNull()) return {};
    if (src.format() == QImage::Format_ARGB32) return src;
    return src.convertToFormat(QImage::Format_ARGB32);
}

void ImageCanvasBridge::notifyLayers() { ++m_revision; emit layersChanged(); }
void ImageCanvasBridge::notifyContent() { ++m_contentVersion; emit contentChanged(); }

void ImageCanvasBridge::setLayers(const QVariantList& v) {
    m_layers = v;
    notifyLayers();
    notifyContent();
}
void ImageCanvasBridge::setCanvasWidth(int v) {
    if (m_canvasW == v || v <= 0) return;
    m_canvasW = v; emit canvasChanged();
}
void ImageCanvasBridge::setCanvasHeight(int v) {
    if (m_canvasH == v || v <= 0) return;
    m_canvasH = v; emit canvasChanged();
}
void ImageCanvasBridge::setCanvasInsetLeft(int v) {
    if (v < 0) v = 0;
    if (m_insetLeft == v) return;
    m_insetLeft = v; emit canvasChanged();
}
void ImageCanvasBridge::setSnapEnabled(bool v) {
    if (m_snapEnabled == v) return;
    m_snapEnabled = v; emit snapChanged();
}
void ImageCanvasBridge::setSnapDistance(qreal v) {
    if (qFuzzyCompare(m_snapDistance, v) || v <= 0) return;
    m_snapDistance = v; emit snapChanged();
}

// 第 index 层的包围盒。裁剪框始终正置（旋转 / 翻转只作用于框内的图片内容，
// 不改变框），所以它就是图层在画布上的可见范围；对齐 / 吸附 / 间距都以它为准。
QVariantMap ImageCanvasBridge::boxOf(int index) const {
    if (index < 0 || index >= m_layers.size()) return {};
    const QVariantMap m = m_layers.at(index).toMap();
    QVariantMap b;
    b["x"]  = m.value("x", 0).toDouble();
    b["y"]  = m.value("y", 0).toDouble();
    b["w"]  = m.value("w", 0).toDouble();
    b["h"]  = m.value("h", 0).toDouble();
    b["cx"] = b["x"].toDouble() + b["w"].toDouble() / 2.0;
    b["cy"] = b["y"].toDouble() + b["h"].toDouble() / 2.0;
    return b;
}

// 吸附参考线：画布 0 / 中心 / 画布边，以及其它图层的左中右（或上中下）。
// 横向参考线以扣除左侧留白后的区域为准（与对齐到画布保持一致）。
QVariantList ImageCanvasBridge::guideValues(bool horizontal, int excludeIndex) const {
    QVariantList xs;
    const qreal inset = horizontal ? m_insetLeft : 0;
    const qreal extent = (horizontal ? m_canvasW : m_canvasH) - inset;
    xs << inset << inset + extent / 2.0 << inset + extent;
    for (int i = 0; i < m_layers.size(); ++i) {
        if (i == excludeIndex) continue;
        const QVariantMap b = boxOf(i);
        const qreal a = horizontal ? b.value("x").toDouble() : b.value("y").toDouble();
        const qreal c = horizontal ? b.value("cx").toDouble() : b.value("cy").toDouble();
        const qreal len = horizontal ? b.value("w").toDouble() : b.value("h").toDouble();
        xs << a << c << (a + len);
    }
    return xs;
}

QVariantList ImageCanvasBridge::resetLayout(const QVariantList& slotSizes,
                                            int viewportW, int viewportH,
                                            int gap) {
    QVariantList out;
    const int n = slotSizes.size();
    if (n <= 0) { setLayers(out); return out; }
    if (gap < 0) gap = 0;
    const int cols = std::max(1, int(std::ceil(std::sqrt(double(n)))));
    const int rows = (n + cols - 1) / cols;

    // 统一缩放：让所有原图按同一 fitScale 后排进视口并留出边距（与剪映等
    // 剪辑软件的预览区一致，保证四角/四边手柄落在画布内、不会被边界裁掉）。
    // 每格只用于排布起点；图层尺寸取「该图实际尺寸 × fit」。
    qreal maxW = 1, maxH = 1;
    for (const QVariant& v : slotSizes) {
        const QVariantMap m = v.toMap();
        maxW = std::max(maxW, m.value("width", 1).toDouble());
        maxH = std::max(maxH, m.value("height", 1).toDouble());
    }
    const qreal totalW = cols * maxW + (cols - 1) * gap;
    const qreal totalH = rows * maxH + (rows - 1) * gap;
    const qreal margin = 0.88;   // 预览边距 12%
    const qreal fit = std::min(1.0, std::min(qreal(viewportW) * margin / std::max(1.0, totalW),
                                              qreal(viewportH) * margin / std::max(1.0, totalH)));
    // 固定画布：画布尺寸 = 播放窗口视口，图层以画布中心排布。
    // 与剪映等剪辑软件一致：预览区就是画布，图层在画布内自由移动/缩放。
    if (viewportW > 0 && viewportH > 0) {
        m_canvasW = viewportW;
        m_canvasH = viewportH;
    }
    const qreal originX = (qreal(m_canvasW) - totalW * fit) / 2.0;
    const qreal originY = (qreal(m_canvasH) - totalH * fit) / 2.0;
    const qreal cellW = maxW * fit;
    const qreal cellH = maxH * fit;
    const qreal g = gap * fit;

    for (int i = 0; i < n; ++i) {
        const QVariantMap m = slotSizes.at(i).toMap();
        const qreal iw = std::max(1.0, m.value("width", cellW).toDouble()) * fit;
        const qreal ih = std::max(1.0, m.value("height", cellH).toDouble()) * fit;
        const int c = i % cols, r = i / cols;
        // 格内左上对齐，不再居中留白
        const qreal x = originX + c * (cellW + g);
        const qreal y = originY + r * (cellH + g);
        QVariantMap layer;
        layer["slot"] = i;
        // 叠放顺序：数值大的在上面，初始与图层序号一致
        layer["z"] = i;
        layer["x"] = x; layer["y"] = y;
        layer["w"] = iw; layer["h"] = ih;
        layer["rotation"] = 0.0;
        layer["flipH"] = false; layer["flipV"] = false;
        layer["visible"] = true;
        layer["srcW"] = m.value("width", 1).toDouble();
        layer["srcH"] = m.value("height", 1).toDouble();
        // 重置按钮回到本次布局的初始尺寸（已按视口 fit），而不是原图原始像素
        layer["initW"] = iw;
        layer["initH"] = ih;
        // 裁剪框与内容尺寸分离：单边缩放只改框(w/h)，内容按 contentW/H 绘制，
        // 框外由 QML clip 裁掉，达到"随便裁剪"而非把整图压进框。
        layer["contentW"] = iw;
        layer["contentH"] = ih;
        // 图片中心相对裁剪框中心的偏移：0 表示图片正好居中（未裁剪）
        layer["contentOX"] = 0.0;
        layer["contentOY"] = 0.0;
        out << layer;
    }
    setLayers(out);
    emit canvasChanged();
    return out;
}

void ImageCanvasBridge::fitCanvasToLayers() {
    // 画布尺寸固定 = 播放窗口视口，不随图层包围盒变化。
}

QVariantMap ImageCanvasBridge::layerAt(int index) const {
    if (index < 0 || index >= m_layers.size()) return {};
    return m_layers.at(index).toMap();
}

QVariantMap ImageCanvasBridge::contentSize(int index) const {
    if (index < 0 || index >= m_layers.size()) return {};
    const QVariantMap m = m_layers.at(index).toMap();
    QVariantMap out;
    out["w"] = m.value("contentW", m.value("w", 1)).toDouble();
    out["h"] = m.value("contentH", m.value("h", 1)).toDouble();
    return out;
}

QVariantMap ImageCanvasBridge::contentOffset(int index) const {
    if (index < 0 || index >= m_layers.size()) return {};
    const QVariantMap m = m_layers.at(index).toMap();
    QVariantMap out;
    // 图片中心相对裁剪框中心的偏移（画布坐标方向，不随旋转 / 翻转）
    out["x"] = m.value("contentOX", 0).toDouble();
    out["y"] = m.value("contentOY", 0).toDouble();
    return out;
}

void ImageCanvasBridge::clampLayer(int index) {
    if (index < 0 || index >= m_layers.size()) return;
    QVariantMap m = m_layers.at(index).toMap();
    const qreal w = std::max(1.0, m.value("w", 1).toDouble());
    const qreal h = std::max(1.0, m.value("h", 1).toDouble());
    const qreal cw = qreal(m_canvasW), ch = qreal(m_canvasH);
    // 允许图层部分被画布裁掉，但中心必须留在画布内（与剪辑软件手感一致）
    const qreal x = std::max(-w / 2.0, std::min(cw - w / 2.0, m.value("x", 0).toDouble()));
    const qreal y = std::max(-h / 2.0, std::min(ch - h / 2.0, m.value("y", 0).toDouble()));
    if (x == m.value("x", 0).toDouble() && y == m.value("y", 0).toDouble()) return;
    m["x"] = x; m["y"] = y;
    m_layers[index] = m;
    notifyLayers();
}

void ImageCanvasBridge::setLayer(int index, const QVariantMap& geometry) {
    if (index < 0 || index >= m_layers.size()) return;
    QVariantMap m = m_layers.at(index).toMap();
    for (auto it = geometry.constBegin(); it != geometry.constEnd(); ++it)
        m[it.key()] = it.value();
    m_layers[index] = m;
    notifyLayers();
}

QVariantMap ImageCanvasBridge::moveLayer(int index, qreal dx, qreal dy, qreal viewScale) {
    QVariantMap b = boxOf(index);
    if (b.isEmpty()) return {};
    const qreal nx = b.value("x").toDouble() + dx;
    const qreal ny = b.value("y").toDouble() + dy;
    QVariantMap snapped;
    if (m_snapEnabled) snapped = snapOffset(index, nx, ny, viewScale);
    const qreal fx = m_snapEnabled ? snapped.value("x", nx).toDouble() : nx;
    const qreal fy = m_snapEnabled ? snapped.value("y", ny).toDouble() : ny;
    setLayer(index, { { "x", fx }, { "y", fy } });
    QVariantMap out = boxOf(index);
    if (m_snapEnabled) {
        out["guideX"] = snapped.value("guideX", -1).toDouble();
        out["guideY"] = snapped.value("guideY", -1).toDouble();
    }
    return out;
}

QVariantMap ImageCanvasBridge::resizeLayer(int index, qreal newW, qreal newH,
                                            bool keepRatio) {
    QVariantMap b = boxOf(index);
    if (b.isEmpty()) return {};
    const qreal oldW = b.value("w").toDouble(), oldH = b.value("h").toDouble();
    if (keepRatio && oldW > 0 && oldH > 0) {
        const qreal s = std::max(newW / oldW, newH / oldH);
        newW = oldW * s; newH = oldH * s;
    }
    newW = std::max(1.0, newW);
    newH = std::max(1.0, newH);
    setLayer(index, { { "w", newW }, { "h", newH } });
    return boxOf(index);
}

// 单边裁剪：edge 对应的边移动，对边固定；图片内容在画布上的绝对位置不动。
//
// 关键：图层框是「裁剪窗口」，不是图片本身。裁剪时框的中心会移动，图片相对
// 框中心的偏移 (contentOX, contentOY) 必须反向补偿框中心的位移，使图片中心
// 在画布坐标系里的绝对位置 (x + w/2 + offX, y + h/2 + offY) 恒定：
//     offX' = offX - (cx' - cx)，offY' = offY - (cy' - cy)
// 否则 clip 容器会跟着框走，表现为「拖上边框整张图跟着往下动」。
// 偏移按画布方向记录、不随旋转，所以旋转过的图层裁剪时图片同样不会移动。
QVariantMap ImageCanvasBridge::resizeEdge(int index, const QString& edge,
                                          qreal delta, bool keepRatio) {
    QVariantMap b = boxOf(index);
    if (b.isEmpty()) return {};
    QVariantMap m = m_layers.at(index).toMap();
    qreal x = b["x"].toDouble(), y = b["y"].toDouble();
    qreal w = b["w"].toDouble(), h = b["h"].toDouble();
    const qreal oldW = w, oldH = h;
    const qreal oldX = x, oldY = y;
    qreal offX = m.value("contentOX", 0).toDouble();
    qreal offY = m.value("contentOY", 0).toDouble();
    if (edge == "left")        { w -= delta; x += delta; }
    else if (edge == "right")  { w += delta; }
    else if (edge == "top")    { h -= delta; y += delta; }
    else if (edge == "bottom") { h += delta; }
    else return boxOf(index);

    // 拖过对边时钳到最小 1px，避免负宽高把裁剪框翻面
    if (w < 1) { x -= (1 - w); w = 1; }
    if (h < 1) { y -= (1 - h); h = 1; }
    if (keepRatio && oldW > 0 && oldH > 0) {
        if (edge == "left" || edge == "right") {
            const qreal nh = h * (w / oldW);
            y += (h - nh) / 2.0; h = nh;
        } else {
            const qreal nw = w * (h / oldH);
            x += (w - nw) / 2.0; w = nw;
        }
    }
    w = std::max(1.0, w); h = std::max(1.0, h);
    // 图片中心保持不动：按框中心的位移反向补偿偏移
    offX -= (x + w / 2.0) - (oldX + oldW / 2.0);
    offY -= (y + h / 2.0) - (oldY + oldH / 2.0);
    m["x"] = x; m["y"] = y; m["w"] = w; m["h"] = h;
    m["contentOX"] = offX; m["contentOY"] = offY;
    m_layers[index] = m;
    // 只发 layersChanged：contentW/H 没变，绝不能 notifyContent()，
    // 否则每帧裁剪都会重取图、重缩放原图，出现闪屏与拖动卡顿。
    notifyLayers();
    return boxOf(index);
}

QVariantMap ImageCanvasBridge::resizeCorner(int index, const QString& corner,
                                            qreal dx, qreal dy, bool keepRatio) {
    QVariantMap b = boxOf(index);
    if (b.isEmpty()) return {};
    const bool left  = (corner == "tl" || corner == "bl");
    const bool top   = (corner == "tl" || corner == "tr");
    const qreal x = b["x"].toDouble(), y = b["y"].toDouble();
    const qreal w = b["w"].toDouble(), h = b["h"].toDouble();
    qreal nw = w + (left ? -dx : dx);
    qreal nh = h + (top  ? -dy : dy);
    if (keepRatio && w > 0 && h > 0) {
        const qreal s = std::max(nw / w, nh / h);
        nw = w * s; nh = h * s;
    }
    nw = std::max(1.0, nw); nh = std::max(1.0, nh);
    // 对角固定：水平方向左上/左下角会推动 x，垂直方向上方两角会推动 y
    const qreal nx = left ? x + (w - nw) : x;
    const qreal ny = top  ? y + (h - nh) : y;
    // 四角与四边统一为「裁剪框」语义：只改框的 x/y/w/h，contentW/H 保持不变，
    // 并按框中心的位移反向补偿图片相对框中心的偏移，让图片在画布上绝对不动
    // （同 resizeEdge）。不做整体缩放（缩放由 scaleLayer / 滚轮 / 底部栏承担）。
    QVariantMap m = m_layers.at(index).toMap();
    m["x"] = nx; m["y"] = ny; m["w"] = nw; m["h"] = nh;
    m["contentOX"] = m.value("contentOX", 0).toDouble()
                     - ((nx + nw / 2.0) - (x + w / 2.0));
    m["contentOY"] = m.value("contentOY", 0).toDouble()
                     - ((ny + nh / 2.0) - (y + h / 2.0));
    m_layers[index] = m;
    notifyLayers();
    return boxOf(index);
}

// TransformSnap.offset(for:xs:ys:tolerance:)：把左/中/右（或上/中/下）里
// 最近的一条引导线拉到目标上，两轴各自独立，只在容差内生效。
QVariantMap ImageCanvasBridge::snapOffset(int index, qreal proposedX,
                                           qreal proposedY, qreal viewScale) const {
    QVariantMap result;
    result["x"] = proposedX; result["y"] = proposedY;
    result["guideX"] = -1.0; result["guideY"] = -1.0;
    if (index < 0 || index >= m_layers.size() || viewScale <= 0) return result;
    const QVariantMap b = boxOf(index);
    const qreal w = b.value("w").toDouble(), h = b.value("h").toDouble();
    const qreal tolerance = m_snapDistance / viewScale;

    struct Shift { qreal move = 0; qreal target = -1; bool hit = false; };
    auto shift = [&](const QVariantList& guides, qreal a, qreal len) -> Shift {
        Shift best;
        const qreal edges[3] = { a, a + len / 2.0, a + len };
        for (qreal gv : edges) {
            for (const QVariant& tv : guides) {
                const qreal target = tv.toDouble();
                const qreal move = target - gv;
                if (std::abs(move) > tolerance) continue;
                if (!best.hit || std::abs(move) < std::abs(best.move))
                    best = { move, target, true };
            }
        }
        return best;
    };
    const Shift sx = shift(guideValues(true, index), proposedX, w);
    const Shift sy = shift(guideValues(false, index), proposedY, h);
    result["x"] = proposedX + sx.move;
    result["y"] = proposedY + sy.move;
    result["guideX"] = sx.hit ? sx.target : -1.0;
    result["guideY"] = sy.hit ? sy.target : -1.0;
    result["dx"] = sx.move; result["dy"] = sy.move;
    return result;
}

// 拖动过程中的吸附提示：只回答"候选位置命中了哪些引导线"，不产生位移。
// 返回 { guideX, guideY }，未命中为 -1。图层位置始终严格等于鼠标位移，
// 因此不会出现"进入容差被吸走、离开容差被弹回"的来回跳动。
QVariantMap ImageCanvasBridge::snapGuides(int index, qreal proposedX,
                                          qreal proposedY, qreal viewScale) const {
    QVariantMap result;
    result["guideX"] = -1.0; result["guideY"] = -1.0;
    if (index < 0 || index >= m_layers.size() || viewScale <= 0) return result;
    const QVariantMap b = boxOf(index);
    const qreal w = b.value("w").toDouble(), h = b.value("h").toDouble();
    const qreal tolerance = m_snapDistance / viewScale;

    auto nearest = [tolerance](const QVariantList& guides, qreal a, qreal len) -> qreal {
        qreal bestTarget = -1.0, bestMove = 0.0;
        const qreal edges[3] = { a, a + len / 2.0, a + len };
        for (qreal gv : edges) {
            for (const QVariant& tv : guides) {
                const qreal target = tv.toDouble();
                const qreal move = std::abs(target - gv);
                if (move > tolerance) continue;
                if (bestTarget < 0.0 || move < bestMove) { bestMove = move; bestTarget = target; }
            }
        }
        return bestTarget;
    };
    result["guideX"] = nearest(guideValues(true, index), proposedX, w);
    result["guideY"] = nearest(guideValues(false, index), proposedY, h);
    return result;
}

// 松手吸附：把第 index 层就近对齐到引导线（单次执行，不参与拖动过程）。
// 返回 { snapped, x, y }；未启用吸附或未命中时 snapped=false 且位置不变。
QVariantMap ImageCanvasBridge::snapLayer(int index) {
    QVariantMap out;
    out["snapped"] = false;
    if (index < 0 || index >= m_layers.size()) return out;
    const QVariantMap b = boxOf(index);
    const qreal x = b.value("x").toDouble(), y = b.value("y").toDouble();
    out["x"] = x; out["y"] = y;
    if (!m_snapEnabled) return out;

    const QVariantMap g = snapOffset(index, x, y, 1.0);
    const qreal nx = g.value("x").toDouble(), ny = g.value("y").toDouble();
    const bool hit = g.value("guideX").toDouble() >= 0.0
                  || g.value("guideY").toDouble() >= 0.0;
    if (hit && (std::abs(nx - x) > 0.01 || std::abs(ny - y) > 0.01)) {
        setLayer(index, { { "x", nx }, { "y", ny } });
        out["x"] = nx; out["y"] = ny; out["snapped"] = true;
    }
    return out;
}

void ImageCanvasBridge::alignLayer(int index, const QString& alignment,
                                   const QString& target) {
    QVariantMap b = boxOf(index);
    if (b.isEmpty()) return;
    const qreal x = b["x"].toDouble(), y = b["y"].toDouble();
    const qreal w = b["w"].toDouble(), h = b["h"].toDouble();
    // 目标盒：画布 / 所有图层包围盒 / 指定图层。
    // 以画布为目标时，左侧先扣掉悬浮工具栏占用的留白，避免图层被对齐到工具栏下方。
    qreal tx = m_insetLeft, ty = 0, tw = m_canvasW - m_insetLeft, th = m_canvasH;
    bool ok = false;
    int ti = target.toInt(&ok);
    if (ok && ti >= 0 && ti < m_layers.size()) {
        const QVariantMap t = boxOf(ti);
        tx = t["x"].toDouble(); ty = t["y"].toDouble();
        tw = t["w"].toDouble(); th = t["h"].toDouble();
    } else if (target == "layers") {
        qreal minX = 1e18, minY = 1e18, maxX = -1e18, maxY = -1e18;
        for (int i = 0; i < m_layers.size(); ++i) {
            const QVariantMap o = boxOf(i);
            minX = std::min(minX, o["x"].toDouble());
            minY = std::min(minY, o["y"].toDouble());
            maxX = std::max(maxX, o["x"].toDouble() + o["w"].toDouble());
            maxY = std::max(maxY, o["y"].toDouble() + o["h"].toDouble());
        }
        tx = minX; ty = minY; tw = maxX - minX; th = maxY - minY;
    }
    qreal nx = x, ny = y;
    if (alignment == "left")          nx = tx;
    else if (alignment == "hcenter")  nx = tx + (tw - w) / 2.0;
    else if (alignment == "right")    nx = tx + tw - w;
    else if (alignment == "top")      ny = ty;
    else if (alignment == "vcenter")  ny = ty + (th - h) / 2.0;
    else if (alignment == "bottom")   ny = ty + th - h;
    setLayer(index, { { "x", std::round(nx) }, { "y", std::round(ny) } });
}

void ImageCanvasBridge::distributeLayers(const QString& mode) {
    const int n = m_layers.size();
    if (n < 3) return;
    const bool horizontal = mode.startsWith("h");
    const bool spacing = mode.endsWith("Spacing");
    QList<int> order;
    for (int i = 0; i < n; ++i) order << i;
    std::sort(order.begin(), order.end(), [&](int a, int c) {
        const QVariantMap ba = boxOf(a), bc = boxOf(c);
        const qreal ka = horizontal ? ba["cx"].toDouble() : ba["cy"].toDouble();
        const qreal kc = horizontal ? bc["cx"].toDouble() : bc["cy"].toDouble();
        return ka < kc;
    });
    const auto pos = [&](int i) {
        const QVariantMap b = boxOf(i);
        return horizontal ? b["x"].toDouble() : b["y"].toDouble();
    };
    const auto len = [&](int i) {
        const QVariantMap b = boxOf(i);
        return horizontal ? b["w"].toDouble() : b["h"].toDouble();
    };
    const int first = order.first(), last = order.last();
    const qreal steps = qreal(n - 1);
    if (spacing) {
        qreal span = pos(last) + len(last) - pos(first);
        qreal sum = 0;
        for (int i : order) sum += len(i);
        const qreal gap = (span - sum) / steps;
        qreal p = pos(first);
        for (int i : order) {
            QVariantMap g;
            if (horizontal) g["x"] = std::round(p); else g["y"] = std::round(p);
            setLayer(i, g);
            p += len(i) + gap;
        }
    } else {
        const qreal from = pos(first) + len(first) / 2.0;
        const qreal to   = pos(last)  + len(last)  / 2.0;
        for (int rank = 0; rank < order.size(); ++rank) {
            const int i = order.at(rank);
            const qreal middle = from + (to - from) * rank / steps;
            const qreal delta = middle - (pos(i) + len(i) / 2.0);
            QVariantMap g;
            if (horizontal) g["x"] = std::round(pos(i) + delta);
            else            g["y"] = std::round(pos(i) + delta);
            setLayer(i, g);
        }
    }
}

// LayerDistances.moving：拖动框到与它在另一轴上重叠的邻近图层/画布的像素间距
QVariantList ImageCanvasBridge::distanceLines(int index) const {
    QVariantList out;
    const QVariantMap b = boxOf(index);
    if (b.isEmpty()) return out;
    const qreal x = b["x"].toDouble(), y = b["y"].toDouble();
    const qreal w = b["w"].toDouble(), h = b["h"].toDouble();
    struct Rect { qreal x, y, w, h; };
    QList<Rect> rects;
    for (int i = 0; i < m_layers.size(); ++i) {
        if (i == index) continue;
        const QVariantMap o = boxOf(i);
        rects << Rect{ o["x"].toDouble(), o["y"].toDouble(),
                       o["w"].toDouble(), o["h"].toDouble() };
    }
    rects << Rect{ 0, 0, qreal(m_canvasW), qreal(m_canvasH) };
    for (bool horizontal : { true, false }) {
        const qreal low  = horizontal ? x : y;
        const qreal high = horizontal ? x + w : y + h;
        const qreal a0   = horizontal ? y : x;
        const qreal a1   = horizontal ? y + h : x + w;
        qreal before = -1e18, after = 1e18;
        for (const Rect& r : rects) {
            const qreal o0 = horizontal ? r.y : r.x;
            const qreal o1 = horizontal ? r.y + r.h : r.x + r.w;
            if (o0 >= a1 || o1 <= a0) continue;   // 另一轴无重叠则不计
            const qreal e0 = horizontal ? r.x : r.y;
            const qreal e1 = horizontal ? r.x + r.w : r.y + r.h;
            if (e0 <= low && e0 > before) before = e0;
            if (e1 >= high && e1 < after) after = e1;
        }
        const qreal across = (a0 + a1) / 2.0;
        if (before > -1e17 && low - before >= 0.5) {
            QVariantMap l;
            l["horizontal"] = horizontal; l["from"] = before; l["to"] = low;
            l["across"] = across; l["length"] = low - before;
            out << l;
        }
        if (after < 1e17 && after - high >= 0.5) {
            QVariantMap l;
            l["horizontal"] = horizontal; l["from"] = high; l["to"] = after;
            l["across"] = across; l["length"] = after - high;
            out << l;
        }
    }
    return out;
}

// ── 图层变换：底部栏按钮在画布模式下的映射 ──────────────────────────────
// 全部是非破坏性几何操作：只改图层 origin/size/rotation/flip，不动像素。
// index < 0 = 作用于全部图层（与 ImageView 的 xxxAll 语义一致）。
void ImageCanvasBridge::scaleLayer(int index, qreal factor) {
    if (factor <= 0) return;
    auto apply = [&](int i) {
        const QVariantMap b = boxOf(i);
        const qreal w = b.value("w").toDouble() * factor;
        const qreal h = b.value("h").toDouble() * factor;
        const qreal cx = b.value("cx").toDouble(), cy = b.value("cy").toDouble();
        QVariantMap m = m_layers.at(i).toMap();
        // 底部 +/- 是整体缩放：框与内容尺寸同步变化，不是裁剪。
        // 以框中心为锚点缩放，图片相对框中心的偏移也按同比例缩放。
        m["contentW"] = m.value("contentW", b.value("w").toDouble()).toDouble() * factor;
        m["contentH"] = m.value("contentH", b.value("h").toDouble()).toDouble() * factor;
        m["contentOX"] = m.value("contentOX", 0).toDouble() * factor;
        m["contentOY"] = m.value("contentOY", 0).toDouble() * factor;
        m["w"] = std::max(1.0, w); m["h"] = std::max(1.0, h);
        m["x"] = cx - w / 2.0;     m["y"] = cy - h / 2.0;
        m_layers[i] = m;
    };
    if (index >= 0) { apply(index); notifyLayers(); notifyContent(); return; }
    for (int i = 0; i < m_layers.size(); ++i) apply(i);
    notifyLayers();
    notifyContent();
}

// 旋转 90° 的整数倍。裁剪框始终正置，所以旋转后框的宽高互换、中心不变；
// 图片内容绕「裁剪框中心」转动（旋转前看到的那块内容整体一起转），因此图片
// 相对框中心的偏移也跟着转同样的角度。
void ImageCanvasBridge::rotateLayer(int index, qreal degrees) {
    auto apply = [&](int i) {
        QVariantMap m = m_layers.at(i).toMap();
        const qreal r = m.value("rotation", 0).toDouble() + degrees;
        m["rotation"] = std::fmod(std::fmod(r, 360.0) + 360.0, 360.0);
        const qreal w = m.value("w", 1).toDouble(), h = m.value("h", 1).toDouble();
        const qreal cx = m.value("x", 0).toDouble() + w / 2.0;
        const qreal cy = m.value("y", 0).toDouble() + h / 2.0;
        const qreal ox = m.value("contentOX", 0).toDouble();
        const qreal oy = m.value("contentOY", 0).toDouble();
        // 框的宽高互换，中心不动
        m["w"] = h; m["h"] = w;
        m["x"] = cx - h / 2.0; m["y"] = cy - w / 2.0;
        // 偏移随图片一起旋转。界面坐标 y 向下，正向角度为顺时针：
        //   +90°: (ox, oy) → (-oy, ox)      -90°: (ox, oy) → (oy, -ox)
        m["contentOX"] = degrees > 0 ? -oy :  oy;
        m["contentOY"] = degrees > 0 ?  ox : -ox;
        m_layers[i] = m;
    };
    if (index >= 0) { if (index < m_layers.size()) apply(index); }
    else for (int i = 0; i < m_layers.size(); ++i) apply(i);
    notifyLayers();
}

void ImageCanvasBridge::flipLayer(int index, bool horizontal) {
    const QString key = horizontal ? "flipH" : "flipV";
    auto apply = [&](int i) {
        QVariantMap m = m_layers.at(i).toMap();
        m[key] = !m.value(key, false).toBool();
        m_layers[i] = m;
    };
    if (index >= 0) { if (index < m_layers.size()) apply(index); }
    else for (int i = 0; i < m_layers.size(); ++i) apply(i);
    notifyLayers();
}

void ImageCanvasBridge::resetLayer(int index) {
    auto apply = [&](int i) {
        QVariantMap m = m_layers.at(i).toMap();
        const qreal sw = m.value("initW", m.value("w", 1)).toDouble();
        const qreal sh = m.value("initH", m.value("h", 1)).toDouble();
        const qreal cx = m.value("x", 0).toDouble() + m.value("w", 1).toDouble() / 2.0;
        const qreal cy = m.value("y", 0).toDouble() + m.value("h", 1).toDouble() / 2.0;
        m["w"] = sw; m["h"] = sh;
        m["x"] = cx - sw / 2.0; m["y"] = cy - sh / 2.0;
        m["contentW"] = sw; m["contentH"] = sh;
        m["contentOX"] = 0.0; m["contentOY"] = 0.0;
        m["rotation"] = 0.0; m["flipH"] = false; m["flipV"] = false;
        m_layers[i] = m;
    };
    if (index >= 0) { if (index < m_layers.size()) apply(index); }
    else for (int i = 0; i < m_layers.size(); ++i) apply(i);
    notifyLayers();
    notifyContent();
    fitCanvasToLayers();
}

QVariantMap ImageCanvasBridge::compose(const QVariantList& images, int labelMode,
                                       const QColor& fillColor) const {
    // 合成的是「图片内容」，不是画布：画布（视口）只是承载图片的工作区，
    // 导出范围、尺寸都与画布无关，只由图层内容决定（与图片剪辑软件一致）。
    //   · 范围：所有可见图层「裁剪框内的图片内容」经旋转 / 翻转后的包围盒。
    //     单张图未裁剪就是原图本身，裁剪后只剩裁剪框里的部分（尺寸随裁剪变化）；
    //     多张图是它们排布后整体占据的范围，图与图之间为透明。
    //   · 分辨率：按原始像素导出。比例取「让显示比例最小的那张图恰好 1:1」，
    //     没有任何一张图会被放大超过原图；被单独放大过的图按比例放大。
    //     恰好 1:1 的图逐像素照搬，不缩放、不插值。
    //   · 裁剪边对齐到原图的整像素：输出里的每个像素都对应原图的完整像素，
    //     边缘不会多出半格的透明空白。
    //   · 被拖到视口外的部分照常导出：预览里看不到不等于被裁掉。
    //   · 空白填充：组合图里图片没覆盖到的地方默认透明（alpha），也可由
    //     fillColor 指定为任意颜色。
    struct Part {
        QImage img;
        int index = 0;
        int zOrder = 0;                            // 叠放顺序（数值大的在上面）
        // 画布坐标（预览像素）
        qreal x = 0, y = 0, w = 0, h = 0;        // 裁剪框
        qreal ccx = 0, ccy = 0, cw = 0, ch = 0;  // 图片中心（画布坐标）与内容尺寸
        qreal rotation = 0;
        bool flipH = false, flipV = false;
        // 以下为导出像素
        bool native = false;                      // 恰好 1:1
        bool axisAligned = true;                  // 旋转为 90° 整数倍
        qreal tx = 0, ty = 0;                     // 裁剪框中心（画布原点为基准）
        qreal ix = 0, iy = 0;                     // 图片落点（以裁剪框中心为原点）
        qreal dw = 0, dh = 0;                     // 图片绘制尺寸
        // 裁剪框内的可见范围：以裁剪框中心为原点的整像素矩形
        int vx0 = 0, vy0 = 0, vw = 0, vh = 0;
        // 可见范围经翻转 / 旋转后的包围盒（以画布原点为基准，整数值）
        qreal minX = 1e18, minY = 1e18, maxX = -1e18, maxY = -1e18;
    };
    QList<Part> parts;
    qreal scale = 0;   // 导出像素 / 画布像素
    const int count = int(std::min(m_layers.size(), images.size()));
    for (int i = 0; i < count; ++i) {
        const QVariantMap m = m_layers.at(i).toMap();
        if (!m.value("visible", true).toBool()) continue;
        const QImage im = toArgb32(images.at(i).value<QImage>());
        if (im.isNull()) continue;
        Part p;
        p.img = im;
        p.index = i;
        p.zOrder = m.value("z", i).toInt();
        p.x = m.value("x", 0).toDouble();
        p.y = m.value("y", 0).toDouble();
        p.w = std::max(1.0, m.value("w", im.width()).toDouble());
        p.h = std::max(1.0, m.value("h", im.height()).toDouble());
        p.cw = m.value("contentW", p.w).toDouble();
        p.ch = m.value("contentH", p.h).toDouble();
        if (p.cw <= 0 || p.ch <= 0) continue;
        // 图片中心 = 裁剪框中心 + 偏移（与界面 delegate 一致）
        p.ccx = p.x + p.w / 2.0 + m.value("contentOX", 0).toDouble();
        p.ccy = p.y + p.h / 2.0 + m.value("contentOY", 0).toDouble();
        p.rotation = m.value("rotation", 0).toDouble();
        p.flipH = m.value("flipH", false).toBool();
        p.flipV = m.value("flipV", false).toBool();
        // 这张图恰好 1:1 时，每个画布像素对应的导出像素数
        scale = std::max(scale, std::min(im.width() / p.cw, im.height() / p.ch));
        parts << p;
    }
    if (parts.isEmpty() || scale <= 0) return {};
    // 按叠放顺序从下到上绘制，重叠时的遮挡关系与画布上一致
    std::stable_sort(parts.begin(), parts.end(),
                     [](const Part& a, const Part& b) { return a.zOrder < b.zOrder; });

    for (Part& p : parts) {
        const qreal W = p.img.width(), H = p.img.height();
        p.dw = p.cw * scale;
        p.dh = p.ch * scale;
        p.native = std::abs(p.dw - W) < 1e-4 && std::abs(p.dh - H) < 1e-4;
        // 图层变换与界面 delegate 一致：图片绕自身中心旋转、翻转，裁剪框是画布上
        // 正置的矩形（不随图片旋转）。
        // 旋转为 90° 整数倍时像素一一对应，中心也取整，保证整像素对齐；
        // 其余角度包围盒向外取整。
        p.axisAligned = std::fmod(std::abs(p.rotation), 90.0) < 1e-6;
        // 换算到「以图片中心为原点、单位为导出像素」的图层坐标系
        p.tx = p.ccx * scale;
        p.ty = p.ccy * scale;
        if (p.axisAligned) { p.tx = std::round(p.tx); p.ty = std::round(p.ty); }
        // 图片左上角相对图片中心的位置
        const qreal left = -p.dw / 2.0, top = -p.dh / 2.0;
        p.ix = std::round(left);
        p.iy = std::round(top);
        // 把裁剪框的四个角变换到图层坐标系（与绘制相反：先逆翻转、再逆旋转），
        // 取其包围盒作为裁剪范围。旋转是 90° 整数倍时它仍是正置矩形。
        const qreal rad = qDegreesToRadians(p.rotation);
        const qreal co = std::cos(rad), si = std::sin(rad);
        const qreal fc[4][2] = {
            { p.x, p.y }, { p.x + p.w, p.y },
            { p.x + p.w, p.y + p.h }, { p.x, p.y + p.h }
        };
        qreal bx0 = 1e18, by0 = 1e18, bx1 = -1e18, by1 = -1e18;
        for (const auto& c : fc) {
            qreal ex = c[0] * scale - p.tx, ey = c[1] * scale - p.ty;
            if (p.flipH) ex = -ex;
            if (p.flipV) ey = -ey;
            const qreal qx =  ex * co + ey * si;
            const qreal qy = -ex * si + ey * co;
            bx0 = std::min(bx0, qx); bx1 = std::max(bx1, qx);
            by0 = std::min(by0, qy); by1 = std::max(by1, qy);
        }
        // 裁剪框与图片的交集（图层坐标系）
        const qreal x0f = std::max(bx0, left), x1f = std::min(bx1, left + p.dw);
        const qreal y0f = std::max(by0, top),  y1f = std::min(by1, top + p.dh);
        if (x1f - x0f < 0.5 || y1f - y0f < 0.5) continue;   // 没有可见内容
        int c0, c1, r0, r1;   // 可见范围相对图片左上角的整像素区间
        if (p.native) {
            // 1:1：裁剪边对齐到原图的整像素
            c0 = int(std::max(0.0, std::round(x0f - left)));
            c1 = int(std::min(W, std::round(x1f - left)));
            r0 = int(std::max(0.0, std::round(y0f - top)));
            r1 = int(std::min(H, std::round(y1f - top)));
        } else {
            // 需要缩放的图：可见范围取整，并限制在图片实际覆盖的像素内
            c0 = std::max(int(std::round(x0f)) - int(p.ix), 0);
            c1 = std::min(int(std::round(x1f)) - int(p.ix),
                          int(std::ceil(p.ix + p.dw - 1e-6)) - int(p.ix));
            r0 = std::max(int(std::round(y0f)) - int(p.iy), 0);
            r1 = std::min(int(std::round(y1f)) - int(p.iy),
                          int(std::ceil(p.iy + p.dh - 1e-6)) - int(p.iy));
        }
        p.vx0 = int(p.ix) + c0;
        p.vy0 = int(p.iy) + r0;
        p.vw = c1 - c0;
        p.vh = r1 - r0;
        if (p.vw <= 0 || p.vh <= 0) continue;

        // 可见范围的四个角经「先旋转、再翻转」后落到画布上的位置
        // （界面实测：rotation 在内，transform 里的翻转在外；顺序反了结果会差 180°）。
        p.minX = 1e18; p.minY = 1e18; p.maxX = -1e18; p.maxY = -1e18;
        const qreal corners[4][2] = {
            { qreal(p.vx0), qreal(p.vy0) }, { qreal(p.vx0 + p.vw), qreal(p.vy0) },
            { qreal(p.vx0 + p.vw), qreal(p.vy0 + p.vh) }, { qreal(p.vx0), qreal(p.vy0 + p.vh) }
        };
        for (const auto& c : corners) {
            const qreal lx = c[0], ly = c[1];
            const qreal rx = lx * co - ly * si, ry = lx * si + ly * co;
            const qreal fx = p.flipH ? -rx : rx, fy = p.flipV ? -ry : ry;
            const qreal dx = fx + p.tx;
            const qreal dy = fy + p.ty;
            const qreal sx = p.axisAligned ? std::round(dx) : std::floor(dx + 1e-6);
            const qreal sy = p.axisAligned ? std::round(dy) : std::floor(dy + 1e-6);
            const qreal ex = p.axisAligned ? std::round(dx) : std::ceil(dx - 1e-6);
            const qreal ey = p.axisAligned ? std::round(dy) : std::ceil(dy - 1e-6);
            p.minX = std::min(p.minX, sx); p.minY = std::min(p.minY, sy);
            p.maxX = std::max(p.maxX, ex); p.maxY = std::max(p.maxY, ey);
        }
    }

    // 导出范围 = 所有可见内容的包围盒
    int minX = INT_MAX, minY = INT_MAX, maxX = INT_MIN, maxY = INT_MIN;
    for (const Part& p : parts) {
        if (p.vw <= 0 || p.vh <= 0) continue;
        minX = std::min(minX, int(p.minX)); minY = std::min(minY, int(p.minY));
        maxX = std::max(maxX, int(p.maxX)); maxY = std::max(maxY, int(p.maxY));
    }
    const int outW = maxX - minX, outH = maxY - minY;
    if (outW <= 0 || outH <= 0) return {};

    QImage result(outW, outH, QImage::Format_ARGB32);
    // 空白处的填充：透明（默认）或任意颜色。只铺在图片没有覆盖到的地方，
    // 图片本身的像素不受影响。
    result.fill(fillColor.isValid() ? fillColor : Qt::transparent);
    QPainter p(&result);
    p.setRenderHint(QPainter::Antialiasing, false);
    p.setRenderHint(QPainter::SmoothPixmapTransform, false);
    for (const Part& t : parts) {
        if (t.vw <= 0 || t.vh <= 0) continue;
        p.save();
        p.translate(t.tx - minX, t.ty - minY);
        // 先旋转、再翻转：翻转在旋转之外，与界面一致
        p.scale(t.flipH ? -1.0 : 1.0, t.flipV ? -1.0 : 1.0);
        p.rotate(t.rotation);
        // 只保留裁剪框内的部分
        p.setClipRect(QRectF(t.vx0, t.vy0, t.vw, t.vh));
        if (t.native) {
            // 1:1：逐像素照搬，不插值
            p.drawImage(QPointF(t.ix, t.iy), t.img);
        } else {
            p.setRenderHint(QPainter::SmoothPixmapTransform, true);
            p.drawImage(QRectF(t.ix, t.iy, t.dw, t.dh), t.img);
        }
        p.restore();
    }
    if (labelMode == 1) {
        // 通道编号标在各自可见范围的左上角，始终正向显示（不随图层旋转 / 翻转）
        QFont f; f.setPixelSize(11); f.setBold(true);
        p.setFont(f);
        QFontMetrics fm(f);
        p.setPen(QColor(255, 255, 255, 230));
        for (const Part& t : parts) {
            if (t.vw <= 0 || t.vh <= 0) continue;
            const QString tag = QString::number(t.index + 1);
            const qreal lx = t.minX - minX, ly = t.minY - minY;
            p.fillRect(QRectF(lx + 2, ly + 2, fm.horizontalAdvance(tag) + 8, fm.height() + 2),
                       QColor(0, 0, 0, 170));
            p.drawText(QPointF(lx + 6, ly + 2 + fm.ascent()), tag);
        }
    }
    p.end();
    // QML 里读不到 QImage 的宽高，这里把导出尺寸一并给出
    QVariantMap out;
    out["image"] = result;
    out["width"] = result.width();
    out["height"] = result.height();
    return out;
}

QString ImageCanvasBridge::exportToDownloads(const QImage& image,
                                              const QString& format) const {
    if (image.isNull()) return {};
    static const QStringList kAllowed = { "png", "jpg", "jpeg", "bmp", "webp", "tiff" };
    QString fmt = format.toLower();
    if (!kAllowed.contains(fmt)) fmt = "png";
    const QString ext = (fmt == "jpeg") ? "jpg" : fmt;
    const QByteArray qtFormat = (ext == "jpg") ? QByteArray("JPEG") : ext.toUpper().toUtf8();
    QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    if (dir.isEmpty()) dir = QDir::homePath() + "/Downloads";
    QDir().mkpath(dir);
    const QString stamp = QDateTime::currentDateTime().toString("yyyyMMdd_HHmmss");
    QString path = QDir(dir).filePath(stamp + "." + ext);
    for (int i = 2; QFileInfo::exists(path) && i < 100; ++i)
        path = QDir(dir).filePath(QString("%1_%2.%3").arg(stamp).arg(i).arg(ext));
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
