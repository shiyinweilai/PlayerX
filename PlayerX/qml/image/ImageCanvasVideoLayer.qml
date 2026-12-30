// ImageCanvasVideoLayer.qml — 空间视图（画布）里的视频图层
//
// 画布的图片图层与「图片通道」一一对应（几何存放在 ImageCanvas.layers、画面取自 ImageBridge），
// 视频不占图片通道，所以用这个独立组件显示：时间线上的每个视频片段在画布上是一个图层，
// 显示它在「播放位置」处的画面，可以像图片一样拖动、滚轮缩放、点选；
// 拖动时间线的播放位置时画面自动更新。
//
// 与图片图层的区别：视频图层的摆放只影响画布里的显示，不参与画布的组合图导出
//（组合图导出的是原图像素；视频画面是某一时刻的帧，不属于原图内容）。
import QtQuick
import PlayerX.ImageTools 1.0
import "ImageEd.js" as Ed

Item {
    id: layer

    // 所属的画布视图
    property var canvas: null
    // 时间线上的视频片段（ed.clips 里的一项）
    property var clip: null
    // 播放位置（秒）：画面取自这一时刻
    property real playhead: 0
    // 这个图层在画布所有视频图层里的序号（0 起，用于初始摆放时错开）
    property int ordinal: 0
    // 是否被选中（选中后显示边框；点击、拖动由它自己处理）
    property bool selected: false

    // 拖动、缩放的结果写回片段（posX / posY / scale 与时间线预览、导出共用同一套参数）。
    // 这里把片段参数换算成画布坐标：画面先等比适配到画布，再按 scale 缩放、按 posX / posY 偏移
    readonly property real srcW: clip ? Math.max(1, Number(clip.width) || 1) : 1
    readonly property real srcH: clip ? Math.max(1, Number(clip.height) || 1) : 1
    // 等比适配到画布后的尺寸（留出边距）
    readonly property real fitW: {
        const availW = Math.max(1, canvas.width - 24), availH = Math.max(1, canvas.height - 24)
        const k = Math.min(availW / srcW, availH / srcH)
        return srcW * k
    }
    readonly property real fitH: {
        const availW = Math.max(1, canvas.width - 24), availH = Math.max(1, canvas.height - 24)
        const k = Math.min(availW / srcW, availH / srcH)
        return srcH * k
    }
    readonly property real s: clip ? Math.max(0.05, Number(clip.scale) || 1) : 1
    width: Math.max(1, fitW * s)
    height: Math.max(1, fitH * s)
    // 拖动中加上显示偏移（拖动时只改这个值，松手才写回片段参数）
    x: (canvas.width - width) / 2 + (clip ? Number(clip.posX) || 0 : 0) * canvas.width + dragDx
    y: (canvas.height - height) / 2 + (clip ? Number(clip.posY) || 0 : 0) * canvas.height + dragDy
    // 多个视频图层从未被摆放时（位置、缩放都是默认值）依次略微错开，避免完全重叠看不出有几个；
    // 一旦拖动、缩放或宫格排布过，就以片段参数为准，不再错开（否则显示位置会与排布结果差一截）
    readonly property bool untouched: !clip || ((Number(clip.posX) || 0) === 0 && (Number(clip.posY) || 0) === 0
                                                && Math.abs((Number(clip.scale) || 1) - 1) < 1e-6)
    transform: Translate { x: layer.untouched ? layer.ordinal * 24 : 0; y: layer.untouched ? layer.ordinal * 24 : 0 }

    // 当前时刻的画面（按播放位置取帧，取到后刷新）
    property var frame: undefined
    readonly property real localTime: clip
        ? (clip.tin || 0) + Math.max(0, playhead - (clip.start || 0)) * (clip.speed || 1) : 0
    readonly property string reqKey: "cv" + ordinal
    function request() {
        if (!clip || !canvas || canvas.width < 4) return
        const eng = canvas.mediaEngine
        if (!eng) return
        eng.requestOverlayFrame(reqKey, clip.path, Math.min(clip.tout - 0.05, localTime),
                                Math.round(width * 2), Math.round(height * 2))
    }
    Connections {
        target: canvas ? canvas.mediaEngine : null
        function onOverlayFrameReady(key, image) {
            if (key === layer.reqKey) layer.frame = image
        }
    }
    Component.onCompleted: request()
    onLocalTimeChanged: request()

    ImageDisplayItem {
        anchors.fill: parent
        fillBox: true
        contentW: width; contentH: height
        rotation: clip ? (clip.rotation || 0) : 0
        property var img: layer.frame
        onImgChanged: if (img !== undefined) image = img
        Component.onCompleted: if (img !== undefined) image = img
    }

    // 选中边框（与时间线预览的裁剪框同款：白色细线）
    Rectangle {
        visible: layer.selected
        anchors.fill: parent
        color: "transparent"
        border.color: "#ffffff"; border.width: 1
    }
    // 未选中时的描边，便于看出视频图层的范围
    Rectangle {
        visible: !layer.selected
        anchors.fill: parent
        color: "transparent"
        border.color: "#3a3a44"; border.width: 1
    }
    // 名称标签
    Rectangle {
        anchors.top: parent.top; anchors.left: parent.left
        anchors.margins: 4
        radius: 3; color: "#aa000000"
        width: label.implicitWidth + 10; height: label.implicitHeight + 4
        Text {
            id: label
            anchors.centerIn: parent
            color: "#c8c8d0"; font.pixelSize: 10
            text: (layer.clip && layer.clip.name ? layer.clip.name : "") + "  " + Ed.timecode(layer.localTime, 30)
        }
    }

    // 手柄：选中后出现，四角圆形 + 四边中间短胶囊（与时间线预览一致）。
    // 拖任意手柄都按对角等比缩放：以画面中心为基准，按指针到中心距离的变化调整大小
    Repeater {
        model: layer.selected ? 8 : 0
        Rectangle {
            id: handle
            objectName: "cvVideoHandle"
            required property int index
            // 0..3 = 左、上、右、下；4..7 = 左上、右上、右下、左下
            // 注意：外层视频图层也有一个 index（视频序号），这里必须写 handle.index，
            // 直接写 index 会被外层的遮蔽，所有手柄都会挤到同一个位置
            readonly property bool isEdge: handle.index < 4
            readonly property bool atLeft: handle.index === 0 || handle.index === 4 || handle.index === 7
            readonly property bool atTop: handle.index === 1 || handle.index === 4 || handle.index === 5
            readonly property bool atRight: handle.index === 2 || handle.index === 5 || handle.index === 6
            readonly property bool atBottom: handle.index === 3 || handle.index === 6 || handle.index === 7
            readonly property real hw: isEdge ? (handle.index === 0 || handle.index === 2 ? 6 : 20) : 12
            readonly property real hh: isEdge ? (handle.index === 1 || handle.index === 3 ? 6 : 20) : 12
            // 位置必须写成绑定：图层尺寸（缩放、取到画面后）变化时手柄要跟着走。
            // 用 parent 取图层尺寸：这里访问不到外层的 layer 这个 id
            readonly property real cx: atLeft ? 0 : (atRight ? parent.width : parent.width / 2)
            readonly property real cy: atTop ? 0 : (atBottom ? parent.height : parent.height / 2)
            x: cx - hw / 2; y: cy - hh / 2
            width: hw; height: hh
            radius: isEdge ? 3 : hw / 2
            color: hMa.containsMouse || hMa.pressed ? "#ffffff" : "#e8e8ec"
            border.color: "#66000000"; border.width: 1
            z: 1
            MouseArea {
                id: hMa
                anchors.fill: parent
                // 扩大一点可点范围，手柄小但好点中
                anchors.margins: -4
                hoverEnabled: true
                cursorShape: handle.isEdge ? ((handle.index === 0 || handle.index === 2) ? Qt.SizeHorCursor : Qt.SizeVerCursor)
                                          : ((handle.index === 4 || handle.index === 6) ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
                preventStealing: true
                property var before: null
                // 按下时指针到画面中心的距离与当时的缩放倍数
                property real d0: 1
                property real s0: 1
                onPressed: (m) => {
                    if (!layer.clip) return
                    before = layer.canvas.beginVideoStep()
                    const p = hMa.mapToItem(handle.parent, m.x, m.y)
                    d0 = Math.max(4, Math.sqrt(Math.pow(p.x - handle.parent.width / 2, 2) + Math.pow(p.y - handle.parent.height / 2, 2)))
                    s0 = Number(layer.clip.scale) || 1
                }
                onPositionChanged: (m) => {
                    if (!pressed || !layer.clip) return
                    // 指针相对画面中心的方向不变、距离变化 → 距离比例即缩放比例
                    //（画面中心不动，符合「拖手柄缩放」的直觉）
                    const p = hMa.mapToItem(handle.parent, m.x, m.y)
                    const d = Math.max(4, Math.sqrt(Math.pow(p.x - handle.parent.width / 2, 2) + Math.pow(p.y - handle.parent.height / 2, 2)))
                    layer.canvas.setVideoScale(layer.clip, Ed.clamp(s0 * d / d0, 0.1, 8))
                }
                onReleased: { if (before) { layer.canvas.endVideoStep(before); before = null } }
                onCanceled: { if (before) { layer.canvas.endVideoStep(before); before = null } }
            }
        }
    }

    // 拖动中的显示偏移（画布像素）：拖动时先只移动画面，松手才写回片段参数。
    // 点击、拖动、滚轮都由画布根级固定铺满的指针交互层统一处理
    //（见 ImageCanvasView 的 moveArea），这里不再放铺满图层的鼠标区域：
    // 那样要么挡住交互层，要么鼠标区域随图层移动、产生拖动残影与闪烁
    property bool _dragging: false
    property real dragDx: 0
    property real dragDy: 0
}
