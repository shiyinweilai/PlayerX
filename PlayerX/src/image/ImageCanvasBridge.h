// ImageCanvasBridge.h — 图片分析「自由画布」图层桥接
//
// 能力模型来自开源项目 Compositor（macOS Swift/Metal 图层编辑器），按 PlayerX
// 的 Qt/C++/QML 框架重新实现，不依赖任何 Cocoa / Metal / Swift 代码：
//   · LayerTransform：origin + size + rotation + flip 的非破坏性变换；
//   · TransformSnap：屏幕固定容差的边缘/中心吸附（画布 + 其它图层）；
//   · LayerAlignment：6 种对齐 + 间距分布；
//   · LayerDistances：拖拽时显示到画布/邻近图层的像素间距。
//
// 图层数据模型：x/y/w/h 是「裁剪框」，始终正置（画布坐标方向），即图层在画布上
// 的可见范围；rotation（90° 整数倍）与 flipH/flipV 只作用于框内的图片内容，绕
// 图片中心变换；图片中心 = 裁剪框中心 + (contentOX, contentOY)，contentW/H 为
// 图片内容（未旋转）的尺寸。因此选中框、手柄、命中检测、对齐、吸附都可以直接
// 以裁剪框为准，旋转过的图层也不例外。
//
// 职责边界：本类只持有「图层几何 + 画布尺寸」的纯数据与算法，不碰
// ImageBridge 的解码/解析能力，也不触达其它模块。图片像素由 QML 通过
// ImageBridge.image(slot) 取得；导出时由 QML 传入 image 列表，本类按图层
// 几何用 QPainter 合成，像素与源逐点一致（不缩放、不插值）。
//
// 暴露给 QML：
//   layers（QVariantList，含 slot/x/y/w/h/rotation/flipH/flipV/visible）
//   canvasWidth / canvasHeight / snapEnabled / snapDistance
//   setCanvasSize / resetLayout / setLayer / moveLayer / resizeLayer
//   snapOffset / alignLayer / distributeLayers / distanceLines
//   compose(images, labelMode) → { image, width, height }（图片内容的原始分辨率合成）
//   exportToDownloads(image, format) → QString

#pragma once

#include <QObject>
#include <QImage>
#include <QVariantList>
#include <QVariantMap>
#include <QString>
#include <QColor>

class ImageCanvasBridge : public QObject {
    Q_OBJECT

public:
    explicit ImageCanvasBridge(QObject* parent = nullptr);

    // 图层几何列表（QVariantList of QVariantMap），QML 可直接绑定渲染。
    Q_PROPERTY(QVariantList layers READ layers WRITE setLayers NOTIFY layersChanged)
    // 几何版本号：delegate 靠它刷新绑定，而不需要 Repeater 重建（避免拖拽时
    // MouseArea 被销毁导致 pressed 丢失）。每次 layersChanged 自动递增。
    Q_PROPERTY(int revision READ revision NOTIFY layersChanged)
    // 内容尺寸版本号：只在 contentW/H 真正改变时递增（缩放/重置/初始化），
    // 拖拽移动与裁剪只改框、不递增，避免每帧重取图 / 重缩放原图导致闪屏。
    Q_PROPERTY(int contentVersion READ contentVersion NOTIFY contentChanged)
    Q_PROPERTY(int canvasWidth  READ canvasWidth  WRITE setCanvasWidth  NOTIFY canvasChanged)
    Q_PROPERTY(int canvasHeight READ canvasHeight WRITE setCanvasHeight NOTIFY canvasChanged)
    Q_PROPERTY(bool snapEnabled READ snapEnabled WRITE setSnapEnabled NOTIFY snapChanged)
    // 吸附容差（屏幕点），Compositor 用固定 10pt 让任意缩放下手感一致
    Q_PROPERTY(qreal snapDistance READ snapDistance WRITE setSnapDistance NOTIFY snapChanged)
    // 画布左侧留白（逻辑像素）：画布上悬浮着工具栏时，对齐与吸附的参考区域
    // 从这段留白之后开始，避免图层被对齐到工具栏下方。导出尺寸不受影响。
    Q_PROPERTY(int canvasInsetLeft READ canvasInsetLeft WRITE setCanvasInsetLeft NOTIFY canvasChanged)

    QVariantList layers() const { return m_layers; }
    int revision() const { return m_revision; }
    int contentVersion() const { return m_contentVersion; }
    void setLayers(const QVariantList& v);
    int canvasWidth()  const { return m_canvasW; }
    int canvasHeight() const { return m_canvasH; }
    int canvasInsetLeft() const { return m_insetLeft; }
    bool snapEnabled() const { return m_snapEnabled; }
    qreal snapDistance() const { return m_snapDistance; }
    void setCanvasWidth(int v);
    void setCanvasHeight(int v);
    void setCanvasInsetLeft(int v);
    void setSnapEnabled(bool v);
    void setSnapDistance(qreal v);

    // 用当前打开的 slot（含原始宽高）初始化画布：等比 fit 到视口内并网格排布，
    // 画布尺寸取包围盒；返回 layers 供 QML 绑定。
    Q_INVOKABLE QVariantList resetLayout(const QVariantList& slotSizes,
                                        int viewportW, int viewportH,
                                        int gap = 0);
    // 画布尺寸 = 所有图层包围盒（贴合内容，不额外留白），最小 1×1
    Q_INVOKABLE void fitCanvasToLayers();

    // 单个图层的几何写入（QML 拖拽结束时提交）
    Q_INVOKABLE void setLayer(int index, const QVariantMap& geometry);
    // 按索引读取单个图层（供 delegate 在 revision 变化时刷新，不重建 delegate）
    Q_INVOKABLE QVariantMap layerAt(int index) const;
    // 内容绘制尺寸（不依赖 revision，供 delegate 独立刷新）
    Q_INVOKABLE QVariantMap contentSize(int index) const;
    // 图片中心相对裁剪框中心的偏移 {x, y}（画布坐标方向，不随旋转 / 翻转）。
    // 裁剪时它反向补偿框中心的位移，保证图片在画布上绝对不动。
    // 只依赖 revision，与 contentVersion 无关，裁剪不会触发重取图 / 重缩放。
    Q_INVOKABLE QVariantMap contentOffset(int index) const;
    // 把图层坐标钳在画布内（画布即视口，不允许拖出边界）
    Q_INVOKABLE void clampLayer(int index);
    // 相对移动（返回吸附后的新位置，供 QML 实时反馈）
    Q_INVOKABLE QVariantMap moveLayer(int index, qreal dx, qreal dy,
                                      qreal viewScale = 1.0);
    // 以固定锚点缩放（拖角手柄），保持宽高比可选
    Q_INVOKABLE QVariantMap resizeLayer(int index, qreal newW, qreal newH,
                                        bool keepRatio = false);
    // 单边/四边缩放：edge ∈ left|right|top|bottom，delta 为该边在画布坐标系的位移。
    // 对边保持固定，因此可用于任意一条边的拖拽缩放（含负向裁剪）。
    Q_INVOKABLE QVariantMap resizeEdge(int index, const QString& edge, qreal delta,
                                        bool keepRatio = false);
    // 四角缩放：corner ∈ tl|tr|bl|br，以对角为固定锚点
    Q_INVOKABLE QVariantMap resizeCorner(int index, const QString& corner,
                                          qreal dx, qreal dy, bool keepRatio = false);

    // TransformSnap：把第 index 层从候选位置吸附到画布/其它图层的边缘与中心。
    // viewScale 把屏幕点容差换算成画布像素；返回 {dx, dy, snapX, snapY, guideX, guideY}
    Q_INVOKABLE QVariantMap snapOffset(int index, qreal proposedX, qreal proposedY,
                                       qreal viewScale = 1.0) const;

    // 拖动中的吸附提示：只返回命中的引导线 { guideX, guideY }（未命中为 -1），
    // 不产生任何位移。返回 { guideX, guideY }
    Q_INVOKABLE QVariantMap snapGuides(int index, qreal proposedX, qreal proposedY,
                                       qreal viewScale = 1.0) const;

    // 松手吸附：把图层就近对齐到引导线，仅在拖拽结束时调用一次。
    // 返回 { snapped, x, y }
    Q_INVOKABLE QVariantMap snapLayer(int index);

    // LayerAlignment：alignment ∈ left|hcenter|right|top|vcenter|bottom
    // target 为 "canvas" | "layers"（所有选中层的包围盒）| 具体图层 index
    Q_INVOKABLE void alignLayer(int index, const QString& alignment,
                                const QString& target = "canvas");
    // LayerDistribution：按水平/垂直中心或间距均分所有图层
    Q_INVOKABLE void distributeLayers(const QString& mode);

    // LayerDistances：拖拽第 index 层时到画布/邻近图层的像素间距辅助线
    Q_INVOKABLE QVariantList distanceLines(int index) const;

    // ── 图层变换（底部栏按钮在画布模式下的映射，非破坏性几何操作）──
    // index < 0 表示作用于全部图层；scale 为倍率，其余为增量/开关。
    Q_INVOKABLE void scaleLayer(int index, qreal factor);
    Q_INVOKABLE void rotateLayer(int index, qreal degrees);
    Q_INVOKABLE void flipLayer(int index, bool horizontal);
    Q_INVOKABLE void resetLayer(int index);

    // 按图层几何合成「图片内容」。导出的是图片本身而不是画布：
    // 范围是所有可见图层内容的包围盒，比例按原始像素（恰好 1:1 的图逐像素照搬，
    // 不缩放、不插值）；画布 / 视口尺寸不参与导出。
    // fillColor：图片没覆盖到的空白处的填充色，默认透明；传任意颜色即以该颜色填充。
    // 返回 { image: QImage, width, height }：QML 里读不到 QImage 的宽高，故一并给出。
    // images 与 layers 顺序一致；labelMode: 0=无, 1=各图层可见范围左上角的通道编号。
    Q_INVOKABLE QVariantMap compose(const QVariantList& images,
                                    int labelMode = 0,
                                    const QColor& fillColor = QColor()) const;
    Q_INVOKABLE QString exportToDownloads(const QImage& image,
                                          const QString& format) const;

signals:
    void layersChanged();
    void contentChanged();
    void canvasChanged();
    void snapChanged();

private:
    static QImage toArgb32(const QImage& src);
    QVariantMap boxOf(int index) const;
    QVariantList guideValues(bool horizontal, int excludeIndex) const;
    void notifyLayers();
    void notifyContent();

    // 画布尺寸由 QML 视口（播放窗口）决定，通过 setCanvasWidth/Height 写入；
    // 这里只是初始默认值，保证首次渲染前 compose 不拿到 0 尺寸。
    static constexpr int kDefaultCanvas = 1200;
    QVariantList m_layers;
    int m_canvasW = kDefaultCanvas;
    int m_canvasH = kDefaultCanvas;
    int m_insetLeft = 0;          // 画布左侧留白（悬浮工具栏占用的宽度）
    int m_revision = 0;
    int m_contentVersion = 0;
    bool m_snapEnabled = true;
    qreal m_snapDistance = 10.0;
};
