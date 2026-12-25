// ImageCanvasView.qml — 图片分析「画布」视图
//
// 画布只是承载图片的工作区：尺寸固定等于视口，图层是画布内可自由拖动 / 缩放 /
// 裁剪的图片框。它与导出无关——导出的是图片本身（按原始分辨率、随裁剪变化），
// 详见 ImageCanvasBridge::compose。预览里图片按视口缩小显示只是「缩放预览」，
// 不代表导出会降低分辨率。
//
// 交互：
//   · 单击图片主体      → 选中该图层（出现选中框与手柄）；
//   · 单击画布空白处    → 取消选中；
//   · 按住图片主体拖动 → 改变图层在画布中的位置（全程严格跟随鼠标）；
//   · 拖四角手柄      → 对角缩放（对边固定，Shift 锁宽高比）；
//   · 拖四边手柄      → 单边缩放/裁剪；
//   · 左侧窄工具栏    → 「排布」展开对齐 / 吸附 / 重置布局；「填充」设置组合图空白处的
//                        填充色（默认透明，可选任意颜色）；「导出」直接导出；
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
    // 组合图空白处的填充：false = 透明（alpha，默认）；true = 使用 fillColor。
    // 只在导出时生效，画布预览仍显示棋盘格。
    property bool fillEnabled: false
    property color fillColor: "#ffffff"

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
    // 一次导出结束：ok 表示是否成功；path 为实际保存路径（失败时为空）；
    // message 为可直接展示给用户的文字；sizeText 为导出尺寸（如 "640 × 1706"）。
    signal exportFinished(bool ok, string path, string message, string sizeText)
    signal selectedSlotChanged(int slot)
    signal selectedIndexChanged(int index)

    // ── 自绘线稿图标 ──
    // 与项目现有图标（铅笔、左侧导航栏）同一套风格：统一按 20×20 的设计网格书写
    // 坐标，圆头圆角；显示时整体缩放到实际尺寸，同一套图形可用于不同大小
    // （窄栏 18px、面板 20px）。
    component ToolGlyph: Canvas {
        id: glyph
        property string name: ""
        property color lineColor: "#a8a8b4"
        // 设计网格上的线宽；小尺寸图形（如 6px 的小箭头）需要调大才能保持清晰
        property real weight: 1.5
        antialiasing: true
        onNameChanged: requestPaint()
        onLineColorChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            ctx.scale(width / 20, height / 20)
            ctx.strokeStyle = lineColor
            ctx.fillStyle = lineColor
            ctx.lineWidth = weight
            ctx.lineCap = "round"
            ctx.lineJoin = "round"
            const line = (x1, y1, x2, y2) => {
                ctx.beginPath(); ctx.moveTo(x1, y1); ctx.lineTo(x2, y2); ctx.stroke()
            }
            // 对齐类图形。axis 为 "x" 表示沿水平方向对齐（左 / 水平居中 / 右），
            // "y" 表示沿竖直方向对齐（顶 / 垂直居中 / 底）。
            // mode 0 / 2（贴边）：一条带两端小横杠的基准线代表画布边缘，
            //   实心方块紧贴它。
            // mode 1（居中）：左右（或上下）各一条基准线代表画布两条边，
            //   实心方块位于正中，并在两侧画出等距的短标线。
            // 这样「贴边」与「居中」的图形结构不同，缩到 18px 也能一眼区分。
            const align = (axis, mode) => {
                const solid = (x, y, w, h) => {
                    ctx.beginPath(); ctx.rect(x, y, w, h); ctx.fill()
                }
                const edgeX = (x) => {            // 竖直基准线，位于 x
                    line(x, 3, x, 17)
                    line(x - 1.6, 3, x + 1.6, 3)
                    line(x - 1.6, 17, x + 1.6, 17)
                }
                const edgeY = (y) => {            // 水平基准线，位于 y
                    line(3, y, 17, y)
                    line(3, y - 1.6, 3, y + 1.6)
                    line(17, y - 1.6, 17, y + 1.6)
                }
                if (axis === "x") {
                    if (mode === 1) {
                        edgeX(3.5); edgeX(16.5)
                        solid(7.25, 6, 5.5, 8)
                        line(5.2, 10, 6.6, 10); line(13.4, 10, 14.8, 10)
                    } else {
                        edgeX(mode === 0 ? 3.5 : 16.5)
                        solid(mode === 0 ? 5.3 : 9.2, 6, 5.5, 8)
                    }
                } else {
                    if (mode === 1) {
                        edgeY(3.5); edgeY(16.5)
                        solid(6, 7.25, 8, 5.5)
                        line(10, 5.2, 10, 6.6); line(10, 13.4, 10, 14.8)
                    } else {
                        edgeY(mode === 0 ? 3.5 : 16.5)
                        solid(6, mode === 0 ? 5.3 : 9.2, 8, 5.5)
                    }
                }
            }
            // 圆弧上的箭头：在 (cx, cy) 为圆心、半径 r、角度 deg 处，沿顺时针方向出箭头
            const arrowOnArc = (cx, cy, r, deg, size) => {
                const rad = deg * Math.PI / 180
                const tx = cx + r * Math.cos(rad), ty = cy + r * Math.sin(rad)
                const bx = Math.sin(rad), by = -Math.cos(rad)     // 逆着行进方向往回
                const c = Math.cos(0.6), s = Math.sin(0.6)
                line(tx, ty, tx + size * (bx * c - by * s), ty + size * (bx * s + by * c))
                line(tx, ty, tx + size * (bx * c + by * s), ty + size * (-bx * s + by * c))
            }
            switch (name) {
            case "alignLeft":     align("x", 0); break
            case "alignHCenter":  align("x", 1); break
            case "alignRight":    align("x", 2); break
            case "alignTop":      align("y", 0); break
            case "alignVCenter":  align("y", 1); break
            case "alignBottom":   align("y", 2); break
            case "magnet": {
                // 马蹄形磁铁：用一条粗线画「左臂 + 底部半圆 + 右臂」，再在两臂顶端
                // 各画一个磁极横杠。整体斜放 -45°。粗线骨架比内外双轮廓更清晰，
                // 缩到 16px 仍能一眼认出是磁铁。
                ctx.save()
                ctx.translate(10, 10)
                ctx.rotate(-Math.PI / 4)
                const armGap = 2.4, r = 4.8, w = 2.6, top = -6.8
                ctx.lineWidth = w
                ctx.beginPath()
                ctx.moveTo(-armGap, top)
                ctx.arc(0, 1.0, r, Math.PI, 0, true)
                ctx.lineTo(armGap, top)
                ctx.stroke()
                // 圆头端点（转角与线端）
                ctx.beginPath(); ctx.arc(-armGap, top, w / 2, 0, 2 * Math.PI); ctx.fill()
                ctx.beginPath(); ctx.arc(armGap, top, w / 2, 0, 2 * Math.PI); ctx.fill()
                // 两个磁极：横跨臂端的短横杠
                ctx.beginPath(); ctx.rect(-armGap - w / 2, -8.8, w, 2); ctx.fill()
                ctx.beginPath(); ctx.rect(armGap - w / 2, -8.8, w, 2); ctx.fill()
                ctx.restore()
                break
            }
            case "reset":
                ctx.beginPath()
                // 顶部留出缺口，箭头落在缺口的一端
                ctx.arc(10, 10.5, 6.5, -55 * Math.PI / 180, 230 * Math.PI / 180)
                ctx.stroke()
                arrowOnArc(10, 10.5, 6.5, 230, 4.2)
                break
            case "export":
                // 下方的托盘 + 向下的箭头（导出 / 下载语义；向上容易被误读为上传）
                ctx.beginPath()
                ctx.moveTo(3.5, 13); ctx.lineTo(3.5, 16.5); ctx.lineTo(16.5, 16.5); ctx.lineTo(16.5, 13)
                ctx.stroke()
                line(10, 3.5, 10, 12.5)
                ctx.beginPath(); ctx.moveTo(6.5, 9); ctx.lineTo(10, 12.5); ctx.lineTo(13.5, 9); ctx.stroke()
                break
            case "fill": {
                // 油漆桶：倾斜的桶身 + 提手 + 桶口，右下角一滴漆
                ctx.save()
                ctx.translate(10, 10)
                ctx.rotate(Math.PI / 5)
                ctx.beginPath()
                ctx.moveTo(-3.6, -3.4); ctx.lineTo(3.6, -3.4)
                ctx.lineTo(3.0, 5.2); ctx.lineTo(-3.0, 5.2)
                ctx.closePath(); ctx.stroke()
                ctx.beginPath(); ctx.moveTo(-3.0, -3.4); ctx.lineTo(-1.4, -6.6); ctx.lineTo(1.4, -6.6)
                ctx.stroke()
                ctx.restore()
                ctx.beginPath(); ctx.arc(15.2, 14.4, 1.5, 0, Math.PI * 2); ctx.fill()
                break
            }
            case "chevron":
                ctx.beginPath(); ctx.moveTo(7, 4); ctx.lineTo(13, 10); ctx.lineTo(7, 16); ctx.stroke()
                break
            case "check":
                // 圆圈 + 对勾：导出成功时替换导出图标，给出明确的「已完成」反馈
                ctx.beginPath(); ctx.arc(10, 10, 7.2, 0, Math.PI * 2); ctx.stroke()
                ctx.beginPath(); ctx.moveTo(6.6, 10.3); ctx.lineTo(9, 12.8); ctx.lineTo(13.6, 7.6); ctx.stroke()
                break
            case "alert":
                // 圆圈 + 感叹号：导出失败时替换导出图标
                ctx.beginPath(); ctx.arc(10, 10, 7.2, 0, Math.PI * 2); ctx.stroke()
                line(10, 6.2, 10, 11)
                line(10, 13.6, 10, 13.9)
                break
            }
        }
    }

    // 窄栏上的图标按钮：悬停提亮，active（展开面板时）为蓝底
    component RailButton: Rectangle {
        id: rb
        property string icon: ""
        property string tooltip: ""
        property bool hasMenu: false
        property bool active: false
        // 结果反馈：临时换成另一个图标与颜色（如导出成功显示对勾），
        // holdMs 毫秒后自动恢复。图标切换时带一次轻微弹跳，让变化更显眼。
        property string _fbIcon: ""
        property color _fbColor: "#ffffff"
        readonly property bool inFeedback: _fbIcon.length > 0
        function showFeedback(fbIcon, fbColor, holdMs) {
            // 参数经信号/函数调用传入时是字符串，必须显式转成 color，
            // 否则赋给 color 属性会落回默认白色，指定的颜色不生效。
            _fbIcon = fbIcon; _fbColor = Qt.color(String(fbColor))
            _fbBounce.restart()
            _fbTimer.interval = holdMs
            _fbTimer.restart()
        }
        signal clicked()
        width: 30; height: 30
        radius: 6
        color: rb.active ? "#2a5fc0" : (rbMa.containsMouse ? "#26262d" : "transparent")
        border.width: rb.active || rb.inFeedback ? 1 : 0
        border.color: rb.active ? "#5b8def" : rb._fbColor
        Behavior on color { ColorAnimation { duration: 90 } }
        Behavior on border.color { ColorAnimation { duration: 140 } }
        scale: rbMa.pressed ? 0.92 : (_fbBounce.running ? _fbBounce.scale : 1)
        Behavior on scale { enabled: !_fbBounce.running
            NumberAnimation { duration: 90; easing.type: Easing.OutCubic } }
        ToolGlyph {
            anchors.centerIn: parent; width: 18; height: 18
            name: rb.inFeedback ? rb._fbIcon : rb.icon
            lineColor: rb.inFeedback ? rb._fbColor
                       : (rb.active ? "#ffffff" : (rbMa.containsMouse ? "#e8e8ec" : "#a8a8b4"))
            Behavior on lineColor { ColorAnimation { duration: 120 } }
        }
        // 弹跳：1 → 1.25 → 1，总时长 260ms
        SequentialAnimation {
            id: _fbBounce
            property real scale: 1
            NumberAnimation { target: _fbBounce; property: "scale"
                from: 1; to: 1.25; duration: 110; easing.type: Easing.OutCubic }
            NumberAnimation { target: _fbBounce; property: "scale"
                from: 1.25; to: 1; duration: 150; easing.type: Easing.OutCubic }
        }
        Timer { id: _fbTimer; onTriggered: rb._fbIcon = "" }
        // 右下角小箭头：提示点击后会展开更多操作
        ToolGlyph {
            visible: rb.hasMenu && !rb.active
            anchors.right: parent.right; anchors.rightMargin: 5
            anchors.bottom: parent.bottom; anchors.bottomMargin: 5
            width: 6; height: 6; name: "chevron"; weight: 4.5; lineColor: "#6c6c78"
        }
        MouseArea { id: rbMa; anchors.fill: parent; hoverEnabled: true
            cursorShape: Qt.PointingHandCursor; onClicked: rb.clicked() }
        ToolTip.visible: rbMa.containsMouse
        ToolTip.delay: 600
        ToolTip.text: rb.tooltip
    }

    // 展开面板里的对齐按钮：图标在上、名称在下
    component AlignCell: Rectangle {
        id: cell
        property string icon: ""
        property string caption: ""
        signal clicked()
        implicitWidth: 58; implicitHeight: 48
        radius: 5
        opacity: enabled ? 1 : 0.35
        color: enabled && cellMa.containsMouse ? "#2a2e36" : "transparent"
        Column {
            anchors.centerIn: parent; spacing: 3
            ToolGlyph { anchors.horizontalCenter: parent.horizontalCenter
                width: 20; height: 20; name: cell.icon
                lineColor: cellMa.containsMouse ? "#ffffff" : "#c8c8d2" }
            Text { anchors.horizontalCenter: parent.horizontalCenter; text: cell.caption
                color: "#b0b0bc"; font.pixelSize: 10 }
        }
        MouseArea { id: cellMa; anchors.fill: parent; hoverEnabled: true
            cursorShape: Qt.PointingHandCursor; onClicked: cell.clicked() }
    }

    // 开关的 visuals：只负责显示，点击由所在整行处理
    component Toggle: Rectangle {
        id: tg
        property bool checked: false
        width: 30; height: 16; radius: 8
        color: tg.checked ? "#5b8def" : "#3a3a44"
        Behavior on color { ColorAnimation { duration: 120 } }
        Rectangle {
            width: 12; height: 12; radius: 6; color: "#ffffff"
            anchors.verticalCenter: parent.verticalCenter
            x: tg.checked ? tg.width - 14 : 2
            Behavior on x { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
        }
    }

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
        // 画布尺寸 = 整个视口。它只是摆放、对齐的坐标基准，不决定导出尺寸
        // （导出的是图片本身，见 _export）。
        ImageCanvas.canvasWidth = width
        ImageCanvas.canvasHeight = height
        ImageCanvas.resetLayout(sizes, width, height, 0)
        // 左侧悬浮着窄工具栏：初始排布让图层整体右移半个留白，使其恰好落在
        // 「留白右侧区域」的中央（resetLayout 是在整个画布宽度里居中的，所以
        // 只补半个留白，补整个会偏右）。
        const inset = _railInset()
        if (inset > 0) {
            for (let i = 0; i < n; ++i) {
                const g = ImageCanvas.layerAt(i)
                if (!g) continue
                ImageCanvas.setLayer(i, { x: (Number(g.x) || 0) + inset / 2, y: Number(g.y) || 0 })
            }
        }
        layerCount = n
        selected = 0
        selectedSlotChanged(0)
        selectedIndexChanged(0)
        clearGuides()
    }

    // 窄栏占用的左侧宽度（窄栏宽度 + 与画布边缘的间距 + 右侧留白）。
    // 对齐、吸附的画布参考线以这段留白之后为准；窗口很窄时不再留白，避免挤压画布。
    readonly property int _railWidth: 38
    readonly property int _railGap: 10
    function _railInset() {
        return width > _railWidth + _railGap + 240 ? _railWidth + _railGap : 0
    }

    // 导出中标记：让按钮在合成/写盘期间有可见变化（转圈 + 按压缩放保持）。
    property bool _exporting: false

    function _export() {
        if (_exporting) return
        const n = ImageBridge.slotCount
        if (n <= 0) { _finishExport(false, "", "没有可导出的图片"); return }
        const imgs = []
        for (let i = 0; i < n; ++i) imgs.push(_src(i))
        _exporting = true
        // 导出图片本身（不是画布）：未裁剪即原图，裁剪后随裁剪框变化
        const fill = fillEnabled ? Qt.color(fillColor) : undefined
        const result = ImageCanvas.compose(imgs, labelMode, fill)
        if (!result || !result.width) { _finishExport(false, "", "导出失败：无法合成图片", ""); return }
        const path = ImageCanvas.exportToDownloads(result.image, exportFormat)
        // 居中提示自己会显示「导出成功 / 已保存到下载文件夹」，这里只给文件名与尺寸
        if (path.length > 0)
            _finishExport(true, path, _baseName(path), result.width + " × " + result.height)
        else _finishExport(false, "", "导出失败：无法写入下载文件夹", "")
    }

    // 统一收尾：清掉进行中状态，并把结果通知外层弹出提示。
    function _finishExport(ok, path, message, sizeText) {
        _exporting = false
        exportStatusChanged(ok ? "" : message)
        exportPathChanged(path)
        exportFinished(ok, path, message, sizeText)
    }

    function _baseName(p) {
        const s = String(p).replace(/\\/g, "/")
        return s.substring(s.lastIndexOf("/") + 1)
    }

    // 解析十六进制颜色（#RGB / #RRGGBB / #AARRGGBB）。合法返回 color，否则返回 null。
    // 输入框每次输入都会调用，非法输入不改变当前填充色。
    function _parseColor(s) {
        const t = String(s).trim()
        const m = /^#?([0-9a-fA-F]+)$/.exec(t)
        if (!m) return null
        let h = m[1]
        if (h.length === 3) h = h[0] + h[0] + h[1] + h[1] + h[2] + h[2]
        else if (h.length !== 6 && h.length !== 8) return null
        const c = Qt.color("#" + h)
        return c || null
    }

    // 颜色的相对亮度（0 黑 ~ 1 白），用于决定色块上的标记用深色还是浅色
    function _luminance(c) {
        const col = Qt.color(String(c).toLowerCase())
        return 0.299 * col.r + 0.587 * col.g + 0.114 * col.b
    }

    // 当前填充色的说明文字：常用色给出中文名，其余只给色值
    function _colorName(c) {
        const names = {
            "#ffffff": "白色", "#000000": "黑色", "#7f7f7f": "灰色",
            "#ff3b30": "红色", "#ff9500": "橙色", "#ffcc00": "黄色",
            "#34c759": "绿色", "#007aff": "蓝色", "#5856d6": "紫色"
        }
        // 颜色属性先转成小写文字再查表
        const key = String(c).toLowerCase()
        return names[key] ? names[key] + "  " + key : key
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

            // 裁剪容器：只决定「透出图片哪一块」。
            // 内容用 contentX/Y 反向补偿框的左上角位移，因此拖边框时图片在画布
            // 上的绝对位置恒定，只有裁剪窗口在动（这才是裁剪，不是整体缩放）。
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
                    // 偏移量依赖 revision（裁剪每帧刷新），但刻意不进 image 绑定：
                    // 图片源仍只由 iv 驱动，裁剪不会触发重取图。
                    readonly property var co: {
                        const r = ImageCanvas.revision
                        void r
                        return ImageCanvas.contentOffset(index)
                    }
                    x: -(Number(co.x) || 0)
                    y: -(Number(co.y) || 0)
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

    // ── 左侧窄工具栏（参考专业修图软件：竖排图标，同类操作合并后点击展开）──
    // 「排布」合并了对齐 / 吸附 / 重置布局三类调整图层位置的操作，点击在右侧展开；
    // 「填充」设置组合图空白处的填充色（默认透明，可选任意颜色）；
    // 「导出」是独立动作，单击直接导出。
    property bool _layoutMenuOpen: false
    // 填充面板的展开状态；与排布面板互斥，同一时间只展开一个
    property bool _fillMenuOpen: false
    // 打开填充面板并收起排布面板
    function _toggleFillMenu() {
        _fillMenuOpen = !_fillMenuOpen
        if (_fillMenuOpen) _layoutMenuOpen = false
    }

    Rectangle {
        id: toolRail
        anchors.left: parent.left; anchors.top: parent.top
        anchors.leftMargin: canvasView._railGap / 2; anchors.topMargin: canvasView._railGap / 2
        width: canvasView._railWidth
        height: Math.min(toolRailCol.implicitHeight + 16, canvasView.height)
        radius: 6
        color: "#e81e1e24"; border.color: "#3a3a44"; border.width: 1
        z: 100
        Column {
            id: toolRailCol
            anchors.top: parent.top; anchors.topMargin: 8
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 4
            RailButton {
                anchors.horizontalCenter: parent.horizontalCenter
                icon: "fill"; tooltip: "填充（组合图空白处的填充色）"
                hasMenu: true; active: canvasView._fillMenuOpen
                onClicked: canvasView._toggleFillMenu()
            }
            RailButton {
                anchors.horizontalCenter: parent.horizontalCenter
                icon: "alignLeft"; tooltip: "排布（对齐 / 吸附 / 重置布局）"
                hasMenu: true; active: canvasView._layoutMenuOpen
                onClicked: { canvasView._layoutMenuOpen = !canvasView._layoutMenuOpen
                             if (canvasView._layoutMenuOpen) canvasView._fillMenuOpen = false }
            }
            Rectangle { anchors.horizontalCenter: parent.horizontalCenter
                width: 20; height: 1; color: "#2e2e36" }
            RailButton {
                id: exportBtn
                anchors.horizontalCenter: parent.horizontalCenter
                icon: "export"; tooltip: "导出图片"
                onClicked: _export()
            }
            // 导出结果直接体现在按钮上：成功变白色对勾，失败变白色感叹号，
            // 1.6 秒后恢复。与居中提示一致，只用黑白，不用彩色。
            Connections {
                target: canvasView
                function onExportFinished(ok, path, message, sizeText) {
                    if (ok) exportBtn.showFeedback("check", "#ffffff", 1600)
                    else exportBtn.showFeedback("alert", "#ffffff", 2000)
                }
            }
        }
    }

    // 排布面板：紧贴窄栏右侧展开；点击面板外或按 Esc 关闭
    Popup {
        id: layoutMenu
        x: toolRail.x + toolRail.width + 6; y: toolRail.y
        padding: 10
        modal: false; dim: false
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        visible: canvasView._layoutMenuOpen
        onClosed: canvasView._layoutMenuOpen = false
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 110 } }
        exit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 90 } }
        background: Rectangle {
            color: "#e8202027"; border.color: "#3a3a44"; border.width: 1; radius: 6
        }
        contentItem: ColumnLayout {
            spacing: 8
            Text { Layout.leftMargin: 2
                text: "对齐到画布"; color: "#8a8f98"; font.pixelSize: 10 }
            GridLayout {
                Layout.alignment: Qt.AlignHCenter
                columns: 3; columnSpacing: 4; rowSpacing: 2
                // 与旧工具条一致：未选中图层时对齐不可用
                Repeater {
                    model: [
                        { t: "左对齐", a: "left", g: "alignLeft" },
                        { t: "水平居中", a: "hcenter", g: "alignHCenter" },
                        { t: "右对齐", a: "right", g: "alignRight" },
                        { t: "顶对齐", a: "top", g: "alignTop" },
                        { t: "垂直居中", a: "vcenter", g: "alignVCenter" },
                        { t: "底对齐", a: "bottom", g: "alignBottom" }
                    ]
                    delegate: AlignCell {
                        required property var modelData
                        enabled: canvasView.selected >= 0
                        icon: modelData.g; caption: modelData.t
                        onClicked: ImageCanvas.alignLayer(canvasView.selected, modelData.a, "canvas")
                    }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.margins: 2; height: 1; color: "#2e2e36" }
            // 吸附开关：整行可点
            Rectangle {
                Layout.fillWidth: true; height: 26; radius: 4
                color: snapRowMa.containsMouse ? "#2a2e36" : "transparent"
                RowLayout {
                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 6; spacing: 6
                    ToolGlyph { width: 16; height: 16; name: "magnet"
                        lineColor: ImageCanvas.snapEnabled ? "#c8c8d2" : "#6c6c78" }
                    Text { Layout.fillWidth: true
                        text: "吸附对齐"; color: "#e8e8ec"; font.pixelSize: 11 }
                    Toggle { checked: ImageCanvas.snapEnabled }
                }
                MouseArea { id: snapRowMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: ImageCanvas.snapEnabled = !ImageCanvas.snapEnabled }
            }
            Rectangle { Layout.fillWidth: true; Layout.margins: 2; height: 1; color: "#2e2e36" }
            // 重置布局会覆盖当前所有摆放，用偏红的悬停色提示
            Rectangle {
                Layout.fillWidth: true; height: 26; radius: 4
                color: resetRowMa.containsMouse ? "#4a2228" : "transparent"
                RowLayout {
                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 6; spacing: 6
                    ToolGlyph { width: 16; height: 16; name: "reset"
                        lineColor: resetRowMa.containsMouse ? "#f0a0a8" : "#c8c8d2" }
                    Text { Layout.fillWidth: true
                        text: "重置布局"; color: resetRowMa.containsMouse ? "#f0a0a8" : "#e8e8ec"
                        font.pixelSize: 11 }
                }
                MouseArea { id: resetRowMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { initialize(); canvasView._layoutMenuOpen = false } }
            }
        }
    }

    // 填充面板：紧贴窄栏右侧展开；点击面板外或按 Esc 关闭
    Popup {
        id: fillMenu
        x: toolRail.x + toolRail.width + 6; y: toolRail.y
        padding: 10
        modal: false; dim: false
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        visible: canvasView._fillMenuOpen
        onClosed: canvasView._fillMenuOpen = false
        // 打开时把当前填充色显示在输入框里，便于查看和修改
        onOpened: customField.syncText()
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 110 } }
        exit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 90 } }
        background: Rectangle {
            // 不透明底：面板里有颜色色块，半透明会让后面的图片与标签透出来干扰识别
            color: "#ff202027"; border.color: "#3a3a44"; border.width: 1; radius: 6
        }
        contentItem: ColumnLayout {
            spacing: 8
            Text { Layout.leftMargin: 2
                text: "空白处填充"; color: "#8a8f98"; font.pixelSize: 10 }
            // 透明开关：整行可点。开启后空白处保持 alpha（默认方式）
            Rectangle {
                Layout.fillWidth: true; height: 26; radius: 4
                color: transparentRowMa.containsMouse ? "#2a2e36" : "transparent"
                RowLayout {
                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 6; spacing: 6
                    Text { Layout.fillWidth: true
                        text: "透明（不填充）"; color: "#e8e8ec"; font.pixelSize: 11 }
                    Toggle { checked: !canvasView.fillEnabled }
                }
                MouseArea { id: transparentRowMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: canvasView.fillEnabled = false }
            }
            Rectangle { Layout.fillWidth: true; Layout.margins: 2; height: 1; color: "#2e2e36" }
            // 常用色：当前色带蓝色外框 + 右上角对勾。不能只靠白色描边区分：
            // 白色块本身与白边同色，灰色边框在深色底上也不明显。
            Flow {
                Layout.alignment: Qt.AlignHCenter
                width: 180; spacing: 5
                Repeater {
                    model: [
                        "#ffffff", "#000000", "#7f7f7f",
                        "#ff3b30", "#ff9500", "#ffcc00",
                        "#34c759", "#007aff", "#5856d6"
                    ]
                    delegate: Item {
                        required property var modelData
                        // 选中 = 正在填充，且填充色就是这个色块。
                        // 颜色属性不能直接和字符串比较（结果并不可靠），
                        // 两边都转成小写文字后再比。
                        readonly property bool chosen: canvasView.fillEnabled
                                                      && String(canvasView.fillColor).toLowerCase()
                                                         === String(modelData).toLowerCase()
                        // 浅色块上的对勾用深色，否则看不清
                        readonly property bool lightColor: _luminance(modelData) > 0.6
                        width: 24; height: 24
                        // 蓝色外框：比色块大一圈，选中时显示
                        Rectangle {
                            anchors.fill: parent; radius: 6
                            color: "transparent"
                            border.width: 2; border.color: "#5b8def"
                            visible: parent.chosen
                        }
                        Rectangle {
                            id: swatch
                            anchors.centerIn: parent
                            width: 18; height: 18; radius: 3
                            color: parent.modelData
                            border.width: 1; border.color: "#5a5a66"
                        }
                        // 右上角对勾：白色等浅色块用黑色，其余用白色
                        Rectangle {
                            visible: parent.chosen
                            anchors.right: parent.right; anchors.top: parent.top
                            width: 11; height: 11; radius: 6
                            color: parent.lightColor ? "#1e1e22" : "#ffffff"
                            Canvas {
                                id: checkCanvas
                                anchors.fill: parent
                                onPaint: {
                                    const ctx = getContext("2d")
                                    ctx.reset()
                                    ctx.strokeStyle = parent.parent.lightColor ? "#ffffff" : "#1e1e22"
                                    ctx.lineWidth = 1.8
                                    ctx.lineCap = "round"; ctx.lineJoin = "round"
                                    ctx.beginPath()
                                    ctx.moveTo(2.6, 5.6); ctx.lineTo(4.6, 7.6); ctx.lineTo(8.4, 3.4)
                                    ctx.stroke()
                                }
                                Connections {
                                    target: parent
                                    function onVisibleChanged() { checkCanvas.requestPaint() }
                                }
                                Connections {
                                    target: canvasView
                                    function onFillEnabledChanged() { checkCanvas.requestPaint() }
                                    function onFillColorChanged() { checkCanvas.requestPaint() }
                                }
                            }
                        }
                        MouseArea { anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: { canvasView.fillColor = modelData; canvasView.fillEnabled = true } }
                    }
                }
            }
            // 当前选中的颜色说明：透明，或颜色名 + 色值
            Text {
                Layout.alignment: Qt.AlignHCenter
                text: canvasView.fillEnabled
                      ? "当前：" + canvasView._colorName(canvasView.fillColor)
                      : "当前：透明（不填充）"
                color: canvasView.fillEnabled ? "#e8e8ec" : "#8a8f98"
                font.pixelSize: 11
            }
            // 自定义：输入十六进制色值（如 #1a2b3c）
            Text { Layout.leftMargin: 2; Layout.topMargin: 2
                text: "自定义"; color: "#8a8f98";  font.pixelSize: 10 }
            Rectangle {
                Layout.fillWidth: true; height: 26; radius: 4
                color: "#26262d"; border.width: 1
                border.color: customField.activeFocus ? "#5b8def" : "#3a3a44"
                Text {
                    visible: !customField.activeFocus && customField.length === 0
                    anchors.fill: parent; anchors.leftMargin: 8
                    verticalAlignment: Text.AlignVCenter
                    text: "#1a2b3c"; color: "#6c6c78"; font.pixelSize: 11
                }
                TextField {
                    id: customField
                    anchors.fill: parent
                    leftPadding: 8; rightPadding: 8
                    color: "#e8e8ec"; font.pixelSize: 11
                    background: null
                    selectByMouse: true
                    // 输入期间保持用户输入的原样（含大小写与未写完的字符），
                    // 不被下面的同步逻辑改写
                    property bool _typing: false
                    onActiveFocusChanged: { if (!activeFocus) _typing = false }
                    // 切换色块或改为透明时，同步显示当前填充色
                    Connections {
                        target: canvasView
                        function onFillEnabledChanged() { customField.syncText() }
                        function onFillColorChanged() { customField.syncText() }
                    }
                    function syncText() {
                        if (_typing) return
                        text = canvasView.fillEnabled ? String(canvasView.fillColor) : ""
                    }
                    // 输入过程中即时校验；合法色值立即生效
                    onTextEdited: {
                        _typing = true
                        const c = canvasView._parseColor(text)
                        if (c) { canvasView.fillColor = c; canvasView.fillEnabled = true }
                    }
                    Keys.onReturnPressed: { canvasView._parseColor(text); focus = false }
                }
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
        _syncInset()
        _maybeInit()
    }
    onHeightChanged: {
        if (height > 0 && ImageCanvas.canvasHeight !== Math.round(height))
            ImageCanvas.canvasHeight = Math.round(height)
        _maybeInit()
    }
    // 把窄栏占用的左侧宽度同步给画布：对齐到画布、吸附参考线都从这段留白之后算起。
    function _syncInset() {
        const v = _railInset()
        if (ImageCanvas.canvasInsetLeft !== v) ImageCanvas.canvasInsetLeft = v
    }
    Component.onCompleted: { _syncInset(); initialize() }
}
