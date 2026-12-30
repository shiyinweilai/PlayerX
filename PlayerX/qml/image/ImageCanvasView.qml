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
//   · 工具栏          → 并入剪辑工作区底部的时间线工具栏（按当前视图切换上下文）：
//                        「添加图片」「撤销 / 重做（⌘Z / ⇧⌘Z）」「删除」（Delete）
//                        「排布」对齐 / 叠放顺序 / 吸附（⌘] / ⌘[ 上下移层）/ 重置布局、
//                        「填充」组合图空白处的填充色（默认透明，可选任意颜色）；
//   · Esc             → 取消选中；
//   · 滚轮 / 双指捏合 → 以指针为锚点缩放选中图层（与时间线预览行为一致）；
//   · 顶部「导出」     → 空间视图下直接导出组合图（⌘S 仍可导出）。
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
import "ImageEd.js" as Ed

Item {
    id: canvasView
    clip: true

    property var slotImageFunc: null
    // 剪辑工作区根（ImageEditorView）。时间线上的视频片段在画布里显示为视频图层：
    // 每个视频片段一个图层，显示播放位置处的画面，可拖动、缩放（见 ImageCanvasVideoLayer）
    property var editor: null
    // 视频取帧用的底层接口（由 editor.mediaEngine 提供）
    readonly property var mediaEngine: editor ? editor.mediaEngine : null
    readonly property var videoClips: {
        if (!editor) return []
        const out = []
        const clips = editor.clips
        for (let i = 0; i < clips.length; ++i)
            if (clips[i] && clips[i].isVideo && clips[i].width > 0 && clips[i].height > 0) out.push(i)
        return out
    }
    // 当前选中的视频图层（对应时间线片段的序号；-1 表示没有）
    property int selectedVideo: -1
    function selectVideo(layerItem) {
        selectedVideo = editor ? editor.clips.indexOf(layerItem.clip) : -1
        // 取消图片图层的选中，避免两边同时出现选中框
        if (selectedVideo >= 0) clearSelection()
        // 同步选中时间线上的片段：右侧属性面板显示它的参数（与时间线里点选一致）
        if (editor && selectedVideo >= 0) {
            editor.clickClip(selectedVideo, 0)
            editor.selectedText = -1
        }
    }
    // 取消视频图层选中（点到画布空白处时调用）
    function clearVideoSelection() { selectedVideo = -1 }

    // ── 宫格排布：把画布上的图片与视频一起按等大的格子排好 ──
    // 行 × 列：如 "1x2"、"2x2"、"3x3"。按「从左到右、从上到下」依次放入格子，
    // 每个素材在格子里等比放大到刚好放下（不超出格子），整体居中。可撤销。
    // 图片写入画布图层的几何；视频换算成片段的 scale / posX / posY（与拖动、缩放同一套参数）
    readonly property var gridPresets: [
        { key: "1x2", label: "1×2" }, { key: "2x2", label: "2×2" }, { key: "2x3", label: "2×3" },
        { key: "3x3", label: "3×3" }, { key: "1x3", label: "1×3" }, { key: "3x2", label: "3×2" }
    ]
    // 素材按「加入的先后」排列：图片按图层顺序，视频按时间线上的顺序；视频排在图片之后
    function _gridItems() {
        const items = []
        for (let i = 0; i < layerCount; ++i) {
            const g = ImageCanvas.layerAt(i)
            if (!g || !Object.keys(g).length || g.visible === false) continue
            const sw = Number(g.srcW) > 0 ? Number(g.srcW) : Number(g.contentW)
            const sh = Number(g.srcH) > 0 ? Number(g.srcH) : Number(g.contentH)
            items.push({ kind: "image", index: i, srcW: Math.max(1, sw), srcH: Math.max(1, sh) })
        }
        for (let k = 0; k < videoLayerRepeater.count; ++k) {
            const it = videoLayerRepeater.itemAt(k)
            if (!it || !it.clip) continue
            items.push({ kind: "video", index: it.clipIndex, srcW: it.srcW, srcH: it.srcH })
        }
        return items
    }
    // 执行宫格排布。rows × cols；gap 为格子间距（画布像素）
    function applyGrid(rows, cols, gap) {
        const items = _gridItems()
        if (items.length === 0) return
        const n = items.length
        // 素材多于格子时自动增加行，保证每个素材都有位置
        if (n > rows * cols) rows = Math.ceil(n / cols)
        gap = gap === undefined ? 8 : gap
        // 每个格子的尺寸：把画布（留出边距与间距）按行列等分。
        // 每个素材在自己的格子里独立等比放到最大、居中（不共用比例：
        // 共用比例会被最难放下的那个素材压小，让其它素材远小于格子）
        const margin = 0.96
        const cellW = (width * margin - (cols - 1) * gap) / cols
        const cellH = (height * margin - (rows - 1) * gap) / rows
        const totalW = cols * cellW + (cols - 1) * gap, totalH = rows * cellH + (rows - 1) * gap
        const originX = (width - totalW) / 2, originY = (height - totalH) / 2
        // 视频：等比适配到画布后的尺寸（与 ImageCanvasVideoLayer 的 fitW / fitH 用同一个公式）
        const availW = Math.max(1, width - 24), availH = Math.max(1, height - 24)
        const layers = []
        for (let i = 0; i < layerCount; ++i) layers.push(ImageCanvas.layerAt(i))
        const edits = []   // 视频的修改（批量写回，整体算一步撤销）
        for (let i = 0; i < n; ++i) {
            const it = items[i]
            const c = i % cols, r = Math.floor(i / cols)
            // 素材在自己的格子里等比放到最大并居中
            const k = Math.min(cellW / it.srcW, cellH / it.srcH)
            const w = it.srcW * k, h = it.srcH * k
            const x = originX + c * (cellW + gap) + (cellW - w) / 2
            const y = originY + r * (cellH + gap) + (cellH - h) / 2
            if (it.kind === "image") {
                const g = Object.assign({}, layers[it.index])
                g.x = x; g.y = y; g.w = w; g.h = h
                g.contentW = w; g.contentH = h; g.contentOX = 0; g.contentOY = 0
                layers[it.index] = g
            } else {
                // scale = 目标尺寸 / 适配画布后的尺寸；posX / posY = 画面中心相对画布中心的偏移比例
                const fw = it.srcW * Math.min(availW / it.srcW, availH / it.srcH)
                const fh = it.srcH * Math.min(availW / it.srcW, availH / it.srcH)
                const scale = Math.min(w / fw, h / fh)
                edits.push({ index: it.index, patch: {
                    scale: scale,
                    posX: (x + w / 2 - width / 2) / width,
                    posY: (y + h / 2 - height / 2) / height } })
            }
        }
        _beginStep("宫格排布")
        ImageCanvas.layers = layers
        if (editor) {
            const before = editor._snap()
            for (let e = 0; e < edits.length; ++e) editor._setClip(edits[e].index, edits[e].patch)
            editor._commit(before)
        }
        _endStep()
        clearGuides()
    }
    // 当前选中的是视频图层时返回它的片段序号，否则 -1
    function _selectedVideoClip() {
        if (selectedVideo < 0 || !editor) return -1
        return videoClips.indexOf(selectedVideo) >= 0 ? selectedVideo : -1
    }
    // 对齐视频到画布：alignment 为 left|hcenter|right|top|vcenter|bottom
    function _alignVideo(clipIndex, alignment) {
        const it = videoLayerRepeater.itemAt(videoClips.indexOf(clipIndex))
        if (!it || !it.clip || !editor) return
        const before = editor._snap()
        // 画面中心 = 画布中心 + posX × 画布宽（见 ImageCanvasVideoLayer 的 x 绑定），据此反推
        const patch = {}
        if (alignment === "left")       patch.posX = -(width - it.width) / 2 / width
        else if (alignment === "right") patch.posX = (width - it.width) / 2 / width
        else if (alignment === "hcenter") patch.posX = 0
        else if (alignment === "top")    patch.posY = -(height - it.height) / 2 / height
        else if (alignment === "bottom") patch.posY = (height - it.height) / 2 / height
        else if (alignment === "vcenter") patch.posY = 0
        editor._setClip(clipIndex, patch)
        editor._commit(before)
    }
    // 画布坐标 (x, y) 处最上面的视频图层；没有时返回 null。
    // 注意返回的是图层对象（不是序号），调用处用 !== null 判断
    function _videoAtPoint(x, y) {
        const items = videoLayerRepeater.count
        for (let i = items - 1; i >= 0; --i) {
            const it = videoLayerRepeater.itemAt(i)
            if (!it || !it.visible || !it.clip) continue
            // 图层的显示位置包含拖动中的偏移
            const px = it.x + it.dragDx, py = it.y + it.dragDy
            if (x >= px && x <= px + it.width && y >= py && y <= py + it.height) return it
        }
        return null
    }
    // 视频图层的拖动、缩放写回片段参数（与时间线预览、导出共用），并记入时间线的撤销历史
    function beginVideoStep() { return editor ? editor._snap() : null }
    function endVideoStep(before) { if (editor && before) editor._commit(before) }
    function setVideoPos(clip, x, y) {
        if (!editor) return
        const i = editor.clips.indexOf(clip)
        if (i >= 0) editor._setClip(i, { posX: x, posY: y })
    }
    function zoomVideo(clip, k) {
        if (!editor) return
        const i = editor.clips.indexOf(clip)
        if (i >= 0) editor._setClip(i, { scale: Ed.clamp((clip.scale || 1) * k, 0.1, 8) })
    }
    function setVideoScale(clip, s) {
        if (!editor) return
        const i = editor.clips.indexOf(clip)
        if (i >= 0) editor._setClip(i, { scale: Ed.clamp(s, 0.1, 8) })
    }
    // 视频图层的层级：在图片图层之上、指针交互层之下。
    // 交互层（层级 50）固定铺满画布、统一处理图片与视频的点选、拖动；
    // 视频图层不能放在交互层之上，否则要么挡住交互层、要么需要再铺一块区域而拦截图片的点击
    //（曾因此出现图片点不了、视频拖不动）。
    // 图片图层的层级 = 叠放顺序 + 2，这里取「比最大叠放顺序大、又小于 50」的值；
    // 叠放顺序特别大时退回到紧贴交互层之下
    readonly property real videoLayerZ: Math.min(49, _maxImageZ() + 3)
    function _maxImageZ() {
        const ls = ImageCanvas.layers
        let m = 0
        for (let i = 0; i < ls.length; ++i) {
            const z = ls[i] && ls[i].z !== undefined ? Number(ls[i].z) : i
            if (z > m) m = z
        }
        return m
    }
    property string renderMode: "standard"
    property bool infoVisible: true
    property int labelMode: 0
    property string exportFormat: "png"
    // 组合图空白处的填充：false = 透明（alpha，默认）；true = 使用 fillColor。
    // 只在导出时生效，画布预览仍显示棋盘格。
    property bool fillEnabled: false
    property color fillColor: "#ffffff"

    // ── 撤销 / 重做 ──
    // 与常用剪辑软件一致，采用「快照」方式：每一步操作开始前记下全部图层的摆放、
    // 已打开的文件和选中项，操作结束后确有变化才记入撤销栈。
    //   · 记入历史：移动、缩放 / 裁剪、滚轮缩放、放大 / 缩小 / 重置、旋转、翻转、
    //               对齐、重置布局、添加图片；
    //   · 不记入：选中 / 取消选中、吸附开关、填充色（属于设置，不是对内容的修改）。
    // 每条记录：{ layers: 图层数据, files: 已打开的文件路径, sel: 选中索引,
    //            label: 操作名, t: 记录时刻 }
    property var _undo: []
    property var _redo: []
    // 进行中的一步操作「开始前」的状态；null 表示当前没有进行中的操作
    property var _pending: null
    property string _pendingLabel: ""
    property int _pendingMergeMs: 0
    // 正在按历史恢复文件列表（关闭 / 重新加载图片）期间，不响应文件桥接层的变更通知
    property bool _restoring: false
    // 刚被关闭的通道序号（删除图片时即被移除的图层序号），-1 表示没有
    property int _closedSlot: -1
    readonly property bool canUndo: _undo.length > 0
    readonly property bool canRedo: _redo.length > 0
    readonly property string _undoKey: Qt.platform.os === "osx" ? "⌘Z" : "Ctrl+Z"
    readonly property string _redoKey: Qt.platform.os === "osx" ? "⇧⌘Z" : "Ctrl+Y"
    readonly property string _saveKey: Qt.platform.os === "osx" ? "⌘S" : "Ctrl+S"
    // 快捷键是否生效：画布所在视图正在显示，且焦点不在文字输入框（如自定义颜色）里，
    // 输入框里的撤销由输入框自己处理
    readonly property bool _shortcutsOn: {
        const f = Window.activeFocusItem
        const typing = !!f && typeof f.cursorPosition === "number"
        return imageView.visible && !typing && ImageBridge.slotCount > 0
    }
    // 当前是否可以删除：选中了一张图片，且没有正在进行的操作
    readonly property bool _deleteOn: selected >= 0 && selected < layerCount
                                      && !_pending && ImageBridge.slotCount > 0

    // 请求添加图片。画布自己不持有文件选择框，由外层（图片视图）打开。
    signal addImagesRequested()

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
            case "undo":
                // 左端带箭头的横线，接一段顺时针绕到左下方的圆弧（退回上一步）
                line(4.2, 5.2, 10, 5.2)
                ctx.beginPath(); ctx.moveTo(7.2, 2.4); ctx.lineTo(4.2, 5.2); ctx.lineTo(7.2, 8.0); ctx.stroke()
                ctx.beginPath(); ctx.arc(10, 11.2, 6, -Math.PI / 2, 160 * Math.PI / 180, false); ctx.stroke()
                break
            case "redo":
                // 撤销的镜像：箭头在右端，圆弧逆时针绕到右下方
                line(10, 5.2, 15.8, 5.2)
                ctx.beginPath(); ctx.moveTo(12.8, 2.4); ctx.lineTo(15.8, 5.2); ctx.lineTo(12.8, 8.0); ctx.stroke()
                ctx.beginPath(); ctx.arc(10, 11.2, 6, -Math.PI / 2, 20 * Math.PI / 180, true); ctx.stroke()
                break
            case "addImage":
                // 图片框 + 中间的加号
                ctx.beginPath(); ctx.rect(3.5, 4.5, 13, 11); ctx.stroke()
                line(10, 7.8, 10, 12.2)
                line(7.8, 10, 12.2, 10)
                break
            case "trash":
                // 垃圾桶：盖子 + 提手 + 桶身
                line(4, 6.2, 16, 6.2)
                line(8.2, 6.2, 8.2, 3.8); line(8.2, 3.8, 11.8, 3.8); line(11.8, 3.8, 11.8, 6.2)
                ctx.beginPath()
                ctx.moveTo(5.6, 6.2); ctx.lineTo(6.4, 16.4); ctx.lineTo(13.6, 16.4); ctx.lineTo(14.4, 6.2)
                ctx.stroke()
                line(8.6, 9, 8.9, 13.8); line(11.4, 9, 11.1, 13.8)
                break
            case "orderFront":
                // 置顶：上面的方框 + 下面的两条横线
                ctx.beginPath(); ctx.rect(6.5, 3.5, 7, 5.5); ctx.stroke()
                line(4, 13, 16, 13); line(4, 16.5, 16, 16.5)
                break
            case "orderBack":
                line(4, 3.5, 16, 3.5); line(4, 7, 16, 7)
                ctx.beginPath(); ctx.rect(6.5, 11, 7, 5.5); ctx.stroke()
                break
            case "orderForward":
                // 上移一层：方框上方的向上箭头
                ctx.beginPath(); ctx.rect(4, 10, 12, 6.5); ctx.stroke()
                line(10, 3.2, 10, 7.6)
                ctx.beginPath(); ctx.moveTo(7.4, 5.4); ctx.lineTo(10, 3.2); ctx.lineTo(12.6, 5.4); ctx.stroke()
                break
            case "orderBackward":
                ctx.beginPath(); ctx.rect(4, 3.5, 12, 6.5); ctx.stroke()
                line(10, 12.4, 10, 16.8)
                ctx.beginPath(); ctx.moveTo(7.4, 14.6); ctx.lineTo(10, 16.8); ctx.lineTo(12.6, 14.6); ctx.stroke()
                break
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
        // 通道已关闭（如刚被删除）时返回空图片，而不是 undefined
        if (!ImageBridge.hasFile(slot)) return ImageBridge.image(slot)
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
        layerCount = n
        selected = 0
        selectedSlotChanged(0)
        selectedIndexChanged(0)
        clearGuides()
    }

    // （原先这里为左侧窄工具栏预留画布左侧留白；工具栏并入时间线后不再需要，
    // 对齐、吸附的画布参考线从画布左缘算起。）
    function _railInset() { return 0 }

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

    // ── 撤销 / 重做 ──
    // 当前图层数据的拷贝（普通数组，之后界面的变化不会影响它）
    function _snapshotLayers() {
        const ls = []
        const n = ImageCanvas.layers.length
        for (let i = 0; i < n; ++i) ls.push(ImageCanvas.layerAt(i))
        return ls
    }
    // 当前已打开的文件路径（与通道顺序一致）
    function _openPaths() {
        const ps = []
        const n = ImageBridge.slotCount
        for (let i = 0; i < n; ++i) ps.push(ImageBridge.filePath(i))
        return ps
    }
    function _sameList(a, b) {
        return JSON.stringify(a) === JSON.stringify(b)
    }
    // full 是否以 prefix 开头
    function _startsWith(full, prefix) {
        if (prefix.length > full.length) return false
        for (let i = 0; i < prefix.length; ++i) if (full[i] !== prefix[i]) return false
        return true
    }
    // 记录一步操作「开始前」的状态。同一时刻只记最外层的一步，嵌套调用被忽略。
    // files：这一步之前的文件列表；只在文件已经变化之后才补记时需要传入
    //        （添加图片时通道先加载完成、再建图层）。
    // mergeMs：大于 0 时，若与上一步同名且间隔小于该时长，则并入上一步
    //          （如连续滚动滚轮），撤销时一次回到这一串操作之前。
    function _beginStep(label, files, mergeMs) {
        if (_pending) return
        _pending = { layers: _snapshotLayers(), files: files || _openPaths(), sel: selected }
        _pendingLabel = label
        _pendingMergeMs = mergeMs || 0
    }
    // 一步操作结束：确有变化才记入撤销栈，并清空重做栈（有新操作后不能再重做）
    function _endStep() {
        if (!_pending) return
        const before = _pending, label = _pendingLabel, mergeMs = _pendingMergeMs
        _pending = null
        const same = _sameList(before.layers, _snapshotLayers())
                   && _sameList(before.files, _openPaths())
        if (same) return
        const now = Date.now()
        if (mergeMs > 0 && _undo.length > 0) {
            const last = _undo[_undo.length - 1]
            if (last.label === label && now - last.t < mergeMs) {
                // 并入上一步：上一步记录的「之前状态」已经覆盖本次，只需刷新时间
                const merged = _undo.slice(0)
                merged[merged.length - 1] = Object.assign({}, last, { t: now })
                _undo = merged
                return
            }
        }
        const stack = _undo.slice(0)
        stack.push({ layers: before.layers, files: before.files, sel: before.sel,
                     label: label, t: now })
        // 历史最多保留 50 步，超出的最早步骤被丢弃
        if (stack.length > 50) stack.shift()
        _undo = stack
        _redo = []
    }
    function _clearHistory() {
        _undo = []
        _redo = []
        _pending = null
    }

    // ── 删除图片 ──
    // 删除所选图片：把它从已打开的图片中移除，其余图片保持原位；可以撤销
    function _deleteSelected() {
        if (!_deleteOn) return
        _beginStep("删除图片")
        // 关闭对应的图片通道。图层的移除与选中项的调整在 onSlotCountChanged 里完成
        ImageBridge.closeSlot(selected)
        _endStep()
    }
    // 移除第 at 个图层（删除图片后调用）：其余图层的摆放不变，只把序号顺次前移
    function _removeLayerAt(at) {
        const keep = []
        for (let i = 0; i < layerCount; ++i) {
            if (i === at) continue
            const g = ImageCanvas.layerAt(i)
            if (!g || !Object.keys(g).length) continue
            g.slot = keep.length      // 图层序号即图片通道序号
            keep.push(g)
        }
        ImageCanvas.layers = keep
        layerCount = keep.length
        _closedSlot = -1
        clearGuides()
        // 被删除通道之后的图片都前移了一位：让各图层按新的通道顺序重新取图
        imageVer++
        // 选中项：删的是所选图层下方的图层则序号前移一位；删的正是所选图层时，
        // 改选原来位置上的那张（没有则选最后一张）
        if (selected > at) selectLayer(selected - 1)
        else if (selected === at) {
            if (keep.length > 0) selectLayer(Math.min(at, keep.length - 1))
            else clearSelection()
        }
    }
    function _undoStep() {
        if (_pending || _undo.length === 0) return
        const step = _undo[_undo.length - 1]
        // 撤销后，栈顶那一步不再与之后的同类操作合并（中间隔着一次撤销）
        let stack = _undo.slice(0, -1)
        if (stack.length > 0)
            stack[stack.length - 1] = Object.assign({}, stack[stack.length - 1], { t: 0 })
        _undo = stack
        _redo = _redo.concat([{ layers: _snapshotLayers(), files: _openPaths(),
                                sel: selected, label: step.label, t: 0 }])
        _restore(step)
    }
    function _redoStep() {
        if (_pending || _redo.length === 0) return
        const step = _redo[_redo.length - 1]
        _redo = _redo.slice(0, -1)
        _undo = _undo.concat([{ layers: _snapshotLayers(), files: _openPaths(),
                                sel: selected, label: step.label, t: 0 }])
        _restore(step)
    }
    // 两个列表第一个不相同的位置；一个是另一个的开头时，返回较短那个的长度
    function _firstDiff(a, b) {
        const n = Math.min(a.length, b.length)
        for (let i = 0; i < n; ++i) if (a[i] !== b[i]) return i
        return n
    }
    // 恢复到某个历史状态：让已打开的文件与快照一致，并恢复图层数据与选中项。
    // 文件只会沿「添加 / 删除」变化，所以这里只做最小改动：缺的补上、多的关掉，
    // 其余图片原地不动（不重新打开整组图片，摆放与选中项才能原样恢复）。
    function _restore(st) {
        _restoring = true
        try {
            const cur = _openPaths(), want = st.files
            // 需要关闭的通道：closeAt 只关这一个，closeFrom 关闭从它到末尾的全部；
            // -1 表示不需要关闭。关闭放在恢复图层之后执行，这样多出来的图层不会
            // 在移除前再去取一次已经关闭的图片。
            let closeAt = -1, closeFrom = -1
            if (!_sameList(cur, want)) {
                const k = _firstDiff(cur, want)
                if (want.length === cur.length + 1
                        && _sameList(want.slice(0, k).concat(want.slice(k + 1)), cur)) {
                    // 快照比当前多一张（撤销删除、重做添加一张）：把它插回原来的位置
                    ImageBridge.insertFile(k, want[k])
                } else if (want.length > cur.length && _startsWith(want, cur)) {
                    // 末尾缺了多张（重做一次加入多张）：按顺序补到末尾
                    ImageBridge.addFiles(want.slice(cur.length))
                } else if (cur.length === want.length + 1
                           && _sameList(cur.slice(0, k).concat(cur.slice(k + 1)), want)) {
                    // 当前比快照多一张（删除、撤销添加一张）：稍后关闭这一个
                    closeAt = k
                } else if (cur.length > want.length && _startsWith(cur, want)) {
                    // 末尾多了多张（撤销一次加入多张）：稍后关闭多出来的部分
                    closeFrom = want.length
                } else {
                    // 其余情况（正常操作不会出现）：重新打开整组图片
                    ImageBridge.openFiles(want)
                }
            }
            // 个别文件未能加载时（如文件已被删除），只恢复实际存在的图层
            const count = Math.max(0, Math.min(st.layers.length, ImageBridge.slotCount))
            const layers = st.layers.slice(0, count)
            ImageCanvas.layers = layers
            layerCount = layers.length
            clearGuides()
            if (layers.length <= 0) clearSelection()
            else selectLayer(st.sel >= 0 && st.sel < layers.length ? st.sel : layers.length - 1)
            // 关闭后，其后的通道会前移一位：让各图层按新的通道顺序重新取图
            if (closeFrom >= 0) {
                // 从后往前关，关闭时不会影响前面的通道编号
                for (let i = cur.length - 1; i >= closeFrom; --i) ImageBridge.closeSlot(i)
                imageVer++
            } else if (closeAt >= 0) {
                ImageBridge.closeSlot(closeAt)
                imageVer++
            }
        } finally {
            _restoring = false
        }
    }

    // 把新追加的通道建立为图层（由 onSlotCountChanged 调用）。已有图层保持不动；
    // 新图层沿用现有图层的显示比例（同分辨率的图片摆在一起大小一致），放在现有
    // 内容的右侧，右侧放不下则放下方，再放不下则居中并略微错开。完成后撤销栈里
    // 多出一步「添加图片」，撤销它即可把这些新加的图片移出列表。
    function _appendLayers() {
        const from = layerCount
        const n = ImageBridge.slotCount
        if (n <= from) return
        // 通道此时已加载完成，所以这一步「之前」的文件列表只含原有的那些
        _beginStep("添加图片", _openPaths().slice(0, from))
        ImageCanvas.canvasWidth = width
        ImageCanvas.canvasHeight = height
        // 现有内容的包围盒，以及它们统一的显示比例（原图像素 → 画布尺寸）
        let box = null
        let scale = 0
        let zTop = -1
        for (let i = 0; i < from; ++i) {
            const g = ImageCanvas.layerAt(i)
            if (!g || !Object.keys(g).length) continue
            zTop = Math.max(zTop, g.z !== undefined ? Number(g.z) : i)
            // 图层框始终正置，直接就是它的占位范围
            const gx = Number(g.x) || 0, gy = Number(g.y) || 0
            const gw = Number(g.w) || 1, gh = Number(g.h) || 1
            box = box ? { x0: Math.min(box.x0, gx), y0: Math.min(box.y0, gy),
                          x1: Math.max(box.x1, gx + gw), y1: Math.max(box.y1, gy + gh) }
                      : { x0: gx, y0: gy, x1: gx + gw, y1: gy + gh }
            if (!(scale > 0) && Number(g.srcW) > 0 && Number(g.initW) > 0)
                scale = Number(g.initW) / Number(g.srcW)
        }
        const inset = _railInset()
        const availW = Math.max(1, width - inset), availH = Math.max(1, height)
        const fits = (px, py, w, h) =>
            px >= inset - 1 && py >= -1 && px + w <= width + 1 && py + h <= height + 1
        const added = []
        for (let s = from; s < n; ++s) {
            const info = ImageBridge.imageInfo(s) || {}
            const srcW = Math.max(1, Number(info.width) || 1)
            const srcH = Math.max(1, Number(info.height) || 1)
            // 没有可参考的比例时（画布上还没有图层）按视口大小自适应，不放大
            let k = scale > 0 ? scale : Math.min(1, availW * 0.6 / srcW, availH * 0.6 / srcH)
            // 按该比例放不进画布时再缩小
            k = Math.min(k, availW * 0.9 / srcW, availH * 0.9 / srcH)
            const w = Math.max(1, srcW * k), h = Math.max(1, srcH * k)
            let x, y
            if (box && fits(box.x1, box.y0, w, h)) { x = box.x1; y = box.y0 }        // 右侧
            else if (box && fits(box.x0, box.y1, w, h)) { x = box.x0; y = box.y1 }   // 下方
            else {
                // 都放不下：居中摆放，一次加入多张时依次略微错开
                const off = 28 * added.length
                x = inset + (availW - w) / 2 + off
                y = (availH - h) / 2 + off
            }
            added.push({ slot: s, x: x, y: y, w: w, h: h,
                         rotation: 0, flipH: false, flipV: false, visible: true,
                         srcW: srcW, srcH: srcH, initW: w, initH: h,
                         contentW: w, contentH: h, contentOX: 0, contentOY: 0,
                         z: zTop + 1 + added.length })
            box = box ? { x0: Math.min(box.x0, x), y0: Math.min(box.y0, y),
                          x1: Math.max(box.x1, x + w), y1: Math.max(box.y1, y + h) }
                      : { x0: x, y0: y, x1: x + w, y1: y + h }
        }
        ImageCanvas.layers = _snapshotLayers().concat(added)
        layerCount = n
        _endStep()
        clearGuides()
        // 选中新加入的第一张，方便立刻调整
        selectLayer(from)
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
            // 叠放顺序：数值大的在上面。没有记录时按图层序号
            readonly property int zOrder: d.z !== undefined ? Number(d.z) : index
            x: lx; y: ly; width: lw; height: lh
            visible: d.visible !== false
            z: layerItem.zOrder + 2

            // 裁剪容器：图层框就是「裁剪窗口」，始终正置（不旋转），所以选中框、
            // 手柄、对齐与吸附都直接以它为准。里面再放一层「图片内容」，旋转与
            // 翻转只作用于图片本身（绕图片中心），不影响裁剪窗口。
            Item {
                anchors.fill: parent
                clip: true
                Item {
                    id: contentItem
                    // 图片中心 = 裁剪框中心 + 偏移（contentOX/OY）。裁剪时偏移反向
                    // 补偿框中心的位移，因此拖边框时图片在画布上的绝对位置恒定，
                    // 只有裁剪窗口在动（这才是裁剪，不是整体缩放）。
                    // 内容尺寸只依赖 contentVersion（缩放/重置/换图时递增），不依赖
                    // revision：拖动与裁剪只改框，绝不重取图、重缩放原图。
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
                    x: layerItem.width / 2 + (Number(co.x) || 0) - width / 2
                    y: layerItem.height / 2 + (Number(co.y) || 0) - height / 2
                    width: cs.w || layerItem.lw
                    height: cs.h || layerItem.lh
                    rotation: Number(layerItem.d.rotation) || 0
                    transform: Scale {
                        xScale: layerItem.d.flipH === true ? -1 : 1
                        yScale: layerItem.d.flipV === true ? -1 : 1
                        origin.x: contentItem.width / 2
                        origin.y: contentItem.height / 2
                    }
                    ImageDisplayItem {
                        id: disp
                        anchors.fill: parent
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

    // ── 视频图层（时间线上的视频片段）──
    // 图片图层与图片通道一一对应，视频不占图片通道，所以单独用一组图层显示：
    // 每个视频片段一个图层，显示播放位置处的画面，可拖动、缩放、点选（见 ImageCanvasVideoLayer）。
    // 层级在图片图层之上、指针交互层之下：指针交互层只处理图片图层的点选 / 拖动 / 空白取消选中
    Repeater {
        id: videoLayerRepeater
        model: canvasView.videoClips.length
        ImageCanvasVideoLayer {
            required property int index
            readonly property int clipIndex: canvasView.videoClips[index]
            // 层级直接设在图层上（设在 Repeater 上的 z 不会作用到它生成的子项）
            z: canvasView.videoLayerZ
            canvas: canvasView
            clip: canvasView.editor ? canvasView.editor.clips[clipIndex] || null : null
            playhead: canvasView.editor ? canvasView.editor.playhead : 0
            ordinal: index
            selected: canvasView.selectedVideo === clipIndex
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
        // 光标：拖动中抓手；悬停在任意图层（图片或视频）上开手；空白处箭头
        cursorShape: pressed ? Qt.ClosedHandCursor
                            : ((moveArea._hoverLayer >= 0 || moveArea._hoverVideo) ? Qt.OpenHandCursor : Qt.ArrowCursor)
        preventStealing: true
        // 只要画布上有图层（图片或视频）就始终启用：这块区域同时负责拖动、点选与取消选中。
        // 不能依赖 selected —— 否则一旦取消选中它就失效，再点图层也选不回来。
        enabled: layerCount > 0 || canvasView.videoClips.length > 0

        // 鼠标当前悬停的图层索引（仅用于光标形状）。视频图层在图片之上：悬停在视频上也算
        readonly property int _hoverLayer: enabled && containsMouse
            ? canvasView._layerAtPoint(mouseX, mouseY) : -1
        property bool _hoverVideo: enabled && containsMouse
            ? !!(canvasView._videoAtPoint(mouseX, mouseY)) : false

        // 按下时的锚点（全部为画布坐标）
        property real sx: 0; property real sy: 0
        property real ox: 0; property real oy: 0
        // 本次按住是否真的拖动过：只有拖动过，松手时才执行吸附。
        // 这样「单击选中」不会把图层悄悄挪到附近的引导线上。
        property bool dragged: false
        // 这次按住拖动的视频图层（按在视频上时）；null 表示这次按的是图片或空白
        property var videoDrag: null
        property var videoBefore: null

        // 按下 / 移动 / 松开的实际逻辑抽成函数，handler 只转发。
        // 这样验证脚本可以直接调用同一份逻辑（合成鼠标事件在这台机器上送不进应用）
        function pressAt(x, y) {
            // 视频图层在图片图层之上：先看是否按在视频上
            const vid = canvasView._videoAtPoint(x, y)
            if (vid !== null) {
                canvasView.selectVideo(vid)
                moveArea.videoDrag = vid
                moveArea.sx = x; moveArea.sy = y
                moveArea.dragged = false
                vid.dragDx = 0; vid.dragDy = 0
                vid._dragging = true
                moveArea.videoBefore = canvasView.beginVideoStep()
                clearGuides()
                return
            }
            const hit = _pressAt(x, y)
            if (hit < 0) return
            // 按在图层上即开始记录；若最终没有拖动，结束时不会有变化、不记入历史
            _beginStep("移动")
            moveArea.sx = x; moveArea.sy = y
            moveArea.dragged = false
            clearGuides()
        }
        function moveTo(x, y) {
            // 拖动视频：只更新显示偏移，画面直接跟随鼠标（鼠标区域固定不动，坐标即画布坐标）
            if (moveArea.videoDrag !== null) {
                moveArea.videoDrag.dragDx = x - moveArea.sx
                moveArea.videoDrag.dragDy = y - moveArea.sy
                return
            }
            if (!sel) return
            if (!moveArea.dragged) {
                // 位移超过 1px 才算拖动，过滤单击时的手部抖动
                if (Math.abs(x - moveArea.sx) + Math.abs(y - moveArea.sy) <= 1) return
                moveArea.dragged = true
            }
            _updateDrag(x, y)
        }
        function releaseAt() {
            // 松开视频：把位置写回片段参数（原位置 + 位移），靠近画布中心时吸附，并提交撤销记录
            if (moveArea.videoDrag !== null) {
                _releaseVideoDrag()
                return
            }
            if (moveArea.dragged) _finishDrag()
            clearGuides()
            _endStep()
        }
        onPressed: (m) => pressAt(m.x, m.y)
        onPositionChanged: (m) => { if (pressed) moveTo(m.x, m.y) }
        onReleased: releaseAt()
        onCanceled: {
            if (moveArea.videoDrag !== null) {
                moveArea.videoDrag.dragDx = 0; moveArea.videoDrag.dragDy = 0
                moveArea.videoDrag._dragging = false
                moveArea.videoDrag = null
                moveArea.videoBefore = null
                return
            }
            clearGuides(); _endStep()
        }
        // 松开视频图层时的收尾
        function _releaseVideoDrag() {
            const vl = moveArea.videoDrag
            if (vl && vl.clip) {
                const w = Math.max(1, canvasView.width), h = Math.max(1, canvasView.height)
                let x = (Number(vl.clip.posX) || 0) + vl.dragDx / w
                let y = (Number(vl.clip.posY) || 0) + vl.dragDy / h
                // 靠近画布中心时吸附（只在松手时做一次，拖动中不吸附）
                if (Math.abs(x) < 0.01) x = 0
                if (Math.abs(y) < 0.01) y = 0
                vl.dragDx = 0; vl.dragDy = 0
                vl._dragging = false
                canvasView.setVideoPos(vl.clip, Ed.clamp(x, -2, 2), Ed.clamp(y, -2, 2))
                canvasView.endVideoStep(moveArea.videoBefore)
            }
            moveArea.videoDrag = null
            moveArea.videoBefore = null
        }
        // 滚轮缩放选中图层（此区域铺满画布，滚轮事件在此处理）。
        // 与空间视图其他布局一致：累积 ±120 才缩放一次（factor 1.1），
        // 避免触控板一次轻扫触发多档缩放、灵敏度太高的问题。
        // macOS 触控板的双指捏合由系统转为带 angleDelta 的滚轮事件，
        // 同样走这条累积路径，与鼠标滚轮行为一致。
        property real _wheelAccum: 0
        onWheel: (w) => {
            // 选中的是视频图层：缩放视频（写回片段参数，可撤销）
            if (canvasView.selectedVideo >= 0 && canvasView.videoClips.indexOf(canvasView.selectedVideo) >= 0) {
                const vc = canvasView.editor ? canvasView.editor.clips[canvasView.selectedVideo] : null
                if (vc) {
                    _wheelAccum += w.angleDelta.y
                    var vdir = 0
                    if (_wheelAccum >= 120)      { vdir = 1;  _wheelAccum -= 120 }
                    else if (_wheelAccum <= -120) { vdir = -1; _wheelAccum += 120 }
                    if (vdir !== 0) {
                        const vb = canvasView.beginVideoStep()
                        canvasView.zoomVideo(vc, vdir > 0 ? 1.1 : 1 / 1.1)
                        canvasView.endVideoStep(vb)
                    }
                    w.accepted = true
                    return
                }
            }
            if (selected < 0) { w.accepted = false; return }
            _wheelAccum += w.angleDelta.y
            var dir = 0
            if (_wheelAccum >= 120)      { dir = 1;  _wheelAccum -= 120 }
            else if (_wheelAccum <= -120) { dir = -1; _wheelAccum += 120 }
            if (dir === 0) { w.accepted = true; return }
            const f = dir > 0 ? 1.1 : 1 / 1.1
            // 连续滚动并入同一步，撤销时一次回到这一串滚动之前的状态
            _beginStep("滚轮缩放", undefined, 600)
            ImageCanvas.scaleLayer(selected, f)
            _endStep()
            w.accepted = true
        }
    }

    // 双指捏合缩放选中图层（以捏合中心为锚）。scale 是手势内累计比例，
    // 换算成相邻事件的增量后缩放，实时跟随手指；整段手势记为一步撤销。
    PinchHandler {
        target: null
        property real lastScale: 1.0
        onActiveChanged: lastScale = 1.0
        onScaleChanged: {
            if (canvasView.selected < 0) return
            var delta = scale / lastScale
            if (delta > 0.999 && delta < 1.001) return
            lastScale = scale
            _beginStep("捏合缩放", undefined, 800)
            ImageCanvas.scaleLayer(canvasView.selected, delta)
            _endStep()
        }
    }

    // 命中检测：返回画布坐标 (cx, cy) 处最上层的可见图层索引，没有则返回 -1。
    // 图层框始终正置（旋转只作用于框内的图片），直接按框判断即可。
    // 从最上层往最下层找，第一个命中的就是视觉上最上层的。
    function _layerAtPoint(cx, cy) {
        const order = _zOrder()
        for (let k = order.length - 1; k >= 0; --k) {
            const i = order[k]
            const m = ImageCanvas.layerAt(i)
            if (!m || m.visible === false) continue
            const x = Number(m.x) || 0, y = Number(m.y) || 0
            const w = Number(m.w) || 1, h = Number(m.h) || 1
            if (cx >= x && cx <= x + w && cy >= y && cy <= y + h) return i
        }
        return -1
    }

    // ── 叠放顺序 ──
    // 每个图层带一个层次值 z（数值大的在上面），调整顺序只改它，不动图片顺序。
    // 第 i 层的层次值；没有记录时等于图层序号
    function _zOf(i) {
        const m = ImageCanvas.layerAt(i)
        return m && m.z !== undefined ? Number(m.z) : i
    }
    // 按从下到上的顺序排列的图层索引
    function _zOrder() {
        const idx = []
        for (let i = 0; i < layerCount; ++i) idx.push(i)
        idx.sort(function (a, b) { return _zOf(a) - _zOf(b) || a - b })
        return idx
    }
    // 所有图层里最大 / 最小的层次值
    function _zMax() {
        let v = -Infinity
        for (let i = 0; i < layerCount; ++i) v = Math.max(v, _zOf(i))
        return v
    }
    function _zMin() {
        let v = Infinity
        for (let i = 0; i < layerCount; ++i) v = Math.min(v, _zOf(i))
        return v
    }
    // 所选图片在「从下到上」顺序中的位置（0 = 最底层）；未选中返回 -1
    function _orderPos() {
        // 读取层次值前先依赖一次版本号，这样层次变化后按钮的可用状态会随之刷新
        const r = ImageCanvas.revision
        void r
        if (selected < 0) return -1
        return _zOrder().indexOf(selected)
    }
    // op：front 置顶 / forward 上移一层 / backward 下移一层 / back 置底
    function _canOrder(op) {
        const pos = _orderPos()
        if (pos < 0) return false
        if (op === "front" || op === "forward") return pos < layerCount - 1
        return pos > 0
    }
    function _orderStep(op) {
        if (!_canOrder(op)) return
        const labels = { front: "置顶", forward: "上移一层", backward: "下移一层", back: "置底" }
        _beginStep(labels[op])
        if (op === "forward" || op === "backward") {
            // 与紧邻的一层互换层次值
            const order = _zOrder(), pos = order.indexOf(selected)
            const other = order[op === "forward" ? pos + 1 : pos - 1]
            const a = _zOf(selected), b = _zOf(other)
            ImageCanvas.setLayer(selected, { z: b })
            ImageCanvas.setLayer(other, { z: a })
        } else if (op === "front") {
            ImageCanvas.setLayer(selected, { z: _zMax() + 1 })
        } else {
            ImageCanvas.setLayer(selected, { z: _zMin() - 1 })
        }
        _endStep()
    }

    // 按下处理（画布坐标）：点在图层上 → 选中它并记录拖拽锚点，返回图层索引；
    // 点在空白处 → 取消选中，返回 -1。
    // 按下即选中，因此「点一下未选中的图层并直接拖动」可以在同一次按住内完成。
    function _pressAt(cx, cy) {
        const hit = _layerAtPoint(cx, cy)
        if (hit < 0) { clearSelection(); clearVideoSelection(); return -1 }
        if (hit !== selected) selectLayer(hit)
        clearVideoSelection()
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
                onPressed: (m) => { sx = m.x; sy = m.y; canvasView._beginStep("缩放 / 裁剪") }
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
                onReleased: { clearGuides(); canvasView._endStep() }
                onCanceled: canvasView._endStep()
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

    // 面板展开状态（由时间线工具栏上的「排布」「填充」按钮控制，
    // 面板本体挂在本视图内，弹出位置用 mapFromItem 从工具栏按钮换算）
    property bool _layoutMenuOpen: false
    // 填充面板的展开状态；与排布面板互斥，同一时间只展开一个
    property bool _fillMenuOpen: false
    // 打开填充面板并收起排布面板
    function _toggleFillMenu() {
        _fillMenuOpen = !_fillMenuOpen
        if (_fillMenuOpen) _layoutMenuOpen = false
    }
    // 弹出面板的锚点：画布视图自己没有按钮了，触发按钮在时间线工具栏
    // （ImageEditorTimeline 的 tlToolbar）上。editor（ImageEditorView 的 id）
    // 通过 timelinePanel alias 暴露按钮引用，把面板左上角贴到按钮正下方。
    function _menuAnchor(btn, menuWidth, menuHeight) {
        if (!btn) return { x: 8, y: 8 }
        const p = canvasView.mapFromItem(btn, 0, btn.height + 6)
        // 右缘越界时向左收回
        let x = p.x
        if (x + menuWidth > canvasView.width - 8) x = Math.max(8, canvasView.width - menuWidth - 8)
        // 下方放不下时整体上移，保证整个面板在画布内
        let y = Math.max(8, p.y)
        if (menuHeight !== undefined && y + menuHeight > canvasView.height - 8)
            y = Math.max(8, canvasView.height - menuHeight - 8)
        return { x: x, y: y }
    }
    function _layoutMenuAnchor() {
        return _menuAnchor(editor && editor.timelinePanel ? editor.timelinePanel.btnLayout : null, 220, 330)
    }
    function _fillMenuAnchor() {
        return _menuAnchor(editor && editor.timelinePanel ? editor.timelinePanel.btnFill : null, 200)
    }


    // 排布面板：从时间线工具栏的「排布」按钮下方弹出；点击面板外或按 Esc 关闭
    Popup {
        id: layoutMenu
        x: canvasView._layoutMenuAnchor().x
        y: canvasView._layoutMenuAnchor().y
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
                        // 选中图片或视频都可以对齐
                        enabled: canvasView.selected >= 0 || canvasView._selectedVideoClip() >= 0
                        icon: modelData.g; caption: modelData.t
                        onClicked: {
                            const vc = canvasView._selectedVideoClip()
                            if (vc >= 0) { canvasView._alignVideo(vc, modelData.a); return }
                            if (canvasView.selected < 0) return
                            canvasView._beginStep("对齐")
                            ImageCanvas.alignLayer(canvasView.selected, modelData.a, "canvas")
                            canvasView._endStep()
                        }
                    }
                }
            }
            // 宫格排布：把画布上的图片和视频一起按等大的格子排好，快速组合
            Text { Layout.leftMargin: 2; Layout.topMargin: 2
                text: "宫格排布"; color: "#8a8f98"; font.pixelSize: 10 }
            GridLayout {
                Layout.alignment: Qt.AlignHCenter
                columns: 3; columnSpacing: 4; rowSpacing: 4
                Repeater {
                    model: canvasView.gridPresets
                    delegate: Rectangle {
                        id: gridCell
                        required property var modelData
                        readonly property int rows: Number(modelData.key.split("x")[0])
                        readonly property int cols: Number(modelData.key.split("x")[1])
                        Layout.preferredWidth: 60; Layout.preferredHeight: 44
                        radius: 4
                        color: gridMa.containsMouse ? "#2a2e36" : "transparent"
                        border.color: gridMa.containsMouse ? "#5b8def" : "#3a3a44"
                        // 宫格示意图：按行列画小方块
                        Grid {
                            anchors.centerIn: parent
                            columns: gridCell.cols
                            spacing: 2
                            Repeater {
                                model: gridCell.rows * gridCell.cols
                                Rectangle { width: gridCell.cols > 2 ? 10 : 14; height: gridCell.rows > 2 ? 8 : 12
                                    radius: 1; color: "#8a8f98" }
                            }
                        }
                        Text {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 2
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: gridCell.modelData.label; color: "#c8c8d2"; font.pixelSize: 10
                        }
                        MouseArea {
                            id: gridMa; anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                canvasView.applyGrid(gridCell.rows, gridCell.cols, 8)
                                canvasView._layoutMenuOpen = false
                            }
                        }
                    }
                }
            }
            Text { Layout.leftMargin: 2; Layout.topMargin: 2
                text: "叠放顺序"; color: "#8a8f98"; font.pixelSize: 10 }
            // 图片之间有重叠时，决定所选图片盖在其他图片上面还是垫在下面
            GridLayout {
                Layout.alignment: Qt.AlignHCenter
                columns: 4; columnSpacing: 4; rowSpacing: 2
                Repeater {
                    model: [
                        { t: "置顶", g: "orderFront", op: "front" },
                        { t: "上移一层", g: "orderForward", op: "forward" },
                        { t: "下移一层", g: "orderBackward", op: "backward" },
                        { t: "置底", g: "orderBack", op: "back" }
                    ]
                    delegate: AlignCell {
                        required property var modelData
                        enabled: canvasView.selected >= 0 && canvasView._canOrder(modelData.op)
                        icon: modelData.g; caption: modelData.t
                        onClicked: canvasView._orderStep(modelData.op)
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
                    onClicked: {
                        canvasView._beginStep("重置布局")
                        initialize()
                        // 视频图层恢复默认：居中、原始缩放
                        if (canvasView.editor) {
                            const eb = canvasView.editor._snap()
                            for (let k = 0; k < canvasView.videoClips.length; ++k)
                                canvasView.editor._setClip(canvasView.videoClips[k], { posX: 0, posY: 0, scale: 1 })
                            canvasView.editor._commit(eb)
                        }
                        canvasView._endStep()
                        canvasView._layoutMenuOpen = false
                    } }
            }
        }
    }

    // 填充面板：从时间线工具栏的「填充」按钮下方弹出；点击面板外或按 Esc 关闭
    Popup {
        id: fillMenu
        x: canvasView._fillMenuAnchor().x
        y: canvasView._fillMenuAnchor().y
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
        function onSlotCountChanged() {
            const n = ImageBridge.slotCount
            if (_restoring) return
            if (n <= 0) {
                // 没有图片了：图层与撤销历史一并清空
                layerCount = 0
                clearSelection()
                _clearHistory()
                return
            }
            // 删除图片：移除对应的图层，其余图片保持原位
            if (n < layerCount) {
                _removeLayerAt(_closedSlot >= 0 && _closedSlot < layerCount
                               ? _closedSlot : layerCount - 1)
                return
            }
            // 追加图片（「添加图片」按钮 / 拖入）：已有图片及其摆放保持不动，
            // 只为新增的通道建立图层
            if (n > layerCount && layerCount > 0) { _appendLayers(); return }
            // 其余情况（新打开一组图片）相当于换了一份新内容：重新排布并清空历史
            _clearHistory()
            initialize()
        }
        // 打开新文件（含替换当前 slot）也要重排：图层几何必须与新图片尺寸匹配，
        // 否则新图沿用旧布局，选中框/手柄位置错乱。
        // 新追加的通道（序号不小于现有图层数）除外：它们由 onSlotCountChanged 统一建图层。
        function onFileOpened(s) {
            imageVer++
            if (_restoring) return
            if (s < layerCount) { _clearHistory(); initialize() }
        }
        // 记录刚关闭的通道序号（删除图片时即被移除的图层序号）
        function onFileClosed(s)       { imageVer++; if (!_restoring) _closedSlot = s }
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
    // ── 撤销 / 重做快捷键 ──
    // macOS 为 ⌘Z / ⇧⌘Z，其余平台为 Ctrl+Z / Ctrl+Y（另兼容 Ctrl+Shift+Z）。
    Shortcut {
        sequences: [StandardKey.Undo]
        enabled: canvasView._shortcutsOn
        onActivated: _undoStep()
    }
    Shortcut {
        sequences: [StandardKey.Redo, "Ctrl+Shift+Z"]
        enabled: canvasView._shortcutsOn
        onActivated: _redoStep()
    }
    // 删除所选图片：Delete 键（Mac 键盘上的退格键）
    Shortcut {
        sequences: ["Delete", "Backspace"]
        enabled: canvasView._deleteOn
        onActivated: _deleteSelected()
    }
    // 叠放顺序：⌘] / ⌘[（与常见修图、演示软件一致），没有修饰键的 [ ] 另有用途
    Shortcut {
        sequence: "Ctrl+]"
        enabled: canvasView._shortcutsOn && canvasView._canOrder("forward")
        onActivated: _orderStep("forward")
    }
    Shortcut {
        sequence: "Ctrl+["
        enabled: canvasView._shortcutsOn && canvasView._canOrder("backward")
        onActivated: _orderStep("backward")
    }
    // Esc 取消选中。有面板展开时留给面板自己处理（关闭面板），避免按键归属不明
    Shortcut {
        sequence: "Escape"
        enabled: canvasView._shortcutsOn && canvasView.selected >= 0
                  && !canvasView._layoutMenuOpen && !canvasView._fillMenuOpen
        onActivated: clearSelection()
    }
    // 导出：⌘S / Ctrl+S
    Shortcut {
        sequences: [StandardKey.Save]
        enabled: canvasView._shortcutsOn
        onActivated: _export()
    }
    Component.onCompleted: { _syncInset(); initialize() }
}
