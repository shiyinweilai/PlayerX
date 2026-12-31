// EditorFrameRender.qml — 把成片画面的某一刻渲染成图片（「导出当前画面为图片」用）
//
// 按导出尺寸搭一个离屏画面：背景色 + 当前时刻所有可见片段（按加入顺序叠放，几何与预览一致）
// + 这一刻显示的文字。排版与预览区、视频导出完全一致，所以导出的图片就是成片在这一刻的样子。
// 放在窗口可见范围之外，只在导出时使用。
import QtQuick
import PlayerX.ImageTools 1.0
import "ImageEd.js" as Ed

Item {
    id: fr

    clip: true
    readonly property real dpr: Math.max(1, Screen.devicePixelRatio)
    property int frameReq: 1000000
    property var pendingDone: null
    property var overlays: []
    property real exportPlayhead: 0
    property int renderVersion: 0

    function fail() {
        const done = pendingDone
        pendingDone = null
        if (done) done(false, "")
    }

    // 兼容两种调用：
    //   setup(layers, playhead, done)
    //   setup(topClip, playhead, layers, done)
    // 实际渲染只使用 layers（当前时刻可见片段在 ed.clips 中的下标，按加入顺序排列）。
    function setup(a, b, c, d) {
        let layers, playhead, done
        if (arguments.length >= 4) {
            layers = c || []
            playhead = b
            done = d
        } else {
            layers = a || []
            playhead = b
            done = c
        }
        pendingDone = done
        overlays = layers
        exportPlayhead = playhead
        bgRect.color = ed.exportBg === "white" ? "#ffffff" : "#000000"
        textsRepeater.sync(playhead)
        renderVersion++
        renderReady()
    }

    function renderReady() {
        if (pendingDone === null) return
        Qt.callLater(function() {
            if (pendingDone === null) return
            let ready = 0
            for (let i = 0; i < layerRepeater.count; ++i) {
                const d = layerRepeater.itemAt(i)
                if (d && d.ready) ++ready
            }
            if (ready < layerRepeater.count) { renderTick.restart(); return }
            finish()
        })
    }
    Timer { id: renderTick; interval: 40; repeat: false; onTriggered: renderReady() }

    function finish() {
        const done = pendingDone
        pendingDone = null
        if (!done) return
        Qt.callLater(function() {
            grabToImage(function(r) {
                const path = Fs.downloadsDir() + "/PlayerX_frame_"
                             + Qt.formatDateTime(new Date(), "yyyyMMdd_HHmmss") + ".png"
                const ok = r.saveToFile(Fs.toFileUrls([path])[0])
                done(ok, ok ? path : "")
            }, Qt.size(fr.width / dpr, fr.height / dpr))
        })
    }

    component LayerItem: Item {
        id: layer
        required property int clipRef
        readonly property var c: ed.clips[layer.clipRef] || null
        property var image: undefined
        readonly property bool ready: !layer.c || layer.image !== undefined
        readonly property real localTime: layer.c
            ? (layer.c.tin || 0) + (exportPlayhead - ed.clipStart(layer.clipRef)) * (layer.c.speed || 1) : 0
        property int req: 0
        x: 0; y: 0
        width: fr.width; height: fr.height
        visible: layer.c !== null && layer.ready
        z: layer.c ? ed.seqOf(layer.c) : 0

        readonly property rect fitR: {
            const cc = layer.c
            if (!cc || !(cc.width > 0) || !(cc.height > 0)) return Qt.rect(0, 0, fr.width, fr.height)
            const f = Ed.fitSize(cc.width, cc.height, fr.width, fr.height)
            return Qt.rect((fr.width - f.w) / 2, (fr.height - f.h) / 2, f.w, f.h)
        }
        readonly property real sx: layer.c ? ed.scaleXOf(layer.c) : 1
        readonly property real sy: layer.c ? ed.scaleYOf(layer.c) : 1
        readonly property rect shownRect: {
            const cc = layer.c
            const rot = cc ? (((Math.round(cc.rotation || 0) % 360) + 360) % 360) : 0
            const bw = (rot === 90 || rot === 270 ? fitR.height : fitR.width)
            const bh = (rot === 90 || rot === 270 ? fitR.width : fitR.height)
            const w = bw * sx, h = bh * sy
            const cx = fitR.x + fitR.width / 2 + (cc ? (cc.posX || 0) * fr.width : 0)
            const cy = fitR.y + fitR.height / 2 + (cc ? (cc.posY || 0) * fr.height : 0)
            return Qt.rect(cx - w / 2, cy - h / 2, w, h)
        }
        readonly property rect cropRect: {
            const k = layer.c ? Ed.cropOnScreen(layer.c) : ({ cropL: 0, cropT: 0, cropR: 0, cropB: 0 })
            return Qt.rect(shownRect.x + shownRect.width * k.cropL, shownRect.y + shownRect.height * k.cropT,
                           shownRect.width * (1 - k.cropL - k.cropR), shownRect.height * (1 - k.cropT - k.cropB))
        }
        function load() {
            if (!layer.c) return
            if (!layer.c.isVideo) {
                const img = ImageBridge.thumbnail(layer.c.path, 4096)
                if (img !== undefined && img !== null && String(img).indexOf("QImage(") >= 0)
                    layer.image = img
                else fail()
                return
            }
            layer.req = fr.frameReq + layer.clipRef + 1
            ed.mediaEngine.requestFrame(layer.req, layer.c.path,
                                        Math.min(Math.max(0, (layer.c.tout || 0) - 0.1), layer.localTime),
                                        Math.round(fr.width * dpr), Math.round(fr.height * dpr), false)
        }
        Connections {
            target: ed.mediaEngine
            function onFrameReady(requestId, image) {
                if (requestId !== layer.req || !layer.c || !layer.c.isVideo) return
                if (image !== undefined && image !== null && String(image).indexOf("QImage(") >= 0)
                    layer.image = image
                else fail()
            }
        }
        Component.onCompleted: load()
        onLocalTimeChanged: if (!layer.c || !layer.c.isVideo) load()
        Connections {
            target: fr
            function onRenderVersionChanged() { layer.image = undefined; load() }
        }

        Item {
            x: layer.cropRect.x; y: layer.cropRect.y
            width: Math.max(1, layer.cropRect.width); height: Math.max(1, layer.cropRect.height)
            clip: true
            Item {
                x: layer.shownRect.x - layer.cropRect.x
                y: layer.shownRect.y - layer.cropRect.y
                width: Math.max(1, layer.shownRect.width); height: Math.max(1, layer.shownRect.height)
                transform: Scale {
                    xScale: layer.c && layer.c.flipH === true ? -1 : 1
                    yScale: layer.c && layer.c.flipV === true ? -1 : 1
                    origin.x: width / 2; origin.y: height / 2
                }
                ImageDisplayItem {
                    anchors.fill: parent
                    rotation: layer.c ? (layer.c.rotation || 0) : 0
                    fillBox: true; contentW: width; contentH: height
                    property var img: layer.image
                    onImgChanged: if (img !== undefined && img !== null && String(img).indexOf("QImage(") >= 0) image = img
                    Component.onCompleted: if (img !== undefined && img !== null && String(img).indexOf("QImage(") >= 0) image = img
                }
            }
        }
    }

    Rectangle { id: bgRect; anchors.fill: parent }

    // 每个可见片段一个独立 delegate；显式把 fr.overlays[layerIndex] 传给 LayerItem，
    // 避免内联组件直接读 modelData 时拿不到正确片段下标。
    Repeater {
        id: layerRepeater
        model: fr.overlays.length
        delegate: Item {
            required property int index
            readonly property int layerIndex: index
            property alias ready: layerItem.ready
            LayerItem { id: layerItem; clipRef: fr.overlays[parent.layerIndex] }
        }
    }

    Repeater {
        id: textsRepeater
        z: 1000000000
        model: ed.texts.length
        function sync(playhead) {
            for (let i = 0; i < count; ++i) {
                const item = itemAt(i)
                if (item) item.shown = playhead >= item.td.start - 0.0005 && playhead < item.td.start + item.td.dur - 0.0005
            }
        }
        EditorTextLayer {
            required property int index
            readonly property var td: ed.texts[index] || null
            property bool shown: false
            visible: shown && td !== null
            t: td
            canvasW: fr.width
            canvasH: fr.height
            exportH: fr.height
        }
    }
}
