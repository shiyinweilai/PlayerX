// ImageEditorView.qml — 图片剪辑工作区（图片模块的主界面，布局参考剪映）
//
// 「开始分析」和「剪辑」合并成了一个工作区：
//   · 左侧  素材库：导入、搜索、排序、缩略图；双击 / 点 + / 拖到时间线即加入时间线
//   · 中间  预览  ：显示播放位置处的画面，可播放、逐帧；可切换到「空间视图」
//                   （网格 / 轮播 / 画布 / 滑动对比 / Alpha 等，即原来的图片分析渲染区）
//   · 右侧  面板分两页。「属性」：没选中时是草稿参数，选中素材时是文件信息，
//                   选中片段或文字时是对应的设置；「图片信息」：原右侧栏的信息卡片
//                   （文件信息、色彩与 ICC、像素统计与直方图），跟随当前通道
//   · 底部  时间线：刻度、片段（主轨道）、文字轨道、播放位置；点击片段时播放位置对齐到它的左端、
//     预览同步切换；拖动排序、拖两端裁剪、框选、分割、删除等
//   · 文字  素材库的「文本」类别提供常用样式，文字排在时间线的文字轨道上，
//           可以在预览里拖动位置，导出时按时间段叠加到成片里
//   · 返回、导出：macOS 上放在系统标题栏（只在剪辑界面显示），界面自身不再有顶栏；
//           Windows 没有这两个标题栏按钮，保留一行顶栏来放它们
//
// 时间线上的片段同时对应图片分析通道（最多前 9 个），所以空间视图里看到的就是
// 时间线上的素材。每一步可撤销的操作都会自动保存，重新打开应用后恢复。
//
// 数据只有一个 clips 数组，每个片段：
//   { id, path, name, isVideo, srcDuration, hasAudio, width, height,
//     tin, tout, speed, volume, fadeIn, fadeOut, rotation, flipH, flipV, scale, posX, posY,
//     cropL, cropT, cropR, cropB（裁剪框：从画面左、上、右、下裁掉的比例，未裁剪时为 0）}
// 视频：使用源时间 [tin, tout)，按 speed 变速；图片：显示 tout 秒。
// 撤销 / 重做采用快照方式：每次操作前记下整个时间线，回退时整体恢复。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX.ImageTools 1.0
import "ImageEd.js" as Ed

Item {
    id: ed

    // 外层的图片视图：提供素材库（pendingFiles）、文件对话框、排序菜单等
    property var host: null
    property alias libraryPanel: libraryPanel
    property alias previewPanel: previewPanel
    property alias clipEditorDialog: clipEditorDialog
    property alias timelinePanel: timelinePanel
    property alias inspectorPanel: inspectorPanel
    // 一次导出结束。ok 表示是否成功；path 为保存路径（失败时为空）；
    // message 为可直接展示的文字；sizeText 为成片时长与尺寸（如 "12.5 秒 · 1920 × 1080"）。
    signal exportFinished(bool ok, string path, string message, string sizeText)
    // 「导出当前画面为图片」结束，参数含义同上（sizeText 为图片尺寸，如 "1920 × 1080 像素"）
    signal frameExportFinished(bool ok, string path, string message, string sizeText)

    // ── 时间线数据 ──
    property var clips: []
    // 选中的片段序号（升序）
    property var selection: []
    // ── 文字（叠加在画面上方的一层，可以和主轨道上的片段错开摆放）──
    // 每条文字：{ id, start, dur, text, size, color, bold, outline, x, y }
    //   start / dur  在时间线上的起点与时长（秒）
    //   size         字号（导出画面上的像素）
    //   outline      描边颜色（"" 表示不描边）
    //   x, y         相对画面中心的偏移，取画面宽高的比例（0 = 居中）
    property var texts: []
    // 选中的文字序号；-1 表示没有选中
    property int selectedText: -1
    // 单选时的序号；没有选中或选中多个时为 -1
    readonly property int selected: selection.length === 1 ? selection[0] : -1
    // 播放位置（秒，从时间线开头算起）
    property real playhead: 0
    property bool playing: false
    property int playingIndex: -1
    property bool loop: false
    property bool snap: true
    // 时间线缩放：每秒对应的像素数
    property real pxPerSec: 30

    // ── 草稿参数 ──
    property string draftName: ""
    property int fps: 30
    property string exportSize: "auto"     // auto = 跟随第一个视频片段的分辨率
    property string exportBg: "black"      // black / white
    property real imageDuration: 3         // 新加入时间线的图片默认显示时长
    property bool exporting: false
    property real exportRatio: 0
    property bool exportDialogOpen: false
    // 最近一次导出成功的文件路径：导出设置弹窗里的「打开所在文件夹」按钮使用
    property string lastExportPath: ""
    // 正在导出当前画面为图片：期间预览区不再取视频帧（取帧一次只能处理一个请求，会互相打断）
    property bool frameExportBusy: false

    // ── 界面布局 ──
    property bool analysisView: false      // 预览区显示「空间视图」
    // 用户点了「返回」：由外层（图片模块 → 主界面）决定回到哪里
    //（入口有两个：顶栏的返回按钮，或 macOS 系统标题栏的返回按钮）
    signal backRequested()
    // 用户点了左侧栏底部的用户图标：由外层打开账号面板
    signal accountRequested()
    // 「导出」是否由应用标题栏提供：macOS = 系统标题栏原生按钮，Windows = 自绘标题栏按钮（AppMenuBar.qml）。
    // 现在所有平台都为 true，剪辑页自己的顶栏始终收起。
    // 返回主界面统一用左侧栏的主页图标，标题栏不放返回按钮。
    readonly property bool titleBarButtons: true
    property bool immersive: false         // 隐藏两侧面板与时间线，让预览区占满
    property real libWidth: 300
    property real inspWidth: 320
    property real timelineHeight: 160
    // 右侧面板被手动收起（面板上的收起按钮；预览区标题栏上有重新展开的按钮）
    property bool inspectorHidden: false
    // 右侧面板当前显示的一页：props = 属性（草稿参数 / 素材 / 片段 / 文字），info = 图片信息
    property string inspectorTab: "props"
    // 窗口太窄时右侧面板自动让位，保证中间的预览区可用
    readonly property bool inspectorVisible: !inspectorHidden && width - libWidth - inspWidth >= 340
    property string notice: ""

    readonly property bool editing: !exporting
    readonly property bool canUndo: _undo.length > 0
    readonly property bool canRedo: _redo.length > 0
    readonly property string inspectorMode: selection.length > 0 ? "clip"
                                       : (selectedText >= 0 ? "text"
                                       : (host && host._selectedCount() === 1 ? "media" : "draft"))
    // 时间线当前所在的轨道位置上显示的文字（播放位置落在其时间范围内的文字）
    function textsAt(t) {
        const out = []
        for (let i = 0; i < texts.length; ++i)
            if (t >= texts[i].start - 0.0005 && t < texts[i].start + texts[i].dur - 0.0005) out.push(i)
        return out
    }
    // 正在输入文字（草稿名称等）时，不响应剪辑用的快捷键
    readonly property bool typing: {
        const f = Window.activeFocusItem
        return !!(f && f.hasOwnProperty("cursorPosition"))
    }
    // 结束文字输入：把焦点从当前输入框（素材搜索、草稿名称、文字内容等）移走。
    // 输入框一旦获得焦点，键盘输入会一直进入它、剪辑快捷键全部失效；所以在输入框以外
    // 的区域按下鼠标时调用它，让键盘立刻回到剪辑操作。输入框自己的点击不受影响
    //（它们在获得焦点之前调用，或本来就不再把焦点交给输入框）。
    // 焦点转移到一个不可见的占位元素上，不改变任何可见状态
    function endTextEditing() {
        if (!typing) return
        focusRelay.focus = true
    }

    // 内部状态
    property var _undo: []
    property var _redo: []
    property var _clipboard: []
    property int _nextId: 1
    // 下一个新片段的加入顺序号（见 seqOf）
    property int _nextSeq: 1
    property var _probeCache: ({})      // 路径 → 探测信息
    property var _probeQueue: []        // 等待探测的视频
    property var _thumbs: ({})          // 视频路径 → 缩略图
    property int _thumbVer: 0
    property var _frameThumbs: ({})      // 「视频路径@时间点」→ 是否已拿到该时刻的缩略图
    // 时间线铺满缩略图用：请求视频在 time 秒处的一帧（同一时刻只请求一次）
    function requestFrameThumb(path, time) {
        const key = path + "@" + time.toFixed(2)
        if (_frameThumbs[key] !== undefined) return
        const t = Object.assign({}, _frameThumbs)
        t[key] = false
        _frameThumbs = t
        if (!media.isVideoFile(path)) { _markFrameThumbMissing(key); return }
        media.requestFrameThumb(path, time, 240)
    }
    function _markFrameThumbMissing(key) {
        const t = Object.assign({}, _frameThumbs)
        t[key] = null
        _frameThumbs = t
        _thumbVer++
    }
    property var _thumbQueue: []
    property int _thumbReq: 0
    // 从素材库拖向时间线的素材 { paths, x, y }（坐标为工作区内坐标）
    property var _drag: null

    MediaEdit { id: media }
    // 取帧、导出用的底层对象（预览区也要用它取视频画面）
    property alias mediaEngine: media

    // ── 时间计算 ──
    function displayDur(c) {
        return c.isVideo ? Math.max(0.05, (c.tout - c.tin) / (c.speed || 1)) : Math.max(0.05, c.tout)
    }
    // 片段所在的轨道：0 = 中间那一行；大于 0 = 上方第几层；小于 0 = 下方第几层。
    // 所有轨道行为完全一致（自己的 start、自由拖动、磁吸、预览与导出），轨道只决定时间线里的行位置，
    // 不决定叠放顺序：所有片段按加入先后 seq 叠放，后加入的在上层。
    // 有效宽/高缩放：scaleX/scaleY 支持独立宽高拉伸；未设置时回退到统一的 scale。
    function scaleXOf(c) { return c ? (c.scaleX !== undefined ? (c.scaleX || 1) : (c.scale || 1)) : 1 }
    function scaleYOf(c) { return c ? (c.scaleY !== undefined ? (c.scaleY || 1) : (c.scale || 1)) : 1 }
    function trackOf(c) { return c ? (c.track || 0) : 0 }
    // 仅用于时间线行位置/历史兼容；所有轨道的拖动、起点与导出规则完全相同
    function isOverlay(c) { return trackOf(c) !== 0 }
    // 片段加入时间线的先后：序号越小越早加入。显示与导出时，所有片段都按这个顺序叠放，
    // 后加入的盖在先加入的上面。分割出来的两部分沿用原片段的顺序；
    // 复制、粘贴出来的片段算重新加入的，排在最后
    function seqOf(c) { return c && typeof c.seq === "number" ? c.seq : 0 }
    // 主轨道上方用到的层数 / 下方用到的层数（所有片段里各自最大的层数）
    readonly property int laneCount: {
        let n = 0
        for (let i = 0; i < clips.length; ++i) n = Math.max(n, clips[i].track || 0)
        return n
    }
    readonly property int belowCount: {
        let n = 0
        for (let i = 0; i < clips.length; ++i) n = Math.max(n, -(clips[i].track || 0))
        return n
    }
    // 成片总时长 = 所有片段里最晚的结束时间（所有轨道行为一致，可自由摆放在任意起点，允许留空隙）
    function totalDuration() {
        let t = 0
        for (let i = 0; i < clips.length; ++i)
            t = Math.max(t, (clips[i].start || 0) + displayDur(clips[i]))
        return t
    }
    // 片段在时间线上的起点：所有轨道都使用片段自己的 start
    function clipStartOf(c) {
        return c ? (c.start || 0) : 0
    }
    function clipStart(index) {
        const c = clips[index]
        return c ? (c.start || 0) : 0
    }
    // 播放位置落在哪个片段里（所有轨道统一按 [start, start+dur) 匹配，重叠时后加入的在上；
    // 空隙时返回 -1）
    function clipIndexAt(t) {
        let last = -1, bestSeq = -Infinity
        for (let i = 0; i < clips.length; ++i) {
            const s = clipStart(i), e = s + displayDur(clips[i])
            if (t >= s - 0.0005 && t < e - 0.0005 && seqOf(clips[i]) >= bestSeq) {
                bestSeq = seqOf(clips[i]); last = i
            }
        }
        return last
    }
    // 这一刻显示的所有片段（含中间行），按加入时间线的先后叠放（后加入的在上层）
    function overlaysAt(t) {
        const list = []
        for (let i = 0; i < clips.length; ++i) {
            const c = clips[i]
            const s = clipStart(i)
            if (t >= s - 0.0005 && t < s + displayDur(c) - 0.0005) list.push(i)
        }
        list.sort(function(a, b) {
            const d = seqOf(clips[a]) - seqOf(clips[b])
            return d !== 0 ? d : a - b
        })
        return list
    }
    // 主轨道片段在时间线上的起始时间（自由起点，拖动中的片段由 tl.moving.t 直接显示）
    function displayStart(i) { return clipStart(i) }

    // ── 探测 ──
    // 界面显示只用缓存里的结果（只读，不触发探测），探测在素材库变化时预先完成。
    // 这样界面在读取结果时不会反过来改动缓存，避免循环绑定。
    function probeCached(path) {
        const p = _probeCache[path]
        if (p) return p
        return { ok: false, isVideo: media.isVideoFile(path), duration: 0, width: 0, height: 0, hasAudio: false }
    }
    // 实际探测：图片走图片模块的快速探测（只读文件头），视频才调用视频探测工具
    function _realProbe(path) {
        if (!media.isVideoFile(path)) {
            const p = ImageBridge.probeFile(path)
            if (p && Number(p.width) > 0 && Number(p.height) > 0)
                return { ok: true, isVideo: false, duration: 0, width: Number(p.width),
                         height: Number(p.height), hasAudio: false }
        }
        return media.probe(path)
    }
    // 取某个文件的探测结果；缓存里没有时立即探测
    function _probe(path) {
        if (_probeCache[path]) return _probeCache[path]
        const c = Object.assign({}, _probeCache)
        c[path] = _realProbe(path)
        _probeCache = c
        return c[path]
    }
    // 预先探测一批文件：图片立即完成；视频探测较慢，放进队列由定时器逐个处理，
    // 一次导入很多视频时界面不会卡住
    function preloadProbes(paths) {
        const c = Object.assign({}, _probeCache)
        let changed = false
        const queue = _probeQueue.slice()
        for (let i = 0; i < paths.length; ++i) {
            const p = paths[i]
            if (c[p]) continue
            if (media.isVideoFile(p)) {
                if (queue.indexOf(p) < 0) queue.push(p)
            } else {
                c[p] = _realProbe(p)
                changed = true
            }
        }
        _probeQueue = queue
        if (changed) _probeCache = c
        probePump.restart()
    }
    Timer {
        id: probePump
        interval: 60
        running: ed._probeQueue.length > 0
        repeat: true
        onTriggered: {
            if (ed._probeQueue.length === 0) return
            const path = ed._probeQueue[0]
            ed._probeQueue = ed._probeQueue.slice(1)
            if (ed._probeCache[path]) return
            const c = Object.assign({}, ed._probeCache)
            c[path] = ed._realProbe(path)
            ed._probeCache = c
        }
    }
    function _makeClip(path) {
        const info = _probe(path)
        if (!info || !info.ok) return null
        const isVideo = !!info.isVideo
        return { id: _nextId++, path: path, name: Ed.baseName(path), isVideo: isVideo,
                 srcDuration: info.duration || 0, hasAudio: !!info.hasAudio,
                 width: info.width || 0, height: info.height || 0,
                 tin: 0, tout: isVideo ? (info.duration || 0) : imageDuration, speed: 1,
                 volume: 1, fadeIn: 0, fadeOut: 0, rotation: 0, flipH: false, flipV: false,
                 scale: 1, scaleX: 1, scaleY: 1, posX: 0, posY: 0, cropL: 0, cropT: 0, cropR: 0, cropB: 0,
                 // 所在轨道：0 = 主轨道，不为 0 = 主轨道之外的第几层；start 为它在成片里的起点（秒）
                 track: 0, start: 0,
                 // 加入时间线的先后（见 seqOf）
                 seq: _nextSeq++ }
    }

    // ── 撤销 / 重做 ──
    function _snap() {
        return { clips: JSON.parse(JSON.stringify(clips)), sel: selection.slice(),
                 texts: JSON.parse(JSON.stringify(texts)), selText: selectedText }
    }
    function _commit(before) {
        let stack = _undo.concat([before])
        if (stack.length > 80) stack = stack.slice(stack.length - 80)
        _undo = stack
        _redo = []
        _afterChange()
    }
    function undo() {
        if (!editing || _undo.length === 0) return
        const st = _undo[_undo.length - 1]
        _undo = _undo.slice(0, -1)
        _redo = _redo.concat([_snap()])
        _apply(st)
    }
    function redo() {
        if (!editing || _redo.length === 0) return
        const st = _redo[_redo.length - 1]
        _redo = _redo.slice(0, -1)
        _undo = _undo.concat([_snap()])
        _apply(st)
    }
    function _apply(st) {
        clips = JSON.parse(JSON.stringify(st.clips))
        texts = JSON.parse(JSON.stringify(st.texts || []))
        selection = st.sel.filter(function(i) { return i >= 0 && i < clips.length })
        selectedText = st.selText >= 0 && st.selText < texts.length ? st.selText : -1
        playhead = Math.min(playhead, totalDuration())
        _afterChange()
    }
    // 上层轨道整理：空出来的层收起（上面的层依次下移）；主轨道变短后，
    // 超出成片末尾的上层片段往前挪回成片范围之内
    function _fixOverlays() {
        if (clips.length === 0) return
        const used = {}
        for (let i = 0; i < clips.length; ++i) used[clips[i].track || 0] = true
        const remap = {}
        let n = 0, m = 0
        for (let k = 1; k <= laneCount; ++k) if (used[k]) remap[k] = ++n
        for (let k = 1; k <= belowCount; ++k) if (used[-k]) remap[-k] = -++m
        const total = totalDuration()
        let changed = false
        const list = clips.slice()
        for (let i = 0; i < list.length; ++i) {
            const c = list[i]
            if (!isOverlay(c)) continue
            const patch = {}
            if (remap[c.track] !== c.track) patch.track = remap[c.track]
            if (patch.track !== undefined) {
                list[i] = Object.assign({}, c, patch)
                changed = true
            }
        }
        if (changed) clips = list
    }
    // 数据变化后的收尾：同步分析通道、自动保存、刷新预览
    function _afterChange() {
        _fixOverlays()
        selection = selection.filter(function(i) { return i >= 0 && i < clips.length })
        if (selectedText >= texts.length) selectedText = -1
        playhead = Math.max(0, Math.min(playhead, totalDuration()))
        _syncSlots()
        _saveLater.restart()
        // 播放中修改音量 / 静音：实时生效
        if (playing && playingIndex >= 0 && playingIndex < clips.length) {
            const c = clips[playingIndex]
            if (c.isVideo) media.setPreviewVolume(c.volume === undefined ? 1 : c.volume, c.volume === 0)
        }
        if (!playing) previewPanel.refresh()
    }

    // ── 加入时间线 ──
    // 从时间线开头算起，时间 t 处应该插在第几个片段之前。
    // 时间线是首尾相接的，素材只能插在片段的边界上：落点在某个片段的前一半
    // 就插在它前面，后一半就插在它后面。
    // 返回片段在 clips 里的序号（新片段插在它之前）；只看主轨道上的片段，主轨道为空时为 0
    function insertIndexAt(t) {
        let acc = 0, last = -1
        for (let i = 0; i < clips.length; ++i) {
            if (isOverlay(clips[i])) continue
            const d = displayDur(clips[i])
            if (t < acc + d) return t - acc < d / 2 ? i : i + 1
            acc += d
            last = i
        }
        return last + 1
    }
    // 磁吸：把时间 t 吸附到最近的片段边界或播放位置（容差内），返回吸附后的时间。
    // 片段边界包括主轨道上片段之间的衔接处，以及上层轨道片段的起点与终点
    function snapTime(t) {
        if (!snap) return t
        const tol = 8 / pxPerSec
        const marks = [0, playhead]
        for (let i = 0; i < clips.length; ++i) {
            const s = clipStart(i), e = s + displayDur(clips[i])
            marks.push(s, e)
        }
        let best = tol, out = t
        for (let k = 0; k < marks.length; ++k)
            if (Math.abs(marks[k] - t) < best) { best = Math.abs(marks[k] - t); out = marks[k] }
        return out
    }
    // 把素材加到时间线。atTime >= 0 时插到该时间处（自动吸附到片段边界），
    // 否则加到时间线末尾。track 不为 0 时放到主轨道之外的第几层（大于 0 在上方，小于 0 在下方），
    // 从 atTime 起依次排开，起点同样吸附；该位置上已经有片段时改放到新的一层（见 freeTrack）；
    // 主轨道上还没有片段时改为加到主轨道。新加入的片段会被选中，播放位置移到它们上。
    function addClips(paths, atTime, track) {
        if (!editing) return []
        pause()
        const made = []
        for (let i = 0; i < paths.length; ++i) {
            if (!Fs.fileExists(paths[i])) continue
            const c = _makeClip(paths[i])
            if (c) made.push(c)
        }
        if (made.length === 0) {
            showNotice("这些文件无法识别，没有加入时间线")
            return []
        }
        const before = _snap()
        const list = clips.slice()
        const sel = []
        let at = atTime >= 0 ? Math.max(0, atTime) : totalDuration()
        let curTrack = track === undefined ? 0 : (track || 0)
        for (let i = 0; i < made.length; ++i) {
            const c = made[i]
            const dur = displayDur(c)
            // 按专业剪辑软件的插入规则落点：不重叠；落在片段上就吸到它的前/后边界，
            // 放不下时只把后续片段右推刚好够的距离
            const plan = planPlacement(list, -1, curTrack, snapPlacementStart(list, -1, curTrack, at, dur), dur)
            const st = plan.start
            const shifts = plan.shifts
            for (const key in shifts) {
                const idx = Number(key)
                list[idx] = Object.assign({}, list[idx], { start: shifts[key] })
            }
            c.start = st
            c.track = curTrack
            list.push(c)
            sel.push(list.length - 1)
            at = c.start + dur
        }
        clips = list
        selection = sel
        playhead = made[0].start
        _commit(before)
        return sel
    }
    // 从素材库加入（双击或点 +）
    function addFromLibrary(paths) { return addClips(paths, playhead) }
    // 把第 from 个片段移到第 to 个位置；返回它移动后的序号
    function moveClip(from, to, before) {
        if (from === to) { _afterChange(); return from }
        const list = clips.slice()
        const c = list.splice(from, 1)[0]
        list.splice(to, 0, c)
        clips = list
        selection = [to]
        _commit(before)
        return to
    }
    // 第 track 层在 [start, start + dur) 这段时间里，除了 exclude 指定的片段外是否已经有片段
    function laneOccupied(track, start, dur, exclude) {
        for (let i = 0; i < clips.length; ++i) {
            if (i === exclude || trackOf(clips[i]) !== track) continue
            const s = clipStart(i)
            if (start < s + displayDur(clips[i]) - 0.0005 && s < start + dur - 0.0005) return true
        }
        return false
    }
    function laneHasAnyClip(track) {
        for (let i = 0; i < clips.length; ++i)
            if (trackOf(clips[i]) === track) return true
        return false
    }
    function freeEmptyTrack(track) {
        const side = track > 0 ? 1 : -1
        const max = timelinePanel.maxLanes
        const startK = track === 0 ? 1 : Math.abs(track)
        for (let k = startK; k <= max; ++k) {
            const cand = side * k
            if (!laneHasAnyClip(cand)) return cand
        }
        return side * max
    }
    function freeEmptyTrackIn(list, track) {
        const side = track > 0 ? 1 : -1
        const max = timelinePanel.maxLanes
        const startK = track === 0 ? 1 : Math.abs(track)
        for (let k = startK; k <= max; ++k) {
            const cand = side * k
            let used = false
            for (let i = 0; i < list.length; ++i)
                if (trackOf(list[i]) === cand) { used = true; break }
            if (!used) return cand
        }
        return side * max
    }
    // 与 laneOccupied 相同，但检查指定列表（addClips 尚未写回 clips 时用）
    function laneOccupiedIn(list, track, start, dur, exclude) {
        for (let i = 0; i < list.length; ++i) {
            if (i === exclude || trackOf(list[i]) !== track) continue
            const s = clipStartOf(list[i], i)
            if (start < s + displayDur(list[i]) - 0.0005 && s < start + dur - 0.0005) return true
        }
        return false
    }
    function freeTrackIn(list, track, start, dur, exclude) {
        const side = track > 0 ? 1 : -1
        const max = timelinePanel.maxLanes
        for (let k = Math.max(1, Math.abs(track)); k <= max; ++k) {
            const cand = side * k
            if (!laneOccupiedIn(list, cand, start, dur, exclude)) return cand
        }
        return side * max
    }
    // 把一个片段放到第 track 层（大于 0 在主轨道上方，小于 0 在下方）时实际应放的层：
    // 这一层在该时间段内没有其它片段就用这一层；已经有的话改放同一侧更靠外的一层
    //（上方的往上找、下方的往下找），让同一时刻显示的片段尽量各占一层、在时间线上互不遮挡。
    // 各侧层数已满（maxLanes）时仍放在原定的那一层
    function freeTrack(track, start, dur, exclude) {
        const side = track > 0 ? 1 : -1
        const max = timelinePanel.maxLanes
        for (let k = Math.max(1, Math.abs(track)); k <= max; ++k) {
            const cand = side * k
            if (!laneOccupied(cand, start, dur, exclude)) return cand
        }
        return side * max
    }
    // 所有轨道共用的起点吸附：起点或终点靠近其它片段的边界/播放位置/0/末尾时贴齐
    function snapOverlayStart(t, dur, exclude) {
        let out = Math.max(0, t)
        if (!snap) return out
        const tol = 8 / pxPerSec
        const marks = [0, playhead, totalDuration()]
        for (let i = 0; i < clips.length; ++i) {
            if (i === exclude) continue
            marks.push(clipStart(i), clipStart(i) + displayDur(clips[i]))
        }
        let best = tol
        for (let k = 0; k < marks.length; ++k) {
            const m = marks[k]
            if (m < -0.0005) continue
            if (Math.abs(m - out) < best) { best = Math.abs(m - out); out = m }
            if (Math.abs(m - (out + dur)) < best) { best = Math.abs(m - (out + dur)); out = m - dur }
        }
        return Math.max(0, out)
    }
    // 拖动已有片段：写回被拖片段的起点/轨道；shifts 是插入时被迫右推的同轨片段（可为空），
    // 和被拖片段在同一次撤销里提交。
    function dropClip(index, track, start, before, shifts) {
        const c = clips[index]
        if (!c) return index
        const t = track === undefined ? trackOf(c) : (track || 0)
        let s = Math.max(0, start)
        let push = shifts
        if (push === undefined) {
            const dur = displayDur(c)
            const sn = snapPlacementStart(clips, index, t, s, dur)
            const dir = t !== trackOf(c) ? 0 : (sn < clipStart(index) - 0.0005 ? -1 : (sn > clipStart(index) + 0.0005 ? 1 : 0))
            const plan = planPlacement(clips, index, t, sn, dur, dir)
            s = plan.start
            push = plan.shifts
        }
        let changed = (t !== trackOf(c)) || Math.abs(s - (c.start || 0)) >= 0.0005
        for (const k in push) if (Math.abs(push[k] - (clips[k].start || 0)) >= 0.0005) changed = true
        if (!changed) { _afterChange(); return index }
        _setClip(index, { start: s, track: t })
        for (const k in push) _setClip(Number(k), { start: push[k] })
        _commit(before)
        return index
    }

    // ── 选中 ──
    function clickClip(index, mods) {
        const ctrl = (mods & Qt.ControlModifier) !== 0 || (mods & Qt.MetaModifier) !== 0
        const shift = (mods & Qt.ShiftModifier) !== 0
        if (shift && selection.length > 0) {
            const a = Math.min(selection[0], index), b = Math.max(selection[selection.length - 1], index)
            const s = []
            for (let i = a; i <= b; ++i) s.push(i)
            selection = s
        } else if (ctrl) {
            const s = selection.slice()
            const at = s.indexOf(index)
            if (at >= 0) s.splice(at, 1)
            else { s.push(index); s.sort(function(x, y) { return x - y }) }
            selection = s
        } else {
            selection = [index]
        }
        if (host) host._clearSelection()
        selectedText = -1
    }
    // 让预览显示第 i 个片段：暂停播放，播放位置对齐到它的左端。
    // 单击片段、拖动排序后调用。播放中如果不先暂停，播放位置跳过去之后会继续前进，
    // 几秒后又进入下一个片段，看起来就像没有切换
    function focusClip(i) {
        if (i < 0 || i >= clips.length) return
        pause()
        playhead = clipStart(i)
    }
    // 让预览显示第 i 条文字：暂停播放，播放位置对齐到它的左端（预览只显示播放位置处的文字）
    function focusText(i) {
        if (i < 0 || i >= texts.length) return
        pause()
        playhead = texts[i].start
    }
    function selectAll() {
        const s = []
        for (let i = 0; i < clips.length; ++i) s.push(i)
        selection = s
    }

    // ── 剪映式片段编辑：弹窗里做裁剪 / 旋转 / 翻转，确认后生成独立片段 ──
    // 与剪映、Premiere 等非编软件一致：非破坏性，不写磁盘新文件、不重编码，
    // 结果作为一条新的片段记录（新 id / seq，带独立裁剪与旋转参数）加入时间线，
    // 原片段保留；预览与导出都按新片段的参数渲染，可撤销。
    property int editClipIndex: -1
    property bool editDialogOpen: false
    function openClipEditor(idx) {
        if (!editing || idx < 0 || idx >= clips.length) return
        editClipIndex = idx
        selection = [idx]
        pause()
        editDialogOpen = true
    }
    // 在弹窗里确认编辑：生成一条新片段（独立 id / seq），替换原片段并保留原片段在素材库里
    function commitClipEdit(patch) {
        if (!editing || editClipIndex < 0 || editClipIndex >= clips.length) { editDialogOpen = false; return }
        const i = editClipIndex
        const c = clips[i]
        const merged = Object.assign({}, c, patch)
        // 给编辑后的片段分配新 id / seq：等同一条独立的新素材进入时间线
        merged.id = _nextId++
        merged.seq = _nextSeq++
        merged.name = (c.name || "未命名") + " · 编辑"
        const before = _snap()
        const a = clips.slice()
        a[i] = merged
        clips = a
        _commit(before)
        editDialogOpen = false
        showNotice("已完成编辑，原片段仍保留，可撤销")
    }
    function cancelClipEdit() {
        editDialogOpen = false
        editClipIndex = -1
    }

    // ── 片段操作（都会记入撤销历史）──
    function _setClip(i, patch) {
        const a = clips.slice()
        a[i] = Object.assign({}, a[i], patch)
        clips = a
    }
    function patchClip(i, patch) {
        if (!editing || i < 0 || i >= clips.length) return
        const c = clips[i]
        let changed = false
        for (const k in patch) if (c[k] !== patch[k]) changed = true
        if (!changed) return
        const before = _snap()
        _setClip(i, patch)
        _commit(before)
    }
    // 同时修改多个片段（多选时）
    function patchSelected(patch) {
        if (!editing || selection.length === 0) return
        const before = _snap()
        for (let i = 0; i < selection.length; ++i) _setClip(selection[i], patch)
        _commit(before)
    }

    // ── 拼图：保持素材各自比例、边界紧贴，并自适应画面比例 ──
    // 先把素材按「统一行高、同一行高度一致、宽度按各自比例、相邻边界紧贴」排好，
    // 算出拼合内容的实际宽高比，再把画布比例自适应成这个比例（分辨率取偶数），
    // 最后按比例缩放所有素材，使拼好的内容正好贴合画面，不留大片黑边。
    // 行列只决定每行最多放几个、最多几行；不因素材数量强行改写。
    // 所有片段同时显示：起点都对齐到 0，最长的素材留在主轨道（决定成片时长），
    // 其余依次放到主轨道上方的各层。可撤销。
    // 顺序：有选中片段时只排选中的（按时间线先后），否则排全部
    function applyCollage(rows, cols) {
        if (!editing || clips.length === 0) return
        const picked = selection.length > 0 ? selection.slice().sort(function(a, b) { return a - b }) : []
        const order = []
        for (let i = 0; i < clips.length; ++i)
            if (picked.length === 0 || picked.indexOf(i) >= 0) order.push(i)
        const n = order.length
        if (n === 0) return
        if (n > 7) { showNotice("拼图最多支持 7 个素材，请先删除多余的片段"); return }
        // 每行最多放 cols 个；行数按素材数量，最多不超过所选行数之外太多
        rows = Math.max(1, Math.ceil(n / cols))
        // 成片时长 = 主轨道的长度，上层轨道的片段只能显示在主轨道的时间范围内。
        // 把最长的素材排在最前面（留在主轨道），成片时长以它为准
        let longestIdx = 0
        for (let k = 1; k < n; ++k)
            if (displayDur(clips[order[k]]) > displayDur(clips[order[longestIdx]])) longestIdx = k
        if (longestIdx > 0) {
            const first = order[0]
            order[0] = order[longestIdx]
            order[longestIdx] = first
        }
        // 每个素材在画面方向上的宽高比（旋转 90° / 270° 时宽高互换）
        const ratio = []
        for (let k = 0; k < n; ++k) {
            const c = clips[order[k]]
            let sw = c.width > 0 ? c.width : 1280, sh = c.height > 0 ? c.height : 720
            const rot = ((Math.round(c.rotation || 0) % 360) + 360) % 360
            if (rot === 90 || rot === 270) { const t = sw; sw = sh; sh = t }
            ratio.push(sw / Math.max(1, sh))
        }
        // 每行素材数
        const rowCounts = []
        for (let k = 0; k < n; k += cols) rowCounts.push(Math.min(cols, n - k))
        // 以统一行高 h 排：每行总宽 = h × 该行素材宽高比之和；拼合内容高度 = h × 行数
        // → 拼合内容的宽高比 = maxRowSum / rowCounts.length，与具体 h 无关
        let maxRowSum = 0
        for (let r = 0; r < rowCounts.length; ++r) {
            let sum = 0
            for (let c = 0; c < rowCounts[r]; ++c) sum += ratio[r * cols + c]
            maxRowSum = Math.max(maxRowSum, sum)
        }
        const contentRatio = maxRowSum / rowCounts.length
        // 自适应画布比例：取最大边不超过 2560、短边不超过 1920 的偶数分辨率，
        // 使画面比例 = 拼合内容比例（允许导出视频要求的偶数宽高）
        let CW, CH
        if (contentRatio >= 1) {
            CW = Math.round(2560 / 2) * 2
            CH = Math.round(CW / contentRatio / 2) * 2
        } else {
            CH = Math.round(2560 / 2) * 2
            CW = Math.round(CH * contentRatio / 2) * 2
        }
        // 控制短边不要过大（≤1920），按比例同步缩小
        const shortSide = Math.min(CW, CH), longSide = Math.max(CW, CH)
        if (shortSide > 1920) {
            const k = 1920 / shortSide
            CW = Math.round(CW * k / 2) * 2
            CH = Math.round(CH * k / 2) * 2
        }
        const W = Math.max(2, CW), H = Math.max(2, CH)
        // 画布尺寸变化后，预览与导出同步按自适应比例走
        exportSize = W + "x" + H
        // 拼合内容正好贴合画布：统一行高 = 画布高 / 行数；最宽一行宽度 = 画布宽
        const rowH = H / rowCounts.length
        let top = 0
        const rowTop = []
        for (let r = 0; r < rowCounts.length; ++r) { rowTop.push(top); top += rowH }
        const longest = displayDur(clips[order[0]])
        const before = _snap()
        for (let k = 0; k < n; ++k) {
            const i = order[k]
            const c = clips[i]
            const r = Math.floor(k / cols), inRow = k - r * cols
            // 这一行各素材的宽度与横向起点（同行素材左右紧贴，整体横向居中）
            let rowW = 0
            for (let q = 0; q < rowCounts[r]; ++q) rowW += rowH * ratio[r * cols + q]
            let left = (W - rowW) / 2
            for (let q = 0; q < inRow; ++q) left += rowH * ratio[r * cols + q]
            const w = rowH * ratio[k], h = rowH
            const cx = left + w / 2 - W / 2, cy = rowTop[r] + h / 2 - H / 2
            // 素材等比适配到画布的尺寸；按目标尺寸反推 scale
            const fitW = Math.min(W, H * ratio[k]), fitH = fitW / ratio[k]
            const scale = h / fitH
            const patch = { scale: scale, scaleX: scale, scaleY: scale, posX: cx / W, posY: cy / H,
                            cropL: 0, cropT: 0, cropR: 0, cropB: 0,
                            start: 0, track: k === 0 ? 0 : k }
            // 每个片段都显示到成片结束：图片直接改显示时长；视频最多到源文件结尾
            if (displayDur(c) < longest) {
                if (c.isVideo) {
                    const speed = c.speed || 1
                    const maxOut = Math.min(c.srcDuration || Infinity, c.tin + longest * speed)
                    if (maxOut > c.tout) patch.tout = maxOut
                } else patch.tout = longest
            }
            _setClip(i, patch)
        }
        _commit(before)
        pause()
        playhead = 0
        showNotice("已自适应 " + W + "×" + H + " 拼好，可直接导出")
    }
    function splitAtPlayhead() {
        if (!editing) return
        // 先看选中的片段里有没有包含播放位置的；都没有时（或没有选中）分割播放位置所在的片段
        let list = selection.filter(function(i) {
            const local = playhead - clipStart(i)
            return local >= 0.05 && local < displayDur(clips[i]) - 0.05
        })
        if (list.length === 0 && clipIndexAt(playhead) >= 0) list.push(clipIndexAt(playhead))
        pause()
        const before = _snap()
        let made = 0
        const sel = []
        for (let k = list.length - 1; k >= 0; --k) {
            const i = list[k]
            const c = clips[i]
            const local = playhead - clipStart(i)
            // 播放位置太靠近片段两端时不分割，避免产生看不见的碎片段
            if (local < 0.05 || displayDur(c) - local < 0.05) continue
            const a = Object.assign({}, c)
            // 切出来的后半段（沿用原片段的加入顺序）；主轨道之外的片段要把起点挪到切分处
            const b = isOverlay(c)
                    ? Object.assign({}, c, { id: _nextId++, start: (c.start || 0) + local })
                    : Object.assign({}, c, { id: _nextId++ })
            if (c.isVideo) {
                const t = Math.min(c.tout, c.tin + local * (c.speed || 1))
                a.tout = t
                b.tin = t
            } else {
                a.tout = local
                b.tout = displayDur(c) - local
            }
            const arr = clips.slice()
            arr.splice(i, 1, a, b)
            clips = arr
            sel.push(i + 1)
            ++made
        }
        if (made === 0) return
        sel.sort(function(x, y) { return x - y })
        // 分割后选中切出来的后半段（与常见剪辑软件一致）
        selection = sel
        _commit(before)
    }
    function removeSelected() {
        if (!editing || selection.length === 0) return
        pause()
        const before = _snap()
        const set = {}
        for (let i = 0; i < selection.length; ++i) set[selection[i]] = true
        const keep = []
        for (let i = 0; i < clips.length; ++i) if (!set[i]) keep.push(clips[i])
        const first = selection[0]
        clips = keep
        selection = keep.length > 0 ? [Math.min(first, keep.length - 1)] : []
        playhead = Math.min(playhead, totalDuration())
        _commit(before)
    }
    function duplicateSelected(stacked) {
        if (!editing || selection.length === 0) return
        const before = _snap()
        const list = clips.slice()
        const sel = []
        const tail = []
        let at = selection[selection.length - 1] + 1
        for (let k = 0; k < selection.length; ++k) {
            const src = clips[selection[k]]
            const c = Object.assign({}, src, { id: _nextId++, seq: _nextSeq++ })
            if (stacked) {
                // 复制并叠放：副本与原片段同轨道、同一起点、同时长，直接盖在它上面
                //（seq 最新 = 最上层）。多选时都叠放到各自原片段上
                c.start = src.start || 0
                tail.push(c)
            } else if (isOverlay(src)) {
                // 上层轨道上的片段：在同一层紧接在原片段后面；后面放不下时留在原处
                const end = (src.start || 0) + displayDur(src)
                c.start = end + displayDur(src) <= totalDuration() ? end : (src.start || 0)
                tail.push(c)
            } else {
                list.splice(at, 0, c)
                sel.push(at)
                ++at
            }
        }
        // 上层轨道上的副本放到数组末尾，免得打乱上面算好的序号
        for (let k = 0; k < tail.length; ++k) {
            list.push(tail[k])
            sel.push(list.length - 1)
        }
        sel.sort(function(x, y) { return x - y })
        clips = list
        selection = sel
        _commit(before)
        // 叠放复制：播放位置对齐到副本左端，预览立即显示叠放效果
        if (stacked && sel.length > 0) focusClip(sel[sel.length - 1])
    }
    function copySelected() {
        if (selection.length === 0) return
        _clipboard = JSON.parse(JSON.stringify(selection.map(function(i) { return clips[i] })))
        showNotice("已复制 " + _clipboard.length + " 个片段")
    }
    function paste() {
        if (!editing || _clipboard.length === 0) return
        const before = _snap()
        const list = clips.slice()
        const sel = []
        const tail = []
        // 主轨道上还没有片段时，粘贴的片段一律放到主轨道上
        const total = totalDuration()
        let at = selection.length > 0 ? selection[selection.length - 1] + 1 : insertIndexAt(playhead)
        // 剪贴板里上层轨道片段中最早的起点：粘贴后整体平移到播放位置
        let firstStart = Infinity
        for (let k = 0; k < _clipboard.length; ++k)
            if (isOverlay(_clipboard[k])) firstStart = Math.min(firstStart, _clipboard[k].start || 0)
        for (let k = 0; k < _clipboard.length; ++k) {
            const src = _clipboard[k]
            const c = Object.assign({}, src, { id: _nextId++, seq: _nextSeq++ })
            if (isOverlay(src) && total > 0) {
                c.start = Ed.clamp(playhead + ((src.start || 0) - firstStart), 0, Math.max(0, total - displayDur(c)))
                tail.push(c)
            } else {
                c.track = 0; c.start = 0
                list.splice(at, 0, c)
                sel.push(at)
                ++at
            }
        }
        for (let k = 0; k < tail.length; ++k) {
            list.push(tail[k])
            sel.push(list.length - 1)
        }
        sel.sort(function(x, y) { return x - y })
        clips = list
        selection = sel
        _commit(before)
    }
    function clearTimeline() {
        if (!editing || clips.length === 0) return
        pause()
        const before = _snap()
        clips = []
        texts = []
        selection = []
        selectedText = -1
        playhead = 0
        _commit(before)
        showNotice("时间线已清空（可撤销）")
    }

    // ── 视频缩略图 ──
    // 结果放在 _thumbs[路径] 里；取不到的记为 null，避免反复请求
    function requestVideoThumb(path) {
        if (_thumbs[path] !== undefined) return
        // 图片的缩略图由图片模块直接解码（时间线会显示它），不需要经过视频工具
        if (!media.isVideoFile(path)) { _markThumbMissing(path); return }
        media.requestThumb(path, 240)
    }
    // 取不到缩略图的文件记为 null，避免反复请求
    function _markThumbMissing(path) {
        const t = Object.assign({}, _thumbs)
        t[path] = null
        _thumbs = t
        _thumbVer++
    }

    // ── 从素材库拖到时间线 ──
    // 素材库和时间线在同一个窗口里，这里用工作区自己的拖拽（一个跟随指针的缩略图 +
    // 时间线上的插入提示线），不经过系统的拖放，松手时按指针位置加入时间线。
    function beginLibraryDrag(paths, thumb, isVideo) {
        pause()
        _drag = { paths: paths.slice(), thumb: thumb, isVideo: isVideo, x: 0, y: 0 }
    }
    // x, y 为工作区坐标。落点所在的轨道由时间线面板按纵坐标判断：0 = 主轨道，
    // 大于 0 = 主轨道上方第几层，小于 0 = 主轨道下方第几层，等于 dropNone = 不在时间线上
    function updateDrag(x, y) {
        if (!_drag) return
        // 素材加入时间线后的时长（时间线显示落点提示用）
        let dur = _drag.dur
        if (dur === undefined) {
            const info = probeCached(_drag.paths[0])
            dur = info && info.isVideo ? (info.duration || 1) : imageDuration
        }
        _drag = Object.assign({}, _drag, { x: x, y: y, dur: dur })
        const tl = timelinePanel
        if (!tl.containsEd(x, y)) { tl.insertT = -1; tl.dropLane = tl.dropNone; return }
        const p = ed.mapFromItem(tl, 0, 0)
        let lane = tl.dropLaneAt(y - p.y)
        // 不把落点映射到"尚未存在的中间层"：只有最上面/最下面的空白才新建层，
        // 已存在的中间层则按指针位置精确命中（避免拖到空旷处总跳到新建层）。
        if (lane > ed.laneCount) lane = Math.min(tl.maxLanes, ed.laneCount + 1)
        if (lane < -ed.belowCount) lane = -Math.min(tl.maxLanes, ed.belowCount + 1)
        let t = Math.max(0, (x - p.x - tl.originX + tl.flickContentX()) / pxPerSec)
        if (lane !== tl.dropNone) {
            // 与 addClips 同一套落点规则，提示线显示的就是松手后的真实位置
            t = planPlacement(clips, -1, lane, snapPlacementStart(clips, -1, lane, t, dur), dur).start
        }
        tl.dropLane = lane
        tl.insertT = lane === tl.dropNone ? -1 : t
    }
    function endDrag() {
        if (!_drag) return
        const paths = _drag.paths
        const t = timelinePanel.insertT
        const lane = timelinePanel.dropLane
        _drag = null
        timelinePanel.insertT = -1
        timelinePanel.dropLane = timelinePanel.dropNone
        // lane 就是片段要放在的轨道（0 = 主轨道）
        if (t >= 0) addClips(paths, t, lane)
    }
    function cancelDrag() {
        _drag = null
        timelinePanel.insertT = -1
        timelinePanel.dropLane = timelinePanel.dropNone
    }

    // ── 专业剪辑软件的落点规则（拖动已有片段 / 从素材库拖入共用）──
    // · 同一轨道绝不重叠；能放进空隙就放进空隙，其他片段原地不动；
    // · 落点中心落在某个片段上：按前半/后半吸到它的前边界或后边界（插入点），
    //   放不下时只把被撞到的后续片段依次右推「刚好够」的距离（保留它们之间原有的空隙）；
    // · 落点在空隙里但空隙不够大：贴着空隙左边界放，把后面的片段右推「刚好够」的距离。
    function planPlacement(list, exclude, track, rawStart, dur, dir) {
        const eps = 0.0005
        const others = []
        for (let k = 0; k < list.length; ++k) {
            if (k === exclude || trackOf(list[k]) !== track) continue
            const st = clipStartOf(list[k])
            others.push({ idx: k, s: st, e: st + displayDur(list[k]) })
        }
        others.sort(function(a, b) { return a.s - b.s })
        const raw = Math.max(0, rawStart)
        let overlap = false
        for (let k = 0; k < others.length; ++k)
            if (raw < others[k].e - eps && others[k].s < raw + dur - eps) { overlap = true; break }
        let S = raw
        if (overlap) {
            // 与别的片段重叠：按「重叠最深的那一片段」定插入点——判定点落在它的前半段就吸到它的
            // 前边界（片段停靠在它左边，它和后面的都不动），落在后半段就吸到它的后边界（插入到它
            // 和下一个之间，仅把它后面的顺延）。素材库拖入同理。这样向右轻碰一组片段时只会停靠，
            // 不会把整组推远。
            // 判定点：向左拖用左边缘（这样才能插到最前面——落点最小为 0 时中心永远到不了
            // 首片段的前半段）；向右拖或没有方向（素材库拖入）用落点中心。
            const judge = dir < 0 ? raw : raw + dur / 2
            let hit = -1, deepest = -1
            for (let k = 0; k < others.length; ++k) {
                const o = others[k]
                if (judge >= o.s - eps && judge < o.e - eps) { hit = k; break }
            }
            if (hit < 0) {
                // 判定点没落在任何片段里（片段比落点还宽等）：取重叠最深（重叠量最大）的片段
                for (let k = 0; k < others.length; ++k) {
                    const o = others[k]
                    const ov = Math.min(raw + dur, o.e) - Math.max(raw, o.s)
                    if (ov > deepest + eps) { deepest = ov; hit = k }
                }
            }
            const o = others[hit]
            let prevEnd = 0
            for (let k = 0; k < hit; ++k) prevEnd = Math.max(prevEnd, others[k].e)
            S = judge < (o.s + o.e) / 2 ? Math.max(prevEnd, o.s - dur) : o.e
        } else {
            // 不重叠：保持在落点；别的片段完全不动
            S = raw
        }
        const shifts = {}
        let cursor = S + dur
        for (let k = 0; k < others.length; ++k) {
            const o = others[k]
            if (o.e <= S + eps) continue
            if (o.s < cursor - eps) {
                shifts[o.idx] = cursor
                cursor = cursor + (o.e - o.s)
            } else {
                cursor = o.e
            }
        }
        return { start: S, shifts: shifts }
    }
    // 起点磁吸：同轨道只吸「接在别的片段后面 / 接在别的片段前面」，不会吸到会重叠的位置；
    // 其它轨道的片段边界、播放位置、0 点都可作为对齐参考。
    function snapPlacementStart(list, exclude, track, raw, dur) {
        const t = Math.max(0, raw)
        if (!snap) return t
        const tol = 8 / pxPerSec
        const marks = [0, playhead, playhead - dur]
        for (let k = 0; k < list.length; ++k) {
            if (k === exclude) continue
            const s = clipStartOf(list[k]), e = s + displayDur(list[k])
            if (trackOf(list[k]) === track) marks.push(e, s - dur)
            else marks.push(s, e, s - dur, e - dur)
        }
        let best = tol, out = t
        for (let m = 0; m < marks.length; ++m) {
            if (marks[m] < -0.0005) continue
            if (Math.abs(marks[m] - t) < best) { best = Math.abs(marks[m] - t); out = marks[m] }
        }
        return Math.max(0, out)
    }
    // 同轨道上、在 refStart 之前的最近片段的结束时间（没有则 0）；裁剪左端时用
    function prevEndOf(index, refStart) {
        const tr = trackOf(clips[index])
        let out = 0
        for (let j = 0; j < clips.length; ++j) {
            if (j === index || trackOf(clips[j]) !== tr) continue
            const e = clipStart(j) + displayDur(clips[j])
            if (e <= refStart + 0.0005) out = Math.max(out, e)
        }
        return out
    }
    // 同轨道上、在 refEnd 之后的最近片段的起点（没有则 Infinity）；裁剪右端时用
    function nextStartOf(index, refEnd) {
        const tr = trackOf(clips[index])
        let out = Infinity
        for (let j = 0; j < clips.length; ++j) {
            if (j === index || trackOf(clips[j]) !== tr) continue
            const st = clipStart(j)
            if (st >= refEnd - 0.0005) out = Math.min(out, st)
        }
        return out
    }
    // 拖动已有片段时的落点计算（时间线预览与松手提交共用，返回被拖片段起点和被推走的片段）
    function _dragPos(index, tRaw, targetTrack) {
        const curTrack = trackOf(clips[index])
        const track = targetTrack !== undefined ? targetTrack : curTrack
        const dur = displayDur(clips[index])
        const snapped = snapPlacementStart(clips, index, track, tRaw, dur)
        // 跨轨道拖动时原起点在另一条轨道上，方向没有意义：按落点中心判定插入点；
        // 同轨道拖动保留方向前沿判定（向左看左边缘、向右看右边缘）
        const dir = track !== curTrack ? 0
                  : (snapped < clipStart(index) - 0.0005 ? -1 : (snapped > clipStart(index) + 0.0005 ? 1 : 0))
        const plan = planPlacement(clips, index, track, snapped, dur, dir)
        return { index: index, t: plan.start, target: index,
                 snapT: Math.abs(snapped - Math.max(0, tRaw)) > 0.0005 ? snapped : -1,
                 track: track, shifts: plan.shifts }
    }
    // 任意轨道片段自由修改起点（允许留空隙），所有轨道共用
    function moveClipStart(index, start, before) {
        const c = clips[index]
        if (!c) return index
        const s = Math.max(0, start)
        if (Math.abs(s - (c.start || 0)) < 0.0005) { _afterChange(); return index }
        _setClip(index, { start: s })
        _commit(before)
        return index
    }
    function moveText(i, t, before) {
        const dur = texts[i].dur
        const start = Ed.clamp(snapTime(t), 0, Math.max(0, totalDuration() - Math.min(dur, 0.5)))
        if (Math.abs(texts[i].start - start) < 0.0005) { _afterChange(); return }
        _setText(i, { start: start })
        _commit(before)
    }
    function clickText(i, mods) {
        const ctrl = (mods & Qt.ControlModifier) !== 0 || (mods & Qt.MetaModifier) !== 0
        if (ctrl && selectedText === i) { selectedText = -1; return }
        selection = []
        selectedText = i
        if (host) host._clearSelection()
    }

    // ── 导出时把文字渲染成图片 ──
    // 文字在导出画面上的位置、字号与预览一致：按导出尺寸把每条文字渲染成一张透明背景的
    // 图片，导出时叠加到对应的时间段上。
    function _exportTexts(done, index, list) {
        if (index >= texts.length) { done(list); return }
        const t = texts[index]
        textRender.render(t, _exportDims.w, _exportDims.h, function(path, image) {
            if (path.length > 0 && image !== undefined)
                list.push({ path: path, image: image, start: t.start, end: t.start + t.dur })
            _exportTexts(done, index + 1, list)
        })
    }

    // ── 分析通道同步 ──
    // 时间线上的图片片段依次对应图片分析通道（最多 9 个），供空间视图使用。
    // 视频片段不占通道。只有片段的文件组成发生变化时才重新打开，
    // 裁剪、调速度等操作不会触发重载。
    function imagePaths() {
        const out = []
        for (let i = 0; i < clips.length && out.length < ImageBridge.maxSlots; ++i)
            if (!clips[i].isVideo) out.push(clips[i].path)
        return out
    }
    property bool _syncing: false
    function _syncSlots() {
        // 打开通道的过程中通道数量会变化，并再次触发对本函数的调用；同步期间不再响应
        if (_syncing) return
        const paths = imagePaths()
        let same = ImageBridge.slotCount === paths.length
        for (let i = 0; same && i < paths.length; ++i)
            if (ImageBridge.filePath(i) !== paths[i]) same = false
        if (same) return
        _syncing = true
        try {
            if (paths.length === 0) ImageBridge.closeAll()
            else {
                ImageBridge.openFiles(paths)
                ImageBridge.playAnimations()
            }
        } finally {
            _syncing = false
        }
    }
    // 时间线里用到、但素材库里没有的文件（如恢复了自动保存的工程），补进素材库
    function ensureLibrary() {
        if (!host || clips.length === 0) return
        const paths = []
        for (let i = 0; i < clips.length; ++i) paths.push(clips[i].path)
        host._mergeLibrary(paths)
    }

    // ── 自动保存 ──
    function _saveProject() {
        media.saveProject(JSON.stringify({ v: 1, clips: clips, texts: texts, nextId: _nextId, nextSeq: _nextSeq, fps: fps,
                                           draftName: draftName, exportSize: exportSize,
                                           exportBg: exportBg, imageDuration: imageDuration,
                                           pxPerSec: pxPerSec, playhead: playhead,
                                           // 界面设置：面板宽度、时间线高度、素材库的查看方式
                                           libWidth: libWidth, inspWidth: inspWidth,
                                           timelineHeight: timelineHeight, snap: snap, loop: loop,
                                           railTab: libraryPanel.railTab, listMode: libraryPanel.listMode }))
    }
    function _loadProject() {
        let d = null
        try {
            const s = media.loadProject()
            if (s.length > 0) d = JSON.parse(s)
        } catch (e) { d = null }
        if (!d || !Array.isArray(d.clips)) return
        const defaults = { speed: 1, volume: 1, fadeIn: 0, fadeOut: 0, rotation: 0,
                           flipH: false, flipV: false, scale: 1, scaleX: 1, scaleY: 1, posX: 0, posY: 0,
                           cropL: 0, cropT: 0, cropR: 0, cropB: 0, track: 0, start: 0 }
        const list = []
        let maxId = 0, maxSeq = 0
        for (let i = 0; i < d.clips.length; ++i) {
            const c = d.clips[i]
            if (!c || typeof c.path !== "string") continue
            const full = Object.assign({}, defaults, c)
            if (typeof full.id !== "number") full.id = ++maxId
            maxId = Math.max(maxId, full.id)
            // 旧草稿没有记录加入顺序：按保存时的排列顺序补上（主轨道上的片段在前）
            if (typeof full.seq !== "number") full.seq = i
            maxSeq = Math.max(maxSeq, full.seq)
            list.push(full)
        }
        clips = list
        texts = Array.isArray(d.texts) ? d.texts.filter(function(t) { return t && typeof t.text === "string" }) : []
        for (let k = 0; k < texts.length; ++k) {
            texts[k] = Object.assign({ size: 48, color: "#ffffff", bold: false, outline: "", x: 0, y: 0, dur: 3, start: 0 }, texts[k])
            if (typeof texts[k].id !== "number") texts[k].id = ++maxId
            maxId = Math.max(maxId, texts[k].id)
        }
        _nextId = Math.max(maxId + 1, d.nextId || 1)
        _nextSeq = Math.max(maxSeq + 1, d.nextSeq || 1)
        fps = d.fps === 24 || d.fps === 60 ? d.fps : 30
        draftName = d.draftName || ""
        // 拼图自适应比例会写出任意偶数分辨率（如 2440x461），不再局限于预设列表
        exportSize = (String(d.exportSize || "") === "auto" || /^[1-9]\d*[02468]x[1-9]\d*[02468]$/.test(String(d.exportSize || "")))
                     ? String(d.exportSize) : "auto"
        exportBg = d.exportBg === "white" ? "white" : "black"
        imageDuration = d.imageDuration > 0 ? d.imageDuration : 3
        // 时间线缩放属于查看方式，不从草稿恢复：始终用默认值（pxPerSec 的初始值），
        // 否则旧草稿里保存的缩放会一直覆盖默认值，调整默认缩放看不出效果。
        playhead = Math.max(0, Math.min(d.playhead || 0, totalDuration()))
        libWidth = Ed.clamp(d.libWidth || 300, 230, 520)
        inspWidth = Ed.clamp(d.inspWidth || 320, 280, 480)
        timelineHeight = Ed.clamp(d.timelineHeight || 160, 150, 460)
        timelinePanel.fitHeight()
        snap = d.snap !== false
        loop = d.loop === true
        libraryPanel.railTab = d.railTab === "text" ? "text" : "media"
        libraryPanel.listMode = d.listMode === true
        _syncSlots()
    }

    // ── 导出 ──
    readonly property var _exportDims: {
        const wh = String(exportSize).split("x")
        if (wh[0] !== "auto") return { w: Number(wh[0]), h: Number(wh[1]) }
        for (let i = 0; i < clips.length; ++i)
            if (clips[i].isVideo && clips[i].width > 0 && clips[i].height > 0)
                return { w: clips[i].width, h: clips[i].height }
        return { w: 1280, h: 720 }
    }
    function startExport() {
        if (!editing || clips.length === 0) return
        pause()
        if (totalDuration() <= 0) { showNotice("请先把图片或视频加到主轨道上，再导出"); return }
        const list = []
        for (let i = 0; i < clips.length; ++i) {
            const c = clips[i]
            // 图片片段带上已经解码好的画面（经过色彩管理）：视频工具读不了 AVIF、HEIC、
            // SVG 这类格式时，底层会改用这份画面
            let img = undefined
            if (!c.isVideo) {
                for (let s = 0; s < ImageBridge.slotCount; ++s)
                    if (ImageBridge.filePath(s) === c.path) { img = ImageBridge.image(s); break }
            }
            list.push({ path: c.path, isVideo: c.isVideo, tin: c.tin, tout: c.tout,
                        // 所在轨道（0 = 主轨道）与起点：主轨道之外的片段按时间段叠加到主轨道画面上
                        track: c.track || 0, start: clipStart(i),
                        // 加入时间线的先后：主轨道之外的片段按它叠放，后加入的在上面
                        seq: seqOf(c),
                        speed: c.speed, hasAudio: c.hasAudio, fadeIn: c.fadeIn,
                        fadeOut: c.fadeOut, volume: c.volume, rotation: c.rotation,
                        flipH: c.flipH, flipV: c.flipV, scale: c.scale, scaleX: c.scaleX, scaleY: c.scaleY,
                        posX: c.posX, posY: c.posY, image: img,
                        cropL: c.cropL, cropT: c.cropT, cropR: c.cropR, cropB: c.cropB,
                        // 素材的宽高：底层计算裁剪后的画面位置时要用
                        width: c.width, height: c.height })
        }
        exporting = true
        exportRatio = 0
        lastExportPath = ""
        // 文字先渲染成与导出画面同尺寸的图片，再交给底层按时间段叠加
        _exportTexts(function(overlays) {
            media.exportTimeline(list, { width: _exportDims.w, height: _exportDims.h,
                                         fps: fps, bgColor: exportBg, texts: overlays })
        }, 0, [])
    }
    function cancelExport() {
        media.cancelExport()
        exporting = false
    }
    // ── 导出当前画面为图片 ──
    // 把成片在播放位置处的画面（含文字）按导出尺寸存成 PNG，保存到下载文件夹
    function exportFrame() {
        if (!editing || clips.length === 0) return
        pause()
        exportDialogOpen = false
        const layers = overlaysAt(playhead)
        if (layers.length === 0) return
        const top = layers[layers.length - 1]
        const W = _exportDims.w, H = _exportDims.h
        frameRender.width = W
        frameRender.height = H
        frameExportBusy = true
        frameExportWatchdog.restart()
        frameRender.setup(clips[top], playhead, layers, function(ok, path) {
            frameExportWatchdog.stop()
            frameExportBusy = false
            frameExportFinished(ok, path, ok ? Ed.baseName(path) : "画面导出失败，请重试",
                                ok ? W + " × " + H + " 像素" : "")
            // 没取到画面（文件读不了等）时也要结束等待状态
            previewPanel.refresh()
        })
    }

    // 预览到哪张图片，右侧的「图片信息」卡片就显示哪张
    onPlayheadChanged: {
        if (analysisView || !host) return
        const i = clipIndexAt(playhead)
        if (i < 0 || clips[i].isVideo) return
        for (let s = 0; s < ImageBridge.slotCount; ++s)
            if (ImageBridge.filePath(s) === clips[i].path) {
                if (host.currentSlot !== s) host.currentSlot = s
                break
            }
    }

    // 「媒体信息」显示哪个文件：时间线预览里优先跟随播放位置处的片段（图片或视频），
    // 否则取当前选中的片段；没有片段时沿用当前通道对应的素材/空。
    readonly property string infoMediaPath: {
        if (clips.length > 0) {
            const i = clipIndexAt(playhead)
            if (i >= 0 && clips[i]) return clips[i].path || ""
            if (selection.length === 1 && clips[selection[0]]) return clips[selection[0]].path || ""
        }
        if (analysisView && ImageBridge.slotCount > 0) {
            const k = Ed.clamp(infoSlot, 0, ImageBridge.slotCount - 1)
            return ImageBridge.filePath(k) || ""
        }
        if (host && host.pendingFiles.length > 0 && host._selectedCount() === 1) {
            return host.pendingFiles[host._selectedIndex()] || ""
        }
        return ""
    }
    readonly property bool infoMediaIsVideo: {
        const p = infoMediaPath
        if (!p) return false
        for (let i = 0; i < clips.length; ++i)
            if (clips[i].path === p && clips[i].isVideo !== undefined) return !!clips[i].isVideo
        return media.isVideoFile(p)
    }
    // 「图片信息」显示哪一张：空间视图里是当前通道；时间线预览里是播放位置处的图片片段。
    readonly property int infoSlot: {
        const n = ImageBridge.slotCount
        if (n === 0) return 0
        let s = host ? host.currentSlot : 0
        if (!analysisView) {
            const i = clipIndexAt(playhead)
            if (i >= 0 && !clips[i].isVideo) {
                for (let k = 0; k < n; ++k)
                    if (ImageBridge.filePath(k) === clips[i].path) { s = k; break }
            }
        }
        return Ed.clamp(s, 0, n - 1)
    }
    // 显示右侧面板的「媒体信息」页：图片和视频都支持。
    function showMediaInfo(clipIndex) {
        inspectorTab = "info"
        inspectorHidden = false
        let i = clipIndex !== undefined ? clipIndex : (selection.length === 1 ? selection[0] : -1)
        if (analysisView || i < 0 || i >= clips.length) return
        pause()
        playhead = clipStart(i)
        selection = [i]
        selectedText = -1
        if (!clips[i].isVideo && host) {
            for (let k = 0; k < ImageBridge.slotCount; ++k)
                if (ImageBridge.filePath(k) === clips[i].path) { host.currentSlot = k; break }
        }
    }
    function toggleInspector() { inspectorHidden = !inspectorHidden }
    // 进入空间视图时自动切到「图片信息」，回到时间线预览时切回「属性」
    onAnalysisViewChanged: inspectorTab = analysisView ? "info" : "props"

    // 界面设置有变化时也自动保存
    onLibWidthChanged: _saveLater.restart()
    onInspWidthChanged: _saveLater.restart()
    onTimelineHeightChanged: _saveLater.restart()
    onSnapChanged: _saveLater.restart()
    onLoopChanged: _saveLater.restart()

    // 点顶栏的「导出」时打开导出面板；导出结束或取消后关闭
    onExportDialogOpenChanged: {
        if (exportDialogOpen) exportDialog.open()
        else exportDialog.close()
    }

    // 导出画面的兜底：取帧长时间没有返回时结束等待并提示
    Timer {
        id: frameExportWatchdog
        interval: 8000
        onTriggered: {
            if (!frameExportBusy) return
            frameExportBusy = false
            frameRender.pendingDone = null
            frameExportFinished(false, "", "画面导出超时，请重试", "")
        }
    }

    // ── 提示 ──
    function showNotice(text) {
        notice = text
        noticeTimer.restart()
    }
    Timer { id: noticeTimer; interval: 2600; onTriggered: ed.notice = "" }
    // 在时间线预览下，如果分析通道被其它入口改动（如顶部菜单关闭全部），
    // 重新与时间线对应；空间视图内的操作（如移除图层）不受影响
    Connections {
        target: ImageBridge
        function onSlotCountChanged() { if (!ed.analysisView) ed._syncSlots() }
    }
    Connections {
        target: host
        function onPendingFilesChanged() { if (host) ed.preloadProbes(host.pendingFiles) }
        function onPendingStatusChanged() {
            if (host && host.pendingStatus.length > 0) showNotice(host.pendingStatus)
        }
    }
    Timer { id: _saveLater; interval: 600; onTriggered: ed._saveProject() }
    // 稍后自动保存（连续修改只保存一次）
    function scheduleSave() { _saveLater.restart() }

    Component.onCompleted: {
        _loadProject()
        if (host) preloadProbes(host.pendingFiles)
        if (draftName === "")
            draftName = "草稿 " + Qt.formatDateTime(new Date(), "M月d日")
    }

    // ── 播放 ──
    // 播放过程中每 1/15 秒前进一次（与视频预览的取帧节奏一致）
    readonly property real playTick: 1 / 15
    function togglePlay() { if (playing) pause(); else play() }
    function play() {
        if (!editing || clips.length === 0) return
        if (analysisView) analysisView = false
        if (playhead >= totalDuration() - 0.001) playhead = 0
        playing = true
        _playClip(clipIndexAt(playhead))
    }
    function pause() {
        if (!playing && playingIndex < 0) return
        playing = false
        playingIndex = -1
        media.stopPreview()
        imageClock.stop()
        previewPanel.refresh()
    }
    // 从当前播放位置开始播放第 i 个片段
    function _playClip(i) {
        if (!playing) return
        if (i < 0 || i >= clips.length) { _playEnded(); return }
        playingIndex = i
        const c = clips[i]
        const left = clipStart(i) + displayDur(c) - playhead
        if (!c.isVideo) {
            // 图片：画面静止，播放位置按固定节奏连续前进，走完这个片段后进入下一个
            const saved = playing
            playing = false
            previewPanel.refresh()
            playing = saved
            imageClock.restart()
            return
        }
        const g = previewPanel.frameSize(c)
        const local = playhead - clipStart(i)
        media.startPreview(c.path, Math.min(c.tout, c.tin + local * (c.speed || 1)),
                           c.tout, c.speed || 1, g.w, g.h,
                           !!(c.hasAudio && c.volume !== 0), c.volume === undefined ? 1 : c.volume,
                           c.volume === 0)
    }
    function _playEnded() {
        playhead = totalDuration()
        if (loop) { playhead = 0; play() } else pause()
    }
    // 播放图片片段时的节拍：每秒 30 次
    Timer {
        id: imageClock
        interval: 33
        repeat: true
        onTriggered: {
            const i = ed.playingIndex
            if (!ed.playing || i < 0 || i >= ed.clips.length) { stop(); return }
            const end = ed.clipStart(i) + ed.displayDur(ed.clips[i])
            if (ed.playhead + 1 / 30 >= end) ed._nextClip()
            else ed.playhead = Math.min(end, ed.playhead + 1 / 30)
        }
    }
    function _nextClip() {
        if (!playing) return
        // 只在主轨道的片段之间切换：主轨道之外的片段（画中画）不参与播放切换
        const i = nextMainIndex(playingIndex, 1)
        if (i < 0) { _playEnded(); return }
        playhead = clipStart(i)
        _playClip(i)
    }
    // 从序号 from 往后（dir > 0）或往前（dir < 0）找主轨道上的下一个片段；没有时返回 -1
    function nextMainIndex(from, dir) {
        for (let i = from + dir; i >= 0 && i < clips.length; i += dir)
            if (!isOverlay(clips[i])) return i
        return -1
    }
    // 逐帧前进 / 后退（n 为帧数，可正可负）
    function step(n) {
        pause()
        playhead = Ed.clamp(playhead + n / fps, 0, totalDuration())
    }
    function jumpTo(t) {
        pause()
        playhead = Ed.clamp(t, 0, totalDuration())
    }
    // 选中上一个 / 下一个片段（只在主轨道的片段之间），播放位置移到它的开头
    function selectAdjacent(dir) {
        if (clips.length === 0) return
        pause()
        let cur = clipIndexAt(playhead)
        if (selection.length > 0) {
            // 以选中的片段为基准（多选时取这一侧最靠边的那个）；选中的是画中画片段时以播放位置为准
            const edge = selection[dir > 0 ? selection.length - 1 : 0]
            if (!isOverlay(clips[edge])) cur = edge
        }
        const i = nextMainIndex(cur, dir)
        if (i < 0) return
        selection = [i]
        playhead = clipStart(i)
        if (host) host._clearSelection()
    }

    Connections {
        target: media
        // 预览画面固定每秒 15 帧，每收到一帧播放位置前进 1/15 秒
        function onPreviewFrame(image) {
            if (!ed.playing) return
            previewPanel.videoImage = image
            const i = ed.playingIndex
            if (i < 0 || i >= ed.clips.length) return
            const end = ed.clipStart(i) + ed.displayDur(ed.clips[i])
            ed.playhead = Math.min(end, ed.playhead + ed.playTick)
        }
        function onPreviewEnded() { if (ed.playing) ed._nextClip() }
        function onThumbReady(path, image) {
            const t = Object.assign({}, ed._thumbs)
            t[path] = image
            ed._thumbs = t
            ed._thumbVer++
        }
        // 某一时刻的视频缩略图已经取到（或确认取不到）：时间线重新读取
        function onFrameThumbReady(path, time, image) {
            const key = path + "@" + time.toFixed(2)
            const t = Object.assign({}, ed._frameThumbs)
            t[key] = true
            ed._frameThumbs = t
            ed._thumbVer++
        }
        function onExportProgress(ratio) { ed.exportRatio = ratio }
        function onExportFinished(ok, path, message) {
            ed.exporting = false
            ed.lastExportPath = ok ? path : ""
            if (ok) {
                // 成功：导出设置弹窗保持打开，底部已有「打开所在文件夹」按钮，
                // 不再弹居中结果提示，避免两个弹窗叠在一起。
                ed.exportDialogOpen = true
                return
            }
            // 失败：关掉设置弹窗，沿用居中提示说明原因
            ed.exportDialogOpen = false
            ed.exportFinished(false, path, message, "")
        }
    }

    // ══ 快捷键 ══
    // 空格、左右方向键由全局快捷键按当前模块分发到本工作区。
    // 素材库的右键菜单开着时，下面的快捷键都不生效：按键会先交给快捷键再交给菜单，
    // 不暂停的话 Esc、上下键会被这里接走，菜单就没法用键盘操作，Esc 也关不掉菜单。
    Shortcut { sequence: "Up"; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing
               onActivated: ed.selectAdjacent(-1) }
    Shortcut { sequence: "Down"; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing
               onActivated: ed.selectAdjacent(1) }
    Shortcut { sequence: "Shift+Left"; enabled: ed.visible && !ed.libraryPanel.menuOpen && !ed.analysisView && !ed.typing
               onActivated: ed.step(-ed.fps) }
    Shortcut { sequence: "Shift+Right"; enabled: ed.visible && !ed.libraryPanel.menuOpen && !ed.analysisView && !ed.typing
               onActivated: ed.step(ed.fps) }
    Shortcut { sequence: "Home"; enabled: ed.visible && !ed.libraryPanel.menuOpen && !ed.analysisView && !ed.typing
               onActivated: ed.jumpTo(0) }
    Shortcut { sequence: "End"; enabled: ed.visible && !ed.libraryPanel.menuOpen && !ed.analysisView && !ed.typing
               onActivated: ed.jumpTo(ed.totalDuration()) }
    Shortcut { sequence: "Ctrl+B"; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing
               onActivated: ed.splitAtPlayhead() }
    Shortcut { sequence: "Delete"; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing
                                           && (ed.selection.length > 0 || ed.selectedText >= 0)
               onActivated: { if (ed.selectedText >= 0) { ed.removeText(ed.selectedText) } else { ed.removeSelected() } } }
    Shortcut { sequence: "Backspace"; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing
                                             && (ed.selection.length > 0 || ed.selectedText >= 0)
               onActivated: { if (ed.selectedText >= 0) { ed.removeText(ed.selectedText) } else { ed.removeSelected() } } }
    Shortcut { sequence: "Ctrl+D"; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing
                                        && (ed.selection.length > 0 || ed.selectedText >= 0)
               onActivated: { if (ed.selectedText >= 0) { ed.duplicateText(ed.selectedText) } else { ed.duplicateSelected() } } }
    Shortcut { sequence: "Ctrl+C"; enabled: ed.visible && !ed.libraryPanel.menuOpen && !ed.analysisView && !ed.typing && ed.selection.length > 0
               onActivated: ed.copySelected() }
    Shortcut { sequence: "Ctrl+V"; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing
               onActivated: ed.paste() }
    Shortcut { sequence: "Ctrl+A"; enabled: ed.visible && !ed.libraryPanel.menuOpen && !ed.analysisView && !ed.typing && ed.clips.length > 0
               onActivated: ed.selectAll() }
    Shortcut { sequence: "Ctrl+Shift+A"; enabled: ed.visible && !ed.libraryPanel.menuOpen && !ed.analysisView && !ed.typing && ed.selection.length > 0
               onActivated: { ed.selection = []; if (ed.host) ed.host._clearSelection() } }
    Shortcut { sequence: "Escape"; enabled: ed.visible && !ed.libraryPanel.menuOpen && !ed.analysisView && !ed.typing
                                           && (ed.selection.length > 0 || ed.selectedText >= 0)
               onActivated: { ed.selection = []; ed.selectedText = -1; if (ed.host) ed.host._clearSelection() } }
    Shortcut { sequences: [StandardKey.Undo]; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing && ed.canUndo
               onActivated: ed.undo() }
    Shortcut { sequences: [StandardKey.Redo]; enabled: ed.visible && !ed.libraryPanel.menuOpen && ed.editing && !ed.analysisView && !ed.typing && ed.canRedo
               onActivated: ed.redo() }

    // ══ 布局 ══
    Rectangle { anchors.fill: parent; color: Ed.cBg }

    // 「导出」按当前视图分流，系统标题栏的导出按钮（macOS）与顶栏的导出按钮（Windows）共用这一个入口：
    //   · 时间线视图：弹出导出对话框（视频 / GIF 成片）
    //   · 空间视图（画布布局）：导出组合图片（按图层摆放与裁剪，原始分辨率）
    //   · 空间视图（网格 / 横排 / 轮播 / auto 布局）：按当前排列拼图导出
    function requestExport() {
        if (!editing || clips.length === 0) return
        if (!analysisView) { exportDialogOpen = true; return }
        const h = host
        if (!h) return
        if (h.layoutMode === "canvas" && h.canvasItem) h.canvasItem._export()
        else h._exportCompose()
    }

    // 剪辑页自己的顶栏在所有平台都收起，不占空间：
    //   · 「导出」统一放在应用标题栏（macOS = 系统标题栏原生按钮，Windows = 自绘标题栏，见 AppMenuBar.qml），
    //     与剪映在 Windows 上的布局一致：导出和窗口控制按钮在同一行。
    //   · 「返回主界面」用剪辑页左侧栏最上面的主页图标。
    //   · 草稿名称、片段数、成片时长在右侧面板「草稿参数」里都有。
    // 下方各区域都以 topBar.bottom 为上边界，高度为 0 时它们直接贴到剪辑页顶部。
    Rectangle {
        id: topBar
        anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
        visible: false
        height: 0
        color: Ed.cPanel
    }

    // 左侧素材库
    ImageEditorLibrary {
        id: libraryPanel
        anchors.top: topBar.bottom; anchors.bottom: parent.bottom; anchors.left: parent.left
        width: ed.immersive ? 0 : ed.libWidth
        visible: !ed.immersive
    }
    // 拖动改变素材库宽度
    Rectangle {
        visible: !ed.immersive
        x: libraryPanel.width - 3; width: 6
        anchors.top: topBar.bottom; anchors.bottom: parent.bottom
        color: splitMa.containsMouse || splitMa.pressed ? Ed.cLine2 : "transparent"
        MouseArea {
            id: splitMa; anchors.fill: parent; hoverEnabled: true
            cursorShape: Qt.SizeHorCursor; preventStealing: true
            property real startX: 0
            property real startW: 0
            onPressed: (m) => { startX = ed.mapFromItem(splitMa, m.x, 0).x; startW = ed.libWidth }
            onPositionChanged: (m) => {
                if (!pressed) return
                ed.libWidth = Ed.clamp(startW + ed.mapFromItem(splitMa, m.x, 0).x - startX, 230, Math.max(230, ed.width * 0.45))
            }
        }
    }

    // 接收焦点的不可见占位元素：结束文字输入时把焦点移到这里（见 endTextEditing）
    FocusScope {
        id: focusRelay
        width: 0; height: 0
        visible: false
        // 占位元素不截获任何按键：按键继续交给快捷键处理
        Keys.onPressed: (e) => { e.accepted = false }
    }

    // 中间：预览 + 时间线
    Item {
        id: centerColumn
        anchors.top: topBar.bottom; anchors.bottom: parent.bottom
        anchors.left: ed.immersive ? parent.left : libraryPanel.right
        anchors.right: (ed.inspectorVisible && !ed.immersive) ? inspectorPanel.left : parent.right

        ImageEditorPreview {
            id: previewPanel
            anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
            anchors.bottom: timelinePanel.top
        }
        // 拖动改变时间线高度
        Rectangle {
            anchors.bottom: timelinePanel.top; height: 6
            anchors.left: parent.left; anchors.right: parent.right
            color: hSplitMa.containsMouse || hSplitMa.pressed ? Ed.cLine2 : Ed.cPanel
            MouseArea {
                id: hSplitMa; anchors.fill: parent; hoverEnabled: true
                cursorShape: Qt.SizeVerCursor; preventStealing: true
                property real startY: 0
                property real startH: 0
                onPressed: (m) => { startY = ed.mapFromItem(hSplitMa, 0, m.y).y; startH = ed.timelineHeight }
                onPositionChanged: (m) => {
                    if (!pressed) return
                    ed.timelineHeight = Ed.clamp(startH + startY - ed.mapFromItem(hSplitMa, 0, m.y).y, 150, ed.height - 330)
                }
            }
        }
        ImageEditorTimeline {
            id: timelinePanel
            anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
            height: ed.immersive ? 0 : ed.timelineHeight
            visible: !ed.immersive
        }
    }

    // 右侧属性面板
    ImageEditorInspector {
        id: inspectorPanel
        anchors.top: topBar.bottom; anchors.bottom: parent.bottom; anchors.right: parent.right
        width: ed.inspWidth
        visible: ed.inspectorVisible && !ed.immersive
    }
    Rectangle {
        visible: inspectorPanel.visible
        x: inspectorPanel.left - 3; width: 6
        anchors.top: topBar.bottom; anchors.bottom: parent.bottom
        color: rSplitMa.containsMouse || rSplitMa.pressed ? Ed.cLine2 : "transparent"
        MouseArea {
            id: rSplitMa; anchors.fill: parent; hoverEnabled: true
            cursorShape: Qt.SizeHorCursor; preventStealing: true
            property real startX: 0
            property real startW: 0
            onPressed: (m) => { startX = ed.mapFromItem(rSplitMa, m.x, 0).x; startW = ed.inspWidth }
            onPositionChanged: (m) => {
                if (!pressed) return
                ed.inspWidth = Ed.clamp(startW - (ed.mapFromItem(rSplitMa, m.x, 0).x - startX), 280, Math.max(280, ed.width * 0.4))
            }
        }
    }

    // 从素材库拖向时间线时跟随指针的缩略图
    Rectangle {
        visible: ed._drag !== null
        z: 1000
        x: ed._drag ? ed._drag.x - width / 2 : 0
        y: ed._drag ? ed._drag.y - height - 10 : 0
        width: 104; height: 76; radius: 6
        color: "#ee17171a"; border.color: Ed.cText; border.width: 1
        ImageDisplayItem {
            anchors.fill: parent; anchors.margins: 4
            visible: ed._drag !== null && !ed._drag.isVideo && ed._drag.thumb !== undefined
            onVisibleChanged: if (visible && ed._drag && ed._drag.thumb !== undefined) image = ed._drag.thumb
            renderMode: "smooth"
        }
        // 视频用已经取到的视频缩略图；还没有缩略图时显示「视频」
        ImageDisplayItem {
            id: dragVideoThumb
            anchors.fill: parent; anchors.margins: 4
            visible: ed._drag !== null && ed._drag.isVideo && ed._thumbs[ed._drag.paths[0]] !== undefined
            image: { const v = ed._thumbVer; return ed._drag && ed._drag.isVideo ? ed.mediaEngine.thumbImage(ed._drag.paths[0]) : ed.mediaEngine.thumbImage("") }
            renderMode: "smooth"
        }
        Text {
            anchors.centerIn: parent
            visible: ed._drag !== null && ed._drag.isVideo && ed._thumbs[ed._drag.paths[0]] === undefined
            text: "视频"; color: Ed.cText; font.pixelSize: 12
        }
        Rectangle {
            visible: ed._drag !== null && ed._drag.paths.length > 1
            anchors.right: parent.right; anchors.top: parent.top
            anchors.margins: -6
            width: 22; height: 22; radius: 11; color: Ed.cText
            Text { anchors.centerIn: parent; text: ed._drag ? String(ed._drag.paths.length) : ""
                color: "#111114"; font.pixelSize: 11; font.bold: true }
        }
    }

    // ══ 导出面板：居中弹出，带遮罩，避免用户注意不到 ══
    Popup {
        id: exportDialog
        parent: Overlay.overlay
        x: (parent.width - width) / 2
        y: (parent.height - height) / 2
        width: 460
        padding: 22
        modal: true
        focus: true
        closePolicy: ed.exporting ? Popup.NoAutoClose : (Popup.CloseOnEscape | Popup.CloseOnPressOutside)
        onAboutToShow: ed.exportDialogOpen = true
        onClosed: ed.exportDialogOpen = false
        background: Rectangle { color: "#ff17171a"; border.color: Ed.cText; border.width: 1; radius: 8 }
        Overlay.modal: Rectangle { color: "#a6101012" }
        contentItem: ColumnLayout {
            spacing: 10
            RowLayout {
                Layout.fillWidth: true
                Text { text: "导出视频"; color: Ed.cText; font.pixelSize: 16; font.bold: true }
                Item { Layout.fillWidth: true }
                ImageEdButton { icon: "close"; visible: !ed.exporting; onClicked: exportDialog.close() }
            }
            Text { text: "成片保存到下载文件夹，格式为 MP4"; color: Ed.cDim; font.pixelSize: 11 }
            Text { text: "画面尺寸"; color: Ed.cDim; font.pixelSize: 11; Layout.topMargin: 6 }
            Flow {
                Layout.fillWidth: true; spacing: 6
                Repeater {
                    model: [{ t: "跟随素材", v: "auto" }, { t: "1920×1080", v: "1920x1080" },
                            { t: "1440×1080", v: "1440x1080" }, { t: "1920×818", v: "1920x818" },
                            { t: "1920×960", v: "1920x960" }, { t: "1920×1038", v: "1920x1038" },
                            { t: "1080×1920", v: "1080x1920" }, { t: "1080×1440", v: "1080x1440" },
                            { t: "1080×2340", v: "1080x2340" }, { t: "1080×1080", v: "1080x1080" },
                            { t: "1080×2160", v: "1080x2160" },
                            { t: "1280×720", v: "1280x720" }, { t: "720×720", v: "720x720" }]
                    ImageEdButton {
                        required property var modelData
                        enabled: !ed.exporting
                        text: modelData.t; flat: false; size: 26
                        checked: ed.exportSize === modelData.v
                        onClicked: ed.exportSize = modelData.v
                    }
                }
            }
            Text { text: "导出为 " + ed._exportDims.w + " × " + ed._exportDims.h; color: Ed.cDim2; font.pixelSize: 10 }
            Text { text: "帧率"; color: Ed.cDim; font.pixelSize: 11 }
            Flow {
                Layout.fillWidth: true; spacing: 6
                Repeater {
                    model: [24, 30, 60]
                    ImageEdButton {
                        required property int modelData
                        enabled: !ed.exporting
                        text: modelData + " 帧/秒"; flat: false; size: 26
                        checked: ed.fps === modelData
                        onClicked: ed.fps = modelData
                    }
                }
            }
            Text { text: "背景颜色"; color: Ed.cDim; font.pixelSize: 11 }
            Flow {
                Layout.fillWidth: true; spacing: 6
                Repeater {
                    model: [{ t: "黑色", v: "black" }, { t: "白色", v: "white" }]
                    ImageEdButton {
                        required property var modelData
                        enabled: !ed.exporting
                        text: modelData.t; flat: false; size: 26
                        checked: ed.exportBg === modelData.v
                        onClicked: ed.exportBg = modelData.v
                    }
                }
            }
            Rectangle { Layout.fillWidth: true; Layout.topMargin: 6; height: 1; color: Ed.cLine2 }
            Text {
                Layout.fillWidth: true
                text: ed.clips.length + " 个片段 · " + Ed.durText(ed.totalDuration())
                      + (ed.clips.length > ImageBridge.maxSlots ? "" : "")
                color: Ed.cDim; font.pixelSize: 11
            }
            // 合成进度
            Rectangle {
                visible: ed.exporting
                Layout.fillWidth: true; height: 8; radius: 4; color: Ed.cActive
                Rectangle {
                    width: parent.width * ed.exportRatio; height: parent.height; radius: 4
                    color: Ed.cText
                    Behavior on width { NumberAnimation { duration: 120 } }
                }
            }
            Text {
                visible: ed.exporting
                text: "正在合成：" + Math.round(ed.exportRatio * 100) + "%"
                color: Ed.cText; font.pixelSize: 12
            }
            RowLayout {
                Layout.fillWidth: true; Layout.topMargin: 6; spacing: 8
                ImageEdButton {
                    visible: !ed.exporting
                    icon: "image"; text: "导出当前画面为图片"; flat: false; size: 32
                    tip: "把成片在播放位置处的画面存成 PNG 图片"
                    onClicked: ed.exportFrame()
                }
                Item { Layout.fillWidth: true }
                ImageEdButton {
                    visible: !ed.exporting && ed.lastExportPath.length > 0
                    icon: "folder"; text: "打开所在文件夹"; flat: false; size: 32
                    tip: "打开最近一次导出文件所在文件夹"
                    onClicked: Fs.revealInFileManager(ed.lastExportPath)
                }
                ImageEdButton {
                    // 导出与取消共用一个按钮：空闲时是「开始导出」，导出中变成「取消导出」；
                    // 关闭弹窗用右上角的 ×
                    text: ed.exporting ? "取消导出" : "开始导出"
                    icon: ed.exporting ? "" : "export"
                    accent: !ed.exporting
                    flat: false; size: 32
                    onClicked: ed.exporting ? ed.cancelExport() : ed.startExport()
                }
            }
        }
    }

    // 导出时渲染文字用的区域：按导出尺寸摆放一条文字，抓取成透明背景的图片
    EditorTextLayer {
        id: textRender
        x: -20000; y: 0
        visible: true
    }
    // 导出当前画面为图片时用的离屏画面（同样放在可见范围之外）
    EditorFrameRender {
        id: frameRender
        x: -20000; y: 0
        width: 16; height: 9
    }

    // 顶部居中的操作提示
    Rectangle {
        visible: ed.notice.length > 0
        z: 900
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: topBar.bottom; anchors.topMargin: 14
        width: noticeText.implicitWidth + 32; height: 34; radius: 17
        color: "#f0f3f3f5"
        Text {
            id: noticeText; anchors.centerIn: parent
            text: ed.notice; color: "#111114"; font.pixelSize: 12
        }
        Behavior on opacity { NumberAnimation { duration: 150 } }
    }

    // 剪映式片段编辑弹窗（裁剪 / 旋转 / 翻转，确认后生成独立新片段）
    ImageClipEditorDialog {
        id: clipEditorDialog
        parent: ed
        anchors.centerIn: parent
        Connections {
            target: ed
            function onEditDialogOpenChanged() {
                if (ed.editDialogOpen) clipEditorDialog.open()
                else clipEditorDialog.close()
            }
        }
        Component.onCompleted: if (ed.editDialogOpen) clipEditorDialog.open()
    }
}
