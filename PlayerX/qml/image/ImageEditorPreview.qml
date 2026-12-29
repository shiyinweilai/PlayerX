// ImageEditorPreview.qml — 预览区：画面、播放控制，以及「空间视图」的承载位置
//
// 画面 = 导出尺寸的画布（黑底或白底）等比放进预览区。片段的画面先等比适配到画布，
// 再应用片段自己的缩放、位置、旋转、翻转——与导出时的处理顺序一致，预览里看到的
// 就是导出的效果。
//
// 图片片段直接显示图片分析通道里的画面（与空间视图同一份数据，色彩管理一致，
// 动图会照常播放）；视频片段由视频工具取帧。
//
// 点画中画片段的画面可以直接选中它；选中任意轨道上的片段后，画面四周出现手柄，
// 可以在画面上按住拖动来移动位置，滚轮 / 双指捏合缩放画面（画面连同裁剪框、手柄一起缩放，
// 与空间视图一致）；拖画面边上的手柄（四条边与四个角）裁剪画面：画中画裁掉的部分完全透明、
// 透出下层画面，主轨道裁掉的部分露出背景色，与导出结果一致。主轨道与画中画的行为一致。
// 手柄拖出画面后裁剪值停在边缘，边线和手柄按橡皮筋曲线缓慢外移，松手回弹（见 applyDrag）。
//
// 预览显示的是「正在看的片段」：播放时是播放位置所在的片段；在时间线上单击选中一个片段时，
// 播放位置会移到它（见 ImageEditorView 的 clickClip），所以预览和右侧面板始终对应同一个片段。
import QtQuick
import QtQuick.Controls
import PlayerX.ImageTools 1.0
import "ImageEd.js" as Ed

Item {
    id: pv

    // 当前显示的片段（播放位置所在的片段）
    readonly property int current: ed.clipIndexAt(ed.playhead)
    readonly property var cur: current >= 0 && current < ed.clips.length ? ed.clips[current] : null
    // 视频片段的当前帧
    property var videoImage: undefined
    property int _frameReq: 0
    readonly property real dpr: Math.max(1, Screen.devicePixelRatio)
    // 空间视图挂在这个区域里
    property alias analysisHost: analysisHost
    // 画面是否正好被选中（只有单选时才能在画面上直接调整）
    readonly property bool adjustable: ed.selected === current && ed.selection.length === 1
    // 当前选中且正在显示的片段（主轨道或画中画）：预览里的手柄、拖动、裁剪都以它为准
    readonly property int activeClip: {
        const i = ed.selected
        if (i < 0 || i >= ed.clips.length || ed.selection.length !== 1) return -1
        const c = ed.clips[i]
        if (!ed.isOverlay(c)) return ed.clipIndexAt(ed.playhead) === i ? i : -1
        const s = ed.clipStart(i)
        return ed.playhead >= s - 0.0005 && ed.playhead < s + ed.displayDur(c) - 0.0005 ? i : -1
    }
    readonly property var activeC: activeClip >= 0 ? ed.clips[activeClip] : null
    readonly property bool activeAdjustable: activeClip >= 0 && !ed.playing && !ed.analysisView
    // 缩放滚轮的连续操作合并成一步撤销
    property var _wheelBefore: null
    // 滚轮累积计步：±120 才缩放一档（与空间视图一致，降低灵敏度）
    property real _wheelAccum: 0
    // 本次按住是否处于「调整所选画面」状态（按下时所显示的片段正好被选中）
    property bool adjusting: false

    readonly property var projectSize: ed._exportDims
    // 画布（导出尺寸）等比放进预览区后的位置与大小
    readonly property rect canvasRect: {
        const s = Ed.fitSize(projectSize.w, projectSize.h, stage.width - 36, stage.height - 36)
        return Qt.rect(Math.round((stage.width - s.w) / 2), Math.round((stage.height - s.h) / 2),
                       Math.max(2, Math.round(s.w)), Math.max(2, Math.round(s.h)))
    }

    // 画布比例选项（即导出尺寸）：v 为 exportSize 的值，r 为宽高比（画小示意图用）。
    // 分辨率都取偶数，视频工具要求宽高为偶数
    readonly property var ratioOptions: [
        { t: "适应（原始）", v: "auto" },
        { t: "16:9", v: "1920x1080", r: 16 / 9 },
        { t: "4:3", v: "1440x1080", r: 4 / 3 },
        { t: "2.35:1", v: "1920x818", r: 2.35 },
        { t: "2:1", v: "1920x960", r: 2.0 },
        { t: "1.85:1", v: "1920x1038", r: 1.85 },
        { t: "9:16", v: "1080x1920", r: 9 / 16 },
        { t: "3:4", v: "1080x1440", r: 0.75 },
        { t: "5.8 寸", v: "1080x2340", r: 9 / 19.5 },
        { t: "1:1", v: "1080x1080", r: 1.0 },
        { t: "1:2", v: "1080x2160", r: 0.5 }
    ]

    // 当前图片片段在分析通道里的画面；不是图片或没有打开时返回 undefined。
    // 通道按文件对应（视频片段不占通道），所以这里按路径查找。
    function slotIndexOf(path) {
        const n = ImageBridge.slotCount
        for (let s = 0; s < n; ++s)
            if (ImageBridge.filePath(s) === path) return s
        return -1
    }
    function slotImage() {
        const ver = ed.host ? ed.host.globalVer : 0     // 动图切帧时重新读取
        if (!pv.cur) return undefined
        const s = slotIndexOf(pv.cur.path)
        if (s < 0) return undefined
        return ImageBridge.image(s)
    }
    // 某个文件在分析通道里的画面（按路径查找通道）
    function slotImageFor(path) {
        const ver = ed.host ? ed.host.globalVer : 0
        const s = slotIndexOf(path)
        if (s < 0) return undefined
        return ImageBridge.image(s)
    }
    // 片段画面在画布上的位置与大小（未旋转时的尺寸；等比适配、居中）
    function contentRect(c) {
        const cw = canvasItem.width, ch = canvasItem.height
        let sw = c.width, sh = c.height
        if (!c.isVideo) {
            // 图片以实际解码出的尺寸为准（带旋转方向的手机照片宽高会互换）
            const img = slotImageFor(c.path)
            if (img !== undefined && img.width > 0 && img.height > 0) { sw = img.width; sh = img.height }
        }
        if (!(sw > 0) || !(sh > 0)) { sw = cw; sh = ch }
        const f = Ed.fitSize(sw, sh, cw, ch)
        return { w: f.w, h: f.h, x: (cw - f.w) / 2, y: (ch - f.h) / 2 }
    }
    // 所选片段（主轨道或画中画）的画面在画布上的显示范围
    readonly property rect activeShownRect: {
        const c = activeC
        if (!c) return Qt.rect(0, 0, 0, 0)
        const r = contentRect(c)
        const rot = ((Math.round(c.rotation || 0) % 360) + 360) % 360
        const w = (rot === 90 || rot === 270 ? r.h : r.w) * (c.scale || 1)
        const h = (rot === 90 || rot === 270 ? r.w : r.h) * (c.scale || 1)
        const cx = r.x + r.w / 2 + (c.posX || 0) * canvasItem.width
        const cy = r.y + r.h / 2 + (c.posY || 0) * canvasItem.height
        return Qt.rect(cx - w / 2, cy - h / 2, w, h)
    }
    // 播放视频时逐帧取画面的尺寸：按素材宽高比等比适配，宽高取偶数
    function frameSize(c) {
        const r = contentRect(c)
        return Ed.fitEven(c.width, c.height, r.w, r.h)
    }
    // 画面经缩放、位移后在画布上的显示范围
    readonly property rect shownRect: {
        if (!pv.cur) return Qt.rect(0, 0, 0, 0)
        const r = contentRect(pv.cur)
        const rot = pv.cur.rotation % 180 !== 0
        const s = pv.cur.scale
        const w = (rot ? r.h : r.w) * s, h = (rot ? r.w : r.h) * s
        return Qt.rect(r.x + (r.w - w) / 2 + pv.cur.posX * canvasItem.width,
                       r.y + (r.h - h) / 2 + pv.cur.posY * canvasItem.height, w, h)
    }

    // 画中画片段的画面在画布上的范围（与 OverlayPicture 的几何一致：等比适配、缩放、
    // 居中后按 posX / posY 偏移；旋转 90°/270° 时宽高互换）
    function overlayRect(i) {
        const c = ed.clips[i]
        if (!c || !ed.isOverlay(c)) return null
        const r = contentRect(c)
        const s = c.scale || 1
        const rot = ((Math.round(c.rotation || 0) % 360) + 360) % 360
        const w = (rot === 90 || rot === 270 ? r.h : r.w) * s
        const h = (rot === 90 || rot === 270 ? r.w : r.h) * s
        const cx = r.x + r.w / 2 + (c.posX || 0) * canvasItem.width
        const cy = r.y + r.h / 2 + (c.posY || 0) * canvasItem.height
        return Qt.rect(cx - w / 2, cy - h / 2, w, h)
    }
    // 播放位置处盖在这个点上的最上面的画中画片段（后加入的优先）；没有时返回 -1
    // 命中范围按裁剪后的画面算：被裁掉的部分可以点到下层
    function overlayHit(x, y) {
        const list = ed.overlaysAt(ed.playhead)
        for (let k = list.length - 1; k >= 0; --k) {
            const c = ed.clips[list[k]]
            if (!c) continue
            const r = overlayRect(list[k])
            if (!r) continue
            const kk = Ed.cropOnScreen(c)
            const cx = r.x + r.width * kk.cropL, cy = r.y + r.height * kk.cropT
            const cw = r.width * (1 - kk.cropL - kk.cropR), ch = r.height * (1 - kk.cropT - kk.cropB)
            if (x >= cx && x <= cx + cw && y >= cy && y <= cy + ch) return list[k]
        }
        return -1
    }
    // 滚轮 / 捏合缩放的目标片段：当前选中且正在显示的片段（主轨道或画中画）
    function zoomTarget() {
        const i = pv.activeClip
        return i >= 0 ? i : -1
    }

    // 「比例」按钮上显示的文字：当前比例的名称，或者自定义尺寸（如 640 × 360）
    function _ratioLabel() {
        for (let k = 0; k < ratioOptions.length; ++k)
            if (ratioOptions[k].v === ed.exportSize) return ratioOptions[k].t
        const d = ed._exportDims
        return d.w + "×" + d.h
    }

    // ── 视频取帧 ──
    function refresh() { frameDelay.restart() }

    // 一个画中画片段在画布上的画面（铺满画布，只显示裁剪矩形内的部分，裁掉的部分透明，
    // 主轨道和其它图层的画面自然透出来）。几何规则与主轨道画面相同：等比适配画布 → scale →
    // 居中后按 posX / posY 偏移 → 旋转 / 翻转
    component OverlayPicture: Item {
        id: opic
        required property var c
        property var picture: undefined      // 视频片段：当前时刻的画面
        property bool selected: false
        readonly property var r: c ? pv.contentRect(c) : ({ x: 0, y: 0, w: 0, h: 0 })
        readonly property real s: c ? (c.scale || 1) : 1
        readonly property var img: !c ? undefined : (c.isVideo ? picture : pv.slotImageFor(c.path))
        x: 0; y: 0
        width: canvasItem.width; height: canvasItem.height
        clip: true
        // 完整画面（未裁剪）在画布上的范围，旋转 90°/270° 时宽高互换
        readonly property rect shownRect: {
            const rot = c ? (((Math.round(c.rotation || 0) % 360) + 360) % 360) : 0
            const w = (rot === 90 || rot === 270 ? r.h : r.w) * s
            const h = (rot === 90 || rot === 270 ? r.w : r.h) * s
            const cx = r.x + r.w / 2 + (c ? (c.posX || 0) * canvasItem.width : 0)
            const cy = r.y + r.h / 2 + (c ? (c.posY || 0) * canvasItem.height : 0)
            return Qt.rect(cx - w / 2, cy - h / 2, w, h)
        }
        readonly property rect cropRect: {
            const k = c ? Ed.cropOnScreen(c) : ({ cropL: 0, cropT: 0, cropR: 0, cropB: 0 })
            return Qt.rect(shownRect.x + shownRect.width * k.cropL, shownRect.y + shownRect.height * k.cropT,
                           shownRect.width * (1 - k.cropL - k.cropR), shownRect.height * (1 - k.cropT - k.cropB))
        }
        // 只在裁剪矩形内绘制画面：裁掉的部分完全透明
        Item {
            id: picBox
            x: opic.cropRect.x; y: opic.cropRect.y
            width: Math.max(1, opic.cropRect.width); height: Math.max(1, opic.cropRect.height)
            clip: true
            // 注意坐标是相对于裁剪框的
            readonly property rect fullRect: {
                const sr = opic.shownRect
                return Qt.rect(sr.x - opic.cropRect.x, sr.y - opic.cropRect.y, sr.width, sr.height)
            }
            Item {
                id: picInner
                x: picBox.fullRect.x + (picBox.fullRect.width - width) / 2
                y: picBox.fullRect.y + (picBox.fullRect.height - height) / 2
                width: Math.max(1, picBox.fullRect.width); height: Math.max(1, picBox.fullRect.height)
                transform: Scale {
                    xScale: opic.c && opic.c.flipH === true ? -1 : 1
                    yScale: opic.c && opic.c.flipV === true ? -1 : 1
                    origin.x: picInner.width / 2; origin.y: picInner.height / 2
                }
                ImageDisplayItem {
                    anchors.fill: parent
                    rotation: opic.c ? (opic.c.rotation || 0) : 0
                    fillBox: true; contentW: width; contentH: height
                    property var img: opic.img
                    onImgChanged: if (img !== undefined) image = img
                    Component.onCompleted: if (img !== undefined) image = img
                }
            }
        }
        // 被选中时显示裁剪后的外框
        Rectangle {
            visible: opic.selected
            x: opic.cropRect.x; y: opic.cropRect.y
            width: opic.cropRect.width; height: opic.cropRect.height
            color: "transparent"; border.color: Ed.cSel; border.width: 1
        }
    }
    // 主轨道之外的一个片段在预览里的图层。每个片段固定一个图层（不随播放位置重建），
    // 只在它的时间范围内显示；视频片段按当前时刻取帧：暂停时拖动播放位置立即刷新，播放中定时刷新
    component OverlayLayer: Item {
        id: ovLayer
        required property int clipIndex     // 片段在 ed.clips 里的序号
        readonly property var clip: ed.clips[clipIndex] || null
        // 这一刻是否显示：在主轨道之外的轨道上，并且播放位置在它的时间范围内
        readonly property bool active: {
            const c = ovLayer.clip
            if (!c || !ed.isOverlay(c)) return false
            const s = ed.clipStart(clipIndex)
            return ed.playhead >= s - 0.0005 && ed.playhead < s + ed.displayDur(c) - 0.0005
        }
        x: 0; y: 0
        width: canvasItem.width; height: canvasItem.height
        visible: active
        // 后加入时间线的片段盖在先加入的上面（与导出的叠放顺序一致）；轨道的上下不参与
        z: clip ? ed.seqOf(clip) : 0
        // 视频片段当前时刻的画面
        property var frame: undefined
        // 这个片段在源视频里对应的时刻（播放位置减去片段起点）
        readonly property real localTime: clip
            ? (clip.tin || 0) + (ed.playhead - ed.clipStart(clipIndex)) * (clip.speed || 1) : 0
        readonly property string reqKey: "ov" + clipIndex
        function request() {
            if (!active || !clip || !clip.isVideo || canvasItem.width < 4) return
            const r = pv.frameSize(clip)
            ed.mediaEngine.requestOverlayFrame(reqKey, clip.path,
                Math.min(clip.tout - 0.05, localTime), Math.round(r.w * pv.dpr), Math.round(r.h * pv.dpr))
        }
        Connections {
            target: ed.mediaEngine
            function onOverlayFrameReady(key, image) {
                if (key === ovLayer.reqKey) ovLayer.frame = image
            }
        }
        Component.onCompleted: request()
        onActiveChanged: if (active && !ed.playing) request()
        onLocalTimeChanged: if (active && !ed.playing) request()
        Timer {
            // 播放中每秒刷新约 6 次（每次都要启动一次取帧，不宜太频繁）
            interval: 160; repeat: true
            running: ovLayer.active && ed.playing && ovLayer.clip !== null && ovLayer.clip.isVideo
            onTriggered: ovLayer.request()
        }
        OverlayPicture {
            id: pic
            c: ovLayer.clip
            picture: ovLayer.frame
            selected: ed.selection.length === 1 && ed.selected === ovLayer.clipIndex
        }
    }
    function updateFrame() {
        if (ed.playing || ed.analysisView || ed.frameExportBusy) return
        const c = pv.cur
        if (!c || !c.isVideo || canvasItem.width < 4) return
        const r = contentRect(c)
        const local = ed.playhead - ed.clipStart(pv.current)
        pv._frameReq++
        // 播放位置正好在片段末尾时，最多取到结尾前 0.1 秒的那一帧（末尾之后没有画面）
        ed.mediaEngine.requestFrame(pv._frameReq, c.path,
                           Math.min(c.tout - 0.1, c.tin + local * (c.speed || 1)),
                           Math.round(r.w * dpr), Math.round(r.h * dpr), false)
    }
    Connections {
        target: ed.mediaEngine
        function onFrameReady(requestId, image) {
            if (requestId !== pv._frameReq) return
            pv.videoImage = image
        }
    }
    onCurChanged: refresh()
    onWidthChanged: refresh()
    onHeightChanged: refresh()
    Connections {
        target: ed
        function onPlayheadChanged() { if (!ed.playing) pv.refresh() }
    }
    Timer { id: frameDelay; interval: 50; onTriggered: pv.updateFrame() }

    // ── 在画面上直接调整所选片段 ──
    function _beginAdjust() { return ed._snap() }
    function _endAdjust(before) {
        if (JSON.stringify(before.clips) !== JSON.stringify(ed.clips)) ed._commit(before)
        else ed._afterChange()
    }
    // 缩放某个片段的画面（滚轮 / 双指捏合调用）：只改片段的 scale，画面以自身中心为基准放大缩小。
    // 裁剪框、边线、手柄都按比例附着在画面上，会随画面一起缩放，与空间视图的行为一致。
    function _zoomSelected(i, k) {
        const c = i >= 0 && i < ed.clips.length ? ed.clips[i] : null
        if (!c || !(k > 0)) return
        ed._setClip(i, { scale: Ed.clamp((c.scale || 1) * k, 0.1, 8) })
    }
    Timer { id: wheelCommit; interval: 450; onTriggered: {
        if (pv._wheelBefore) { ed._commit(pv._wheelBefore); pv._wheelBefore = null } } }

    Rectangle { anchors.fill: parent; color: Ed.cBg }

    // ══ 顶栏：标题、预览方式、展开 ══
    Rectangle {
        id: pvHeader
        anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
        height: 36; color: Ed.cPanel
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Ed.cLine }
        Text {
            anchors.left: parent.left; anchors.leftMargin: 14; anchors.verticalCenter: parent.verticalCenter
            text: ed.analysisView
                  ? "空间视图 — " + (ed.host ? ed.host._layoutName() : "")
                  : (pv.cur ? "正在预览 — " + pv.cur.name : "预览")
            color: ed.analysisView ? Ed.cText : Ed.cDim
            font.pixelSize: 12
            elide: Text.ElideMiddle
            width: Math.max(60, parent.width - 250)
        }
        Row {
            anchors.right: parent.right; anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter; spacing: 6
            // 预览方式切换
            Rectangle {
                width: 150; height: 24; radius: 4; color: Ed.cPanel2
                border.color: Ed.cLine2
                Rectangle {
                    width: 73; height: 20; radius: 3
                    anchors.verticalCenter: parent.verticalCenter
                    x: ed.analysisView ? 75 : 2
                    color: ed.analysisView ? Ed.cCard : Ed.cActive
                    Behavior on x { NumberAnimation { duration: 120 } }
                }
                Text {
                    width: 73; height: parent.height
                    x: 2; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                    text: "时间线"; font.pixelSize: 11
                    color: !ed.analysisView ? "#ffffff" : Ed.cDim
                }
                Text {
                    width: 73; height: parent.height
                    x: 75; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                    text: "空间视图"; font.pixelSize: 11
                    color: ed.analysisView ? "#111114" : Ed.cDim
                }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: (m) => ed.analysisView = m.x > 75
                }
            }
            // 画布比例（导出尺寸）：从「比例」按钮下方弹出，点外面或 Esc 关闭
            ImageEdButton {
                id: btnRatio
                objectName: "btnRatio"
                icon: "crop"; text: pv._ratioLabel(); flat: false
                tip: "画布比例（决定导出画面的宽高比）"
                checked: ratioMenu.opened
                onClicked: ratioMenu.opened ? ratioMenu.close() : ratioMenu.open()
            }
            Popup {
                id: ratioMenu
                x: Math.max(0, btnRatio.mapToItem(pv, 0, 0).x - 60)
                y: btnRatio.mapToItem(pv, 0, 0).y + btnRatio.height + 6
                padding: 6
                modal: false; dim: false
                closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
                enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 110 } }
                exit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 90 } }
                background: Rectangle { color: "#e8202027"; border.color: "#3a3a44"; border.width: 1; radius: 6 }
                contentItem: Column {
                    spacing: 1
                    Repeater {
                        model: pv.ratioOptions
                        delegate: Item {
                            id: row
                            required property var modelData
                            readonly property bool on: (ed.exportSize === modelData.v)
                            width: 190; height: 28
                            // 悬停底色
                            Rectangle {
                                anchors.fill: parent; radius: 4
                                color: rowMa.containsMouse ? "#2a2a32" : "transparent"
                            }
                            Row {
                                anchors.fill: parent; anchors.leftMargin: 10; anchors.rightMargin: 10
                                spacing: 8
                                Text {
                                    text: row.modelData.t; font.pixelSize: 12
                                    color: row.on ? "#ffffff" : Ed.cText
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 110; elide: Text.ElideRight
                                }
                                // 宽高比示意框（按选项的比例画一个小方框）
                                Item {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 24; height: 24
                                    Rectangle {
                                        anchors.centerIn: parent
                                        readonly property real fit: 20 / Math.max(row.modelData.r || 1, 1 / (row.modelData.r || 1))
                                        width: (row.modelData.r || 1) >= 1 ? 20 : Math.max(4, fit)
                                        height: (row.modelData.r || 1) >= 1 ? Math.max(4, fit) : 20
                                        color: "transparent"
                                        border.color: row.on ? "#ffffff" : "#9a9fa8"; border.width: 1
                                    }
                                }
                                Text {
                                    text: row.on ? "✓" : " "; font.pixelSize: 12; color: "#ffffff"
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 14; horizontalAlignment: Text.AlignHCenter
                                }
                            }
                            MouseArea {
                                id: rowMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: { ed.exportSize = row.modelData.v; ratioMenu.close() }
                            }
                        }
                    }
                }
            }
            // 右侧面板被收起时，在这里重新展开
            ImageEdButton {
                objectName: "btnShowInspector"
                visible: !ed.inspectorVisible && !ed.immersive
                icon: "list"; flat: false
                tip: "展开右侧面板"
                onClicked: ed.inspectorHidden = false
            }
            ImageEdButton {
                icon: ed.immersive ? "collapse" : "expand"
                flat: false
                tip: ed.immersive ? "恢复面板" : "放大预览区"
                onClicked: ed.immersive = !ed.immersive
            }
        }
    }

    // ══ 画面区 ══
    Item {
        id: stage
        objectName: "pvStage"
        anchors.top: pvHeader.bottom; anchors.bottom: transport.top
        anchors.left: parent.left; anchors.right: parent.right
        clip: true

        // 空间视图（由外层的图片视图挂进来）
        Item { id: analysisHost; anchors.fill: parent; visible: ed.analysisView }

        // 画布
        Item {
            id: canvasItem
            visible: !ed.analysisView
            x: pv.canvasRect.x; y: pv.canvasRect.y
            width: pv.canvasRect.width; height: pv.canvasRect.height
            Rectangle {
                anchors.fill: parent
                color: ed.exportBg === "white" ? "#ffffff" : "#000000"
                border.color: Ed.cLine2; border.width: 1
            }
            // 图片片段
            // 画面的大小由方框的几何决定：ImageDisplayItem 的 fillBox 模式按方框出图、
            // 不看 imgScale，所以缩放、位置要直接算进 x / y / width / height。
            // 旋转、翻转用 QML 变换作用在整个方框上，内容不会被方框裁掉。
            Item {
                id: imageClipItem
                objectName: "pvImage"
                readonly property var img: pv.cur && !pv.cur.isVideo ? pv.slotImage() : undefined
                visible: img !== undefined
                readonly property var r: pv.cur ? pv.contentRect(pv.cur) : ({ x: 0, y: 0, w: 0, h: 0 })
                readonly property real s: pv.cur ? pv.cur.scale : 1
                // 画面方框：等比适配的尺寸 × 缩放，居中于适配框，再按片段位置偏移
                x: r.x + (r.w - width) / 2 + (pv.cur ? pv.cur.posX * canvasItem.width : 0)
                y: r.y + (r.h - height) / 2 + (pv.cur ? pv.cur.posY * canvasItem.height : 0)
                width: Math.max(1, r.w * s); height: Math.max(1, r.h * s)
                // 翻转作用在旋转之后的屏幕方向上（与导出一致）
                transform: Scale {
                    xScale: pv.cur && pv.cur.flipH === true ? -1 : 1
                    yScale: pv.cur && pv.cur.flipV === true ? -1 : 1
                    origin.x: imageClipItem.width / 2; origin.y: imageClipItem.height / 2
                }
                ImageDisplayItem {
                    id: imageDisplay
                    anchors.fill: parent
                    rotation: pv.cur ? pv.cur.rotation : 0
                    fillBox: true; contentW: width; contentH: height
                    // 有画面时才赋值；没有画面时隐藏，不赋空值
                    property var img: imageClipItem.img
                    onImgChanged: if (img !== undefined) image = img
                    Component.onCompleted: if (img !== undefined) image = img
                }
            }
            // 视频片段（结构与图片片段相同）
            Item {
                id: videoClipItem
                visible: pv.cur !== null && pv.cur.isVideo && pv.videoImage !== undefined
                readonly property var r: pv.cur ? pv.contentRect(pv.cur) : ({ x: 0, y: 0, w: 0, h: 0 })
                readonly property real s: pv.cur ? pv.cur.scale : 1
                x: r.x + (r.w - width) / 2 + (pv.cur ? pv.cur.posX * canvasItem.width : 0)
                y: r.y + (r.h - height) / 2 + (pv.cur ? pv.cur.posY * canvasItem.height : 0)
                width: Math.max(1, r.w * s); height: Math.max(1, r.h * s)
                transform: Scale {
                    xScale: pv.cur && pv.cur.flipH === true ? -1 : 1
                    yScale: pv.cur && pv.cur.flipV === true ? -1 : 1
                    origin.x: videoClipItem.width / 2; origin.y: videoClipItem.height / 2
                }
                ImageDisplayItem {
                    id: videoItem
                    anchors.fill: parent
                    rotation: pv.cur ? pv.cur.rotation : 0
                    fillBox: true; contentW: width; contentH: height
                    // 取到新的视频帧时才赋值；没有画面时隐藏，不赋空值
                    Connections {
                        target: pv
                        function onVideoImageChanged() { if (pv.videoImage !== undefined) videoItem.image = pv.videoImage }
                    }
                    Component.onCompleted: if (pv.videoImage !== undefined) videoItem.image = pv.videoImage
                }
            }
            // 取景外框（画布范围）
            Rectangle { anchors.fill: parent; color: "transparent"; border.color: Ed.cLine2; border.width: 1 }

            // 主轨道之外的片段（画中画）：都叠在主轨道画面上方、文字下方，
            // 按加入时间线的先后叠放，后加入的在上面（与导出的叠放顺序一致）
            Item {
                objectName: "pvOverlayStack"
                anchors.fill: parent
                visible: !ed.analysisView
                Repeater {
                    model: ed.clips.length
                    OverlayLayer { required property int index; clipIndex: index }
                }
            }

            // 主轨道画面的四块裁剪遮罩：裁掉主轨道画面的边缘时填背景色。
            // 放在主轨道画面之后、画中画图层之前，不会盖住画中画
            Repeater {
                objectName: "pvCropMasks"
                model: cropFrame.baseCropped ? 4 : 0
                Rectangle {
                    required property int index
                    readonly property rect r: pv.shownRect
                    readonly property rect k: cropFrame.baseCropRect
                    color: ed.exportBg === "white" ? "#ffffff" : "#000000"
                    // 0 = 上方，1 = 下方：横跨整个画面宽度；2 = 左侧，3 = 右侧：从裁剪框的边到画面的边
                    x: index === 3 ? k.x + k.width : r.x
                    y: index === 0 ? r.y : (index === 1 ? k.y + k.height : k.y)
                    width: (index === 0 || index === 1) ? r.width : (index === 2 ? k.x - r.x : r.x + r.width - k.x - k.width)
                    height: index === 0 ? k.y - r.y : (index === 1 ? r.y + r.height - k.y - k.height : k.height)
                    visible: width > 0 && height > 0
                }
            }

            // 时间线为空时的引导
            Text {
                visible: ed.clips.length === 0 && !ed.analysisView
                anchors.centerIn: parent
                text: ed.host && ed.host.pendingFiles.length > 0
                      ? "双击左侧素材，或把素材拖到下方时间线，开始你的大作吧~"
                      : "点左侧「导入」添加图片或视频，开始你的大作吧~"
                color: Ed.cDim; font.pixelSize: 13
                horizontalAlignment: Text.AlignHCenter
                width: Math.min(parent.width - 40, implicitWidth)
                wrapMode: Text.Wrap
            }

            // 文字：叠加在画面上方，只在它的时间范围内显示
            Repeater {
                id: textRepeater
                model: ed.texts.length
                EditorTextLayer {
                    required property int index
                    readonly property var td: ed.texts[index] || null
                    visible: !ed.analysisView && td !== null
                             && ed.playhead >= td.start - 0.0005 && ed.playhead < td.start + td.dur - 0.0005
                    t: td
                    canvasW: canvasItem.width
                    canvasH: canvasItem.height
                    exportH: ed._exportDims.h
                }
            }
            // 所选文字的外框：按住拖动调整位置
            Rectangle {
                objectName: "pvTextFrame"
                readonly property var td: ed.selectedText >= 0 && ed.selectedText < ed.texts.length ? ed.texts[ed.selectedText] : null
                readonly property var lay: td !== null ? textRepeater.itemAt(ed.selectedText) : null
                readonly property rect lr: lay !== null ? Qt.rect(lay.label.x, lay.label.y, lay.label.width, lay.label.height) : Qt.rect(0, 0, 0, 0)
                visible: !ed.analysisView && td !== null && lay !== null && lay.visible && !ed.playing
                x: lr.x - 4; y: lr.y - 4
                width: lr.width + 8; height: lr.height + 8
                color: "transparent"
                border.color: Ed.cSel; border.width: 1
                z: 5
                MouseArea {
                    objectName: "pvTextMa"
                    anchors.fill: parent
                    anchors.margins: -6
                    acceptedButtons: Qt.LeftButton
                    cursorShape: Qt.SizeAllCursor
                    preventStealing: true
                    property var before: null
                    property real sx: 0
                    property real sy: 0
                    property real px0: 0
                    property real py0: 0
                    onPressed: (m) => {
                        if (parent.td === null) return
                        before = ed._snap()
                        sx = m.x; sy = m.y
                        px0 = parent.td.x; py0 = parent.td.y
                    }
                    onPositionChanged: (m) => {
                        if (!pressed || before === null || parent.td === null) return
                        let x = px0 + (m.x - sx) / canvasItem.width
                        let y = py0 + (m.y - sy) / canvasItem.height
                        // 靠近居中时吸附
                        if (Math.abs(x) < 0.01) x = 0
                        if (Math.abs(y) < 0.01) y = 0
                        ed._setText(ed.selectedText, { x: Ed.clamp(x, -2, 2), y: Ed.clamp(y, -2, 2) })
                    }
                    onReleased: { if (before) { ed._commit(before); before = null } }
                }
            }

            // 按住拖动移动所选片段的画面；滚轮缩放。
            // 所有轨道行为一致：按在画中画画面上就选中并拖动画中画，
            // 按在主轨道画面上（画中画之外）就选中并拖动主轨道；点画面外空白处取消选中
            MouseArea {
                objectName: "canvasMa"
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton
                hoverEnabled: true
                cursorShape: pv.activeAdjustable ? Qt.SizeAllCursor : Qt.ArrowCursor
                preventStealing: true
                property var before: null
                property real startX: 0
                property real startY: 0
                property real posX0: 0
                property real posY0: 0
                // 这次按住要拖动的片段（按下时决定，拖动过程中不变）
                property int dragTarget: -1
                onPressed: (m) => {
                    adjusting = false
                    const hit = pv.overlayHit(m.x, m.y)
                    // 按在画中画画面上：选中它并当场拖动（主轨道与画中画行为一致）
                    if (hit >= 0) {
                        ed.clickClip(hit, 0)
                        dragTarget = hit
                    } else if (pv.current >= 0) {
                        // 点在画中画之外的画面：按在主轨道画面上就选中主轨道并可直接拖动；
                        // 点在主轨道画面外则取消选中
                        const r = pv.shownRect
                        if (m.x < r.x || m.y < r.y || m.x > r.x + r.width || m.y > r.y + r.height) {
                            ed.selection = []
                            return
                        }
                        ed.clickClip(pv.current, 0)
                        adjusting = true
                        dragTarget = pv.current
                    } else {
                        ed.selection = []
                        return
                    }
                    before = ed._snap()
                    startX = m.x; startY = m.y
                    posX0 = ed.clips[dragTarget].posX || 0
                    posY0 = ed.clips[dragTarget].posY || 0
                }
                onPositionChanged: (m) => {
                    if (!pressed || before === null || dragTarget < 0 || dragTarget >= ed.clips.length) return
                    let px = posX0 + (m.x - startX) / canvasItem.width
                    let py = posY0 + (m.y - startY) / canvasItem.height
                    // 靠近中心时吸附，方便回到居中
                    if (Math.abs(px) < 0.01) px = 0
                    if (Math.abs(py) < 0.01) py = 0
                    // 画面边缘与画布边缘对齐时吸附（8 像素内）。画面等比适配后居中，中心在
                    // 「画布中心 + posX × 画布宽」处；画面半宽为 halfX 时，左边缘贴住画布左缘
                    // 对应 posX = halfX - 0.5，右边缘贴住画布右缘对应 posX = 0.5 - halfX
                    const c = ed.clips[dragTarget]
                    if (c) {
                        const r0 = pv.contentRect(c)
                        const rot = ((Math.round(c.rotation || 0) % 360) + 360) % 360
                        const s = c.scale || 1
                        const halfX = (rot === 90 || rot === 270 ? r0.h : r0.w) * s / 2 / canvasItem.width
                        const halfY = (rot === 90 || rot === 270 ? r0.w : r0.h) * s / 2 / canvasItem.height
                        const snapX = 8 / canvasItem.width, snapY = 8 / canvasItem.height
                        if (Math.abs(px - (halfX - 0.5)) <= snapX) px = halfX - 0.5
                        if (Math.abs(px - (0.5 - halfX)) <= snapX) px = 0.5 - halfX
                        if (Math.abs(py - (halfY - 0.5)) <= snapY) py = halfY - 0.5
                        if (Math.abs(py - (0.5 - halfY)) <= snapY) py = 0.5 - halfY
                    }
                    ed._setClip(dragTarget, { posX: Ed.clamp(px, -2, 2), posY: Ed.clamp(py, -2, 2) })
                }
                onReleased: { if (before) { pv._endAdjust(before); before = null } dragTarget = -1; adjusting = false }
                onWheel: (w) => {
                    const i = pv.zoomTarget()
                    if (i < 0) return
                    if (!pv._wheelBefore) pv._wheelBefore = ed._snap()
                    // 与空间视图一致：累积 ±120 才缩放一次（factor 1.1），
                    // 触控板轻扫不会一次触发多档缩放
                    pv._wheelAccum += w.angleDelta.y
                    var dir = 0
                    if (pv._wheelAccum >= 120)      { dir = 1;  pv._wheelAccum -= 120 }
                    else if (pv._wheelAccum <= -120) { dir = -1; pv._wheelAccum += 120 }
                    if (dir !== 0) {
                        // 画面连同裁剪框、手柄一起缩放（与空间视图一致）
                        pv._zoomSelected(i, dir > 0 ? 1.1 : 1 / 1.1)
                        wheelCommit.restart()
                    }
                }
            }
            // 双指捏合缩放所选片段画面（与滚轮同语义；触控板捏合在 macOS 上
            // 也可能表现为带 angleDelta 的滚轮事件，已由上面的累积逻辑覆盖）。
            PinchHandler {
                target: null
                property real lastScale: 1.0
                property var before: null
                onActiveChanged: {
                    lastScale = 1.0
                    if (!active && before) { pv._endAdjust(before); before = null }
                }
                onScaleChanged: {
                    const i = pv.zoomTarget()
                    if (i < 0 || i >= ed.clips.length) return
                    var delta = scale / lastScale
                    if (delta > 0.999 && delta < 1.001) return
                    lastScale = scale
                    if (!before) before = ed._snap()
                    pv._zoomSelected(i, delta)
                }
            }
            // ── 所选画面的裁剪框（主轨道与画中画共用）──
            // 选中任意轨道上的片段时，它的画面四周出现裁剪框：拖四条边或四个角上的手柄，
            // 把框外的画面裁掉。做法是用四块背景色的遮罩盖住框外的部分，画面本身不做重采样；
            // 框内的部分保持原来的大小和位置。遮罩和边线都不接收鼠标事件，只有手柄接收鼠标事件
            Item {
                id: cropFrame
                objectName: "pvCropFrame"
                anchors.fill: parent
                // 当前所选片段（主轨道或画中画），以及它的裁剪框（已按旋转、翻转换算到屏幕方向）
                readonly property var c: pv.activeC
                readonly property var cropOf: c ? Ed.cropOnScreen(c) : ({ cropL: 0, cropT: 0, cropR: 0, cropB: 0 })
                readonly property rect cropRect: {
                    const r = pv.activeShownRect
                    const k = cropOf
                    return Qt.rect(r.x + r.width * k.cropL, r.y + r.height * k.cropT,
                                   r.width * (1 - k.cropL - k.cropR), r.height * (1 - k.cropT - k.cropB))
                }
                readonly property bool cropped: c !== null && Ed.isCropped(c)
                // 主轨道画面的裁剪框（供主轨道遮罩使用）
                readonly property bool baseCropped: pv.cur !== null && Ed.isCropped(pv.cur)
                readonly property rect baseCropRect: {
                    const r = pv.shownRect
                    const k = pv.cur ? Ed.cropOnScreen(pv.cur) : ({ cropL: 0, cropT: 0, cropR: 0, cropB: 0 })
                    return Qt.rect(r.x + r.width * k.cropL, r.y + r.height * k.cropT,
                                   r.width * (1 - k.cropL - k.cropR), r.height * (1 - k.cropT - k.cropB))
                }
                readonly property color maskColor: ed.exportBg === "white" ? "#ffffff" : "#000000"

                // 手柄拖动的边界处理：
                // · 界内 1:1 跟随；靠近画面边缘（或压到最小保留区）8 像素内吸附对齐
                // · 拖出画面后裁剪值停在边界，手柄按橡皮筋曲线缓慢外移，松手回弹（见 overshoot）
                function snapEdge(raw, min, max, dimPx) {
                    const s = 8 / Math.max(1, dimPx)
                    if (Math.abs(raw - min) <= s) return min
                    if (Math.abs(raw - max) <= s) return max
                    return Ed.clamp(raw, min, max)
                }
                // 画面放大超出画布时：裁剪框拖到画布边缘可吸附对齐。
                // target 是裁剪框的某条边与画布对应边重合时的裁剪比例
                function snapToCanvas(raw, side, r, max) {
                    const s = 8 / Math.max(1, side === 0 || side === 2 ? r.width : r.height)
                    let target = NaN
                    if (side === 0)      target = -r.x / r.width                                   // 左边 → 画布左缘
                    else if (side === 1) target = -r.y / r.height                                 // 上边 → 画布上缘
                    else if (side === 2) target = (r.x + r.width - canvasItem.width) / r.width    // 右边 → 画布右缘
                    else if (side === 3) target = (r.y + r.height - canvasItem.height) / r.height // 下边 → 画布下缘
                    return (isFinite(target) && target >= 0 && target <= max && Math.abs(raw - target) <= s) ? target : raw
                }
                // 越界橡皮筋（与系统滚动回弹同一条曲线）：鼠标越界 overPx 像素时，手柄只外移
                // (1 - 1/(overPx·c/dim + 1))·dim/2，越拖越慢、最多外移 dim/2，四个方向手感一致。
                // dim 是画面在该方向的像素尺寸；负值表示向内侧压缩
                function overshoot(overPx, dim) {
                    if (!(dim > 0) || !isFinite(overPx)) return 0
                    const a = Math.abs(overPx)
                    if (a < 0.5) return 0
                    const v = (1 - 1 / (a * 0.55 / dim + 1)) * dim / 2
                    return overPx > 0 ? v : -v
                }

                // 越界拖拽时裁剪框与手柄的橡皮筋偏移（裁剪值仍留在合法范围内）；正值向外、负值向内
                property real overLeft: 0
                property real overRight: 0
                property real overTop: 0
                property real overBottom: 0
                function resetRubber() { overLeft = 0; overRight = 0; overTop = 0; overBottom = 0 }
                // 松手后回弹到边界
                function releaseRubber() { springBack.restart() }
                // 一次拖动：h 是被拖动的手柄（atLeft / atTop / atRight / atBottom 标明它控制哪几条边），
                // p 是鼠标在画布上的位置，startCrop 是按下时的裁剪框（屏幕方向）。
                // 界内按鼠标位置更新裁剪值；鼠标越过边界后裁剪值停在边界，对应的边按橡皮筋外移
                function applyDrag(h, p, startCrop) {
                    const c = cropFrame.c
                    const r = pv.activeShownRect
                    if (!c || !(r.width > 1) || !(r.height > 1) || !isFinite(p.x) || !isFinite(p.y)) return
                    // 鼠标相对画面范围的位置（比例；拖出画面时小于 0 或大于 1）
                    const fx = (p.x - r.x) / r.width, fy = (p.y - r.y) / r.height
                    let l = startCrop.cropL, t = startCrop.cropT, rr = startCrop.cropR, b = startCrop.cropB
                    const room = 1 - Ed.cropMinKeep
                    resetRubber()
                    if (h.atLeft) {
                        const hi = room - t - rr - b
                        l = snapEdge(snapToCanvas(fx, 0, r, hi), 0, hi, r.width)
                        // 鼠标在裁剪框左边之外 → 向外橡皮筋；已压到最小保留区还继续向右拖 → 向内压缩
                        let over = (l - fx) * r.width
                        if (over < 0 && l < hi - 1e-6) over = 0
                        overLeft = overshoot(over, r.width)
                    }
                    if (h.atTop) {
                        const hi = room - l - rr - b
                        t = snapEdge(snapToCanvas(fy, 1, r, hi), 0, hi, r.height)
                        let over = (t - fy) * r.height
                        if (over < 0 && t < hi - 1e-6) over = 0
                        overTop = overshoot(over, r.height)
                    }
                    if (h.atRight) {
                        const hi = room - l - t - b
                        rr = snapEdge(snapToCanvas(1 - fx, 2, r, hi), 0, hi, r.width)
                        let over = (fx - (1 - rr)) * r.width
                        if (over < 0 && rr < hi - 1e-6) over = 0
                        overRight = overshoot(over, r.width)
                    }
                    if (h.atBottom) {
                        const hi = room - l - t - rr
                        b = snapEdge(snapToCanvas(1 - fy, 3, r, hi), 0, hi, r.height)
                        let over = (fy - (1 - b)) * r.height
                        if (over < 0 && b < hi - 1e-6) over = 0
                        overBottom = overshoot(over, r.height)
                    }
                    // 换算回画面自身的方向，收进合法范围后记到片段上
                    const own = Ed.cropFromScreen({ cropL: l, cropT: t, cropR: rr, cropB: b },
                                                   c.rotation, c.flipH, c.flipV)
                    ed._setClip(pv.activeClip, Ed.clampCrop(own.cropL, own.cropT, own.cropR, own.cropB))
                }
                ParallelAnimation {
                    id: springBack
                    NumberAnimation { target: cropFrame; property: "overLeft";   to: 0; duration: 220; easing.type: Easing.OutCubic }
                    NumberAnimation { target: cropFrame; property: "overRight";  to: 0; duration: 220; easing.type: Easing.OutCubic }
                    NumberAnimation { target: cropFrame; property: "overTop";    to: 0; duration: 220; easing.type: Easing.OutCubic }
                    NumberAnimation { target: cropFrame; property: "overBottom"; to: 0; duration: 220; easing.type: Easing.OutCubic }
                }

                // 裁剪框的边线：白色细线；越界拖动时随橡皮筋向外延伸（与参考图一致）
                Rectangle {
                    objectName: "pvCropBorder"
                    visible: pv.activeAdjustable
                    x: cropFrame.cropRect.x - cropFrame.overLeft
                    y: cropFrame.cropRect.y - cropFrame.overTop
                    width: Math.max(1, cropFrame.cropRect.width + cropFrame.overLeft + cropFrame.overRight)
                    height: Math.max(1, cropFrame.cropRect.height + cropFrame.overTop + cropFrame.overBottom)
                    color: "transparent"
                    border.color: "#ffffff"; border.width: 1
                }
                // 手柄：四角圆形、四边中间短胶囊（与参考图一致）；显示位置允许超出画布
                Repeater {
                    objectName: "pvCropHandles"
                    model: pv.activeAdjustable ? 8 : 0
                    Rectangle {
                        id: handle
                        objectName: "pvCropHandle"
                        required property int index
                        // 0..3 = 左、上、右、下；4..7 = 左上、右上、右下、左下
                        readonly property bool isEdge: index < 4
                        readonly property bool atLeft: index === 0 || index === 4 || index === 7
                        readonly property bool atTop: index === 1 || index === 4 || index === 5
                        readonly property bool atRight: index === 2 || index === 5 || index === 6
                        readonly property bool atBottom: index === 3 || index === 6 || index === 7
                        readonly property rect k: cropFrame.cropRect
                        // 四角圆形 12×12；四边中间短胶囊 20×6 / 6×20
                        readonly property real hw: isEdge ? (index === 0 || index === 2 ? 6 : 20) : 12
                        readonly property real hh: isEdge ? (index === 1 || index === 3 ? 6 : 20) : 12
                        readonly property real cx: atLeft ? k.x : (atRight ? k.x + k.width : k.x + k.width / 2)
                        readonly property real cy: atTop ? k.y : (atBottom ? k.y + k.height : k.y + k.height / 2)
                        readonly property real ox: atLeft ? -cropFrame.overLeft : (atRight ? cropFrame.overRight : 0)
                        readonly property real oy: atTop ? -cropFrame.overTop : (atBottom ? cropFrame.overBottom : 0)
                        x: cx + ox - hw / 2
                        y: cy + oy - hh / 2
                        width: hw; height: hh
                        radius: isEdge ? 3 : hw / 2
                        color: hMa.containsMouse || hMa.pressed ? "#ffffff" : "#e8e8ec"
                        border.color: "#66000000"; border.width: 1
                        MouseArea {
                            id: hMa; anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: handle.isEdge ? ((handle.index === 0 || handle.index === 2) ? Qt.SizeHorCursor : Qt.SizeVerCursor)
                                                      : ((handle.index === 4 || handle.index === 6) ? Qt.SizeFDiagCursor : Qt.SizeBDiagCursor)
                            preventStealing: true
                            property var before: null
                            property var startCrop: null
                            onPressed: (m) => {
                                if (cropFrame.c === null) return
                                springBack.stop()
                                before = ed._snap()
                                startCrop = Ed.cropOnScreen(cropFrame.c)
                                cropFrame.resetRubber()
                                m.accept()
                            }
                            onPositionChanged: (m) => {
                                if (!pressed || cropFrame.c === null || startCrop === null) return
                                cropFrame.applyDrag(handle, hMa.mapToItem(canvasItem, m.x, m.y), startCrop)
                            }
                            onReleased: {
                                cropFrame.releaseRubber()
                                if (before) { pv._endAdjust(before); before = null }
                                startCrop = null
                            }
                            onCanceled: { cropFrame.resetRubber(); if (before) { pv._endAdjust(before); before = null }; startCrop = null }
                        }
                    }
                }
            }
            // 画面上方的提示
            Text {
                visible: pv.activeAdjustable && !ed.playing
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom; anchors.bottomMargin: 10
                text: "拖动移动画面 · 滚轮缩放 · 拖边上的手柄裁剪"
                color: "#b3ffffff"; font.pixelSize: 11
            }
        }
    }

    // ══ 播放控制条 ══
    Rectangle {
        id: transport
        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
        height: 40; color: Ed.cPanel
        visible: !ed.analysisView
        Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: Ed.cLine }
        // 时间码
        Row {
            anchors.left: parent.left; anchors.leftMargin: 14
            anchors.verticalCenter: parent.verticalCenter; spacing: 4
            Text { text: Ed.timecode(ed.playhead, ed.fps); color: Ed.cText; font.pixelSize: 12
                font.family: "Menlo, Monaco, Courier New, monospace" }
            Text { text: "/"; color: Ed.cDim2; font.pixelSize: 12
                font.family: "Menlo, Monaco, Courier New, monospace" }
            Text { text: Ed.timecode(ed.totalDuration(), ed.fps); color: Ed.cDim; font.pixelSize: 12
                font.family: "Menlo, Monaco, Courier New, monospace" }
        }
        // 播放控制
        Row {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter; spacing: 4
            ImageEdButton { icon: "skipBack"; tip: "到开头（Home）"; onClicked: ed.jumpTo(0) }
            ImageEdButton { icon: "stepBack"; tip: "上一帧（←）"; onClicked: ed.step(-1) }
            ImageEdButton {
                icon: ed.playing ? "pause" : "play"
                checked: ed.playing
                tip: ed.playing ? "暂停（空格）" : "播放（空格）"
                enabled: ed.clips.length > 0
                onClicked: ed.togglePlay()
            }
            ImageEdButton { icon: "stepFwd"; tip: "下一帧（→）"; onClicked: ed.step(1) }
            ImageEdButton { icon: "skipFwd"; tip: "到结尾（End）"; onClicked: ed.jumpTo(ed.totalDuration()) }
        }
        Row {
            anchors.right: parent.right; anchors.rightMargin: 12
            anchors.verticalCenter: parent.verticalCenter; spacing: 8
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: pv.projectSize.w + " × " + pv.projectSize.h + " · " + ed.fps + " 帧/秒"
                color: Ed.cDim2; font.pixelSize: 11
            }
            ImageEdButton { icon: "loop"; checked: ed.loop; tip: "循环播放"; onClicked: ed.loop = !ed.loop }
        }
    }
}
