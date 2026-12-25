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

// 第 index 层的 upright 包围盒（忽略旋转，与 Compositor 的 box(of:) 一致）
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

QVariantMap ImageCanvasBridge::resizeEdge(int index, const QString& edge,
                                          qreal delta, bool keepRatio) {
    QVariantMap b = boxOf(index);
    if (b.isEmpty()) return {};
    qreal x = b["x"].toDouble(), y = b["y"].toDouble();
    qreal w = b["w"].toDouble(), h = b["h"].toDouble();
    const qreal oldW = w, oldH = h;
    if (edge == "left")        { w -= delta; x += delta; }
    else if (edge == "right")  { w += delta; }
    else if (edge == "top")    { h -= delta; y += delta; }
    else if (edge == "bottom") { h += delta; }
    else return boxOf(index);

    // 拖过对边时钳到最小 1px，避免负宽高把图层翻面（裁剪语义由画布裁掉）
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
    setLayer(index, { { "x", x }, { "y", y },
                      { "w", std::max(1.0, w) }, { "h", std::max(1.0, h) } });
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
    // 四角与四边统一为「裁剪框」语义：只改框的 x/y/w/h，内容尺寸
    // contentW/H 保持不变，超出框的部分由画布 clip 裁掉。不做整体缩放
    // （缩放由 scaleLayer / 滚轮 / 底部栏承担），避免"拖角想裁剪却变缩放"。
    QVariantMap m = m_layers.at(index).toMap();
    m["x"] = nx; m["y"] = ny; m["w"] = nw; m["h"] = nh;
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
        // 底部 +/- 是整体缩放：框与内容尺寸同步变化，不是裁剪
        m["contentW"] = m.value("contentW", b.value("w").toDouble()).toDouble() * factor;
        m["contentH"] = m.value("contentH", b.value("h").toDouble()).toDouble() * factor;
        m["w"] = std::max(1.0, w); m["h"] = std::max(1.0, h);
        m["x"] = cx - w / 2.0;     m["y"] = cy - h / 2.0;
        m_layers[i] = m;
    };
    if (index >= 0) { apply(index); notifyLayers(); notifyContent(); return; }
    for (int i = 0; i < m_layers.size(); ++i) apply(i);
    notifyLayers();
    notifyContent();
}

void ImageCanvasBridge::rotateLayer(int index, qreal degrees) {
    auto apply = [&](int i) {
        QVariantMap m = m_layers.at(i).toMap();
        const qreal r = m.value("rotation", 0).toDouble() + degrees;
        m["rotation"] = std::fmod(std::fmod(r, 360.0) + 360.0, 360.0);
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
        m["rotation"] = 0.0; m["flipH"] = false; m["flipV"] = false;
        m_layers[i] = m;
    };
    if (index >= 0) { if (index < m_layers.size()) apply(index); }
    else for (int i = 0; i < m_layers.size(); ++i) apply(i);
    notifyLayers();
    notifyContent();
    fitCanvasToLayers();
}

QImage ImageCanvasBridge::compose(const QVariantList& images,
                                  const QColor& bgColor,
                                  int labelMode) const {
    if (m_canvasW <= 0 || m_canvasH <= 0) return {};
    QList<QImage> imgs;
    imgs.reserve(images.size());
    for (const QVariant& v : images) imgs << toArgb32(v.value<QImage>());
    QImage out(m_canvasW, m_canvasH, QImage::Format_ARGB32);
    out.fill(bgColor.isValid() ? bgColor : QColor(10, 10, 14));
    QPainter p(&out);
    p.setRenderHint(QPainter::Antialiasing, false);
    p.setRenderHint(QPainter::SmoothPixmapTransform, false);
    const int count = std::min(m_layers.size(), imgs.size());
    for (int i = 0; i < count; ++i) {
        const QVariantMap m = m_layers.at(i).toMap();
        if (!m.value("visible", true).toBool()) continue;
        const QImage& im = imgs.at(i);
        if (im.isNull()) continue;
        const qreal dx = m.value("x", 0).toDouble();
        const qreal dy = m.value("y", 0).toDouble();
        const qreal rotation = m.value("rotation", 0).toDouble();
        const bool flipH = m.value("flipH", false).toBool();
        const bool flipV = m.value("flipV", false).toBool();
        p.save();
        p.translate(dx + m.value("w", im.width()).toDouble() / 2.0,
                    dy + m.value("h", im.height()).toDouble() / 2.0);
        if (rotation != 0) p.rotate(rotation);
        if (flipH || flipV) p.scale(flipH ? -1.0 : 1.0, flipV ? -1.0 : 1.0);
        // 图层框即裁剪框：内容按 contentW/H 绘制，超出框的部分裁掉
        const qreal lw = m.value("w", im.width()).toDouble();
        const qreal lh = m.value("h", im.height()).toDouble();
        const qreal cw = m.value("contentW", lw).toDouble();
        const qreal ch = m.value("contentH", lh).toDouble();
        p.setClipRect(QRectF(-lw / 2.0, -lh / 2.0, lw, lh));
        if (std::abs(cw - im.width()) < 0.5 && std::abs(ch - im.height()) < 0.5) {
            p.drawImage(QPointF(-im.width() / 2.0, -im.height() / 2.0), im);
        } else {
            p.setRenderHint(QPainter::SmoothPixmapTransform, true);
            p.drawImage(QRectF(-cw / 2.0, -ch / 2.0, cw, ch), im);
        }
        if (labelMode == 1) {
            const QString tag = QString::number(i + 1);
            QFont f; f.setPixelSize(11); f.setBold(true);
            p.setFont(f);
            QFontMetrics fm(f);
            const int tw = fm.horizontalAdvance(tag) + 8;
            const int th = fm.height() + 2;
            p.fillRect(QRectF(-im.width() / 2.0 + 2, -im.height() / 2.0 + 2, tw, th),
                       QColor(0, 0, 0, 170));
            p.setPen(QColor(255, 255, 255, 230));
            p.drawText(QPointF(-im.width() / 2.0 + 6,
                               -im.height() / 2.0 + 2 + fm.ascent()), tag);
        }
        p.restore();
    }
    p.end();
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
