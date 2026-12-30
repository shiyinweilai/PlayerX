// ImageClipEditorDialog.qml — 剪映式片段编辑弹窗
//
// 独立弹窗里完成裁剪（左 / 上 / 右 / 下）、旋转 90°、水平翻转、垂直翻转。
// 预览只作用在弹窗内，不改动主预览；点「完成编辑」后由 ed.commitClipEdit()
// 生成一条带新 id / seq、独立裁剪与旋转参数的新片段记录（非破坏性，不写磁盘新文件）。
// 所有编辑状态都放在一个普通 JS 对象 draft 里，避免 QML 绑定递归。
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX.ImageTools 1.0
import "ImageEd.js" as Ed

Popup {
    id: dlg
    width: Math.min(760, ed.width - 40)
    height: Math.min(560, ed.height - 40)
    anchors.centerIn: parent
    modal: true
    padding: 0
    closePolicy: Popup.CloseOnEscape

    // 编辑中的参数草稿（普通 JS 对象，slider 直接改它，不参与 QML 绑定环）
    property var draft: ({ cropL: 0, cropT: 0, cropR: 0, cropB: 0, rotation: 0, flipH: false, flipV: false })
    // 版本号：每次改草稿后递增，供界面刷新
    property int rev: 0
    property var previewImage: undefined
    property bool _ready: false

    function refresh() { rev++ }

    onAboutToShow: {
        const c = (ed.editClipIndex >= 0 && ed.editClipIndex < ed.clips.length) ? ed.clips[ed.editClipIndex] : null
        draft = c ? { cropL: c.cropL || 0, cropT: c.cropT || 0, cropR: c.cropR || 0, cropB: c.cropB || 0,
                      rotation: c.rotation || 0, flipH: c.flipH === true, flipV: c.flipV === true } :
                    { cropL: 0, cropT: 0, cropR: 0, cropB: 0, rotation: 0, flipH: false, flipV: false }
        _ready = true
        refresh()
        requestPreview()
    }
    onClosed: {
        _ready = false
        if (ed.editDialogOpen) ed.cancelClipEdit()
    }
    function currentClip() {
        return (ed.editClipIndex >= 0 && ed.editClipIndex < ed.clips.length) ? ed.clips[ed.editClipIndex] : null
    }
    function requestPreview() {
        const c = currentClip()
        if (!c) return
        if (c.isVideo) {
            const start = ed.clipStart(ed.editClipIndex)
            const local = (c.tin || 0) + Math.max(0, ed.playhead - start) * (c.speed || 1)
            ed.mediaEngine.requestOverlayFrame("clipedit", c.path,
                Math.min((c.tout || 1) - 0.05, local), 720, 720)
        } else if (ed.host) {
            for (let i = 0; i < ImageBridge.slotCount; ++i)
                if (ImageBridge.filePath(i) === c.path) { previewImage = ImageBridge.image(i); return }
        }
    }
    Connections {
        target: ed.mediaEngine
        function onOverlayFrameReady(key, image) {
            if (key === "clipedit" && dlg._ready) previewImage = image
        }
    }
    // 手柄拖拽的纯计算：index 为手柄序号(0..7)，px/py 为 stage 坐标，
    // start 为按下时的草稿；geo 为 { vx, vy, vw, vh, rotation }（旋转后的可见画面）
    function computeCropByHandle(index, px, py, start, geo) {
        const fx = geo.vx, fy = geo.vy, fw = geo.vw, fh = geo.vh
        function edgeRatio(edge) {
            if (edge === 0) return Ed.clamp((px - fx) / Math.max(1, fw), 0, 0.95)
            if (edge === 1) return Ed.clamp((py - fy) / Math.max(1, fh), 0, 0.95)
            if (edge === 2) return Ed.clamp((fx + fw - px) / Math.max(1, fw), 0, 0.95)
            return Ed.clamp((fy + fh - py) / Math.max(1, fh), 0, 0.95)
        }
        const bScreen = Ed.cropOnScreen(start)
        let sl = bScreen.cropL, st = bScreen.cropT, sr = bScreen.cropR, sb = bScreen.cropB
        if (index === 0 || index === 4 || index === 7) sl = edgeRatio(0)
        if (index === 1 || index === 4 || index === 5) st = edgeRatio(1)
        if (index === 2 || index === 5 || index === 6) sr = edgeRatio(2)
        if (index === 3 || index === 6 || index === 7) sb = edgeRatio(3)
        sl = Math.min(sl, 0.95 - sr); sr = Math.min(sr, 0.95 - sl)
        st = Math.min(st, 0.95 - sb); sb = Math.min(sb, 0.95 - st)
        // 屏幕方向裁剪 → 画面自身方向（与主预览、导出一致）
        return Ed.cropFromScreen({ cropL: sl, cropT: st, cropR: sr, cropB: sb },
                                 start.rotation || 0, start.flipH === true, start.flipV === true)
    }

    function setCrop(which, x) {
        const d = draft
        if (which === 0) d.cropL = x
        else if (which === 1) d.cropT = x
        else if (which === 2) d.cropR = x
        else d.cropB = x
        draft = d
        refresh()
    }
    function rotateBy(deg) { const d = draft; d.rotation = (d.rotation + deg) % 360; draft = d; refresh() }
    function flip(axis) { const d = draft; d[axis] = !d[axis]; draft = d; refresh() }
    function resetAll() {
        draft = { cropL: 0, cropT: 0, cropR: 0, cropB: 0, rotation: 0, flipH: false, flipV: false }
        refresh()
    }
    function apply() {
        const d = draft
        let l = Ed.clamp(d.cropL, 0, 0.95), t = Ed.clamp(d.cropT, 0, 0.95)
        let r = Ed.clamp(d.cropR, 0, 0.95), b = Ed.clamp(d.cropB, 0, 0.95)
        const overH = Math.max(0, l + r - 0.95)
        if (overH > 0) { l -= overH / 2; r -= overH / 2 }
        const overV = Math.max(0, t + b - 0.95)
        if (overV > 0) { t -= overV / 2; b -= overV / 2 }
        ed.commitClipEdit({ cropL: l, cropT: t, cropR: r, cropB: b,
                            rotation: d.rotation, flipH: d.flipH, flipV: d.flipV,
                            scale: 1, posX: 0, posY: 0 })
    }

    background: Rectangle { color: "#16161b"; radius: 8; border.color: "#3a3a44"; border.width: 1 }

    contentItem: ColumnLayout {
        anchors.fill: parent; spacing: 0
        Rectangle {
            Layout.fillWidth: true; Layout.preferredHeight: 44; color: "#1c1c22"
            RowLayout {
                anchors.fill: parent; anchors.leftMargin: 16; anchors.rightMargin: 12
                Text {
                    Layout.fillWidth: true
                    text: "编辑素材" + (currentClip() ? "  ·  " + (currentClip().name || "") : "")
                    color: "#e8e8ec"; font.pixelSize: 14; font.bold: true; elide: Text.ElideMiddle
                }
                ImageEdButton { icon: "close"; size: 24; flat: true; tip: "关闭（不保存）"; onClicked: dlg.close() }
            }
        }
        RowLayout {
            Layout.fillWidth: true; Layout.fillHeight: true; spacing: 14
            Rectangle {
                id: previewArea
                Layout.fillWidth: true; Layout.fillHeight: true
                Layout.leftMargin: 16; color: "#101014"; radius: 4
                Canvas {
                    anchors.fill: parent
                    onPaint: {
                        const ctx = getContext("2d")
                        ctx.clearRect(0, 0, width, height)
                        for (let y = 0; y < height; y += 14)
                            for (let x = 0; x < width; x += 14)
                                if ((Math.floor(x / 14) + Math.floor(y / 14)) % 2 === 0) {
                                    ctx.fillStyle = "#1c1c22"; ctx.fillRect(x, y, 14, 14)
                                }
                    }
                    Component.onCompleted: requestPaint()
                }
                // 预览区：固定铺满的拖动区域 + 画面 + 裁剪框手柄
                // 手柄拖动只更新 draft 的裁剪值；所有几何都从 draft 派生，不随鼠标区域自抵消
                Item {
                    id: stage
                    anchors.fill: parent
                    anchors.margins: 12
                    readonly property var c: currentClip()
                    readonly property var d: draft
                    readonly property int r: rev
                    readonly property real rawRatio: (c && c.height > 0) ? (c.width / c.height) : 1
                    readonly property bool swapped: d.rotation === 90 || d.rotation === 270
                    readonly property real fullW0: Math.min(width, height * rawRatio)
                    readonly property real fullH0: fullW0 / Math.max(0.01, rawRatio)
                    // 完整画面在预览区中的位置（居中）
                    readonly property real fx: (width - fullW0) / 2
                    readonly property real fy: (height - fullH0) / 2
                    // 旋转 90/270 后可见画面的宽高与位置
                    readonly property real visualW: swapped ? fullH0 : fullW0
                    readonly property real visualH: swapped ? fullW0 : fullH0
                    readonly property real vx: fx + (fullW0 - visualW) / 2
                    readonly property real vy: fy + (fullH0 - visualH) / 2
                    // 屏幕方向上的裁剪（与主预览/导出共用 Ed.cropOnScreen）
                    readonly property var ks: Ed.cropOnScreen(stage.d)
                    readonly property real kL: ks.cropL
                    readonly property real kT: ks.cropT
                    readonly property real kR: ks.cropR
                    readonly property real kB: ks.cropB
                    readonly property real cropX: vx + visualW * kL
                    readonly property real cropY: vy + visualH * kT
                    readonly property real cropW: Math.max(2, visualW * (1 - kL - kR))
                    readonly property real cropH: Math.max(2, visualH * (1 - kT - kB))
                    // 完整画面（未裁剪）：与主预览同一套几何，fillBox:true 精确铺满，不留黑边
                    Item {
                        x: stage.fx; y: stage.fy
                        width: stage.fullW0; height: stage.fullH0
                        transform: Scale {
                            xScale: stage.d.flipH ? -1 : 1; yScale: stage.d.flipV ? -1 : 1
                            origin.x: stage.fullW0 / 2; origin.y: stage.fullH0 / 2
                        }
                        ImageDisplayItem {
                            anchors.fill: parent
                            rotation: stage.d.rotation
                            fillBox: true; contentW: width; contentH: height
                            property var img: dlg.previewImage
                            onImgChanged: if (img !== undefined) image = img
                            Component.onCompleted: if (img !== undefined) image = img
                        }
                    }
                    // 裁剪框外四块遮罩：半透明黑，突出裁剪后的区域
                    Rectangle { x: stage.vx; y: stage.vy; width: stage.visualW; height: Math.max(0, stage.cropY - stage.vy); color: "#99000000" }
                    Rectangle { x: stage.vx; y: stage.cropY + stage.cropH; width: stage.visualW; height: Math.max(0, stage.vy + stage.visualH - stage.cropY - stage.cropH); color: "#99000000" }
                    Rectangle { x: stage.vx; y: stage.cropY; width: Math.max(0, stage.cropX - stage.vx); height: stage.cropH; color: "#99000000" }
                    Rectangle { x: stage.cropX + stage.cropW; y: stage.cropY; width: Math.max(0, stage.vx + stage.visualW - stage.cropX - stage.cropW); height: stage.cropH; color: "#99000000" }
                    // 裁剪框白色细边
                    Rectangle {
                        x: stage.cropX; y: stage.cropY; width: stage.cropW; height: stage.cropH
                        color: "transparent"; border.color: "#ffffff"; border.width: 1
                    }
                    // 8 个手柄：四角圆形、四边中间短胶囊（与时间线预览同款）
                    Repeater {
                        model: 8
                        Rectangle {
                            id: hdl
                            required property int index
                            readonly property bool isEdge: index < 4
                            readonly property bool atLeft: index === 0 || index === 4 || index === 7
                            readonly property bool atTop: index === 1 || index === 4 || index === 5
                            readonly property bool atRight: index === 2 || index === 5 || index === 6
                            readonly property bool atBottom: index === 3 || index === 6 || index === 7
                            readonly property real hw: isEdge ? (index === 0 || index === 2 ? 6 : 20) : 12
                            readonly property real hh: isEdge ? (index === 1 || index === 3 ? 6 : 20) : 12
                            readonly property real cx: atLeft ? stage.cropX : (atRight ? stage.cropX + stage.cropW : stage.cropX + stage.cropW / 2)
                            readonly property real cy: atTop ? stage.cropY : (atBottom ? stage.cropY + stage.cropH : stage.cropY + stage.cropH / 2)
                            x: cx - hw / 2; y: cy - hh / 2
                            width: hw; height: hh
                            radius: isEdge ? 3 : hw / 2
                            color: hMa.containsMouse || hMa.pressed ? "#ffffff" : "#e8e8ec"
                            border.color: "#66000000"; border.width: 1
                            z: 2
                            MouseArea {
                                id: hMa
                                anchors.fill: parent; anchors.margins: -6
                                hoverEnabled: true; preventStealing: true
                                cursorShape: hdl.isEdge ? ((hdl.index === 0 || hdl.index === 2) ? Qt.SizeHorCursor : Qt.SizeVerCursor)
                                                       : ((hdl.index === 4 || hdl.index === 6) ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
                                property var startDraft: null
                                property var startPos: null
                                onPressed: (m) => {
                                    startDraft = Object.assign({}, dlg.draft)
                                    startPos = hMa.mapToItem(stage, m.x, m.y)
                                    m.accept()
                                }
                                onPositionChanged: (m) => {
                                    if (!pressed || startDraft === null) return
                                    const p = hMa.mapToItem(stage, m.x, m.y)
                                    const nd = Object.assign({}, dlg.draft)
                                    const k = dlg.computeCropByHandle(hdl.index, p.x, p.y, startDraft,
                                        { vx: stage.vx, vy: stage.vy, vw: stage.visualW, vh: stage.visualH, rotation: startDraft.rotation })
                                    nd.cropL = k.cropL; nd.cropT = k.cropT
                                    nd.cropR = k.cropR; nd.cropB = k.cropB
                                    dlg.draft = nd
                                    dlg.refresh()
                                }
                                onReleased: { startDraft = null; startPos = null }
                                onCanceled: { startDraft = null; startPos = null }
                            }
                        }
                    }
                }
                Text {
                    anchors.bottom: parent.bottom; anchors.bottomMargin: 8
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "拖动四边或四角手柄裁剪，确认后生成独立新片段"
                    color: "#7a7a84"; font.pixelSize: 11
                }
            }
            Rectangle {
                Layout.preferredWidth: 250; Layout.fillHeight: true
                Layout.rightMargin: 16; color: "#1c1c22"; radius: 4
                ColumnLayout {
                    anchors.fill: parent; anchors.margins: 14; spacing: 10
                    Text { text: "旋转 / 翻转"; color: "#e8e8ec"; font.pixelSize: 13; font.bold: true }
                    RowLayout { spacing: 6
                        ImageEdButton { text: "左转 90°"; flat: false; Layout.fillWidth: true; onClicked: dlg.rotateBy(270) }
                        ImageEdButton { text: "右转 90°"; flat: false; Layout.fillWidth: true; onClicked: dlg.rotateBy(90) }
                    }
                    RowLayout { spacing: 6
                        ImageEdButton { text: "水平翻转"; flat: false; checked: dlg.draft.flipH; Layout.fillWidth: true; onClicked: dlg.flip("flipH") }
                        ImageEdButton { text: "垂直翻转"; flat: false; checked: dlg.draft.flipV; Layout.fillWidth: true; onClicked: dlg.flip("flipV") }
                    }
                    Rectangle { Layout.fillWidth: true; height: 1; color: "#3a3a44" }
                    Text { text: "裁剪（按画面四边）"; color: "#e8e8ec"; font.pixelSize: 13; font.bold: true }
                    Text { Layout.fillWidth: true; wrapMode: Text.WordWrap
                        text: "可直接拖预览手柄，或用下面滑杆精确调节。"
                        color: "#8a8f98"; font.pixelSize: 11 }
                    Repeater {
                        model: [{ label: "左", key: 0 }, { label: "上", key: 1 }, { label: "右", key: 2 }, { label: "下", key: 3 }]
                        ColumnLayout {
                            required property var modelData
                            Layout.fillWidth: true; spacing: 2
                            readonly property real v: modelData.key === 0 ? dlg.draft.cropL : (modelData.key === 1 ? dlg.draft.cropT : (modelData.key === 2 ? dlg.draft.cropR : dlg.draft.cropB))
                            RowLayout {
                                Text { text: modelData.label; color: "#c8c8d2"; font.pixelSize: 11; Layout.preferredWidth: 20 }
                                Item { Layout.fillWidth: true }
                                Text { text: Math.round(v * 100) + "%"; color: "#8a8f98"; font.pixelSize: 11 }
                            }
                            ImageEdSlider {
                                Layout.fillWidth: true
                                from: 0; to: 0.9
                                value: v
                                onCommitted: dlg.setCrop(modelData.key, value)
                            }
                        }
                    }
                    Item { Layout.fillHeight: true }
                    ImageEdButton { text: "重置"; flat: false; Layout.fillWidth: true; onClicked: dlg.resetAll() }
                }
            }
        }
        Rectangle {
            Layout.fillWidth: true; Layout.preferredHeight: 52; color: "#1c1c22"
            RowLayout {
                anchors.fill: parent; anchors.rightMargin: 16; anchors.leftMargin: 16; spacing: 10
                Item { Layout.fillWidth: true }
                ImageEdButton { text: "取消"; flat: false; size: 30; onClicked: dlg.close() }
                ImageEdButton { objectName: "btnClipEditApply"; text: "完成编辑"; accent: true; size: 30; onClicked: dlg.apply() }
            }
        }
    }
}
