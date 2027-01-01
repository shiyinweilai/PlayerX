// ImageEditorTimeline.qml — 时间线面板：工具栏、刻度、片段、播放位置
//
// 交互（与常见剪辑软件一致）：
//   · 点击刻度或片段所在那一行的空白处、按住拖动 → 移动播放位置；点空白处同时取消选中
//   · 片段下方的空白处（含没有文字的文字轨道）：单击移动播放位置；按住拖动框选片段，
//     选区是从按下处到指针处的矩形（与截图框选一致），只选中与矩形相交的片段
//   · 点击片段 → 选中（按住 Ctrl / Shift 多选），暂停播放，播放位置对齐到片段的左端，
//     预览同步切换到这个片段；按住片段左右拖动 → 调整顺序，其余片段自动让位，
//     靠近片段边界或播放位置时吸附，松开后播放位置跟随被移动的片段
//   · 按住片段上下拖动可以换轨道：向上拖 → 放到主轨道上方的层，向下拖 → 放到主轨道下方的层，
//     拖回主轨道一行则放回主轨道。主轨道之外的片段是画中画，有自己的起点、可以与其它片段重叠，
//     都显示在主轨道画面上面，彼此按加入时间线的先后叠放（后加入的在上面）；
//     轨道在主轨道上方还是下方只决定片段在时间线里的位置
//   · 拖片段两端 → 裁剪：视频裁掉开头或结尾，图片调整显示时长；后面的片段自动跟上
//   · 把素材库里的素材拖进来 → 拖到主轨道一行：按插入位置的提示线加入时间线；
//     拖到主轨道上方或下方：放到对应的一层，拖到所有层的上面 / 下面则新建一层。
//     这个位置上已经有片段时自动改放到新的一层，让它们各自占一层
//   · 工具栏右侧调整时间线缩放；按住 Ctrl 滚动滚轮也可以缩放
//
// 工具栏与空间视图共用：预览区切到空间视图且布局为画布时，左侧片段工具
// 整组换成画布图层工具（添加图片 / 撤销重做 / 删除 / 排布 / 填充），
// 右侧时间线缩放组隐藏——两个视图只有时间与空间的差异，按钮也合用一套。
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX.ImageTools 1.0
import "ImageEd.js" as Ed

Item {
    id: tl

    readonly property real originX: 18       // 时间线内容左侧的留白
    readonly property real rulerH: 26        // 刻度高度
    readonly property real trackH: 58        // 主轨道片段的高度
    readonly property real textTrackH: 26
    readonly property real laneGap: 9       // 轨道之间的间距
    readonly property real topGap: 26       // 主轨道上方留出的空间：素材或片段拖到这里会新建最上面一层
    // 主轨道之外的轨道（画中画）：上方第 1 层紧贴主轨道上方，数字越大越靠上；
    // 下方第 1 层（track = -1）紧贴主轨道下方，数字越大越靠下。
    // 各层上的片段都显示在主轨道画面上面，彼此按加入时间线的先后叠放（后加入的在上面），
    // 轨道在主轨道上方还是下方不决定叠放顺序。
    // 把素材拖到最上面一行之上会新建最上面一层，拖到文字轨道或更下方会新建最下面一层。上下各最多 maxLanes 层
    readonly property int maxLanes: 6
    // 落点标记：不在时间线上
    readonly property int dropNone: -99
    // 显示用的层数：拖动过程中如果指向新的一层，这一层也先显示出来（其余各层相应让位）
    readonly property int lanes: Math.max(ed.laneCount,
                                          moving && (moving.track || 0) > 0 ? moving.track : 0,
                                          dropLane > ed.laneCount ? dropLane : 0)
    readonly property int belowLanes: Math.max(ed.belowCount,
                                               moving && (moving.track || 0) < 0 ? -(moving.track || 0) : 0,
                                               dropLane < 0 && dropLane !== dropNone && -dropLane > ed.belowCount
                                                   ? -dropLane : 0)
    readonly property real laneCount: lanes + belowLanes
    // 每一层的高度：正常与主轨道相同；层数多、面板放不下时逐层压扁，保证都在面板内
    readonly property real laneH: laneCount > 0
        ? Math.max(30, Math.min(trackH + laneGap,
                                (flick.height - rulerH - topGap - trackH - laneGap - textTrackH - 10 - 28) / laneCount))
        : trackH + laneGap
    // 主轨道的位置：上方的各层在它上面，下方的各层和文字轨道在它下面
    readonly property real trackY: rulerH + topGap + lanes * laneH
    readonly property real belowY: trackY + trackH + laneGap
    readonly property real textTrackY: belowY + belowLanes * laneH
    // 第 k 层轨道的纵坐标（k 大于 0 是上方的层，小于 0 是下方的层），以及层内片段的高度
    function laneY(k) { return k > 0 ? rulerH + topGap + (lanes - k) * laneH : belowY + (-k - 1) * laneH }
    readonly property real laneClipH: laneH - laneGap
    // 拖动悬浮时片段的纵坐标：片段中心对准指针，但整个片段限制在时间线可视区内
    function floatY(py, h) {
        const top = flick.contentY + 2
        const bottom = flick.contentY + flick.height - h - 2
        return Ed.clamp(py - h / 2, top, Math.max(top, bottom))
    }
    // 面板高度跟随轨道数调整：放不下所有轨道时加高，轨道变少后收缩，
    // 避免下方大片空黑；即使只有主轨道，也保持能显示约两行轨道（预留拖放画中画的空间）
    function fitHeight() {
        const rows = Math.max(lanes + 1 + belowLanes, 1)
        const need = flick.y + rulerH + topGap + rows * (trackH + laneGap) + textTrackH + 10 + 20 + 6
        const limit = Math.min(460, Math.max(150, ed.height - 330))
        ed.timelineHeight = Ed.clamp(need, 150, limit)
    }
    onLaneCountChanged: fitHeight()
    // 纵坐标（相对时间线面板）落在哪条轨道，返回片段将放在的轨道：dropNone = 不在时间线上（工具栏上），
    // 0 = 主轨道，大于 0 = 主轨道上方第几层，小于 0 = 主轨道下方第几层。
    // 落在所有层的上面（主轨道上方的留白里）是最上面新建的一层；落在下方的层、文字轨道或更下面，
    // 是下方的某一层或最下面新建的一层
    function dropLaneAt(y) {
        const cy = y - flick.y
        if (cy < 0 || cy > flick.height) return dropNone
        // 主轨道一行（上下各放宽 4 像素）
        if (cy >= trackY - 4 && cy <= trackY + trackH + 4) return 0
        if (cy < trackY) {
            if (cy < rulerH + topGap - 4) return Math.min(maxLanes, ed.laneCount + 1)
            const k = Math.floor((trackY - cy) / laneH) + 1
            return Ed.clamp(k, 1, Math.max(1, lanes))
        }
        const by = cy - belowY
        if (by < belowLanes * laneH)
            return -Ed.clamp(Math.floor(by / laneH) + 1, 1, Math.max(1, belowLanes))
        return -Math.min(maxLanes, ed.belowCount + 1)
    }
    // 正在拖动的文字片段 { index, start }
    property var textMoving: null
    // 正在拖动排序的片段 { index, t, target, snapT, track }。track 为它拖动后所在的轨道：
    // 0 = 主轨道（按 target 插到其它片段之间），不为 0 = 主轨道之外的第几层（起点为 t）
    property var moving: null
    // 片段拖动中、指针停在边缘自动滚动时，用它按新的滚动位置重算落点（拖动结束置空）
    property var clipDragRefresh: null
    // 从素材库拖入时的落点：insertT 为落点时间（秒），dropLane 为片段将放在的轨道
    //（dropNone = 不在时间线上，0 = 主轨道，大于 0 / 小于 0 = 上方 / 下方第几层）
    property real insertT: -1
    property int dropLane: -99
    // 拖动时指向的主轨道之外的轨道（0 表示不在）：拖动片段时看 moving.track，拖入素材时看 dropLane
    readonly property int dragLane: moving ? (moving.track || 0) : (dropLane === dropNone ? 0 : dropLane)

    // ── 空间视图（画布布局）的合并工具 ──
    // 时间线与画布共用这块工具栏：时间线视图显示片段工具，空间视图的画布布局
    // 显示图层工具（两个视图只有「时间」和「空间」的差异，不再各摆一套按钮）。
    // cv 为 null 表示当前不是画布布局（按钮组整体隐藏）。
    readonly property var cv: ed.analysisView && ed.host
                              && ed.host.layoutMode === "canvas" ? ed.host.canvasItem : null
    // 排布 / 填充按钮的引用：画布的弹出面板要把面板锚到按钮正下方（跨文件
    // id 不可见，用 alias 暴露给 ImageCanvasView._menuAnchor）
    property alias btnLayout: btnLayout
    property alias btnFill: btnFill

    // 时间线内容覆盖的时间范围（至少铺满可视区域）
    function contentDuration() {
        return Math.max(ed.totalDuration() + 240 / ed.pxPerSec, (flick.width - originX - 40) / ed.pxPerSec)
    }
    // 刻度间隔（秒）：保证相邻刻度至少 72 像素
    function tickStep() {
        const steps = [0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        for (let i = 0; i < steps.length; ++i)
            if (steps[i] * ed.pxPerSec >= 72) return steps[i]
        return 1200
    }
    function tickText(t, step) {
        const m = Math.floor(t / 60)
        const s = t - m * 60
        return m + ":" + (step < 1 ? s.toFixed(1) : String(Math.round(s))).padStart(step < 1 ? 4 : 2, "0")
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
    // 拼图宫格选项：rows 为行数、cols 为列数，label 为显示文字（行 × 列）
    readonly property var collageOptions: [
        { rows: 1, cols: 2, label: "1×2" }, { rows: 1, cols: 3, label: "1×3" }, { rows: 1, cols: 4, label: "1×4" },
        { rows: 2, cols: 2, label: "2×2" }, { rows: 2, cols: 3, label: "2×3" }, { rows: 3, cols: 3, label: "3×3" }
    ]
    // 面板坐标（相对工作区）是否落在时间线内
    function containsEd(x, y) {
        const p = ed.mapFromItem(tl, 0, 0)
        return x >= p.x && x <= p.x + tl.width && y >= p.y && y <= p.y + tl.height
    }
    // 播放位置对应的横坐标（内容坐标）
    function playheadX() { return originX + ed.playhead * ed.pxPerSec }
    // 让播放位置保持在可视范围内（播放中、跳转、缩放后）
    function ensureVisible() {
        const x = playheadX()
        if (x < flick.contentX + 60) flick.contentX = Math.max(0, x - 60)
        else if (x > flick.contentX + flick.width - 90)
            flick.contentX = x - flick.width + 90
    }
    // 按住播放头竖线拖动时更新播放位置（x 为指针在 content 里的横坐标）；
    // 指针靠近可视区左右边缘时让时间线自动滚动，继续拖动就能越过当前可视范围
    function scrubPlayhead(x) {
        ed.playhead = Ed.clamp((x - tl.originX) / ed.pxPerSec, 0, ed.totalDuration())
        const vx = x - flick.contentX
        if (vx < 36) flick.contentX = Math.max(0, flick.contentX - (36 - vx) * 0.35)
        else if (vx > flick.width - 36) flick.contentX += (vx - (flick.width - 36)) * 0.35
    }
    function zoomBy(f) {
        // 以当前可视范围的中点为基准缩放
        const mid = (flick.contentX + flick.width / 2 - originX) / ed.pxPerSec
        ed.pxPerSec = Ed.clamp(ed.pxPerSec * f, 2, 1200)
        flick.contentX = Math.max(0, mid * ed.pxPerSec + originX - flick.width / 2)
    }
    // 时间线上的滚轮：上下滚动 = 横向滚动时间线；按住 Ctrl = 以指针处为基准缩放。
    // 由下面的滚轮处理器调用（x 为指针在时间线面板中的横坐标）
    function handleWheel(angleDelta, pixelDelta, mods, x) {
        if ((mods & Qt.ControlModifier) !== 0) {
            // 指针指向的时刻在缩放前后保持在屏幕同一位置
            const fx = x + flick.contentX
            const t = (fx - originX) / ed.pxPerSec
            ed.pxPerSec = Ed.clamp(ed.pxPerSec * (angleDelta.y > 0 ? 1.15 : 1 / 1.15), 2, 1200)
            flick.contentX = Ed.clamp(t * ed.pxPerSec + originX - x, 0, flick.contentWidth - flick.width)
        } else {
            // 触控板给出像素位移，鼠标滚轮给出滚动格数（每格 120）
            let dx
            if (pixelDelta.x !== 0) dx = -pixelDelta.x
            else if (pixelDelta.y !== 0) dx = -pixelDelta.y
            else if (angleDelta.y !== 0) dx = -angleDelta.y / 120 * 64
            else dx = -angleDelta.x / 120 * 64
            flick.contentX = Ed.clamp(flick.contentX + dx, 0, flick.contentWidth - flick.width)
        }
    }
    function fitWidth() {
        const total = ed.totalDuration()
        if (total <= 0) return
        ed.pxPerSec = Ed.clamp((flick.width - originX - 80) / total, 2, 1200)
        flick.contentX = 0
    }

    Connections {
        target: ed
        function onPlayheadChanged() { tl.ensureVisible() }
        function onPxPerSecChanged() { tl.ensureVisible() }
    }

    Rectangle { anchors.fill: parent; color: Ed.cPanel }
    Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: Ed.cLine }

    // ══ 工具栏 ══
    Item {
        id: toolbar
        objectName: "tlToolbar"
        anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
        height: 38
        // 在工具栏任意位置按下时结束文字输入（输入框不再占用键盘）。
        // 只旁听按下，不拦截各按钮自己的点击
        TapHandler {
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            gesturePolicy: TapHandler.WithinBounds
            grabPermissions: PointerHandler.CanNotPassApproval
            onTapped: ed.endTextEditing()
        }
        Row {
            objectName: "tlLeftRow"
            anchors.left: parent.left; anchors.leftMargin: 8
            anchors.verticalCenter: parent.verticalCenter; spacing: 2
            // ── 时间线视图：片段工具 ──
            Row {
                objectName: "tlFragRow"
                spacing: 2
                visible: !tl.cv
                ImageEdButton { icon: "undo"; tip: "撤销（Ctrl+Z）"; enabled: ed.canUndo; onClicked: ed.undo() }
                ImageEdButton { icon: "redo"; tip: "重做（Ctrl+Shift+Z）"; enabled: ed.canRedo; onClicked: ed.redo() }
                Item { width: 6; height: 1 }
                ImageEdButton { icon: "snap"; text: "磁吸"; checked: ed.snap; tip: "拖动时吸附到片段边界与播放位置"
                    onClicked: ed.snap = !ed.snap }
                Item { width: 6; height: 1 }
                // 画布比例（导出尺寸）：菜单从按钮下方弹出，点外面或 Esc 关闭
                ImageEdButton {
                    id: btnRatio
                    objectName: "btnRatio"
                    icon: "crop"; text: "比例"
                    tip: "画布比例（决定导出画面的宽高比）"
                    checked: ratioMenu.opened
                    onClicked: ratioMenu.opened ? ratioMenu.close() : ratioMenu.open()
                }
                // 编辑：与右键菜单「编辑」一致，对当前选中片段（无选中时取播放位置处片段）做裁剪 / 旋转 / 翻转
                ImageEdButton {
                    id: btnEdit
                    objectName: "btnEdit"
                    icon: "edit"; text: "编辑"
                    tip: "编辑所选片段（裁剪 / 旋转 / 翻转）"
                    enabled: ed.editing && ed.clips.length > 0
                    onClicked: {
                        let idx = ed.selection.length > 0 ? ed.selection[0] : ed.clipIndexAt(ed.playhead)
                        if (idx < 0) idx = 0
                        ed.openClipEditor(idx)
                    }
                }
                // 拼图：把时间线上的素材按宫格紧贴排满画面（按当前比例），可直接导出
                ImageEdButton {
                    id: btnCollage
                    objectName: "btnCollage"
                    icon: "grid"; text: "拼图"
                    tip: "把时间线上的素材按宫格排满画面（按当前画布比例）"
                    checked: collageMenu.opened
                    enabled: ed.editing && ed.clips.length > 0
                    onClicked: collageMenu.opened ? collageMenu.close() : collageMenu.open()
                }
                Item { width: 6; height: 1 }
                ImageEdButton { icon: "split"; text: "分割"; tip: "在播放位置处把片段切成两段（Ctrl+B）"
                    enabled: ed.editing && ed.clips.length > 0; onClicked: ed.splitAtPlayhead() }
                ImageEdButton { icon: "trash"; text: "删除"; tip: "删除所选片段（Delete）"
                    enabled: ed.editing && ed.selection.length > 0; onClicked: ed.removeSelected() }
                ImageEdButton { icon: "copy"; tip: "复制一份所选片段，粘贴到它右侧（Ctrl+C 复制，Ctrl+V 粘贴）"
                    enabled: ed.selection.length > 0; onClicked: ed.duplicateSelected() }
                Item { width: 6; height: 1 }
                ImageEdButton { icon: "clear"; text: "清空"; tip: "清空时间线（可撤销）"
                    enabled: ed.editing && ed.clips.length > 0; onClicked: ed.clearTimeline() }
            }
            // ── 空间视图（画布布局）：图层工具 ──
            // 与原画布工具栏一一对应：添加图片 / 撤销重做 / 删除 / 排布 / 填充。
            Row {
                objectName: "tlCanvasRow"
                spacing: 2
                visible: !!tl.cv
                ImageEdButton { icon: "addImage"; text: "添加图片"; tip: "把图片加入画布"
                    onClicked: if (tl.cv) tl.cv.addImagesRequested() }
                ImageEdButton { icon: "undo"; tip: "撤销（" + (tl.cv ? tl.cv._undoKey : "") + "）"
                    enabled: tl.cv && tl.cv.canUndo; onClicked: if (tl.cv) tl.cv._undoStep() }
                ImageEdButton { icon: "redo"; tip: "重做（" + (tl.cv ? tl.cv._redoKey : "") + "）"
                    enabled: tl.cv && tl.cv.canRedo; onClicked: if (tl.cv) tl.cv._redoStep() }
                ImageEdButton { icon: "trash"; text: "删除"; tip: "删除所选图层（Delete）"
                    enabled: tl.cv && tl.cv._deleteOn; onClicked: if (tl.cv) tl.cv._deleteSelected() }
                Item { width: 6; height: 1 }
                ImageEdButton { id: btnLayout; objectName: "tlBtnLayout"; icon: "alignLeft"; text: "排布"
                    tip: "对齐 / 叠放顺序 / 吸附 / 重置布局"
                    checked: tl.cv && tl.cv._layoutMenuOpen
                    onClicked: if (tl.cv) { tl.cv._layoutMenuOpen = !tl.cv._layoutMenuOpen
                                           if (tl.cv._layoutMenuOpen) tl.cv._fillMenuOpen = false } }
                ImageEdButton { id: btnFill; objectName: "tlBtnFill"; icon: "fill"; text: "填充"
                    tip: "组合图空白处的填充色（默认透明）"
                    checked: tl.cv && tl.cv._fillMenuOpen
                    onClicked: if (tl.cv) tl.cv._toggleFillMenu() }
            }
        }
        Row {
            objectName: "tlRightRow"
            anchors.right: parent.right; anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter; spacing: 4
            visible: !tl.cv
            Item { width: 4; height: 1 }
            ImageEdButton { icon: "zoomOut"; tip: "缩小时间线"; onClicked: tl.zoomBy(1 / 1.4) }
            // 窄的时候省掉缩放滑杆，避免和左侧的工具按钮重叠
            ImageEdSlider {
                visible: tl.width > 600
                anchors.verticalCenter: parent.verticalCenter
                width: 90
                from: 0; to: 1; showFill: false
                // 缩放范围 2 ~ 1200 像素/秒，按对数分布
                readonly property real lo: Math.log(2)
                readonly property real hi: Math.log(1200)
                value: (Math.log(ed.pxPerSec) - lo) / (hi - lo)
                onCommitted: ed.pxPerSec = Math.exp(lo + Ed.clamp(value, 0, 1) * (hi - lo))
            }
            ImageEdButton { icon: "zoomIn"; tip: "放大时间线"; onClicked: tl.zoomBy(1.4) }
            ImageEdButton { icon: "fit"; text: "适应"; tip: "时间线铺满宽度"; onClicked: tl.fitWidth() }
        }
    }

    // ══ 时间线内容（可横向滚动）══
    Flickable {
        id: flick
        objectName: "tlFlick"
        anchors.top: toolbar.bottom; anchors.bottom: parent.bottom
        anchors.left: parent.left; anchors.right: parent.right
        anchors.bottomMargin: 8
        contentWidth: Math.max(width, ed.totalDuration() * ed.pxPerSec + originX + 240)
        contentHeight: height
        flickableDirection: Flickable.HorizontalFlick
        boundsBehavior: Flickable.StopAtBounds
        clip: true

        Item {
            id: content
            width: Math.max(flick.width, ed.totalDuration() * ed.pxPerSec + tl.originX + 240)
            height: flick.height

            // 刻度
            Item {
                id: ruler
                width: parent.width; height: tl.rulerH
                readonly property real step: tl.tickStep()
                Repeater {
                    // 小刻度
                    model: Math.max(0, Math.ceil(tl.contentDuration() / (ruler.step / 5)) + 1)
                    Rectangle {
                        required property int index
                        visible: (ruler.step / 5) * ed.pxPerSec >= 7 && index % 5 !== 0
                        x: tl.originX + index * (ruler.step / 5) * ed.pxPerSec
                        y: ruler.height - 5
                        width: 1; height: 5
                        color: Ed.cDim2
                    }
                }
                Repeater {
                    model: Math.max(0, Math.floor(tl.contentDuration() / ruler.step) + 1)
                    Item {
                        required property int index
                        x: tl.originX + index * ruler.step * ed.pxPerSec
                        y: 0
                        width: ruler.step * ed.pxPerSec; height: ruler.height
                        Rectangle { y: parent.height - 9; width: 1; height: 9; color: Ed.cDim2 }
                        Text { x: 5; anchors.verticalCenter: parent.verticalCenter
                            text: tl.tickText(index * ruler.step, ruler.step)
                            color: Ed.cDim; font.pixelSize: 10 }
                    }
                }
            }

            // 轨道空白处（刻度以下、片段和文字之外的地方）：
            //   · 片段所在的那一行：按下拖动移动播放位置；点击取消选中
            //   · 片段下方的空白处（含没有文字的文字轨道）：单击移动播放位置；按住拖动框选片段。
            //     选区是从按下处到当前指针处的矩形（与截图框选一致），只选中与这个矩形相交的片段，
            //     矩形没有碰到片段时什么都不选；拖到左右边缘时时间线自动滚动
            MouseArea {
                id: trackMa
                objectName: "trackMa"
                y: tl.rulerH
                width: parent.width; height: parent.height - tl.rulerH
                preventStealing: true
                hoverEnabled: true
                // 片段下方显示箭头（框选时是十字），片段那一行显示抓手
                cursorShape: mouseY + tl.rulerH >= tl.trackY + tl.trackH
                             ? (marqueeing ? Qt.CrossCursor : Qt.ArrowCursor) : Qt.ClosedHandCursor
                property bool belowClips: false      // 本次按下是否落在片段下方
                property real anchorX: 0             // 按下处对应的时间线内容横坐标（不随滚动改变）
                property real anchorY: 0             // 按下处相对刻度下沿的纵坐标
                property bool marqueeing: false      // 本次按下是否在框选
                property real lastX: 0               // 指针在面板中的横坐标（自动滚动时用它刷新选区）
                property real lastY: 0               // 指针相对刻度下沿的纵坐标
                onPressed: (m) => {
                    ed.endTextEditing()
                    if (ed.selection.length > 0) ed.selection = []
                    if (ed.host) ed.host._clearSelection()
                    ed.pause()
                    belowClips = m.y + tl.rulerH >= tl.trackY + tl.trackH
                    if (belowClips) { anchorX = m.x; anchorY = m.y; marqueeing = false; return }
                    ed.playhead = Ed.clamp((m.x - tl.originX) / ed.pxPerSec, 0, ed.totalDuration())
                }
                onPositionChanged: (m) => {
                    if (!pressed) return
                    if (!belowClips) {
                        ed.playhead = Ed.clamp((m.x - tl.originX) / ed.pxPerSec, 0, ed.totalDuration())
                        return
                    }
                    // 拖出一定距离才算框选（避免手抖把单击变成框选）
                    if (!marqueeing) {
                        if (Math.abs(m.x - anchorX) < 4 && Math.abs(m.y - anchorY) < 4) return
                        marqueeing = true
                        marquee.visible = true
                    }
                    lastX = m.x - flick.contentX
                    lastY = m.y
                    updateMarquee(m.x, m.y)
                    edgeAutoScroll.onDrag(lastX)
                }
                onReleased: (m) => {
                    if (!belowClips) return
                    edgeAutoScroll.stop()
                    marquee.visible = false
                    // 单击（没有拖动）：移动播放位置
                    if (!marqueeing) {
                        ed.playhead = Ed.clamp((anchorX - tl.originX) / ed.pxPerSec, 0, ed.totalDuration())
                        return
                    }
                    // 框选：选中与选区矩形相交的片段；矩形没有碰到任何片段时什么都不选
                    const sel = clipsInRect(marqueeRect(m.x, m.y))
                    ed.selection = sel
                    ed.selectedText = -1
                    if (ed.host) ed.host._clearSelection()
                    // 框选后只选中一个片段：与单击一样，播放位置对齐到它的左端，预览显示它
                    if (sel.length === 1) ed.focusClip(sel[0])
                }
                onCanceled: { edgeAutoScroll.stop(); marquee.visible = false }
                // 选区矩形（本区域的坐标：横坐标是时间线内容坐标，纵坐标相对刻度下沿）：
                // 从按下处到 (cx, cy)，并限制在可视范围内
                function marqueeRect(cx, cy) {
                    const vx = flick.contentX
                    const x1 = Ed.clamp(Math.min(anchorX, cx), vx, vx + flick.width)
                    const x2 = Ed.clamp(Math.max(anchorX, cx), vx, vx + flick.width)
                    const y1 = Ed.clamp(Math.min(anchorY, cy), 0, height)
                    const y2 = Ed.clamp(Math.max(anchorY, cy), 0, height)
                    return { x: x1, y: y1, w: x2 - x1, h: y2 - y1 }
                }
                // 与选区矩形相交的片段（序号列表）。片段的位置、大小与时间线上的画法一致
                function clipsInRect(r) {
                    const sel = []
                    for (let i = 0; i < ed.clips.length; ++i) {
                        const c = ed.clips[i]
                        if (!c) continue
                        const onLane = ed.isOverlay(c)
                        const x = tl.originX + ed.displayStart(i) * ed.pxPerSec
                        const y = (onLane ? tl.laneY(c.track || 0) : tl.trackY) - tl.rulerH
                        if (x < r.x + r.w && x + Math.max(5, ed.displayDur(c) * ed.pxPerSec) > r.x
                                && y < r.y + r.h && y + (onLane ? tl.laneClipH : tl.trackH) > r.y) sel.push(i)
                    }
                    return sel
                }
                // 选区矩形画在时间线面板上：从按下处到当前指针处
                function updateMarquee(cx, cy) {
                    const r = marqueeRect(cx, cy)
                    marquee.x = r.x - flick.contentX
                    marquee.y = flick.y + tl.rulerH + r.y
                    marquee.width = r.w
                    marquee.height = r.h
                }
            }
            // 文字轨道上的文字片段
            Repeater {
                model: ed.texts.length
                delegate: textDelegate
            }

            // 拖动时指向的主轨道之外的那一层：显示一条淡淡的高亮带（新建的层也先显示出来）
            Rectangle {
                visible: tl.dragLane !== 0
                x: tl.originX - 8
                width: parent.width - tl.originX + 16
                y: tl.laneY(tl.dragLane) - 4
                height: tl.laneClipH + 8
                color: "#14ffffff"
                radius: 6
            }

            // 轨道底色
            Rectangle {
                x: tl.originX - 8; y: tl.trackY - 7
                width: parent.width - tl.originX + 16; height: tl.trackH + 14
                color: Ed.cBg
                radius: 6
                Rectangle { anchors.fill: parent; color: "transparent"; border.color: Ed.cLine; border.width: 1; radius: 6 }
            }

            // 片段
            Repeater {
                model: ed.clips.length
                delegate: clipDelegate
            }

            // 素材拖入主轨道时的插入位置提示线
            Rectangle {
                visible: tl.insertT >= 0 && tl.dropLane === 0
                x: tl.originX + tl.insertT * ed.pxPerSec - 1
                y: tl.trackY - 4
                width: 2; height: tl.trackH + 8
                color: Ed.cSel
                Rectangle { anchors.top: parent.top; anchors.horizontalCenter: parent.horizontalCenter
                    width: 8; height: 5; color: Ed.cSel }
            }
            // 素材拖到主轨道之外的轨道时的落点提示：显示素材放上去后占的位置和所在的那一层
            Rectangle {
                visible: ed._drag !== null && tl.dropLane !== tl.dropNone && tl.dropLane !== 0 && tl.insertT >= 0
                z: 20
                x: tl.originX + tl.insertT * ed.pxPerSec
                y: tl.laneY(tl.dragLane)
                width: Math.max(12, (ed._drag && ed._drag.dur > 0 ? ed._drag.dur : 3) * ed.pxPerSec)
                height: tl.laneClipH
                radius: 5
                color: "#2effffff"
                border.color: Ed.cSel; border.width: 1
            }
            // 拖动已有片段时的落点预览框：在松手后将落的位置显示一个白框轮廓，
            // 悬浮的片段本体跟手，落点看这里
            Rectangle {
                visible: tl.moving !== null
                z: 9
                x: tl.originX + (tl.moving ? tl.moving.t : 0) * ed.pxPerSec
                y: tl.laneY(tl.moving ? (tl.moving.track || 0) : 0)
                width: Math.max(5, (tl.moving && ed.clips[tl.moving.index] ? ed.displayDur(ed.clips[tl.moving.index]) : 0) * ed.pxPerSec)
                height: (tl.moving ? (tl.moving.track || 0) : 0) === 0 ? tl.trackH : tl.laneClipH
                radius: 5
                color: "transparent"
                border.color: Ed.cSel; border.width: 1
            }

            // 播放位置指示线
            // 层级要高于片段（拖动时 10）和文字条（8），这样白线始终压在缩略图上面，不会被遮挡
            Rectangle {
                id: playheadLine
                z: 30
                x: tl.playheadX()
                y: 0; width: 1; height: parent.height
                color: "#ffffff"
                Rectangle {
                    anchors.top: parent.top; anchors.horizontalCenter: parent.horizontalCenter
                    width: 11; height: 13; color: "transparent"
                    // 顶部的三角手柄
                    Canvas {
                        anchors.fill: parent
                        onPaint: {
                            const c = getContext("2d")
                            c.reset()
                            c.fillStyle = "#ffffff"
                            c.beginPath()
                            c.moveTo(0, 0); c.lineTo(parent.width, 0); c.lineTo(parent.width, 6)
                            c.lineTo(parent.width / 2, parent.height); c.lineTo(0, 6)
                            c.closePath(); c.fill()
                        }
                    }
                }

                // 整条竖线都能抓取拖动：左右各 8 像素的透明热区（覆盖从刻度到底部），
                // hover 时出现半透明高亮带和「按住拖动」提示；按住后保持按下处与竖线的
                // 相对偏移跟随指针（不跳变），靠近可视区左右边缘时时间线自动滚动。
                // 注意热区随竖线一起移动，指针位置要映射到 content 坐标再换算
                MouseArea {
                    id: lineMa
                    objectName: "playheadLineMa"
                    x: -8; width: 17
                    y: 0; height: parent.height
                    acceptedButtons: Qt.LeftButton
                    hoverEnabled: true
                    cursorShape: lineMa.pressed || lineMa.containsMouse ? Qt.SizeHorCursor : Qt.ArrowCursor
                    preventStealing: true
                    // 按下处指针与竖线的水平偏移（content 坐标），拖动时保持不变
                    property real grabOffset: 0
                    onPressed: (m) => {
                        ed.pause()
                        grabOffset = lineMa.mapToItem(content, m.x, 0).x - tl.playheadX()
                    }
                    onPositionChanged: (m) => {
                        if (!pressed) return
                        tl.scrubPlayhead(lineMa.mapToItem(content, m.x, 0).x - grabOffset)
                    }
                    onReleased: edgeAutoScroll.stop()
                    onCanceled: edgeAutoScroll.stop()
                }

                // hover 高亮带（拖动时加深一点）
                Rectangle {
                    visible: lineMa.containsMouse || lineMa.pressed
                    anchors.top: parent.top; anchors.bottom: parent.bottom
                    width: 17; x: -8
                    color: lineMa.pressed ? "#30ffffff" : "#1fffffff"
                }

                // 附着在竖线上的提示：左右箭头 + 「按住拖动」，跟随竖线移动；按下拖动时隐藏
                Rectangle {
                    visible: lineMa.containsMouse && !lineMa.pressed
                    width: hintRow.implicitWidth + 16; height: 20; radius: 10
                    x: 8; y: 18
                    color: "#e0e8f0ff"
                    border.color: "#3a3a44"; border.width: 1
                    Row {
                        id: hintRow
                        anchors.centerIn: parent
                        spacing: 4
                        Text { text: "‹"; color: "#202026"; font.pixelSize: 12; anchors.verticalCenter: parent.verticalCenter }
                        Text { text: "按住拖动"; color: "#202026"; font.pixelSize: 10; anchors.verticalCenter: parent.verticalCenter }
                        Text { text: "›"; color: "#202026"; font.pixelSize: 12; anchors.verticalCenter: parent.verticalCenter }
                    }
                }
            }
        }
    }

    // 刻度条上的拖动（盖在滚动区域之上，不随内容滚动）
    MouseArea {
        objectName: "rulerMa"
        // 紧贴在工具栏下方。注意 bottom 是锚线而不是数值，这里要用「纵坐标 + 高度」
        y: toolbar.y + toolbar.height; height: tl.rulerH
        width: parent.width
        cursorShape: Qt.ClosedHandCursor
        preventStealing: true
        onPressed: (m) => {
            ed.endTextEditing()
            ed.pause(); ed.playhead = Ed.clamp((m.x - tl.originX + flick.contentX) / ed.pxPerSec, 0, ed.totalDuration())
        }
        onPositionChanged: (m) => { if (pressed) ed.playhead = Ed.clamp((m.x - tl.originX + flick.contentX) / ed.pxPerSec, 0, ed.totalDuration()) }
    }

    // 滚轮处理器：时间线是一个可滚动区域，滚动区域会优先拿走滚轮事件，
    // 放在各控件上的滚轮处理收不到；专用的滚轮处理器优先级更高
    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: (event) => tl.handleWheel(event.angleDelta, event.pixelDelta, event.modifiers, point.position.x)
    }

    // 框选拖到左右边缘时，让时间线持续向那个方向滚动
    Timer {
        id: edgeAutoScroll
        interval: 16; repeat: true
        property real dir: 0
        function onDrag(x) {
            // 距离边缘 28 像素以内开始滚动，越靠近越快（x 为指针在时间线面板中的横坐标）
            const margin = 28
            dir = x < margin ? -Math.min(1, (margin - x) / margin)
                 : x > flick.width - margin ? Math.min(1, (x - (flick.width - margin)) / margin) : 0
            if (dir !== 0 && !running) start()
            else if (dir === 0 && running) stop()
        }
        onTriggered: {
            if (dir === 0) { stop(); return }
            flick.contentX = Ed.clamp(flick.contentX + dir * 14, 0, flick.contentWidth - flick.width)
            // 指针不动、内容在滚动：拖动中的片段 / 选区要跟着刷新
            if (tl.clipDragRefresh) tl.clipDragRefresh()
            else trackMa.updateMarquee(trackMa.lastX + flick.contentX, trackMa.lastY)
        }
    }
    // 画布比例菜单：从工具栏「比例」按钮下方弹出，点外面或 Esc 关闭
    Popup {
        id: ratioMenu
        objectName: "tlRatioMenu"
        x: Ed.clamp(btnRatio.mapToItem(tl, 0, 0).x - 6, 0, Math.max(0, tl.width - width))
        y: btnRatio.mapToItem(tl, 0, 0).y + btnRatio.height + 6
        padding: 6
        modal: false; dim: false
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 110 } }
        exit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 90 } }
        background: Rectangle { color: "#e8202027"; border.color: "#3a3a44"; border.width: 1; radius: 6 }
        contentItem: Column {
            spacing: 1
            Repeater {
                model: tl.ratioOptions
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

    // 拼图宫格菜单：从工具栏「拼图」按钮下方弹出，点外面或 Esc 关闭
    Popup {
        id: collageMenu
        objectName: "tlCollageMenu"
        x: Ed.clamp(btnCollage.mapToItem(tl, 0, 0).x - 6, 0, Math.max(0, tl.width - width))
        y: btnCollage.mapToItem(tl, 0, 0).y + btnCollage.height + 6
        padding: 10
        modal: false; dim: false
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 110 } }
        exit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 90 } }
        background: Rectangle { color: "#e8202027"; border.color: "#3a3a44"; border.width: 1; radius: 6 }
        contentItem: ColumnLayout {
            spacing: 8
            Text { Layout.leftMargin: 2
                text: "按宫格摆放素材 · 当前比例 " + (ed.exportSize === "auto" ? "跟随素材" : ed.exportSize)
                color: "#8a8f98"; font.pixelSize: 10 }
            GridLayout {
                Layout.alignment: Qt.AlignHCenter
                columns: 3; columnSpacing: 4; rowSpacing: 4
                Repeater {
                    model: tl.collageOptions
                    delegate: Rectangle {
                        id: collageCell
                        required property var modelData
                        readonly property int rows: modelData.rows
                        readonly property int cols: modelData.cols
                        Layout.preferredWidth: 72; Layout.preferredHeight: 48
                        radius: 4
                        color: collageMa.containsMouse ? "#2a2e36" : "transparent"
                        border.color: collageMa.containsMouse ? "#5b8def" : "#3a3a44"
                        Grid {
                            anchors.centerIn: parent; anchors.verticalCenterOffset: -4
                            columns: collageCell.cols; spacing: 2
                            Repeater {
                                model: collageCell.rows * collageCell.cols
                                // 小方块按行列数自适应，整组始终约 50 × 26
                                Rectangle {
                                    width: (52 - (collageCell.cols - 1) * 2) / collageCell.cols
                                    height: (26 - (collageCell.rows - 1) * 2) / collageCell.rows
                                    radius: 1; color: "#c8c8d2" }
                            }
                        }
                        Text {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 2
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: collageCell.modelData.label; color: "#c8c8d2"; font.pixelSize: 10
                        }
                        MouseArea {
                            id: collageMa; anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: { ed.applyCollage(collageCell.rows, collageCell.cols); collageMenu.close() }
                        }
                    }
                }
            }
        }
    }

    // 框选的范围提示：从按下处到指针处的矩形
    Rectangle {
        id: marquee
        objectName: "tlMarquee"
        visible: false
        z: 50
        color: "#22ffffff"
        border.color: Ed.cSel
        border.width: 1
    }

    // 横向滚动指示
    Rectangle {
        anchors.bottom: parent.bottom; anchors.bottomMargin: 2
        anchors.left: parent.left; anchors.right: parent.right; anchors.leftMargin: 12; anchors.rightMargin: 12
        height: 3; radius: 1.5; color: Ed.cLine
        visible: flick.contentWidth > flick.width + 2
        Rectangle {
            height: parent.height; radius: parent.height / 2; color: Ed.cDim2
            width: Math.max(24, parent.width * flick.width / flick.contentWidth)
            x: (parent.width - width) * (flick.contentX / Math.max(1, flick.contentWidth - flick.width))
            Behavior on color { ColorAnimation { duration: 80 } }
        }
    }

    // 空时间线的提示
    Item {
        anchors.fill: flick
        visible: ed.clips.length === 0
        Rectangle {
            x: tl.originX - 8; y: tl.trackY - 7
            width: parent.width - tl.originX + 16; height: tl.trackH + 14
            color: "transparent"; radius: 8
            border.color: Ed.cLine2; border.width: 1
        }
        Text {
            x: tl.originX; y: tl.trackY
            width: parent.width - tl.originX; height: tl.trackH
            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
            text: ed._drag !== null ? "松开，把素材加入时间线" : "素材拖拽到这里，开始你的大作吧~"
            color: ed._drag !== null ? Ed.cText : Ed.cDim
            font.pixelSize: 13
        }
    }

    // 接收从访达拖入的文件
    DropArea {
        anchors.fill: flick
        onEntered: (drag) => { drag.accepted = (drag.urls && drag.urls.length > 0) || drag.hasText }
        onDropped: (drop) => {
            if (drop.urls && drop.urls.length > 0) {
                const added = ed.host ? ed.host._importPaths(drop.urls) : []
                if (added.length > 0) ed.addClips(added, tl.snapDrop(drop.x))
            } else if (drop.hasText) {
                const added = ed.host ? ed.host._importPaths(drop.text.split("\n")) : []
                if (added.length > 0) ed.addClips(added, tl.snapDrop(drop.x))
            }
        }
    }
    function flickContentX() { return flick.contentX }
    function snapDrop(x) {
        return ed.snapTime(Math.max(0, (x - tl.originX + flick.contentX) / ed.pxPerSec))
    }

    // ══ 文字片段 ══
    Component {
        id: textDelegate
        Item {
            id: textItem
            required property int index
            readonly property var td: ed.texts[index] || ({ start: 0, dur: 0.5, text: "" })
            readonly property bool sel: ed.selectedText === index
            readonly property bool isMoving: tl.textMoving !== null && tl.textMoving.index === index
            x: tl.originX + (isMoving ? tl.textMoving.start : td.start) * ed.pxPerSec
            y: tl.textTrackY
            width: Math.max(14, (isMoving ? tl.textMoving.dur : td.dur) * ed.pxPerSec)
            height: tl.textTrackH
            z: 8

            Rectangle {
                anchors.fill: parent
                radius: 4
                color: textItem.sel ? "#3a3a42" : "#2a2a30"
                border.width: textItem.sel ? 2 : 1
                border.color: textItem.sel ? Ed.cSel : (textMa.containsMouse ? Ed.cDim : Ed.cLine2)
                clip: true
                Row {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left; anchors.leftMargin: 6
                    spacing: 5
                    Text { text: "T"; color: Ed.cDim; font.pixelSize: 11; font.bold: true
                        anchors.verticalCenter: parent.verticalCenter }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: textItem.td.text
                        color: Ed.cText; font.pixelSize: 11
                        elide: Text.ElideRight
                        width: Math.max(0, textItem.width - 28)
                    }
                }
            }
            // 主体：点击选中；左右拖动调整起点
            MouseArea {
                id: textMa
                objectName: "textBody"
                anchors.fill: parent
                anchors.leftMargin: 7; anchors.rightMargin: 7
                acceptedButtons: Qt.LeftButton
                hoverEnabled: true
                cursorShape: Qt.OpenHandCursor
                preventStealing: true
                property real pressX: 0
                property real pressStart: 0
                property bool moved: false
                // 按下时没有按 Ctrl / Shift：这次是单独点选
                property bool plainClick: false
                property var before: null
                onPressed: (m) => {
                    pressX = textMa.mapToItem(content, m.x, m.y).x
                    pressStart = textItem.td.start
                    moved = false
                    plainClick = (m.modifiers & (Qt.ControlModifier | Qt.ShiftModifier | Qt.MetaModifier)) === 0
                    ed.clickText(textItem.index, m.modifiers)
                }
                onPositionChanged: (m) => {
                    if (!pressed) return
                    const x = textMa.mapToItem(content, m.x, m.y).x
                    if (!moved) {
                        if (Math.abs(x - pressX) < 6) return
                        moved = true
                        before = ed._snap()
                    }
                    const total = ed.totalDuration()
                    let st = pressStart + (x - pressX) / ed.pxPerSec
                    if (ed.snap) {
                        const tol = 8 / ed.pxPerSec
                        if (Math.abs(st - ed.playhead) < tol) st = ed.playhead
                    }
                    st = Ed.clamp(st, 0, Math.max(0, total - 0.2))
                    tl.textMoving = { index: textItem.index, start: st, dur: textItem.td.dur }
                }
                onReleased: {
                    if (moved && tl.textMoving !== null) {
                        const mv = tl.textMoving
                        const b = before
                        tl.textMoving = null
                        ed.moveText(mv.index, mv.start, b)
                        // 拖动后播放位置跟随这条文字，预览里继续能看到它
                        ed.focusText(mv.index)
                    } else if (plainClick) {
                        // 单击（没有拖动）：暂停播放，播放位置对齐到这条文字的左端，预览里就能看到它
                        ed.focusText(textItem.index)
                    }
                    before = null
                }
                onCanceled: { tl.textMoving = null; before = null }
            }
            // 左端：推迟起点（结束时间不变）
            Rectangle {
                width: 7; height: parent.height
                anchors.left: parent.left
                color: tlm.containsMouse || tlm.pressed ? Ed.cSel : "transparent"
                MouseArea {
                    id: tlm
                    objectName: "textTrimL"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.SizeHorCursor
                    preventStealing: true
                    property var before: null
                    property real anchorX: 0
                    onPressed: (m) => { before = ed._snap(); anchorX = tlm.mapToItem(content, m.x, 0).x }
                    onPositionChanged: (m) => { if (pressed) _apply(m) }
                    function _apply(m) {
                        const b = before.texts[textItem.index]
                        const dt = (tlm.mapToItem(content, m.x, 0).x - anchorX) / ed.pxPerSec
                        const start = Ed.clamp(b.start + dt, 0, b.start + b.dur - 0.2)
                        ed._setText(textItem.index, { start: start, dur: b.dur - (start - b.start) })
                    }
                    onReleased: { if (before) { ed._commit(before); before = null } }
                }
            }
            // 右端：调整时长
            Rectangle {
                width: 7; height: parent.height
                anchors.right: parent.right
                color: trm.containsMouse || trm.pressed ? Ed.cSel : "transparent"
                MouseArea {
                    id: trm
                    objectName: "textTrimR"
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.SizeHorCursor
                    preventStealing: true
                    property var before: null
                    property real anchorX: 0
                    onPressed: (m) => { before = ed._snap(); anchorX = trm.mapToItem(content, m.x, 0).x }
                    onPositionChanged: (m) => { if (pressed) _apply(m) }
                    function _apply(m) {
                        const b = before.texts[textItem.index]
                        const dt = (trm.mapToItem(content, m.x, 0).x - anchorX) / ed.pxPerSec
                        ed._setText(textItem.index, { dur: Ed.clamp(b.dur + dt, 0.2, ed.totalDuration() - b.start) })
                    }
                    onReleased: { if (before) { ed._commit(before); before = null } }
                }
            }
        }
    }

    // ══ 片段 ══
    Component {
        id: clipDelegate
        Item {
            id: clipItem
            required property int index
            readonly property var c: ed.clips[index] || ({ isVideo: false, tout: 0.05, name: "" })
            readonly property bool sel: ed.selection.indexOf(clipItem.index) >= 0
            readonly property bool isMoving: tl.moving !== null && tl.moving.index === clipItem.index
            // 所在轨道：拖动时用拖动后所在的轨道，平时用片段自己的轨道（0 = 主轨道）
            readonly property int track: clipItem.isMoving ? (tl.moving.track || 0) : (clipItem.c.track || 0)
            readonly property bool onLane: track !== 0
            // 拖动插入时被迫右推的同轨片段：实时预览它们将移动到的位置
            readonly property var pushedStart: (tl.moving !== null && tl.moving.shifts !== undefined && !clipItem.isMoving)
                                               ? tl.moving.shifts[clipItem.index] : undefined
            // 拖动中：跟手悬浮——x 跟随鼠标真实位置（不吸附），y 中心跟随指针、限制在时间线内，
            // 松手才落到预览框位置；平时：x 用片段起点（或被迫右推后的预览位置），y 固定在所在轨道
            x: clipItem.isMoving ? tl.originX + tl.moving.raw * ed.pxPerSec
                                 : tl.originX + (clipItem.pushedStart !== undefined ? clipItem.pushedStart : ed.displayStart(clipItem.index)) * ed.pxPerSec
            y: clipItem.isMoving ? tl.floatY(tl.moving.py, clipItem.height)
                                 : (onLane ? tl.laneY(track) : tl.trackY)
            width: Math.max(5, ed.displayDur(clipItem.c) * ed.pxPerSec)
            height: onLane ? tl.laneClipH : tl.trackH
            // 主轨道之外的片段画在主轨道片段上面（只是时间线上的画法；预览里的叠放顺序看加入先后）
            z: clipItem.isMoving ? 10 : (onLane ? 2 + track + tl.maxLanes : 1)
            opacity: clipItem.isMoving ? 0.85 : 1

            Rectangle {
                anchors.fill: parent
                radius: 5
                color: clipItem.c.isVideo ? Ed.cClipVid : Ed.cClipImg
                border.width: clipItem.sel ? 2 : 1
                border.color: clipItem.isMoving ? Ed.cSel : (clipItem.sel ? Ed.cSel : (bodyMa.containsMouse ? Ed.cDim : Ed.cLine2))
                clip: true
                Behavior on border.color { ColorAnimation { duration: 80 } }
                // 缩略图铺满整个片段。每张固定宽度、按固定间距排布，片段变窄（裁剪、缩小时间线）
                // 时只是把露不下的部分裁掉，图片本身不缩小。
                //   · 图片片段：同一张图首尾相接地平铺
                //   · 视频片段：每张对应片段里一个时间点的画面，按它在片段中的位置换算到源视频的时间
                readonly property real thumbW: clipItem.c.isVideo ? 72 : 56
                readonly property real thumbGap: clipItem.c.isVideo ? 4 : 0
                readonly property real thumbStep: thumbW + thumbGap
                Repeater {
                    model: Math.max(1, Math.ceil(Math.max(1, clipItem.width - 6) / parent.thumbStep))
                    ImageDisplayItem {
                        id: thumbCell
                        required property int index
                        // 这一张左边缘在片段内的位置（像素）
                        readonly property real offset: index * parent.thumbStep
                        x: 3 + offset; y: 3
                        width: parent.thumbW; height: clipItem.height - 6
                        visible: x < clipItem.width - 3
                        // 这一张对应的源时间点（视频用）：片段起点 + 这张图的位置在片段时长中的占比
                        readonly property real at: {
                            const c = clipItem.c
                            if (!c.isVideo) return 0
                            const ratio = offset / Math.max(1, clipItem.width - 6)
                            return c.tin + ratio * (c.tout - c.tin)
                        }
                        // 视频缩略图按时间点缓存；图片缩略图由图片模块直接解码
                        readonly property bool ready: !clipItem.c.isVideo || ed._frameThumbs[thumbKey] === true
                        property string thumbKey: ""
                        image: {
                            const v = ed._thumbVer
                            if (!clipItem.c.isVideo) return ImageBridge.thumbnail(clipItem.c.path, 240)
                            return ed.mediaEngine.frameThumbImage(clipItem.c.path, thumbCell.at)
                        }
                        Component.onCompleted: request()
                        onAtChanged: request()
                        function request() {
                            if (!clipItem.c.isVideo) return
                            thumbKey = clipItem.c.path + "@" + thumbCell.at.toFixed(2)
                            ed.requestFrameThumb(clipItem.c.path, thumbCell.at)
                        }
                    }
                }
                // 名称与时长
                Rectangle {
                    x: 3; y: 3
                    width: nameText.implicitWidth + 10; height: 16; radius: 3
                    color: "#c8101012"
                    visible: clipItem.width > 26
                    Text {
                        id: nameText
                        anchors.centerIn: parent
                        text: (clipItem.c.isVideo ? "" : "") + (clipItem.c.name || "")
                        color: Ed.cText; font.pixelSize: 10
                        elide: Text.ElideRight
                        width: Math.min(implicitWidth, Math.max(10, clipItem.width - 12))
                    }
                }
                Text {
                    anchors.left: parent.left; anchors.leftMargin: 6; anchors.bottom: parent.bottom; anchors.bottomMargin: 4
                    visible: clipItem.width > 54
                    text: clipItem.c.isVideo
                          ? "视频 " + Ed.secText(ed.displayDur(clipItem.c)) + (clipItem.c.speed !== 1 ? " · " + clipItem.c.speed + " 倍速" : "")
                          : Ed.secText(clipItem.c.tout)
                    color: "#e6f3f3f5"; font.pixelSize: 10
                }
                // 选中时的一层提亮
                Rectangle { anchors.fill: parent; color: clipItem.sel ? "#14ffffff" : "transparent" }
            }

            // 片段主体：点击选中；按住拖动调整位置。左右拖动是在所在轨道内移动；
            // 上下拖动可以换轨道：拖到主轨道上方是放到上层轨道（画中画），拖回主轨道一行是放回主轨道
            MouseArea {
                id: bodyMa
                objectName: "clipBody"
                anchors.fill: parent
                anchors.leftMargin: 8; anchors.rightMargin: 8
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                hoverEnabled: true
                cursorShape: Qt.OpenHandCursor
                // 不让时间线的滚动区域抢走鼠标，否则拖动一开始就会被取消
                preventStealing: true
                property real pressX: 0
                property real pressY: 0
                property real pressStart: 0     // 按下时片段的起点
                property bool moved: false
                // 按下时没有按 Ctrl / Shift：这次是单独点选
                property bool plainClick: false
                property var before: null
                onPressed: (m) => {
                    ed.endTextEditing()
                    // 右键：选中这个片段并弹出片段菜单（图层 / 复制 / 删除）
                    if (m.button === Qt.RightButton) {
                        clipMenu.popupFor(clipItem.index, bodyMa, m.x, m.y)
                        return
                    }
                    const p = bodyMa.mapToItem(content, m.x, m.y)
                    pressX = p.x; pressY = p.y
                    pressStart = ed.clipStart(clipItem.index)
                    moved = false
                    plainClick = (m.modifiers & (Qt.ControlModifier | Qt.ShiftModifier | Qt.MetaModifier)) === 0
                    ed.clickClip(clipItem.index, m.modifiers)
                }
                onPositionChanged: (m) => {
                    if (!pressed) return
                    const p = bodyMa.mapToItem(content, m.x, m.y)
                    const dx = p.x - pressX
                    if (!moved) {
                        if (Math.abs(dx) < 6 && Math.abs(p.y - pressY) < 6) return
                        moved = true
                        before = ed._snap()
                        ed.pause()
                    }
                    bodyMa._lastVx = p.x - flick.contentX
                    bodyMa._lastPy = p.y
                    bodyMa._updateMoving(p.x, p.y)
                    tl.clipDragRefresh = bodyMa._refresh
                    edgeAutoScroll.onDrag(bodyMa._lastVx)
                }
                // 所有轨道行为一致：起点 = 按下时起点 + 鼠标水平位移，磁吸与落点规则统一走 ed._dragPos；
                // 纵向只决定落在哪一行（轨道）。其他片段不动，落在片段上时吸到插入点，放不下才右推刚好够的距离。
                property real _lastVx: 0
                property real _lastPy: 0
                function _updateMoving(px, py) {
                    let lane = tl.dropLaneAt(py + flick.y)
                    if (lane === tl.dropNone) lane = trackOf(clipItem.c)
                    const start = pressStart + (px - pressX) / ed.pxPerSec
                    const pos = ed._dragPos(clipItem.index, start, lane)
                    // raw / py：拖动中片段跟手悬浮用的真实位置（不吸附）；t 是松手后的落点
                    tl.moving = { index: clipItem.index, t: pos.t, target: pos.target,
                                  snapT: pos.snapT, track: lane, shifts: pos.shifts,
                                  raw: Math.max(0, start), py: py }
                }
                // 指针停在边缘、时间线自动滚动时，按新的滚动位置重算落点
                function _refresh() {
                    if (!pressed || !moved) return
                    bodyMa._updateMoving(bodyMa._lastVx + flick.contentX, bodyMa._lastPy)
                }
                onReleased: {
                    if (moved && tl.moving !== null) {
                        const mv = tl.moving
                        tl.moving = null
                        // 所有轨道统一：写回起点与落点行，播放位置跟随片段新起点
                        edgeAutoScroll.stop(); tl.clipDragRefresh = null
                        const at = ed.dropClip(mv.index, mv.track, mv.t, before, mv.shifts)
                        ed.focusClip(at)
                    } else if (plainClick) {
                        // 单击（没有拖动）：暂停播放，播放位置对齐到片段的左端，预览同步切换到它
                        ed.focusClip(clipItem.index)
                    }
                    before = null
                }
                onCanceled: { tl.moving = null; before = null; edgeAutoScroll.stop(); tl.clipDragRefresh = null }
            }
            // 左端：裁剪开头（图片为缩短时长，右端位置不变）。只在片段选中时显示和响应
            Rectangle {
                width: 9; height: parent.height
                anchors.left: parent.left
                visible: clipItem.sel
                color: trimLMa.containsMouse || trimLMa.pressed ? Ed.cSel : "transparent"
                MouseArea {
                    id: trimLMa; anchors.fill: parent
                    objectName: "clipTrimL"
                    hoverEnabled: true
                    cursorShape: Qt.SizeHorCursor
                    preventStealing: true
                    property var before: null
                    property real anchorX: 0
                    onPressed: (m) => { before = ed._snap(); anchorX = trimLMa.mapToItem(content, m.x, 0).x }
                    onPositionChanged: (m) => { if (!pressed) return; _apply(m) }
                    function _apply(m) {
                        const b = before.clips[clipItem.index]
                        const dt = (trimLMa.mapToItem(content, m.x, 0).x - anchorX) / ed.pxPerSec
                        const c = ed.clips[clipItem.index]
                        // 所有轨道一致：左端裁剪时右端位置不变，起点随之移动；
                        // 向左延长时最多延长到同轨道前一个片段的结束处，不会盖住别的片段
                        const bs = b.start || 0
                        const prevEnd = ed.prevEndOf(clipItem.index, bs)
                        if (c.isVideo) {
                            const sp = c.speed || 1
                            const tin = Ed.clamp(b.tin + dt * sp, Math.max(0, b.tin + (prevEnd - bs) * sp), c.tout - 0.05)
                            ed._setClip(clipItem.index, { tin: tin, start: bs + (tin - b.tin) / sp })
                        } else {
                            const tout = Ed.clamp(b.tout - dt, 0.2, Math.min(600, b.tout + bs - prevEnd))
                            ed._setClip(clipItem.index, { tout: tout, start: bs + (b.tout - tout) })
                        }
                    }
                    onReleased: { if (before) { ed._commit(before); before = null } }
                }
            }
            // 右端：视频裁剪结尾；图片调整显示时长。只在片段选中时显示和响应
            Rectangle {
                width: 9; height: parent.height
                anchors.right: parent.right
                visible: clipItem.sel
                color: trimRMa.containsMouse || trimRMa.pressed ? Ed.cSel : "transparent"
                MouseArea {
                    id: trimRMa; anchors.fill: parent
                    objectName: "clipTrimR"
                    hoverEnabled: true
                    cursorShape: Qt.SizeHorCursor
                    preventStealing: true
                    property var before: null
                    property real anchorX: 0
                    onPressed: (m) => { before = ed._snap(); anchorX = trimRMa.mapToItem(content, m.x, 0).x }
                    onPositionChanged: (m) => { if (!pressed) return; _apply(m) }
                    function _apply(m) {
                        const dt = (trimRMa.mapToItem(content, m.x, 0).x - anchorX) / ed.pxPerSec
                        const c = ed.clips[clipItem.index]
                        const b = before.clips[clipItem.index]
                        // 上层轨道上的片段最多延长到成片末尾；所有轨道向右延长时最多到同轨道下一个片段的起点
                        const bs = b.start || 0
                        const nextCap = ed.nextStartOf(clipItem.index, bs + ed.displayDur(b)) - bs
                        const cap = Math.min(ed.isOverlay(b) ? Math.max(0.2, ed.totalDuration() - bs) : Infinity,
                                             Math.max(0.2, nextCap))
                        if (b.isVideo)
                            ed._setClip(clipItem.index, { tout: Ed.clamp(b.tout + dt * (b.speed || 1), b.tin + 0.05, Math.min(b.srcDuration || Infinity, b.tin + cap * (b.speed || 1))) })
                        else
                            ed._setClip(clipItem.index, { tout: Ed.clamp(b.tout + dt, 0.2, Math.min(600, cap)) })
                    }
                    onReleased: { if (before) { ed._commit(before); before = null } }
                }
            }
        }
    }

    // 片段右键菜单（时间线上右键点片段时弹出）：图层顺序 / 复制一份 / 删除
    ImageEdClipMenu { id: clipMenu; editor: ed; timeline: tl }
}
