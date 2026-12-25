// ImageCanvasView.qml — 图片分析「画布」视图
//
// 与剪映等剪辑软件一致：预览区（播放窗口）就是画布，画布尺寸固定等于视口，
// 图层是画布内可自由拖动/缩放的素材框。
//
// 交互：
//   · 单击图片主体      → 选中该图层（出现选中框与手柄）；
//   · 单击画布空白处    → 取消选中；
//   · 按住图片主体拖动 → 改变图层在画布中的位置（全程严格跟随鼠标）；
//   · 拖四角手柄      → 对角缩放（对边固定，Shift 锁宽高比）；
//   · 拖四边手柄      → 单边缩放/裁剪；
//   · 底部栏          → 旋转 / 翻转 / 等比缩放 / 重置；
//   · 滚轮            → 以指针为锚点缩放选中图层。
//
// 拖拽与吸附的设计约束（与剪映等剪辑软件一致）：
//   1. 接收拖拽的 MouseArea 固定铺满画布，绝不绑定图层几何。若让它跟随图层
//      移动，鼠标相对它的局部坐标不再反映真实位移，位置只能靠绑定刷新的时序差
//      推进，会抖动。
//   2. 拖动过程中图层位置 = 按下时位置 + 鼠标累计位移，吸附只显示引导线、
//      不参与位置计算；否则会"进入容差被吸走、离开容差被弹回"来回横跳。
//   3. 松手时才执行一次吸附对齐，且仅当本次按住确实拖动过（单击选中不吸附）。
//   4. 画布上的指针交互（点选 / 取消选中 / 拖动 / 滚轮缩放）全部由同一块固定
//      铺满画布的 MouseArea 接管，它不能依赖 selected 决定是否启用，否则取消
//      选中后就再也点不回任何图层。
//
// 重要实现约束：Repeater 的 model 是「层数」而不是 ImageCanvas.layers。
// 若直接绑定 layers，每次 setLayer() 都会 emit layersChanged → Repeater 销毁
// 重建 delegate → MouseArea 的 pressed 丢失，拖拽只能走第一帧（表现为拖不动）。
// delegate 靠 ImageCanvas.revision 触发 layerAt(index) 重新求值来刷新几何。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX 1.0
import PlayerX.ImageTools 1.0

Item {
    id: canvasView
    clip: true

    property var slotImageFunc: null
    property string renderMode: "standard"
    property bool infoVisible: true
    property int labelMode: 0
    property string exportFormat: "png"

    property int selected: -1
    property bool showGuides: true
    property var _guides: ({ x: -1, y: -1 })
    property var _distances: []
    property int layerCount: 0
    // 图片源版本号：只在打开文件 / 换帧 / alpha 视图切换时递增。
    // ImageDisplayItem 的 image 绑定只依赖它，绝不随几何 revision 刷新。
    property int imageVer: 0

    signal exportPathChanged(string path)
    signal exportStatusChanged(string status)
    signal selectedSlotChanged(int slot)
    signal selectedIndexChanged(int index)

    function _src(slot) {
        return canvasView.slotImageFunc ? canvasView.slotImageFunc(slot) : undefined
    }

    // 画布尺寸固定 = 视口；图层按视口 fit 后排布在中心。
    function initialize() {
        const n = ImageBridge.slotCount
        if (n <= 0 || width <= 0 || height <= 0) return
        const sizes = []
        for (let i = 0; i < n; ++i) {
            if (!ImageBridge.hasFile(i)) { sizes.push({ width: 1, height: 1 }); continue }
            const m = ImageBridge.imageInfo(i)
            sizes.push({ width: m.width || 1, height: m.height || 1 })
        }
        ImageCanvas.canvasWidth = width
        ImageCanvas.canvasHeight = height
        ImageCanvas.resetLayout(sizes, width, height, 0)
        layerCount = n
        selected = 0
        selectedSlotChanged(0)
        selectedIndexChanged(0)
        clearGuides()
    }

    function _export() {
        const n = ImageBridge.slotCount
        if (n <= 0) { exportStatusChanged("没有可导出的图片"); return }
        const imgs = []
        for (let i = 0; i < n; ++i) imgs.push(_src(i))
        const result = ImageCanvas.compose(imgs, "#0a0a0e", labelMode)
        if (!result || result.width === 0) { exportStatusChanged("画布合成失败"); return }
        const path = ImageCanvas.exportToDownloads(result, exportFormat)
        if (path.length > 0) exportStatusChanged("")
        else exportStatusChanged("导出失败")
        exportPathChanged(path)
    }

    function selectLayer(idx) {
        const ls = ImageCanvas.layers
        if (idx < 0 || idx >= ls.length) return
        selected = idx
        const m = ls[idx]
        selectedSlotChanged(Number(m.slot !== undefined ? m.slot : idx))
        selectedIndexChanged(idx)
    }
    function clearSelection() {
        selected = -1
        selectedIndexChanged(-1)
    }
    function clearGuides() {
        _guides = { x: -1, y: -1 }
        _distances = []
    }

    // 选中层几何（根级读取，供拖把手定位）；revision 让绑定随 C++ 数据刷新
    readonly property var sel: {
        const r = ImageCanvas.revision
        void r
        if (selected < 0) return null
        const m = ImageCanvas.layerAt(selected)
        if (!m || Object.keys(m).length === 0) return null
        return { x: Number(m.x) || 0, y: Number(m.y) || 0,
                 w: Number(m.w) || 1, h: Number(m.h) || 1,
                 slot: Number(m.slot !== undefined ? m.slot : selected) }
    }

    // 画布背景：固定视口大小，棋盘格表示空白区
    Rectangle { anchors.fill: parent; color: "#101014" }
    Canvas {
        id: checker
        anchors.fill: parent
        onPaint: {
            const ctx = getContext("2d")
            ctx.fillStyle = "#14141a"
            ctx.fillRect(0, 0, width, height)
            ctx.fillStyle = "#101016"
            for (let y = 0; y < height; y += 16)
                for (let x = 0; x < width; x += 16)
                    if ((Math.floor(x / 16) + Math.floor(y / 16)) % 2 === 0)
                        ctx.fillRect(x, y, 16, 16)
        }
        Component.onCompleted: requestPaint()
    }
    // 画布边框：明确"画布到此为止"
    Rectangle {
        anchors.fill: parent
        color: "transparent"
        border.color: "#2a2a34"; border.width: 1
        z: 1
    }

    // ── 图层（model 为层数，delegate 不随几何变化重建）──
    Repeater {
        id: layerRepeater
        model: layerCount
        delegate: Item {
            id: layerItem
            required property int index
            // revision 变化时重新求值：这是 delegate 刷新的唯一触发点
            readonly property var d: {
                const r = ImageCanvas.revision
                void r
                return ImageCanvas.layerAt(index)
            }
            readonly property real lx: Number(d.x) || 0
            readonly property real ly: Number(d.y) || 0
            readonly property real lw: Number(d.w) || 1
            readonly property real lh: Number(d.h) || 1
            readonly property int slot: index   // resetLayout 中 slot === index，不依赖 revision
            readonly property real layerRot: Number(d.rotation) || 0
            readonly property bool flipH: d.flipH === true
            readonly property bool flipV: d.flipV === true
            x: lx; y: ly; width: lw; height: lh
            visible: d.visible !== false
            z: index + 2
            rotation: layerItem.layerRot
            transform: Scale {
                xScale: layerItem.flipH ? -1 : 1
                yScale: layerItem.flipV ? -1 : 1
                origin.x: layerItem.width / 2
                origin.y: layerItem.height / 2
            }

            // 裁剪容器：单边缩放只改框，内容按 contentW/H 绘制
            Item {
                anchors.fill: parent
                clip: true
                ImageDisplayItem {
                    id: disp
                    // 内容尺寸/图片源只依赖 contentVersion（缩放/重置/换图时递增），
                    // 不依赖 revision：拖动与裁剪只改框，绝不重取图、重缩放原图。
                    readonly property var cs: {
                        const v = ImageCanvas.contentVersion
                        void v
                        return ImageCanvas.contentSize(index)
                    }
                    width: cs.w || layerItem.lw
                    height: cs.h || layerItem.lh
                    // 命令式赋值：由 imageVer 显式驱动，避免 QML 把 image 绑定
                    // 卷入 delegate 的 revision 依赖图，导致拖拽时每帧重取图。
                    property int iv: 0
                    Connections {
                        target: canvasView
                        function onImageVerChanged() { disp.iv = canvasView.imageVer }
                    }
                    Component.onCompleted: disp.iv = canvasView.imageVer
                    image: {
                        const v = disp.iv
                        void v
                        return _src(index)
                    }
                    renderMode: canvasView.renderMode
                    fillBox: true
                    contentW: width
                    contentH: height
                    enabled: false
                }
            }

            // 选中框
            Rectangle {
                anchors.fill: parent
                color: "transparent"
                border.color: canvasView.selected === index ? "#5b8def" : "#3a3a44"
                border.width: canvasView.selected === index ? 2 : 1
            }

            // 通道标签
            Rectangle {
                visible: canvasView.infoVisible
                anchors.top: parent.top; anchors.left: parent.left
                anchors.margins: 4
                radius: 3; color: "#aa000000"
                implicitWidth: tagRow.implicitWidth + 10
                implicitHeight: tagRow.implicitHeight + 4
                RowLayout {
                    id: tagRow; anchors.centerIn: parent; spacing: 5
                    Rectangle { Layout.preferredWidth: 18; Layout.preferredHeight: 16; radius: 3; color: "#3a6fd8"
                        Text { anchors.centerIn: parent; text: String(index + 1); color: "#fff"; font.pixelSize: 10; font.bold: true } }
                    Text { color: "#c8c8d0"; font.pixelSize: 10
                        text: ImageBridge.fileName(layerItem.slot) || "—" }
                }
            }
        }
    }

    // ── 指针交互层（根级，固定铺满画布，坐标即视口坐标）──
    // 职责：点选图层 / 点空白取消选中 / 拖动 / 滚轮缩放，全部在这一块处理。
    // 重要：这块区域绝不能绑定图层几何。若让它跟随图层移动，鼠标相对它的局部
    // 坐标就不再反映真实位移，图层位置只能靠"绑定刷新慢一帧"的时序差推进，
    // 表现为拖动抖动、与吸附叠加后来回横跳（残影/闪烁的根因）。
    // 这里始终固定在 (0,0)，位移 = 当前鼠标画布坐标 - 按下时画布坐标，与帧时序无关。
    MouseArea {
        id: moveArea
        anchors.fill: parent
        z: 50
        hoverEnabled: true
        // 光标：拖动中抓手；悬停在任意图层上开手；空白处箭头
        cursorShape: pressed ? Qt.ClosedHandCursor
                            : (moveArea._hoverLayer >= 0 ? Qt.OpenHandCursor : Qt.ArrowCursor)
        preventStealing: true
        // 只要画布上有图层就始终启用：这块区域同时负责拖动、点选与取消选中。
        // 不能依赖 selected —— 否则一旦取消选中它就失效，再点图层也选不回来。
        enabled: layerCount > 0

        // 鼠标当前悬停的图层索引（仅用于光标形状）
        readonly property int _hoverLayer: enabled && containsMouse
            ? canvasView._layerAtPoint(mouseX, mouseY) : -1

        // 按下时的锚点（全部为画布坐标）
        property real sx: 0; property real sy: 0
        property real ox: 0; property real oy: 0
        // 本次按住是否真的拖动过：只有拖动过，松手时才执行吸附。
        // 这样「单击选中」不会把图层悄悄挪到附近的引导线上。
        property bool dragged: false

        onPressed: (m) => {
            const hit = _pressAt(m.x, m.y)
            if (hit < 0) return
            moveArea.sx = m.x; moveArea.sy = m.y
            moveArea.dragged = false
            clearGuides()
        }
        onPositionChanged: (m) => {
            if (!pressed || !sel) return
            if (!moveArea.dragged) {
                // 位移超过 1px 才算拖动，过滤单击时的手部抖动
                if (Math.abs(m.x - moveArea.sx) + Math.abs(m.y - moveArea.sy) <= 1) return
                moveArea.dragged = true
            }
            _updateDrag(m.x, m.y)
        }
        onReleased: {
            if (moveArea.dragged) _finishDrag()
            clearGuides()
        }
        onCanceled: clearGuides()
        // 滚轮缩放选中图层（此区域铺满画布，滚轮事件在此处理）
        onWheel: (w) => {
            if (selected < 0) { w.accepted = false; return }
            const f = w.angleDelta.y > 0 ? 1.1 : 1 / 1.1
            ImageCanvas.scaleLayer(selected, f)
            w.accepted = true
        }
    }

    // 命中检测：返回画布坐标 (cx, cy) 处最上层的可见图层索引，没有则返回 -1。
    // 图层 z = index + 2，所以从大往小找，第一个命中的就是视觉上最上层的。
    // 图层按 90° 步进绕中心旋转：旋转 90°/270° 时视觉范围的宽高与存储的 w/h 互换。
    function _layerAtPoint(cx, cy) {
        for (let i = layerCount - 1; i >= 0; --i) {
            const m = ImageCanvas.layerAt(i)
            if (!m || m.visible === false) continue
            let x = Number(m.x) || 0, y = Number(m.y) || 0
            let w = Number(m.w) || 1, h = Number(m.h) || 1
            if (Math.round(Number(m.rotation) || 0) % 180 !== 0) {
                const mx = x + w / 2, my = y + h / 2
                x = mx - h / 2; y = my - w / 2
                const t = w; w = h; h = t
            }
            if (cx >= x && cx <= x + w && cy >= y && cy <= y + h) return i
        }
        return -1
    }

    // 按下处理（画布坐标）：点在图层上 → 选中它并记录拖拽锚点，返回图层索引；
    // 点在空白处 → 取消选中，返回 -1。
    // 按下即选中，因此「点一下未选中的图层并直接拖动」可以在同一次按住内完成。
    function _pressAt(cx, cy) {
        const hit = _layerAtPoint(cx, cy)
        if (hit < 0) { clearSelection(); return -1 }
        if (hit !== selected) selectLayer(hit)
        const g = ImageCanvas.layerAt(hit)
        moveArea.ox = Number(g.x) || 0; moveArea.oy = Number(g.y) || 0
        return hit
    }

    // 拖拽更新：入参为画布坐标。
    // 图层位置严格等于「按下时位置 + 鼠标累计位移」，吸附只提供引导线提示，
    // 不参与位置计算 —— 从根上消除"进入容差被吸走、离开容差被弹回"的抖动。
    function _updateDrag(cx, cy) {
        if (!sel) return
        const nx = moveArea.ox + (cx - moveArea.sx)
        const ny = moveArea.oy + (cy - moveArea.sy)
        ImageCanvas.setLayer(selected, { x: nx, y: ny })
        ImageCanvas.clampLayer(selected)
        let gx = -1, gy = -1
        if (ImageCanvas.snapEnabled) {
            const g = ImageCanvas.snapGuides(selected, nx, ny, 1.0)
            gx = g.guideX !== undefined ? g.guideX : -1
            gy = g.guideY !== undefined ? g.guideY : -1
        }
        _guides = { x: gx, y: gy }
        _distances = ImageCanvas.distanceLines(selected)
    }

    // 松手吸附：仅调用一次，把图层对齐到最近引导线。
    function _finishDrag() {
        if (selected < 0) return
        ImageCanvas.snapLayer(selected)
    }

    // ── 8 个缩放手柄（四角 + 四边中点）──
    Repeater {
        model: selected >= 0 ? 8 : 0
        delegate: Rectangle {
            id: handle
            required property int index
            readonly property bool isCorner: index < 4
            readonly property string cornerName: index === 0 ? "tl" : index === 1 ? "tr"
                                              : index === 2 ? "bl" : "br"
            readonly property string edgeName: index === 4 ? "left" : index === 5 ? "right"
                                            : index === 6 ? "top" : "bottom"
            readonly property var g: sel || ({ x: 0, y: 0, w: 0, h: 0 })
            x: isCorner ? (g.x + ((index === 1 || index === 3) ? g.w : 0) - 5)
                        : (index === 5 ? g.x + g.w - 5 : (index === 4 ? g.x - 5 : g.x))
            y: isCorner ? (g.y + ((index >= 2) ? g.h : 0) - 5)
                        : (index === 7 ? g.y + g.h - 5 : (index === 6 ? g.y - 5 : g.y))
            width: isCorner ? 10 : (index < 6 ? 10 : g.w)
            height: isCorner ? 10 : (index < 6 ? g.h : 10)
            visible: !!sel
            color: "transparent"
            z: 60
            Rectangle {
                anchors.centerIn: parent
                width: Math.min(parent.width, 10)
                height: Math.min(parent.height, 10)
                radius: 2
                color: "#ffffff"; border.color: "#5b8def"; border.width: 1
                visible: handle.isCorner || handle.index >= 4
            }
            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: handle.isCorner
                              ? ((handle.index === 0 || handle.index === 3)
                                     ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
                              : (handle.index < 6 ? Qt.SizeHorCursor : Qt.SizeVerCursor)
                preventStealing: true
                property real sx: 0; property real sy: 0
                onPressed: (m) => { sx = m.x; sy = m.y }
                onPositionChanged: (m) => {
                    if (!pressed || !sel) return
                    const keep = !!(m.modifiers & Qt.ShiftModifier)
                    const dx = m.x - sx
                    const dy = m.y - sy
                    if (handle.isCorner)
                        ImageCanvas.resizeCorner(selected, handle.cornerName, dx, dy, keep)
                    else
                        ImageCanvas.resizeEdge(selected, handle.edgeName,
                                               handle.index < 6 ? dx : dy, keep)
                    ImageCanvas.clampLayer(selected)
                }
                onReleased: clearGuides()
            }
        }
    }

    // ── 吸附引导线 / 距离辅助线 ──
    Rectangle {
        visible: showGuides && _guides.x >= 0
        x: _guides.x; y: 0
        width: 1; height: canvasView.height
        color: "#7ec8ff"; z: 80
    }
    Rectangle {
        visible: showGuides && _guides.y >= 0
        x: 0; y: _guides.y
        width: canvasView.width; height: 1
        color: "#7ec8ff"; z: 80
    }
    Repeater {
        // 固定 4 个 delegate（上下左右各一条），避免拖拽时 model 每帧换成新数组
        // 导致 Repeater 销毁重建、画面闪烁。visible 由 _distances[i] 控制。
        model: 4
        delegate: Item {
            required property int index
            readonly property var line: _distances.length > index ? _distances[index] : null
            visible: showGuides && !!line
            readonly property bool horiz: line ? !!line.horizontal : true
            readonly property real from: line ? Number(line.from) || 0 : 0
            readonly property real to: line ? Number(line.to) || 0 : 0
            readonly property real across: line ? Number(line.across) || 0 : 0
            readonly property real len: Math.abs(to - from)
            z: 79
            Rectangle {
                x: horiz ? Math.min(from, to) : across
                y: horiz ? across : Math.min(from, to)
                width: horiz ? len : 1
                height: horiz ? 1 : len
                color: "#5b8def"
            }
            Text {
                x: horiz ? (from + to) / 2 : across + 4
                y: horiz ? across - 16 : (from + to) / 2 - 8
                text: Math.round(len) + " px"
                color: "#9ecbff"; font.pixelSize: 11
            }
        }
    }

    // 说明：点击取消选中与滚轮缩放原先由这里一块 z:0 的「空白区」MouseArea 处理。
    // 现在画布上的指针交互统一由上面的 moveArea 接管（它铺满画布且有图层时始终启用），
    // 这里不再保留重复的处理，避免点击逻辑分散在两处、各管一半。

    // ── 画布工具条（对齐 / 吸附 / 重置 / 导出）──
    Rectangle {
        anchors.top: parent.top; anchors.horizontalCenter: parent.horizontalCenter
        anchors.topMargin: 10
        width: toolRow.implicitWidth + 20; height: 36
        radius: 6; color: "#e81e1e24"; border.color: "#3a3a44"; border.width: 1
        z: 100
        RowLayout {
            id: toolRow; anchors.centerIn: parent; spacing: 6
            Text { text: "画布"; color: "#9a9fa6"; font.pixelSize: 12 }
            Repeater {
                model: [
                    { t: "左对齐", a: "left" }, { t: "水平居中", a: "hcenter" }, { t: "右对齐", a: "right" },
                    { t: "顶对齐", a: "top" }, { t: "垂直居中", a: "vcenter" }, { t: "底对齐", a: "bottom" }
                ]
                delegate: Rectangle {
                    required property var modelData
                    width: 56; height: 24; radius: 3
                    color: alMa.containsMouse ? "#3a3a44" : "#252528"
                    border.color: "#3a3a44"; border.width: 1
                    Text { anchors.centerIn: parent; text: modelData.t; color: "#e8e8ec"; font.pixelSize: 10 }
                    MouseArea { id: alMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { if (selected >= 0) ImageCanvas.alignLayer(selected, modelData.a, "canvas") } }
                }
            }
            Rectangle { width: 1; height: 20; color: "#3a3a44" }
            Rectangle {
                width: 56; height: 24; radius: 3
                color: ImageCanvas.snapEnabled ? "#2a5fc0" : (snMa.containsMouse ? "#3a3a44" : "#252528")
                border.color: ImageCanvas.snapEnabled ? "#5b8def" : "#3a3a44"; border.width: 1
                Text { anchors.centerIn: parent; text: "吸附"; color: "#e8e8ec"; font.pixelSize: 10 }
                MouseArea { id: snMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: ImageCanvas.snapEnabled = !ImageCanvas.snapEnabled }
            }
            Rectangle {
                width: 56; height: 24; radius: 3
                color: rsMa.containsMouse ? "#3a3a44" : "#252528"
                border.color: "#3a3a44"; border.width: 1
                Text { anchors.centerIn: parent; text: "重置布局"; color: "#e8e8ec"; font.pixelSize: 10 }
                MouseArea { id: rsMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor; onClicked: initialize() }
            }
            Rectangle {
                width: 56; height: 24; radius: 3
                color: "#2a5fc0"; border.color: "#5b8def"; border.width: 1
                Text { anchors.centerIn: parent; text: "导出"; color: "#fff"; font.pixelSize: 10; font.bold: true }
                MouseArea { anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor; onClicked: _export() }
            }
        }
    }

    Connections {
        target: ImageBridge
        function onSlotCountChanged() { initialize() }
        // 打开新文件（含替换当前 slot）也要重排：图层几何必须与新图片尺寸匹配，
        // 否则新图沿用旧布局，选中框/手柄位置错乱。
        function onFileOpened(s)       { imageVer++; initialize() }
        function onFileClosed(s)       { imageVer++ }
        function onFrameChanged(s)     { imageVer++ }
    }
    // 视口尺寸就绪后若从未初始化成功，补一次 initialize。
    // 场景：文件先打开、画布 Loader 后激活时，Component.onCompleted 时刻
    // width/height 可能尚未布局（=0），initialize 提前 return，此后再无触发点，
    // 表现为"第一次打开图片没有选中框/手柄，第二次打开才出现"。
    function _maybeInit() {
        if (layerCount <= 0 && ImageBridge.slotCount > 0 && width > 0 && height > 0)
            initialize()
    }
    onWidthChanged: {
        if (width > 0 && ImageCanvas.canvasWidth !== Math.round(width))
            ImageCanvas.canvasWidth = Math.round(width)
        _maybeInit()
    }
    onHeightChanged: {
        if (height > 0 && ImageCanvas.canvasHeight !== Math.round(height))
            ImageCanvas.canvasHeight = Math.round(height)
        _maybeInit()
    }
    Component.onCompleted: initialize()
}
