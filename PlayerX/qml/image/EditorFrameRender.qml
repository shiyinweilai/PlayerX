// EditorFrameRender.qml — 把成片画面的某一刻渲染成图片（「导出当前画面为图片」用）
//
// 按导出尺寸搭一个离屏画面：背景色 + 当前片段的画面（等比适配后应用片段的缩放、位置、
// 旋转、翻转、裁剪）+ 这一刻显示的文字。排版与预览区、视频导出完全一致，所以导出的图片
// 就是成片在这一刻的样子。
//
// 裁剪的做法与预览区相同：画面本身不变，在它上面盖四块背景色的遮罩，盖住裁剪框之外的部分。
//
// 放在窗口可见范围之外，只在导出时使用。
import QtQuick
import PlayerX.ImageTools 1.0
import "ImageEd.js" as Ed

Item {
    id: fr

    clip: true
    readonly property real dpr: Math.max(1, Screen.devicePixelRatio)
    // 取视频帧用的请求号：从一个较大的数开始，避免和预览区的请求号撞上
    property int frameReq: 1000000
    property var pendingDone: null
    // 这一刻显示的片段（主轨道上没有片段时为 null）
    property var currentClip: null
    // 这一刻显示的画中画片段（主轨道之外的片段，在 ed.clips 里的序号，按加入时间线的先后排列），
    // 以及它们各自要显示的画面（图片 = 解码好的原图，视频 = 取到的帧，还没有时为 undefined）
    property var overlays: []
    property var overlayPics: []
    // 还需要取画面的上层视频片段（在 overlays 里的序号），依次处理
    property var frameQueue: []
    // 当前这次取帧是为了谁：-1 = 主轨道片段，否则为 overlays 里的序号
    property int frameWant: -1
    property real exportPlayhead: 0

    // 把播放位置 playhead 处的画面渲染成图片，保存到下载文件夹；结束后调用 done(ok, path)。
    // overlays 为这一刻显示的画中画片段（在 ed.clips 里的序号，按加入时间线的先后排列）
    function setup(c, playhead, ovs, done) {
        pendingDone = done
        currentClip = c
        overlays = ovs || []
        exportPlayhead = playhead
        bgRect.color = ed.exportBg === "white" ? "#ffffff" : "#000000"
        textsRepeater.sync(playhead)
        // 上层轨道里的图片片段直接有画面；视频片段要先取帧，按顺序一个一个取
        const pics = [], queue = []
        for (let i = 0; i < overlays.length; ++i) {
            const o = ed.clips[overlays[i]]
            if (!o.isVideo) {
                let img
                for (let s = 0; s < ImageBridge.slotCount; ++s)
                    if (ImageBridge.filePath(s) === o.path) { img = ImageBridge.image(s); break }
                pics.push(img)
            } else {
                pics.push(undefined)
                queue.push(i)
            }
        }
        overlayPics = pics
        frameQueue = queue
        if (!c) { nextFrame(); return }
        if (!c.isVideo) {
            // 图片：直接用分析通道里解码好的原始画面
            let img
            for (let s = 0; s < ImageBridge.slotCount; ++s)
                if (ImageBridge.filePath(s) === c.path) { img = ImageBridge.image(s); break }
            if (img === undefined) { pendingDone = null; done(false, ""); return }
            pic.sourceImage = img
            nextFrame()
            return
        }
        // 视频：按导出尺寸（乘以屏幕像素比，保证清晰）取一帧
        const local = playhead - ed.clipStart(ed.clipIndexAt(playhead))
        fr.frameReq++
        frameWant = -1
        ed.mediaEngine.requestFrame(fr.frameReq, c.path,
                                    Math.min(c.tout - 0.1, c.tin + local * (c.speed || 1)),
                                    Math.round(fr.width * dpr), Math.round(fr.height * dpr), false)
    }
    // 依次取上层轨道视频片段在当前时刻的画面；都取完后抓取整幅画面
    function nextFrame() {
        if (frameQueue.length === 0) { finish(); return }
        const k = frameQueue[0]
        frameQueue = frameQueue.slice(1)
        const o = ed.clips[overlays[k]]
        const local = exportPlayhead - ed.clipStart(overlays[k])
        fr.frameReq++
        frameWant = k
        ed.mediaEngine.requestFrame(fr.frameReq, o.path,
                                    Math.min(o.tout - 0.1, o.tin + local * (o.speed || 1)),
                                    Math.round(fr.width * dpr), Math.round(fr.height * dpr), false)
    }

    function finish() {
        const done = pendingDone
        pendingDone = null
        if (!done) return
        // 等排版完成后抓取。抓取结果按屏幕像素比放大，这里按比例缩小，得到导出尺寸的图片
        Qt.callLater(function() {
            grabToImage(function(r) {
                const path = Fs.downloadsDir() + "/PlayerX_frame_"
                             + Qt.formatDateTime(new Date(), "yyyyMMdd_HHmmss") + ".png"
                const ok = r.saveToFile(Fs.toFileUrls([path])[0])
                done(ok, ok ? path : "")
            }, Qt.size(fr.width / dpr, fr.height / dpr))
        })
    }

    Connections {
        target: ed.mediaEngine
        function onFrameReady(requestId, image) {
            if (requestId !== fr.frameReq || fr.pendingDone === null) return
            if (fr.frameWant < 0) {
                pic.sourceImage = image
            } else if (!image.isNull()) {
                const pics = fr.overlayPics.slice()
                pics[fr.frameWant] = image
                fr.overlayPics = pics
            }
            fr.nextFrame()
        }
    }

    Rectangle { id: bgRect; anchors.fill: parent }

    // 片段画面在画面上的位置与大小（等比适配、居中；未旋转时的尺寸）
    readonly property rect fitRect: {
        const c = currentClip
        if (!c || !(c.width > 0) || !(c.height > 0)) return Qt.rect(0, 0, width, height)
        const f = Ed.fitSize(c.width, c.height, width, height)
        return Qt.rect((width - f.w) / 2, (height - f.h) / 2, f.w, f.h)
    }
    // 片段画面：与预览区相同，大小由方框几何决定（fillBox 模式不看 imgScale），
    // 缩放、位置直接算进 x / y / width / height；旋转、翻转用 QML 变换作用于整个方框。
    // 所有片段按加入时间线的先后统一叠放：主轨画面的 z 也用它的加入顺序 seq
    Item {
        id: pic
        visible: fr.currentClip !== null
        z: fr.currentClip ? ed.seqOf(fr.currentClip) : 0
        // 拿到画面时才赋值，不赋空值
        property var sourceImage: undefined
        onSourceImageChanged: if (sourceImage !== undefined) picDisplay.image = sourceImage
        Component.onCompleted: if (sourceImage !== undefined) picDisplay.image = sourceImage
        readonly property real sx: fr.currentClip ? ed.scaleXOf(fr.currentClip) : 1
        readonly property real sy: fr.currentClip ? ed.scaleYOf(fr.currentClip) : 1
        x: fr.fitRect.x + (fr.fitRect.width - width) / 2
           + (fr.currentClip ? fr.currentClip.posX * fr.width : 0)

        y: fr.fitRect.y + (fr.fitRect.height - height) / 2
           + (fr.currentClip ? fr.currentClip.posY * fr.height : 0)

        width: Math.max(1, fr.fitRect.width * sx); height: Math.max(1, fr.fitRect.height * sy)
        transform: Scale {
            xScale: fr.currentClip && fr.currentClip.flipH === true ? -1 : 1
            yScale: fr.currentClip && fr.currentClip.flipV === true ? -1 : 1
            origin.x: pic.width / 2; origin.y: pic.height / 2
        }
        ImageDisplayItem {
            id: picDisplay
            anchors.fill: parent
            rotation: fr.currentClip ? fr.currentClip.rotation : 0
            fillBox: true; contentW: width; contentH: height
        }
    }

    // 画面经缩放、位移后的大小（未旋转时的尺寸；位置偏移已包含在 pic 的 x / y 里）
    readonly property real shownW: pic.width
    readonly property real shownH: pic.height
    // 画面在离屏画面上的位置与大小（旋转 90° / 270° 时宽高互换）
    readonly property rect shownRect: {
        const cx = pic.x + pic.width / 2
        const cy = pic.y + pic.height / 2
        const rot = fr.currentClip ? (((Math.round(fr.currentClip.rotation) % 360) + 360) % 360) : 0
        const w = (rot === 90 || rot === 270) ? shownH : shownW
        const h = (rot === 90 || rot === 270) ? shownW : shownH
        return Qt.rect(cx - w / 2, cy - h / 2, w, h)
    }
    readonly property rect cropRect: {
        const r = shownRect
        const k = fr.currentClip ? Ed.cropOnScreen(fr.currentClip) : ({ cropL: 0, cropT: 0, cropR: 0, cropB: 0 })
        return Qt.rect(r.x + r.width * k.cropL, r.y + r.height * k.cropT,
                       r.width * (1 - k.cropL - k.cropR), r.height * (1 - k.cropT - k.cropB))
    }
    // 裁剪框之外的四块遮罩（背景色）：z 与主轨画面相同（按加入顺序排序），
    // 不会盖住排序在它下层的片段
    Repeater {
        model: fr.currentClip && Ed.isCropped(fr.currentClip) ? 4 : 0
        Rectangle {
            required property int index
            z: fr.currentClip ? ed.seqOf(fr.currentClip) : 0
            readonly property rect r: fr.shownRect
            readonly property rect k: fr.cropRect
            color: bgRect.color
            // 0 = 上方，1 = 下方：横跨整个画面宽度；2 = 左侧，3 = 右侧：从裁剪框的边到画面的边
            x: index === 3 ? k.x + k.width : r.x
            y: index === 0 ? r.y : (index === 1 ? k.y + k.height : k.y)
            width: (index === 0 || index === 1) ? r.width : (index === 2 ? k.x - r.x : r.x + r.width - k.x - k.width)
            height: index === 0 ? k.y - r.y : (index === 1 ? r.y + r.height - k.y - k.height : k.height)
            visible: width > 0 && height > 0
        }
    }

    // 这一刻显示的一个画中画片段（主轨道之外的片段）的画面。铺满画布、只在裁剪矩形内绘制，
    // 裁掉的部分完全透明，主轨道与其它图层自然透出来
    component OverlayPic: Item {
        id: opic
        required property int index        // 在 fr.overlays 里的序号
        readonly property var oc: ed.clips[fr.overlays[index]] || null
        readonly property var img: fr.overlayPics[index]
        visible: oc !== null && img !== undefined
        // 后加入时间线的片段盖在先加入的上面（与导出的叠放顺序一致）；轨道的上下不参与
        z: oc ? ed.seqOf(oc) : 0
        x: 0; y: 0
        width: fr.width; height: fr.height
        clip: true
        readonly property rect fitR: {
            const c = oc
            if (!c || !(c.width > 0) || !(c.height > 0)) return Qt.rect(0, 0, fr.width, fr.height)
            const f = Ed.fitSize(c.width, c.height, fr.width, fr.height)
            return Qt.rect((fr.width - f.w) / 2, (fr.height - f.h) / 2, f.w, f.h)
        }
        readonly property real sx: oc ? ed.scaleXOf(oc) : 1
        readonly property real sy: oc ? ed.scaleYOf(oc) : 1
        readonly property rect shownRect: {
            const rot = oc ? (((Math.round(oc.rotation || 0) % 360) + 360) % 360) : 0
            const bw = (rot === 90 || rot === 270 ? fitR.height : fitR.width)
            const bh = (rot === 90 || rot === 270 ? fitR.width : fitR.height)
            const w = bw * sx, h = bh * sy
            const cx = fitR.x + fitR.width / 2 + (oc ? oc.posX * fr.width : 0)
            const cy = fitR.y + fitR.height / 2 + (oc ? oc.posY * fr.height : 0)
            return Qt.rect(cx - w / 2, cy - h / 2, w, h)
        }
        readonly property rect cropRect: {
            const k = oc ? Ed.cropOnScreen(oc) : ({ cropL: 0, cropT: 0, cropR: 0, cropB: 0 })
            return Qt.rect(shownRect.x + shownRect.width * k.cropL, shownRect.y + shownRect.height * k.cropT,
                           shownRect.width * (1 - k.cropL - k.cropR), shownRect.height * (1 - k.cropT - k.cropB))
        }
        Item {
            x: opic.cropRect.x; y: opic.cropRect.y
            width: Math.max(1, opic.cropRect.width); height: Math.max(1, opic.cropRect.height)
            clip: true
            Item {
                x: opic.shownRect.x - opic.cropRect.x
                y: opic.shownRect.y - opic.cropRect.y
                width: Math.max(1, opic.shownRect.width); height: Math.max(1, opic.shownRect.height)
                transform: Scale {
                    xScale: opic.oc && opic.oc.flipH === true ? -1 : 1
                    yScale: opic.oc && opic.oc.flipV === true ? -1 : 1
                    origin.x: width / 2; origin.y: height / 2
                }
                ImageDisplayItem {
                    anchors.fill: parent
                    rotation: opic.oc ? opic.oc.rotation : 0
                    fillBox: true; contentW: width; contentH: height
                    property var img: opic.img
                    onImgChanged: if (img !== undefined) image = img
                    Component.onCompleted: if (img !== undefined) image = img
                }
            }
        }
    }
    // 画中画片段（主轨道之外的片段）：与主轨道画面按加入时间线的先后统一叠放，后加入的在上层
    Repeater {
        model: fr.overlays.length
        OverlayPic { required property int index }
    }

    // 这一刻显示的文字（始终画在所有片段之上：片段的 z 是加入顺序 seq）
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
