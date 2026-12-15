// VideoCellDelegate.qml — 视频宫格单元格组件
//
// 设计目标
// --------
// 把原 Main.qml > Grid > Repeater 内联展开的 cell delegate 抽离为独立组件，
// 行为/视觉与原内联实现 100% 等价（仅做"挪窝"，不动逻辑）。这样做的好处：
//   1. Main.qml 体积大幅缩小（从 4757 行降到 ~4100 行），可读性提升；
//   2. 后续接入图片模式 / 其他媒体模式时，只需新增一个同形态的 *CellDelegate.qml，
//      Repeater 用 Loader 按当前媒体类型切换 sourceComponent 即可，宫格容器
//      （Grid/视频区/HUD/快捷键）完全不用改；
//   3. 独立组件天然可单独测试 / 热重载，迭代成本更低。
//
// 对外接口
// --------
//   property int  playerIdx — 当前 cell 对应的 player 索引（由 Repeater 通过
//                              viewRoot.slotPlayerIndex(index) 计算后传入）。
//   property var  viewRoot   — Main.qml 的 ApplicationWindow root。子组件通过它
//                              访问 fmtTime / 评分 / 选中态 / 可见性等共享状态，
//                              以及 openReplaceFor / focusVideoArea 等透传函数。
//
// 注意：Engine / Reference / Rating 等 QML 单例可全局直接引用，无需注入；
//       FlatToolButton 是 Main.qml 内 inline component，会通过组件父级上下文继承。
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX 1.0
import "../common/MainLogic.js" as Logic
import "RatingLogic.js" as RatingLogic

Rectangle {
    // 顶层属性（抽离唯一新增）：playerIdx / slotIndex / viewRoot；其余沿用原 cell 内属性。
    //   · playerIdx：底层 player 索引（评分 / seek / 视频信息等一律用它）
    //   · slotIndex：当前 visual 槽位（= Repeater 的 index，即数字键 1..9 的序号）
    //     仅「放大本路」这类必须与数字键语义对齐的操作使用。
    //     两者在有 REF 置顶 / 拖拽重排时并不相等，混用会导致操作错路。
    property int  playerIdx: -1
    property int  slotIndex: -1
    property var  viewRoot:  null
    property var  multiGroupDialog: null
    property var  ratingsDialog: null
    property var  ratingToast: null
    // VideoArea 引用：用于监听 lanesSwapped 交换特效信号（信号定义在
    // videoArea 上，viewRoot（Main root）上只有透传函数没有该信号）
    property var  videoAreaRef: null

    // 本路视频真实宽高比（width/height），供「画面靠拢」计算 contain 渲染后的
    // 单侧黑边。用 Connections 跟随 Engine 的 position/files 变化刷新，
    // 与 VideoInfoBlock.qml 的 refreshInfo() 同一套做法。0 = 未知（不靠拢）。
    property real _videoAspect: 0
    function _refreshVideoAspect() {
        try {
            var inf = Engine.videoInfoAt(cell.playerIdx)
            var w = inf ? inf.width : 0
            var h = inf ? inf.height : 0
            var a = (w > 0 && h > 0) ? (w / h) : 0
            if (Math.abs(a - cell._videoAspect) > 1e-4) cell._videoAspect = a
        } catch (e) { cell._videoAspect = 0 }
    }
    Connections {
        target: Engine
        function onPositionChanged() { cell._refreshVideoAspect() }
        function onFileCountChanged() { cell._refreshVideoAspect() }
    }
    onPlayerIdxChanged: cell._refreshVideoAspect()

    // ─── 翻组被拦截时的窗口提示（纯视觉，不参与任何逻辑）───────────────
    // 触发链：MultiGroupDialog.navigate() 发现本组没评完 → emit unratedBlocked(missing)
    //   → Main 转接 videoArea.flashUnratedChannels(missing)
    //   → 各 cell 若在名单里就抖一下；只要弹窗还开着就持续呼吸描边。
    //
    // 两层反馈各解决一个问题：
    //   · 抖动负责"立刻抓住注意力"，在按下一组的瞬间给出"走不了"的直觉反馈；
    //   · 呼吸描边负责"持续指认是哪几路"，因为拦截弹窗是模态窗，
    //     单次抖动很容易被盖住，用户需要抬眼就能看到具体哪几路没完成。
    //
    // 只用横向抖动 + 琥珀色描边呼吸：不做缩放（缩放会让画面重采样，破坏 1:1 像素）、
    // 不用红色（避免被误读成"报错/失败"），统一用琥珀橙 #ffb020。
    property real _alertShakeX: 0

    // 抖动只做绘制层位移（transform），不改 x/y，不影响 Grid 布局与邻居排布。
    // 【位移必须取整】动画中间值是小数，直接喂给 Translate 会让视频纹理按
    // 亚像素平移 → 触发重采样，抖动期间画面发虚。取整后抖动期间仍是整数像素，
    // 与项目一贯坚持的"1:1 像素上屏"一致。
    transform: Translate { x: Math.round(cell._alertShakeX) }

    // 拦截提示动效：横向抖动 2 个来回（幅度递减，有自然衰减感）。
    // 全程 ~300ms，力度克制（±7px），只求"眼角能瞥见"。
    SequentialAnimation {
        id: alertAnim
        NumberAnimation { target: cell; property: "_alertShakeX"; from: 0;  to: -7; duration: 55; easing.type: Easing.OutQuad }
        NumberAnimation { target: cell; property: "_alertShakeX"; from: -7; to: 7;  duration: 90; easing.type: Easing.InOutQuad }
        NumberAnimation { target: cell; property: "_alertShakeX"; from: 7;  to: -4; duration: 80; easing.type: Easing.InOutQuad }
        NumberAnimation { target: cell; property: "_alertShakeX"; from: -4; to: 0;  duration: 70; easing.type: Easing.OutQuad }
    }

    // 本路是否仍处于「被拦截且未完成」状态：弹窗开着 + 本路在未完成名单里。
    // 语义与 unratedChecker() 一致（>=0 为 player 索引，-2/-3 是滑动哨兵，
    // 哨兵不对应任何窗口，自然不会命中）。
    readonly property bool _alertActive: {
        var d = cell.multiGroupDialog
        if (!d || !d.unratedDialogVisible) return false
        var arr = d._pendingMissing
        if (!arr || typeof arr.indexOf !== "function") return false
        return arr.indexOf(cell.playerIdx) >= 0
    }

    // 琥珀色描边呼吸层：只画边框、不填色、不接收鼠标（Rectangle 默认不拦截事件），
    // 因此不会影响选中、打分、拖拽、放大等任何交互。
    // z=90：盖在 HUD（5~20）之上让用户一眼看到，但低于手机比例内选中框(100)
    // 与 checklist 弹窗(210)/菜单(300)，不会遮挡它们。
    //
    // 【为什么是"呼吸"而不是"闪一下就结束"】拦截弹窗是 ApplicationModal，
    // 会盖在视频窗之上；单次 600ms 的脉冲很可能正好被弹窗挡住或用户没看见。
    // 只要弹窗还开着、本路还没评完，就持续缓慢呼吸（1.4s 一轮），
    // 用户随时抬眼都能定位到具体是哪几路——弹窗关闭即自动停止。
    //
    // 【opacity 为何用中间属性】动画会"接管"它目标的属性，若让 opacity 既绑定
    // 表达式又挂动画，两者会互相抢写（qmlint 报 duplicate-property-binding）。
    // 这里让动画只驱动 _alertBreathe，opacity 纯粹由绑定算出，
    // 停止时还能靠 Behavior 平滑淡出，不出现硬切。
    Rectangle {
        id: alertBorder
        anchors.fill: videoBox
        color: "transparent"
        border.color: "#ffb020"
        border.width: 3
        radius: 3
        z: 90
        visible: opacity > 0.01
        opacity: cell._alertActive ? alertBorder._alertBreathe : 0
        property real _alertBreathe: 0.3

        Behavior on opacity { NumberAnimation { duration: 180 } }

        // 用显式 target 而不是 `SequentialAnimation on _alertBreathe`：
        // 后者会把属性声明处的初值当成"另一路绑定"，触发 qmllint
        // duplicate-property-binding 告警。
        SequentialAnimation {
            id: alertBreatheAnim
            running: cell._alertActive
            loops: Animation.Infinite
            NumberAnimation {
                target: alertBorder; property: "_alertBreathe"
                from: 0.30; to: 0.90; duration: 700; easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: alertBorder; property: "_alertBreathe"
                from: 0.90; to: 0.30; duration: 700; easing.type: Easing.InOutQuad
            }
            // 停止后（running=false）把值复位，让 opacity 绑定回到 0
            onRunningChanged: if (!running) alertBorder._alertBreathe = 0.3
        }
    }

    // 收到"翻组被拦"通知：只有本路在未完成名单里才抖一下。
    Connections {
        target: cell.videoAreaRef
        ignoreUnknownSignals: true
        function onUnratedFlashRequested(players) {
            if (!players || typeof players.length !== "number") return
            if (players.indexOf(cell.playerIdx) < 0) return
            // 从当前值重启：连按下一组时每次都完整播一遍
            alertAnim.restart()
        }
    }

    id: cell

    // 【星星打分失效 / checklist 不弹出的根因】RatingLogic.js 没有 `.pragma library`，
    // 每个 import 它的 QML **组件实例**都会拿到一份独立的模块状态副本（Grid 里最多
    // 9 个 VideoCellDelegate 实例，就是 9 份互不相干的 _root/_multiGroupDialog/
    // _ratingsDialog）。本文件此前从未调用过 `RatingLogic._initRating(...)`，
    // 于是每个 cell 自己那份 `_root` 一直是模块顶部兜底的空对象 `{}`：
    //   · 点星星 -> _writeRating 里 `_root.cellRatings.slice()` 直接抛
    //     TypeError: Cannot call method 'slice' of undefined -> 打分失效；
    //   · 抛异常导致后面 `_multiGroupDialog._bumpState()` / checklist 联动
    //     统统没机会执行 -> checklist 弹窗也不会跳出来。
    // 这里补上初始化，让每个 cell 实例的模块副本都指向真正的共享对象。
    Component.onCompleted: {
        RatingLogic._initRating({
            root: viewRoot,
            multiGroupDialog: multiGroupDialog,
            ratingsDialog: ratingsDialog,
            ratingToast: ratingToast
        })
        cell._refreshVideoAspect()
    }
    width:  (parent.width  - parent.spacing * (parent.columns - 1)) / Math.max(1, parent.columns)
    height: (parent.height - parent.spacing * (parent.rows    - 1)) / Math.max(1, parent.rows)
    color: "#000"
    // 手机固定尺寸模式下 videoBox 可能比 cell 还大（以保持"任何窗口大小都等于真机像素"），
    // 必须裁剪到 cell 边界，避免溢出绘到隔壁 cell。常态下 clip 也无功能副作用。
    clip: true
    // 【通道拖拽重排】拖起时半透明 + 淡蓝边框（视觉反馈）
    opacity: cell._dragOpacity
    Behavior on opacity { NumberAnimation { duration: 120 } }
    // 选中边框：跟随 viewRoot.selectedIdx（QML 层显式选中状态），不跟
    // Engine.activeIndex —— 这样默认 selectedIdx=-1 时不会有任何
    // cell 被高亮，避免视觉干扰；点击空白也能取消选中。
    //   - 配色用低饱和雾蓝 #4a6fa5：辨识度足够，但比 #3a7afe 柔和
    //   - 未选中保持深灰 #222，与原视觉一致
    //   - 120ms 过渡，切换 / 评分时观感顺滑
    readonly property bool _isActive: viewRoot.selectedIdx === cell.playerIdx
    // 锁定手机比例时，cell 自身边框淡化为黑（黑边里看不见），选中框由内框 videoBox 绘制；
    // 未锁定时 cell 边框 = 选中框（保持原视觉）。
    readonly property bool _phoneLocked: viewRoot && (viewRoot.phoneFixedActive || viewRoot.phoneAspectRatio > 0)
    border.color: cell._dragBorder.length > 0 ? cell._dragBorder
                : cell._dropTarget ? "#3b8ef2"
                : cell._phoneLocked ? "#000"
                : cell._isRefLane
                  ? (cell._isActive ? "#d4a72c" : "#5c4718")
                : (cell._isActive ? "#4a6fa5" : "#222")
    border.width: cell._isRefLane && !cell._phoneLocked ? 1
                 : cell._dropTarget ? 3 : 2
    Behavior on border.color { ColorAnimation { duration: 120 } }


    // ─── 单路状态（依赖 Engine 每帧 tick 时发出的 positionChanged）──
    // 通过函数代替属性绑定，强制每次 Engine.position 变化都重新求值，
    // 这样单路时间/进度条与该路真实播放位置保持同步。
    function _pos() { Engine.position; return Engine.positionAt(cell.playerIdx) }
    function _dur() { Engine.duration; return Engine.durationAt(cell.playerIdx) }
    function _playing() { Engine.playing; return Engine.playingAt(cell.playerIdx) }

    // 单路首/末帧判定：与 Main.qml 全局工具栏使用同一半帧容差策略。
    // 用途：本 cell 独立工具条上的 << / < / > / >> 灰化，避免用户在末帧
    // 处连按下一帧让底层单路播放器空跑造成卡顿。
    // 依赖 Engine.position/duration，会随 Engine 60Hz tick 自动重求值。
    function _cellFrameDur() {
        var fd = (typeof Engine.frameDurationAt === "function")
                 ? Engine.frameDurationAt(cell.playerIdx) : 0
        return (fd && fd > 0) ? fd : (1.0 / 30.0)
    }
    function _atFirstFrameLocal() {
        var d = _dur()
        if (d <= 0) return false
        return _pos() <= _cellFrameDur() * 0.5
    }
    function _atLastFrameLocal() {
        var d = _dur()
        if (d <= 0) return false
        return (d - _pos()) <= _cellFrameDur() * 0.5
    }

    // REF 参考视频通道（lane 目录名为 REF，或目录 === MultiGroupDialog.refVideoPath）：
    // 只显示视频，不参与任何评分 UI。
    // 依赖 Engine.filePathAt 的 NOTIFY（filesChanged），替换/切组后绑定自动重求值。
    readonly property bool _isRefLane: {
        try {
            var fp = Engine.filePathAt(cell.playerIdx) || ""
            var dir = fp.substring(0, fp.lastIndexOf("/"))
            if (dir.length > 0 && dir.split("/").pop() === "REF") return true
            // 手动模式参考视频：目录路径 === MultiGroupDialog 配置的 refVideoPath
            if (cell.multiGroupDialog && cell.multiGroupDialog.refVideoPath
                && cell.multiGroupDialog.refVideoPath.length > 0
                && dir === cell.multiGroupDialog.refVideoPath) return true
        } catch (e) {}
        return false
    }

    // ─── "已打星但 checklist 未勾"提醒判定 ───────────────────────────
    // 四个条件同时满足才提示：
    //   1) 处于评分模式
    //   2) 不是 REF 参考视频（REF 只做对照，不参与评分，也从不打分）
    //   3) 本路已经打过分（任一维度 > 0；无维度配置时总分 > 0）
    //   4) 当前模式配置了 checklist，但本文件的勾选为空
    //
    // 为什么用"任一维度 > 0"而不是"全部维度打完"：
    //   交互链路是「点任意一颗星 → 立刻弹出 checklist 弹窗 → 用户没勾就关掉」，
    //   所以只要动过星就有漏勾的可能，正好对应你说的"只勾了星星"。
    //   星星没打完的通道本来就会被「未评分」对话框拦住，不会漏到下一组。
    //
    // 只用于 UI 提醒，不参与任何评分 / 校验 / 导出逻辑。
    readonly property bool _hasAnyRating: {
        var arr = viewRoot.cellRatings
        var i = cell.playerIdx
        if (!arr || i < 0 || i >= arr.length) return false
        var v = arr[i]
        if (typeof v === "object" && v !== null) {
            for (var k in v) if (v[k] > 0) return true
            return false
        }
        return typeof v === "number" && v > 0
    }
    readonly property bool _ckCheckedEmpty: {
        // 显式依赖全局变更计数：checklist 存 QSettings，不读它绑定不会刷新
        var _rev = viewRoot.checklistRevision
        // 显式依赖文件列表：翻组 / 替换本路后 filePathAt 会变，必须重算
        var _dep = Engine.titles
        var ck = viewRoot.reviewChecklist
        if (!(ck && typeof ck.length === "number" && ck.length > 0)) return false
        if (typeof Rating === "undefined") return false
        var fp = ""
        try { fp = Engine.filePathAt(cell.playerIdx) || "" } catch (e) { fp = "" }
        if (fp.length === 0) return true
        var raw = Rating.loadString("checklist:" + fp, "")
        if (!raw || raw.length === 0) return true
        try {
            var arr2 = JSON.parse(raw)
            return !(arr2 && typeof arr2.length === "number" && arr2.length > 0)
        } catch (e) { return true }
    }
    readonly property bool _showCkWarning:
        viewRoot.reviewMode && !cell._isRefLane
        && cell._hasAnyRating && cell._ckCheckedEmpty

    // ─── 内容内框（手机比例 / 固定尺寸锁定）───────────────────
    // 三种模式（与 Main.qml root 上的属性保持一致）：
    //   1) viewRoot.phoneFixedActive (W>0 && H>0)：固定像素尺寸；
    //      videoBox 永远 = (phoneFixedWidth × phoneFixedHeight)，
    //      与 cell 大小完全无关。窗口缩放时蓝框尺寸保持不变；
    //      若 cell 比 videoBox 小，则由 cell.clip 裁掉超出部分。
    //   2) viewRoot.phoneAspectRatio > 0：按比例（宽÷高）居中开框，
    //      videoBox 在 cell 内做"contain"适配（保持比例不裁剪）。
    //   3) 都 = 0：videoBox 退化为整个 cell（行为同改造前）。
    // 所有 HUD（序号、路径、控制条、选中框）都锚定到 videoBox。
    // 视频内部的滚轮缩放/右键拖拽/Ctrl+双击复位作用在 Engine 视图变换上，
    // 不会改变 videoBox 自身尺寸。
    Item {
        id: videoBox
        readonly property real _cellAspect: Math.max(0.0001, cell.width / Math.max(1, cell.height))
        readonly property bool _fixed: viewRoot && viewRoot.phoneFixedActive
        // 屏幕校准系数：把 CSS px 标准预设缩放到当前显示器上接近真机大小。
        // 保护：viewRoot 可能为空、属性可能为 undefined / 0 / NaN，统统回退到 1.0。
        readonly property real _scale: {
            if (!viewRoot) return 1.0
            var s = viewRoot.phoneDisplayScale
            if (typeof s !== "number" || isNaN(s) || s <= 0) return 1.0
            return s
        }
        readonly property real _fixW: _fixed ? viewRoot.phoneFixedWidth  * _scale : 0
        readonly property real _fixH: _fixed ? viewRoot.phoneFixedHeight * _scale : 0
        readonly property real _lock: _fixed
                                       ? (_fixW / Math.max(1, _fixH))
                                       : ((viewRoot && viewRoot.phoneAspectRatio > 0)
                                          ? viewRoot.phoneAspectRatio : 0)
        // 固定尺寸模式：尺寸恒等于真机像素，与 cell 大小解耦。
        readonly property real _w: _fixed
                                    ? _fixW
                                    : (_lock <= 0
                                        ? cell.width
                                        : (_cellAspect > _lock ? cell.height * _lock : cell.width))
        readonly property real _h: _fixed
                                    ? _fixH
                                    : (_lock <= 0
                                        ? cell.height
                                        : (_cellAspect > _lock ? cell.height : cell.width / _lock))
        width:  _w
        height: _h
        anchors.centerIn: parent
        // ── 画面靠拢（gatherStrength > 0 时生效）────────────────────────
        // 关键：未启用手机比例锁定时 videoBox 是铺满整个 cell 的（_w=cell.width），
        // 画面"居中留黑边"发生在 VideoFrameProvider 内部的 contain 渲染里，
        // 所以不能用 (cell.width - videoBox.width) 算黑边（恒为 0，靠拢无效）。
        // 正确口径：视频真实宽高比 vAspect = width/height，则 contain 渲染宽
        //   renderW = min(videoBox.width, videoBox.height * vAspect)
        // 单侧黑边 slack = (videoBox.width - renderW)/2；这里按本 cell 所在列
        // 相对网格水平中心的位置，把整个 videoBox（含锚定它的 HUD）朝中心平移
        // slack × 强度。强度 1 时相邻画面仅剩 grid.spacing 的间隙。
        // 只动水平位置，不动尺寸/比例/布局；所有通道用同一强度联动。
        readonly property real _gather: (viewRoot && viewRoot.gatherStrength > 0)
                                        ? Math.min(1, viewRoot.gatherStrength) : 0
        readonly property int _cols: (videoAreaRef && videoAreaRef.gridCols)
                                     ? Math.max(1, videoAreaRef.gridCols()) : 1
        readonly property int _col: (cell.slotIndex % _cols)
        // 列位置相对中心归一化到 [-1, 1]：左列 -1、右列 +1、中间列 0。
        readonly property real _bias: (_cols > 1)
                                      ? (_col - (_cols - 1) / 2) / ((_cols - 1) / 2) : 0
        // 视频真实宽高比（由 cell 的 Connections 维护 _videoAspect）
        readonly property real _vAspect: cell._videoAspect
        readonly property real _renderW: (_vAspect > 0)
            ? Math.min(videoBox.width, videoBox.height * _vAspect)
            : videoBox.width
        // 可平移的最大幅度 = 单侧黑边。
        readonly property real _slack: Math.max(0, (videoBox.width - _renderW) / 2)
        anchors.horizontalCenterOffset: -_bias * _slack * _gather

        // 锁定态下，由内框绘制选中框（与 cell.border 二选一，避免双层框）
        Rectangle {
            anchors.fill: parent
            color: "transparent"
            visible: cell._phoneLocked
            border.color: cell._isActive ? "#4a6fa5" : "#222"
            border.width: 2
            Behavior on border.color { ColorAnimation { duration: 120 } }
            z: 100   // 压过视频帧，但低于上层 HUD/控制条
        }
    }

    // ── HUD 锚定基准（画面实际矩形）─────────────────────────────────────
    // videoBox 铺满整个 cell，竖屏时左右各有 _slack 黑边，画面本身只在中间
    // _renderW 宽的区域。HUD 若锚 videoBox.right 会落到黑边里。
    // hudBox 与 videoBox 同级（cell 的直接子项），水平居中于 videoBox、宽 =
    // 画面渲染宽，正好覆盖画面，并天然跟随 videoBox 的靠拢平移。
    // 【必须是 cell 直接子项】QML anchors 只能锚兄弟或父级；若把 hudBox 放进
    // videoBox 内，cell 下的 HUD 就成了跨级锚定，坐标会静默落到 (0,0)，
    // 所有右侧 HUD 挤到左上角。
    // 不影响 VideoFrameProvider / 选中框 / 滚轮缩放（仍以 videoBox 为基准）。
    Item {
        id: hudBox
        width: videoBox._renderW
        height: videoBox.height
        anchors.centerIn: videoBox
    }

    VideoFrameProvider {
        id: vp
        anchors.fill: videoBox
        anchors.margins: 2
        engine: Engine
        playerIndex: cell.playerIdx
        // 关闭 QtQuick 场景图对本 Item 的纹理插值。本 Item 内部
        // 已经用 sws Lanczos 把帧缩到屏幕物理像素并 1:1 上屏，
        // QtQuick 再做双线性会引入二次重采样 → 网格伪影/字模糊。
        smooth: false
        antialiasing: false
    }

    // ─── 滚轮缩放（独立 WheelHandler，挂在 cell 根 Item 上）────────────────
    // 不依赖任何 MouseArea，避免与左/右键 MouseArea 的层级竞争。
    WheelHandler {
        id: wheelZoom
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        target: null
        onWheel: function(event) {
            if (Engine.fileCount <= 0) return
            var dy = event.angleDelta.y
            if (dy === 0) return
            var step = dy / 120.0
            if (Math.abs(step) < 1e-3) step = (dy > 0 ? 0.05 : -0.05)
            var factor = Math.pow(2.0, step / 12.0)
            // 以 videoBox（画面区）归一化：锁定手机比例后，黑边上滚轮也能合理定位
            // （黑边区域被 clamp 到画面边界）。
            var w = Math.max(1, videoBox.width)
            var h = Math.max(1, videoBox.height)
            var lx = (event.x - videoBox.x) / w
            var ly = (event.y - videoBox.y) / h
            Engine.zoomBy(factor,
                Math.max(0, Math.min(1, lx)),
                Math.max(0, Math.min(1, ly)))
            event.accepted = true
        }
    }

    // ─── 旧「通道编号」数字（保留逻辑，不再显示）────────────────────────
    // 这里的 text 用的是 playerIdx + 1，即底层 player 索引，等价于"该文件在
    // 文件夹里的通道号"。有 REF 置顶（REF 底层是最后一路、显示被压到第 0 槽）
    // 或拖拽重排时，它会与屏幕上的视觉位置错位：REF 挤占了所谓"通道 1"，
    // 旁边 A 显示 1 却其实对应数字键 2，与「放大本路」提示的序号对不上。
    // 按需求：只把显示关掉，计算与 REF 分支原样保留（不删任何逻辑），
    // 屏幕上的编号改由下方 windowBadge 的"窗口号"承担。
    Label {
        id: idxBadge
        anchors.left: hudBox.left
        anchors.top: hudBox.top
        anchors.leftMargin: 6
        anchors.topMargin: 4
        // REF 参考视频通道：数字换成金色 "REF"，一眼与普通评分通道区分
        text: cell._isRefLane ? "REF" : (cell.playerIdx + 1)
        color: cell._isRefLane ? "#f5c518" : "#ffffff"
        font.bold: true
        font.pixelSize: 12
        style: Text.Outline
        styleColor: "#80000000"
        z: 5
        visible: false
    }

    // ─── 窗口编号徽标（着色小圆圈，显示在每个通道最左上角）──────────────
    // 语义：纯"窗口号"，从左到右从 1 开始，= 当前显示槽位 + 1，与数字键 /
    // 「放大本路」按钮提示的序号完全一致（两者都用 cell.slotIndex）。
    //
    // 为什么不用 playerIdx：playerIdx 是底层 player 索引（文件夹通道号），
    // REF 被置顶到第 0 槽时它仍然是最末一路；拖拽重排后同样会错位。
    // 窗口号只反映"它在屏幕上排第几个窗口"，因此有 REF 时 REF = 1、
    // A = 2、B = 3…，不会出现"REF 占了通道 1"的误解。
    //
    // 单路放大视图的特殊处理：
    //   Single 布局下 Repeater 只渲染 1 个 cell，slotIndex 恒为 0，
    //   直接用它会让编号永远是 1（无论放大的是哪一路）。此时改为向
    //   VideoArea 反查 slotOfPlayer(playerIdx)，还原它在多路布局里的位置。
    //
    // 不绑定任何多余逻辑：不参与评分、不参与选中、不参与放大判定，
    // 也不响应鼠标（无 MouseArea，点击直接穿透到下层 cell），
    // 仅跟随「通道信息」开关（C 键）与其它 HUD 一起显隐。
    Rectangle {
        id: windowBadge
        anchors.left: hudBox.left
        anchors.top: hudBox.top
        anchors.leftMargin: 6
        anchors.topMargin: 4
        width: 18
        height: 18
        radius: 9
        // 低饱和雾蓝填充（与选中边框 #4a6fa5 同色系，取稍高不透明度保证
        // 在亮/暗画面上都能读清），外加一圈极淡白描边提升与视频的分离度。
        color: "#cc4a6fa5"
        border.width: 1
        border.color: "#59ffffff"
        z: 6
        visible: viewRoot.effectiveChannelVisible

        // 窗口号（1 起）。依赖 _laneOrderBump / fileCount / layoutMode
        // 自动重算，拖拽重排、翻组、切换布局后都会即时更新。
        readonly property int windowNo: {
            // 显式依赖：拖拽交换只改 _laneOrder + _laneOrderBump，若不在
            // 绑定里直接读到这两个属性，编号可能停在旧值。
            var _dep = Engine.fileCount
            var _bump = cell.videoAreaRef ? cell.videoAreaRef._laneOrderBump : 0
            if (Engine.layoutMode === 0) {
                // 单路：反查原始槽位（slotIndex 在单路下恒为 0，不可用）
                if (cell.videoAreaRef
                        && typeof cell.videoAreaRef.slotOfPlayer === "function") {
                    var s = cell.videoAreaRef.slotOfPlayer(cell.playerIdx)
                    if (s >= 0) return s + 1
                }
                // 兜底：顺序表不可用（极端场景）时退回 player 索引
                return cell.playerIdx + 1
            }
            return (cell.slotIndex >= 0 ? cell.slotIndex : cell.playerIdx) + 1
        }

        Text {
            anchors.centerIn: parent
            text: windowBadge.windowNo
            color: "#ffffff"
            font.pixelSize: 11
            font.bold: true
        }
    }

    // 顶部左上角"路径胶囊"：紧贴序号徽标右侧，显性显示 父目录/文件名。
    //
    // 设计动机（方案 B）
    // -----------------
    //   原本路径塞在右上 channelBar 里，与 帧号/时间/星条/⋯/⤢/✕ 共抢一行；
    //   三宫格小窗下右侧固定占用 ≈270px，留给路径只剩 <100px，文件名经常被
    //   省略到只剩 "1…"，无法区分多路同名 1.mp4。
    //
    //   方案 B 把路径独立成左上角自有胶囊，与 channelBar 同 y、不增加遮挡高度，
    //   宽度上限独立计算（cell 宽 ≈55%），且不与右侧按钮区争夺空间。
    //
    //   左 = "是谁"（路径） | 右 = "是什么状态/能做什么"（数据 + 操作按钮）。
    //
    // 显隐与样式
    // -----------
    //   · 与 channelBar 共用 effectiveChannelVisible：按 C 一并隐藏；
    //   · 整体 hover 弹 ToolTip 显示完整路径，便于深层目录辨识；
    //   · 文件名末尾省略（ElideRight），目录段始终完整显示。
    Rectangle {
        id: pathBar
        anchors.left: windowBadge.right
        anchors.top: windowBadge.top
        anchors.leftMargin: 6
        radius: 3
        // 调稀透明度（0xaa≈67% → 0x33≈20%），在不遮挡画面的前提下
        // 保留一点点软遮罩，避免路径/文件名文字与同色底画面贴一起不可读。
        color: "#33000000"
        z: 5
        visible: viewRoot.effectiveChannelVisible && fileNameLabel.text !== "—"
        // 宽度上限：不再写死"扣 280"，而是动态跟随右上 channelBar 的实际宽度。
        // 公式： cell宽 − windowBadge右边 − leftMargin(6) − channelBar实宽 − channelBar右锁margin(6) − 安全间距(8)
        // 这样 HUD 变窄后 pathBar 可以跨越原本被 280 硕占的区域，三宫格中也能尽量完整显示。
        // channelBar 不可见时 (effectiveChannelVisible=false) 以 0 计，路径可独享整个顶部。
        // 注：这里的左偏移基准已从旧的 idxBadge 换成 windowBadge（固定 18px 圆圈）——
        // 旧徽标隐藏后仍会按 "REF"/数字 撑出不同宽度，用它算会忽宽忽窄。
        readonly property int _channelOccupiedW: channelBar.visible ? (channelBar.width + 6 + 8) : 8
        readonly property int _maxAvailWidth:
            Math.max(150, hudBox.width - (windowBadge.width + 6) - 6 - _channelOccupiedW)

        // 【为什么需要 TextMetrics】原来 implicitWidth 是 pathRow.implicitWidth + 12，
        // 而 pathRow 的隐式宽度又由 pathInner（= 目录 implicitWidth + 文件名
        // implicitWidth）逐级累加而来。Text 的 implicitWidth 是带小数且各自
        // 取整的，累加后与实际排版宽度存在亚像素差；只要差一丁点，
        // Text.elide 就判定"放不下"并把尾部换成省略号——于是出现
        // "A/1.mp4" 明明右侧还有大片空白却显示成 "A/1.m…"。
        // 这里直接用 TextMetrics 量出两段的真实 advanceWidth 相加，
        // 再加 3px 余量，保证只要没被右侧胶囊条真正挤到，就一个字都不省略。
        TextMetrics {
            id: dirMetrics
            // 字体直接绑定到实际渲染的 Text，避免默认字体族/粗细不一致
            // 造成测量偏差（Text 可能继承 ApplicationWindow 的全局字体）。
            font: dirPrefixLabel.font
            text: pathBar.pathInfo.dir.length > 0
                  ? (pathBar.pathInfo.dir + "/")
                  : ""
        }
        TextMetrics {
            id: fileMetrics
            font: fileNameLabel.font
            text: pathBar.pathInfo.file
        }

        // 目录 + 文件名的真实排版宽度（未含左右 6px 内边距）
        readonly property real _textW: dirMetrics.advanceWidth + fileMetrics.advanceWidth

        implicitWidth:  Math.ceil(_textW) + 12 + 3
        implicitHeight: pathRow.implicitHeight + 4
        width:  Math.min(implicitWidth, _maxAvailWidth)
        height: implicitHeight

        // 路径解析：拆出 dir / file 两段；显式引用 Engine.titles 让本绑定能在
        // 视频切换 / 替换时自动重算（titles 带 NOTIFY filesChanged）。
        readonly property var pathInfo: {
            var _dep = Engine.titles
            var p = Engine.filePathAt(cell.playerIdx)
            if (!p || p.length === 0) return { dir: "", file: "—" }
            var norm = p.replace(/\\/g, "/")
            var parts = norm.split("/")
            var fname = parts.length > 0 ? parts[parts.length - 1] : norm
            var parent = parts.length > 1 ? parts[parts.length - 2] : ""
            return { dir: parent, file: fname }
        }

        RowLayout {
            id: pathRow
            anchors.fill: parent
            anchors.leftMargin: 6
            anchors.rightMargin: 6
            anchors.topMargin: 2
            anchors.bottomMargin: 2
            spacing: 0

            Item {
                id: pathInner
                Layout.fillWidth: true
                Layout.preferredHeight: 14
                // 用 TextMetrics 的实测宽度，而不是各 Text 的 implicitWidth。
                // 原因：fileNameLabel 同时有 left/right 锚点，其 implicitWidth 与
                // 父项宽度互相依赖，首轮布局若算出 0 就再也不会重算，
                // parent 的 preferredWidth 被冻结成"只有目录"的窄宽度，
                // 于是文件名被 elide 成 "A/1.m…"——即用户看到的现象。
                Layout.preferredWidth: pathBar._textW
                Layout.minimumWidth: Math.min(dirMetrics.advanceWidth + 16, 160)

                // 目录段：永远完整显示（不省略），靠左
                Text {
                    id: dirPrefixLabel
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    color: "#9fd3ff"          // 略偏冷色，让目录与文件名一眼可辨
                    font.pixelSize: 11
                    text: pathBar.pathInfo.dir.length > 0
                          ? (pathBar.pathInfo.dir + "/")
                          : ""
                }
                // 文件名段：占用剩余宽度，超出从尾部省略
                Text {
                    id: fileNameLabel
                    anchors.left: dirPrefixLabel.right
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    color: "#e8e8ec"
                    font.pixelSize: 11
                    elide: Text.ElideRight    // 文件名尾部省略
                    text: pathBar.pathInfo.file
                }
            }
        }

        ToolTip.visible: pathHover.containsMouse && fileNameLabel.text !== "—"
        ToolTip.delay: 400
        ToolTip.timeout: 8000
        ToolTip.text: {
            var _dep = Engine.titles
            var p = Engine.filePathAt(cell.playerIdx)
            return (p && p.length > 0) ? p : ""
        }
        MouseArea {
            id: pathHover
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.NoButton  // 仅悬停显示 ToolTip，不拦截点击
        }
    }

    // 【REF 通道专属标识】左上角第二行小字：紧跟路径胶囊下方换行显示，与左列对齐。
    //   · 去掉胶囊底/描边，只留一行金色小字 + 描边阴影，避免与路径行抢视觉；
    //   · 左边缘与序号徽标/路径胶囊同为 6px，整体左列两行整齐对齐；
    //   · 跟随 effectiveChannelVisible（C 键）显隐，与其他 HUD 统一。
    Text {
        id: refBanner
        anchors.left: hudBox.left
        anchors.leftMargin: 6
        anchors.top: pathBar.bottom
        anchors.topMargin: 2
        text: "◈ 参考视频 · 不参与评分"
        color: "#f5c518"
        font.pixelSize: 10
        font.bold: true
        style: Text.Outline
        styleColor: "#99000000"
        z: 5
        visible: cell._isRefLane && viewRoot.effectiveChannelVisible
    }

    // 顶部右侧"通道信息"胶囊条：帧号 · 时间戳 · 文件名。
    // 受全局"通道信息"开关控制，默认显示；帧号/时间戳随 Engine.position 自动刷新。
    Rectangle {
        id: channelBar
        anchors.right: hudBox.right
        anchors.top: hudBox.top
        anchors.margins: 6
        radius: 6
        // 【苹果深色玻璃观感】(Vibrancy Dark 风格，参考 macOS 视频播放器悬浮控件)
        //   底色：#66101014  ≈ 40% α 的近黑，比原 #55000000 略透一点，让下方视频
        //          画面能"渗"上来一点色彩，形成深色玻璃的通透感。
        //   无描边：与图 2 悬浮按钮观感一致，去掉勾边让胶囊融入视频。
        //   圆角：保留 6，与全局深色 Popup / ToolTip 主题的圆角对齐。
        // 注意：Qt Quick 的 Rectangle 无法真正对下层做高斯模糊（需要 MultiEffect/FastBlur
        // 每帧采样视频纹理，性能代价大且不好裁剪），此处走"半透明深色"路线，
        // 与项目现有 phoneAspectPopup / ToolTip 深色主题一致。
        color: "#66101014"
        border.width: 0
        z: 5
        visible: viewRoot.effectiveChannelVisible
        // 宽/高按内容自适应；同时设"可用上限"避免文件名过长把胶囊条
        // 撑出本路 cell 边界（参考图：右路 ours_hysj.../1.mp4 越界到下一路）。
        // 上限 = cell 宽 − 右锚 margin (6) − 左上角序号徽标占位 (22+6 margin+6 安全间距 = 34) ≈ cell.width − 40。
        // 当 implicitWidth 超过上限时，width 收敛到上限，channelRow 在 anchors.fill
        // 下被同步压缩，唯一可压缩项 pathLabelWrap 触发 ElideLeft 省略。
        readonly property int _maxAvailWidth: Math.max(120, hudBox.width - 40)
        implicitWidth:  channelCol.implicitWidth + 12
        implicitHeight: channelCol.implicitHeight + 6
        width:  Math.min(implicitWidth, _maxAvailWidth)
        height: implicitHeight

        // 动态信息（帧号/时间戳）随引擎位置变化刷新
        property var info: ({})
        function refreshInfo() {
            if (visible) info = Engine.videoInfoAt(cell.playerIdx)
        }
        Connections {
            target: Engine
            function onPositionChanged() { channelBar.refreshInfo() }
        }
        onVisibleChanged: refreshInfo()
        Component.onCompleted: refreshInfo()

        // 两行布局（ColumnLayout）：
        //   第 1 行：评分星条 + 操作按钮（⋯ ⤢ ✕）—— 用户高频交互的入口
        //   第 2 行：帧号 + 时间戳            —— 仅展示用的实时数据
        //   第 3 行：多维评分星条（multi_dim 模式，每个维度一行，位于时间戳下方）
        // 整体右对齐，channelBar 宽度由各行 implicitWidth 的较大者决定。
        ColumnLayout {
            id: channelCol
            anchors.fill: parent
            anchors.leftMargin: 6
            anchors.rightMargin: 6
            anchors.topMargin: 2
            anchors.bottomMargin: 2
            spacing: 2

            // ────── 第 1 行：评分 + 操作按钮 ──────
            RowLayout {
                id: channelRowTop
                Layout.alignment: Qt.AlignRight
                spacing: 6

                // 评分星条：非 multi_dim 模式且无维度配置时显示（有维度时走 multiDimBlock）
                // 【恒定隐藏】原设计里"无维度配置"时把星星塞在顶部行末尾作为兜底；
                // 但软件启动时远程配置尚未拉回 → cellReviewDimensions.length === 0，
                // 会先在顶部露一排星星；几百毫秒后拉到维度 → 切换到下方"总分"行，
                // 视觉上星星"从上方跳到下方"很突兀（见 issue：启动跳变）。
                // 由于所有正式模式（quality/qualityAB/quality_slide/multi_dim 等）
                // 都必然配置了维度，"无维度"只可能出现在"远程配置永远拉不到"的极端场景，
                // 此时用户本就无法评分，索性不显示这个孤儿星条，让 UI 稳定不跳。
                // 保留完整实现以便未来需要时可通过恢复 visible 条件复用。
                Row {
                    id: inlineStarRow
                    spacing: 2
                    visible: false
                    Layout.alignment: Qt.AlignVCenter
                    property int hoverRating: 0
                    readonly property int currentRating: {
                        var arr = viewRoot.cellRatings
                        var i = cell.playerIdx
                        if (i < 0 || i >= arr.length) return 0
                        var v = arr[i]
                        return (typeof v === "number" && v > 0) ? v : 0
                    }
                    Repeater {
                        model: viewRoot.reviewMaxStars > 0 ? viewRoot.reviewMaxStars : 5
                        delegate: Item {
                            width: 18
                            height: 18
                            property int starIndex: index + 1
                            property bool active: inlineStarRow.hoverRating > 0
                                ? starIndex <= inlineStarRow.hoverRating
                                : starIndex <= inlineStarRow.currentRating
                            Text {
                                anchors.centerIn: parent
                                text: parent.active ? "★" : "☆"
                                // 空心星星：深色玻璃底 + 纯白 + 加粗，深浅视频底都清晰可辨。
                                // 点亮的实心星星保持金黄 #f5c518。
                                color: parent.active ? "#f5c518" : "#ffffff"
                                font.pixelSize: 15
                                font.bold: true
                            }
                            MouseArea {
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                onEntered: inlineStarRow.hoverRating = parent.starIndex
                                onExited:  inlineStarRow.hoverRating = 0
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.RightButton) {
                                        RatingLogic._writeRating(cell.playerIdx, 0)
                                    } else {
                                        RatingLogic._writeRating(cell.playerIdx, parent.starIndex)
                                    }
                                    inlineStarRow.hoverRating = 0
                                }
                            }
                        }
                    }
                    ToolTip.visible: inlineStarRow.hoverRating > 0
                    ToolTip.delay: 200
                    ToolTip.timeout: 1500
                    ToolTip.text: "左键打分 · 右键清空"
                }

                // 【cell hover 工具按钮】⋯ 替换本路、⤢ 放大/还原、✕ 关闭本路
            Rectangle {
                id: moreBtn
                Layout.preferredWidth: 18
                Layout.preferredHeight: 18
                Layout.leftMargin: 2
                radius: 9
                visible: viewRoot.effectiveChannelVisible
                color: replaceArea.containsMouse ? "#3a78c8"
                      : replaceArea.pressed     ? "#2a5994"
                                                : "#55ffffff"
                Behavior on color { ColorAnimation { duration: 90 } }
                Text {
                    anchors.centerIn: parent
                    // 用水平三点 ⋯（macOS/iOS/Material 通用的"更多/打开选项"语义），
                    // 避开 ↻ 与"重置/重新加载"视觉撞车。需要靠下半像素才视觉居中。
                    anchors.verticalCenterOffset: -1
                    text: "⋯"
                    color: "white"
                    font.pixelSize: 14
                    font.bold: true
                }
                MouseArea {
                    id: replaceArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        // 直接走替换流程：viewRoot 上的 openReplaceFor 包办两步
                        // (pendingReplaceIdx 写入 + replaceDialog.open())
                        viewRoot.openReplaceFor(cell.playerIdx)
                    }
                }
                ToolTip.visible: replaceArea.containsMouse
                ToolTip.delay: 400
                ToolTip.timeout: 8000
                // 显示完整路径；用 Engine.titles 作响应式依赖（titles 带 NOTIFY filesChanged），
                // 切换 / 替换视频后 ToolTip 文本会自动刷新；路径取不到时回退到文件名。
                ToolTip.text: {
                    var arr = Engine.titles
                    var i = cell.playerIdx
                    var p = Engine.filePathAt(i)
                    if (p && p.length > 0) return p
                    return (i >= 0 && i < arr.length) ? arr[i] : "替换本路视频"
                }
            }
            // 【cell hover 工具按钮】放大/还原本路：等价于按数字键 1..9。
            //   · 当前不是单路视图，或单路视图但聚焦的不是本路 → 进入单路并聚焦本路（=放大）
            //   · 当前是单路视图且聚焦的就是本路           → 回到上次的多路布局（=还原）
            // 复用 RatingLogic._toggleOne(slot)，与数字键完全同一套行为，不重复实现。
            // 【必须传槽位而非 player 索引】_toggleOne 的入参语义是「数字键对应的显示槽位」，
            //   内部还会再过一次 slotPlayerIndex()。有 REF 置顶（REF 底层是最后一路、
            //   显示在第 0 槽）或拖拽重排时，playerIdx ≠ slotIndex，传 playerIdx 会被
            //   二次映射到别的通道——表现为「明明 hover 的是第一个格子(REF)，点下去
            //   却放大了数字键 4 对应的那一路」。
            // 用方框图标 ⤢ / ⤡ 区分两态：放大态显示 ⤡（视觉上"缩回"），多路态显示 ⤢。
            Rectangle {
                id: zoomBtn
                Layout.preferredWidth: 18
                Layout.preferredHeight: 18
                Layout.leftMargin: 2
                radius: 9
                visible: viewRoot.effectiveChannelVisible
                // 当前是否处于"本路单路放大"态（activeIndex 是 player 索引，故用 playerIdx 比对）
                readonly property bool isSolo:
                    Engine.layoutMode === 0
                    && Engine.activeIndex === cell.playerIdx
                // 数字键序号：显示槽位（0-based）+1，与屏幕上的通道序号 / 数字键一致。
                // 单路视图下 Repeater 只有 1 个 cell、slotIndex 恒为 0，此时多路布局里的
                // 序号无法得知，沿用旧行为不显示具体数字（只提示"再按数字键"）。
                readonly property int keyNo:
                    (cell.slotIndex >= 0 ? cell.slotIndex : cell.playerIdx) + 1
                readonly property bool isMultiLane: Engine.layoutMode !== 0
                color: zoomArea.containsMouse ? "#3a78c8"
                      : zoomArea.pressed     ? "#2a5994"
                                             : "#55ffffff"
                Behavior on color { ColorAnimation { duration: 90 } }
                Text {
                    anchors.centerIn: parent
                    // ⤢ = 放大（four arrows out）；⤡ = 缩回（arrows in）
                    // 这两个 Unicode 在大部分平台都有完整字形，无需依赖 SF Symbols。
                    text: zoomBtn.isSolo ? "⤡" : "⤢"
                    color: "white"
                    font.pixelSize: 12
                    font.bold: true
                }
                MouseArea {
                    id: zoomArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    // 传槽位号（不是 playerIdx）：与数字键同语义，_toggleOne 内部再做一次映射
                    onClicked: RatingLogic._toggleOne(cell.slotIndex >= 0
                                                      ? cell.slotIndex : cell.playerIdx)
                }
                ToolTip.visible: zoomArea.containsMouse
                ToolTip.delay: 400
                ToolTip.timeout: 3000
                ToolTip.text: zoomBtn.isSolo
                              ? "还原多路布局（同：再按数字键）"
                              : (zoomBtn.isMultiLane
                                 ? "放大本路（等同按数字键 " + zoomBtn.keyNo + "）"
                                 : "放大本路")
            }
            // 关闭本路的 ✕ 按钮：常驻显示（不随 hover 消失），仅当用户按 C
            // 关闭通道信息条 / 全屏抑制角标时才隐藏，与同一行的 #idx·时间·文件名
            // 信息条共用一套可见性，避免鼠标在 ⋯/✕ 与 cell 边缘之间
            // 闪掉、菜单边缘抖动。
            // 调用 Engine.closeAt(idx) 后，fileCount 变化会触发 visibleCount/Repeater
            // 重新求值，UI 自动收拢 —— 不需要额外手动刷新。
            Rectangle {
                Layout.preferredWidth: 18
                Layout.preferredHeight: 18
                Layout.leftMargin: 2
                radius: 9
                visible: viewRoot.effectiveChannelVisible
                color: closeArea.containsMouse ? "#e0454d"
                      : closeArea.pressed     ? "#a83239"
                                              : "#55ffffff"
                Behavior on color { ColorAnimation { duration: 90 } }
                Text {
                    anchors.centerIn: parent
                    text: "✕"
                    color: "white"
                    font.pixelSize: 11
                    font.bold: true
                }
                MouseArea {
                    id: closeArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Engine.closeAt(cell.playerIdx)
                }
                ToolTip.visible: closeArea.containsMouse
                ToolTip.delay: 600
                ToolTip.timeout: 3000
                ToolTip.text: "关闭本路视频"
            }
            }   // ← end of channelRowTop（第 1 行：星条 + ⋯ + ⤢ + ✕）

            // ──────── 第 2 行：帧号 + 时间戳（实时数据） ────────
            // 仅展示用，不交互；右对齐贴齐 channelBar 右边界。
            // 单独成行后，避免与第 1 行的星条/按钮抢同一行的可用宽度，
            // 三宫格小窗下也能完整显示「#frame · 0.000s」。
            RowLayout {
                id: channelRowBottom
                Layout.alignment: Qt.AlignRight
                spacing: 8

                // 帧号（固定最小宽度，避免 1/2/3/4 位数字之间抖动）
                // 深色玻璃底 + 白字加粗，在任何视频画面下都清晰可辨。
                Text {
                    color: "#ffffff"
                    font.pixelSize: 11
                    font.bold: true
                    font.family: "Menlo, Monaco, Courier New, monospace"
                    horizontalAlignment: Text.AlignRight
                    Layout.minimumWidth: 56
                    Layout.preferredWidth: 56
                    text: channelBar.info.frameNum !== undefined
                          ? "#" + channelBar.info.frameNum
                          : "#—"
                }
                Rectangle {
                    Layout.preferredWidth: 1
                    Layout.preferredHeight: 12
                    // 分隔小竖线：深色玻璃底上用半透明白
                    color: "#55ffffff"
                }
                // 时间戳（固定最小宽度，避免抖动）
                Text {
                    color: "#ffffff"
                    font.pixelSize: 11
                    font.bold: true
                    font.family: "Menlo, Monaco, Courier New, monospace"
                    horizontalAlignment: Text.AlignRight
                    Layout.minimumWidth: 70
                    Layout.preferredWidth: 70
                    text: channelBar.info.pts !== undefined
                          ? channelBar.info.pts.toFixed(3) + "s"
                          : "—"
                }
            }
            // ────── 第 3 行：多维评分行（multi_dim 模式，或其他模式有维度配置时）──────
            Column {
                id: multiDimBlock
                // 评分维度行只在"确有评分任务"时显示：随便拖入的散文件没有绑定
                // 任何任务（multiGroupDialog.active=false），此时即便 Rating.currentMode
                // 持久化残留着上次的 multi_dim、维度配置也还在，也不该凭空出现星条。
                visible: !cell._isRefLane
                         && viewRoot.reviewMode && (viewRoot.isMultiDimMode || viewRoot.cellReviewDimensions.length > 0)
                         && cell.multiGroupDialog && cell.multiGroupDialog.active
                spacing: 1
                Layout.alignment: Qt.AlignRight

                Repeater {
                    id: dimRepeater
                    // 【关键】直接把整个数组作为 model：
                    // 当 root.reviewDimensions = _dims 时数组引用变化，Repeater 会完全销毁重建所有 delegate，
                    // 内层 Repeater 也随之全部重建，从新的 modelData 直接读 starCount，
                    // 彻底避免 QML var 惰性求值 / binding 依赖建立失败等问题。
                    model: viewRoot.cellReviewDimensions
                    delegate: Row {
                        id: dimRow
                        spacing: 2
                        layoutDirection: Qt.LeftToRight
                        // 直接从 modelData 拿维度对象（delegate 重建时会带上最新数据）
                        readonly property var dimData: modelData || null
                        property string dimKey: dimData ? (dimData.key || "") : ""
                        property int dimHover: 0

                        Text {
                            text: dimRow.dimKey
                            // 维度名（"总分/动作/物理/商品"等）：深色玻璃底 + 纯白 + 加粗，
                            // 字号 12、宽度 26 保持不变，避免撑开原布局。
                            color: "#ffffff"
                            font.pixelSize: 12
                            font.bold: true
                            width: 24
                            horizontalAlignment: Text.AlignRight
                            anchors.verticalCenter: parent.verticalCenter
                        }

                            Repeater {
                            // 直接从外层 delegate 的 dimData 取 starCount：
                            // delegate 由外层 Repeater 重建时创建，dimData 就是最新维度对象
                            model: {
                                var d = dimRow.dimData
                                if (!d) return 5
                                if (d.starCount > 0) return d.starCount
                                return (d.levels && d.levels.length > 0) ? d.levels.length : 5
                            }
                            delegate: Item {
                                id: dimStarItem
                                width: 16; height: 16
                                property int starIdx: index + 1
                                property int curScore: {
                                    var arr = viewRoot.cellRatings
                                    var i = cell.playerIdx
                                    if (!arr || i < 0 || i >= arr.length) return 0
                                    var v = arr[i]
                                    return (typeof v === "object" && v !== null) ? (v[dimRow.dimKey] || 0) : 0
                                }
                                property bool lit: dimRow.dimHover > 0
                                    ? dimStarItem.starIdx <= dimRow.dimHover
                                    : dimStarItem.starIdx <= dimStarItem.curScore
                                Text {
                                    anchors.centerIn: parent
                                    text: dimStarItem.lit ? "★" : "☆"
                                    // 空心星与维度名保持同色系（纯白 + 加粗），
                                    // 在深色玻璃底 + 各种视频底色下稳定可见；
                                    // 点亮的实心星保持金黄 #f5c518。
                                    color: dimStarItem.lit ? "#f5c518" : "#ffffff"
                                    font.pixelSize: 14
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    onEntered: dimRow.dimHover = dimStarItem.starIdx
                                    onExited:  dimRow.dimHover = 0
                                    onClicked: function(mouse) {
                                        if (mouse.button === Qt.RightButton) {
                                            RatingLogic._writeRating(cell.playerIdx, 0, dimRow.dimKey)
                                        } else {
                                            RatingLogic._writeRating(cell.playerIdx, dimStarItem.starIdx, dimRow.dimKey)
                                            // 打完任意维度后弹出 checklist（有 checklist 配置即弹，不限评分模式）
                                            console.log("[Checklist] 星星点击 dimKey=" + dimRow.dimKey
                                                + " starIdx=" + dimStarItem.starIdx
                                                + " reviewChecklist=" + JSON.stringify(viewRoot.reviewChecklist)
                                                + " length=" + (viewRoot.reviewChecklist ? viewRoot.reviewChecklist.length : "null"))
                                            if (viewRoot.reviewChecklist
                                                    && viewRoot.reviewChecklist.length > 0) {
                                                var fp = Engine.filePathAt(cell.playerIdx)
                                                console.log("[Checklist] 准备弹窗 fp=" + fp
                                                    + " popup.parent=" + checklistPopup.parent
                                                    + " popup.visible=" + checklistPopup.visible)
                                                checklistPopup._filePath = fp || ""
                                                checklistPopup._loadChecked()
                                                // 定位到 dimRow 左侧，避免遮挡星星
                                                var mapped = dimRow.mapToItem(cell, 0, 0)
                                                var popH = checklistPopup.implicitHeight
                                                var popW = checklistPopup.width
                                                // 优先显示在左侧；若左侧空间不足则显示在右侧
                                                var px = mapped.x - popW - 6
                                                if (px < 0) px = mapped.x + dimRow.width + 6
                                                // 水平钳制到 Popup 实际可视边界（Overlay）内：
                                                // Popup 显示在覆盖整个窗口的 overlay 上，其可见范围
                                                // 由 overlay 决定。cell.Window 在 Windows 上不稳，
                                                // 改用 overlay 宽度 + cell→overlay 坐标映射，跨平台一致。
                                                var ov = checklistPopup.Overlay.overlay
                                                if (ov && ov.width > 0) {
                                                    var cellInOv = cell.mapToItem(ov, 0, 0)
                                                    var ovW = ov.width
                                                    var absX = cellInOv.x + px
                                                    // 右溢出：整体左移贴右边（留 4px 余量）
                                                    if (absX + popW > ovW - 4)
                                                        px = ovW - 4 - popW - cellInOv.x
                                                    // 左溢出：贴左边
                                                    if (cellInOv.x + px < 4)
                                                        px = 4 - cellInOv.x
                                                }
                                                // 垂直居中对齐 dimRow
                                                var py = mapped.y + (dimRow.height - popH) / 2
                                                py = Math.max(4, Math.min(py, cell.height - popH - 4))
                                                checklistPopup.x = px
                                                checklistPopup.y = py
                                                checklistPopup.open()
                                                console.log("[Checklist] open() 已调用 popup.visible=" + checklistPopup.visible)
                                            } else {
                                                console.warn("[Checklist] 条件不满足，不弹窗：reviewChecklist=",
                                                    JSON.stringify(viewRoot.reviewChecklist))
                                            }
                                        }
                                        dimRow.dimHover = 0
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }   // ← end of channelCol（ColumnLayout 三行布局）
    }

    // ─── checklist 漏勾提示（仅"已打星但没勾检查项"时出现）───────────────
    // 用户场景：只点了星星就直接翻下一组，checklist 一个都没勾。
    // 星条看起来"已经评完"，很容易漏掉检查项，导致导出的标注数据缺一项。
    // 这里在右上通道信息栏正下方补一行醒目提示，帮助快速定位漏勾的通道。
    //
    // 为什么放在 channelBar 外面而不是作为 channelCol 的第 4 行：
    //   channelBar 的宽度由各行 implicitWidth 的较大者决定，多塞一行文字
    //   会把整个信息栏撑宽，进而挤压左侧路径胶囊，让文件名重新变成省略号。
    //   独立悬挂在下方则完全不参与 channelBar 的宽度计算。
    //
    // 显隐条件见 cell._showCkWarning：非 REF + 有 checklist 配置 +
    // 已打分 + checklist 勾选为空。纯提示，不参与任何评分 / 校验逻辑。
    Text {
        id: ckWarningRow
        anchors.right: channelBar.right
        anchors.top: channelBar.bottom
        anchors.topMargin: 3
        // 跟随通道信息栏（C 键）显隐：HUD 全隐藏时提示也不单独残留。
        visible: cell._showCkWarning && viewRoot.effectiveChannelVisible
        text: "⚠ 已打分，未勾检查项"
        // 琥珀黄而非红色：这是"漏了一步"的提醒，不是错误告警。
        // style 描边保证在亮/暗画面上都能读清。
        color: "#f0b429"
        font.pixelSize: 10
        font.bold: true
        style: Text.Outline
        styleColor: "#99000000"
        z: 5
    }

    // ─── Checklist Popup（打完总分后弹出，多维评分模式专用）──────────────
    Popup {
        id: checklistPopup
        width: 180
        padding: 0
        modal: false
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
        z: 210

        // 【切组残留修复】上一组的 checklist 弹窗随组切换残留：
        // 底部按钮点击时鼠标必然落在 Popup 外 → 触发 CloseOnPressOutside 自动关闭；
        // 而快捷键（Ctrl+↓）无鼠标事件 → Popup 保持打开，翻组后仍悬浮在旧位置。
        // 统一修复：文件列表变化（翻组 / 切宫格 / 关闭通道等）时，若本弹窗仍开着，
        // 直接关闭——两个入口行为对齐，且覆盖单路浏览翻页等其他切组路径。
        Connections {
            target: Engine
            function onFilesChanged() {
                if (checklistPopup.visible) {
                    console.log("[Checklist] filesChanged → 关闭残留的 checklist 弹窗")
                    checklistPopup.close()
                }
            }
        }

        property string _filePath: ""
        // 当前勾选的 key 集合（JS 对象当 Set 用）
        property var _checked: ({})

        // 从持久化读取已勾选项
        function _loadChecked() {
            var key = "checklist:" + _filePath
            if (_filePath.length === 0 || typeof Rating === "undefined") {
                _checked = {}
                return
            }
            var raw = Rating.loadString(key, "")
            if (raw.length === 0) { _checked = {}; return }
            try {
                var arr = JSON.parse(raw)
                var obj = {}
                for (var i = 0; i < arr.length; i++) obj[arr[i]] = true
                _checked = obj
            } catch(e) { _checked = {} }
        }

        // 保存勾选项到持久化
        function _saveChecked() {
            if (_filePath.length === 0 || typeof Rating === "undefined") return
            var key = "checklist:" + _filePath
            var arr = Object.keys(_checked).filter(function(k){ return _checked[k] })
            Rating.saveString(key, JSON.stringify(arr))
        }

        // 切换某个 key 的勾选状态（含互斥逻辑）
        function _toggle(key) {
            var excl = viewRoot.reviewChecklistExclusiveKey
            var newChecked = Object.assign({}, _checked)
            if (newChecked[key]) {
                // 已勾选 → 取消
                delete newChecked[key]
            } else {
                if (key === excl) {
                    // 勾选互斥项 → 清空其他所有
                    newChecked = {}
                    newChecked[key] = true
                } else {
                    // 勾选普通项 → 取消互斥项
                    delete newChecked[excl]
                    newChecked[key] = true
                }
            }
            _checked = newChecked
            _saveChecked()
            // 通知 Main.qml：checklist 勾选变化 → 触发 allGroupsRated 响应式重算，
            // 让"下一组"按钮亮/灰状态与"下一组切换未评分校验"同步生效。
            if (viewRoot && typeof RatingLogic._onChecklistChanged === "function") {
                try { RatingLogic._onChecklistChanged() } catch (e) {}
            }
        }

        background: Rectangle {
            color: "#cc1a1a1f"
            border.color: "#33ffffff"
            border.width: 1
            radius: 6
        }

        Column {
            id: checklistCol
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 0 }
            spacing: 0

            // 标题
            Item {
                width: parent.width
                height: 28
                Text {
                    anchors { left: parent.left; leftMargin: 10; verticalCenter: parent.verticalCenter }
                    text: "问题标记"
                    color: "#e8e8ec"
                    font.pixelSize: 12
                    font.bold: true
                }
                // 关闭按钮
                Text {
                    anchors { right: parent.right; rightMargin: 8; verticalCenter: parent.verticalCenter }
                    text: "✕"
                    color: "#888"
                    font.pixelSize: 11
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: checklistPopup.close()
                    }
                }
                // 分隔线
                Rectangle {
                    anchors { bottom: parent.bottom; left: parent.left; right: parent.right }
                    height: 1
                    color: "#33ffffff"
                }
            }

            // checklist 列表
            Repeater {
                model: viewRoot.reviewChecklist || []
                delegate: Item {
                    id: clItem
                    width: checklistCol.width
                    height: 28
                    readonly property var clData: modelData || {}
                    readonly property string clKey: clData.key || ""
                    readonly property bool clChecked: checklistPopup._checked[clKey] === true

                    // hover 背景
                    Rectangle {
                        anchors.fill: parent
                        color: clHover.containsMouse ? "#0a64f0" : "transparent"
                        Behavior on color { ColorAnimation { duration: 80 } }
                    }

                    // 勾选框
                    Rectangle {
                        id: clCheckBox
                        anchors { left: parent.left; leftMargin: 10; verticalCenter: parent.verticalCenter }
                        width: 13; height: 13
                        radius: 3
                        color: clItem.clChecked ? "#0a64f0" : "transparent"
                        border.color: clItem.clChecked ? "#0a64f0" : "#888888"
                        border.width: 1
                        Behavior on color { ColorAnimation { duration: 80 } }
                        Text {
                            anchors.centerIn: parent
                            text: "✓"
                            color: "white"
                            font.pixelSize: 9
                            font.bold: true
                            visible: clItem.clChecked
                        }
                    }

                    // label 文字
                    Text {
                        anchors { left: clCheckBox.right; leftMargin: 6; right: parent.right; rightMargin: 6; verticalCenter: parent.verticalCenter }
                        text: clItem.clData.label || clItem.clKey
                        color: "#e8e8ec"
                        font.pixelSize: 12
                        elide: Text.ElideRight
                    }

                    // 点击区域
                    MouseArea {
                        id: clHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: checklistPopup._toggle(clItem.clKey)
                    }

                    // 悬浮 definition 提示（自定义 Popup，限宽换行，避免横跨屏幕）
                    Popup {
                        id: defTip
                        visible: clHover.containsMouse && (clItem.clData.definition || "").length > 0
                        width: 220
                        padding: 8
                        modal: false
                        closePolicy: Popup.NoAutoClose
                        x: -width - 6
                        y: (clItem.height - implicitHeight) / 2
                        z: 300
                        background: Rectangle {
                            color: "#cc1a1a1f"
                            border.color: "#33ffffff"
                            border.width: 1
                            radius: 6
                        }
                        Text {
                            width: 204
                            text: clItem.clData.definition || ""
                            color: "#e8e8ec"
                            font.pixelSize: 12
                            wrapMode: Text.WordWrap
                        }
                    }
                }
            }

            // 底部留白
            Item { width: 1; height: 6 }
        }

        // 动态高度：标题28 + 每行28 + 底部6
        implicitHeight: 28 + (viewRoot.reviewChecklist ? viewRoot.reviewChecklist.length * 28 : 0) + 6
    }

    // ─── 【通道拖拽重排】拖起本 cell → 悬浮到其它通道格子上松手交换位置 ───
    // 设计：
    //   · 仅在多路布局（非 Single）下可用；REF 通道不可拖动也不可作目标。
    //   · 只改 VideoArea._laneOrder（显示槽位→player 索引映射），底层
    //     player 索引、评分、seek 全部不动，保证数据不错位。
    //   · 实现复用 cellMouse（左键分支）：左键按下后移动超过 12px 即进入
    //     拖拽态（拖起半透明 + 淡蓝边框），松手在目标格子上完成交换；
    //     未超过阈值 = 普通单击选中，与既有交互零冲突。右键拖拽平移不受影响。
    property real _dragOpacity: 1.0
    property string _dragBorder: ""
    property bool _laneDragging: false
    // 左键拖拽过程中的最新全局位置（cell 坐标系），松手时用于落点判定
    property real _dragLastX: 0
    property real _dragLastY: 0
    property var _dragTimer: null
    // ── 【拖拽抬起缩影】拖拽中原格子作为占位变暗 ──
    // 缩影（跟随鼠标的快照）由 VideoArea 顶层统一渲染；本格只负责
    // 变暗 + 边框提示，让用户明白"原位置已空出"。
    // 目标格高亮：拖拽经过可交换格子时边框常亮（提前暗示"松手会交换到这里"）
    property bool _dropTarget: false
    // 进入拖拽态（左键按住移动超阈值时由 cellMouse 调用）
    function _beginLaneDrag() {
        if (cell._laneDragging) return
        console.log("[LaneDrag] BEGIN drag cell=" + cell.playerIdx)
        cell._laneDragging = true
        // 先对本格画面拍快照（生成跟随鼠标的"抬起缩影"），再变暗原格：
        // 顺序不能反，否则缩影会拍下变暗后的画面
        if (cell.videoAreaRef && typeof cell.videoAreaRef._startDragGhost === "function")
            cell.videoAreaRef._startDragGhost(videoBox, cell.playerIdx + 1)
        // 半透明+蓝框标记原位置空出（占位提示）
        cell._dragOpacity = 0.35
        cell._dragBorder = "#3b8ef2"
        cellMouse.cursorShape = Qt.ClosedHandCursor
    }
    function _endLaneDrag(dropAtX, dropAtY) {
        var wasDragging = cell._laneDragging
        cell._laneDragging = false
        cell._dragOpacity = 1.0
        cell._dragBorder = ""
        cellMouse.cursorShape = Qt.ArrowCursor
        // 结束缩影跟随（淡出）+ 清除所有格子的目标高亮
        if (cell.videoAreaRef && typeof cell.videoAreaRef._endDragGhost === "function")
            cell.videoAreaRef._endDragGhost()
        _clearAllDropTargets()
        if (wasDragging) _dropAtScenePoint(dropAtX, dropAtY)
    }
    // 清除全部兄弟格子的 _dropTarget 高亮
    function _clearAllDropTargets() {
        var g = cell.parent
        if (!g) return
        for (var i = 0; i < g.children.length; ++i) {
            var ch = g.children[i]
            if (ch && ch !== cell && typeof ch._dropTarget !== "undefined")
                ch._dropTarget = false
        }
    }
    // 全局坐标 → 目标槽位 → 交换 laneOrder
    function _dropAtScenePoint(sx, sy) {
        if (!viewRoot || typeof viewRoot.slotPlayerIndex !== "function") return
        // 遍历 Grid 中的所有 cell（Repeater 兄弟），找到包含落点的那个
        var g = cell.parent        // Grid
        if (!g) return
        var target = null
        for (var i = 0; i < g.children.length; ++i) {
            var ch = g.children[i]
            if (!ch || ch === cell) continue
            if (typeof ch.playerIdx === "undefined" || ch.playerIdx < 0) continue
            var p = ch.mapToItem(null, 0, 0)
            if (sx >= p.x && sx < p.x + ch.width
                    && sy >= p.y && sy < p.y + ch.height) {
                target = ch
                break
            }
        }
        console.log("[LaneDrag] drop 判定: cell=" + cell.playerIdx
            + " 落点(" + sx.toFixed(0) + "," + sy.toFixed(0) + ")"
            + " → target=" + (target ? target.playerIdx : "无"))
        if (!target) return
        // 按"显示槽位 s：slotPlayerIndex(s) === playerIdx"反查双方槽位
        var mySlot = -1, targetSlot = -1
        for (var s = 0; s < Engine.fileCount && s < 9; ++s) {
            var pi = viewRoot.slotPlayerIndex(s)
            if (pi === cell.playerIdx) mySlot = s
            if (pi === target.playerIdx) targetSlot = s
        }
        if (mySlot < 0 || targetSlot < 0) return
        if (mySlot === targetSlot) return
        // REF 槽保护 + 交换
        if (typeof viewRoot.swapLaneOrder === "function")
            viewRoot.swapLaneOrder(mySlot, targetSlot)
        // 交换成功后 _laneOrderBump 触发重渲染，两个格子画面直接换位；
        // 缩影淡出（_endLaneDrag 已处理）后视觉变化一目了然
    }

    // ─── 主交互层：左键选中/双击暂停 + 右键拖拽平移/单击信息面板 ──────────
    // 设计说明：
    //   · 单一 MouseArea 同时接 LeftButton | RightButton，彻底消除层级竞争。
    //   · 左键单击：选中本路（Engine.activeIndex + selectedIdx）。
    //     【绝对不允许】切换信息面板，信息面板仅右键单击或快捷键 V 触发。
    //   · 左键双击：仅在 singleControlsHoverEnabled 开启时切换该路暂停。
    //   · 右键按住拖拽：Engine.panBy() 平移（zoom>1 时平移放大画面，zoom==1 时同步偏移）。
    //   · 右键单击（未拖拽）：切换本 cell 信息面板。
    //   · Ctrl+左键双击：TapHandler 负责复位视图变换。
    MouseArea {
        id: cellMouse
        anchors.fill: parent
        z: 2
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: (pressed && pressedButtons & Qt.RightButton) ? Qt.ClosedHandCursor : Qt.ArrowCursor

        property real _rLastX: 0
        property real _rLastY: 0
        property bool _rMoved: false
        // 左键拖拽重排状态：按下起点 + 拖拽刚结束标志
        property real _lLastX: 0
        property real _lLastY: 0
        property bool _justDragged: false

        onPressed: function(mouse) {
            if (mouse.button === Qt.RightButton) {
                _rLastX = mouse.x
                _rLastY = mouse.y
                _rMoved = false
            } else if (mouse.button === Qt.LeftButton) {
                _lLastX = mouse.x
                _lLastY = mouse.y
                _justDragged = false
                console.log("[LaneDrag] press cell=" + cell.playerIdx
                    + " layoutMode=" + Engine.layoutMode
                    + " isRef=" + cell._isRefLane
                    + " tab=" + (viewRoot ? viewRoot.currentTab : "null")
                    + " x=" + mouse.x + " y=" + mouse.y)
            }
        }
        onPositionChanged: function(mouse) {
            if (pressedButtons & Qt.RightButton) {
                var dx = mouse.x - _rLastX
                var dy = mouse.y - _rLastY
                _rLastX = mouse.x
                _rLastY = mouse.y
                if (Math.abs(dx) + Math.abs(dy) < 0.5) return
                _rMoved = true
                // 以 videoBox（画面区）归一化：锁定手机比例后拖拽在黑边/画面中表现一致。
                var w = Math.max(1, videoBox.width)
                var h = Math.max(1, videoBox.height)
                Engine.panBy(dx / w, dy / h)
                return
            }
            // 左键拖拽重排：移动超阈值（12px）且非 REF/非 Single 时进入拖拽态
            if ((pressedButtons & Qt.LeftButton) && !cell._laneDragging) {
                var ldx = mouse.x - _lLastX
                var ldy = mouse.y - _lLastY
                if (Math.abs(ldx) + Math.abs(ldy) >= 12) {
                    console.log("[LaneDrag] move超阈值 cell=" + cell.playerIdx
                        + " dist=" + (Math.abs(ldx) + Math.abs(ldy))
                        + " playerIdxOK=" + (cell.playerIdx >= 0)
                        + " layoutOK=" + (Engine.layoutMode !== 0)
                        + " isRef=" + cell._isRefLane
                        + " tabOK=" + (viewRoot && viewRoot.currentTab === "play"))
                }
                if (Math.abs(ldx) + Math.abs(ldy) >= 12
                        && cell.playerIdx >= 0
                        && viewRoot && viewRoot.currentTab === "play"
                        && Engine.layoutMode !== 0
                        && !cell._isRefLane) {
                    cell._beginLaneDrag()
                }
            }
            if ((pressedButtons & Qt.LeftButton) && cell._laneDragging) {
                // 持续记录最新全局位置（cell 坐标系），供松手落点判定
                var gp = cell.mapToItem(null, mouse.x, mouse.y)
                cell._dragLastX = gp.x
                cell._dragLastY = gp.y
                // 缩影跟随鼠标移动（VideoArea 顶层渲染）
                if (cell.videoAreaRef && typeof cell.videoAreaRef._moveDragGhost === "function")
                    cell.videoAreaRef._moveDragGhost(gp.x, gp.y)
                // 拖拽经过的格子常亮蓝框（提前暗示"松手会交换到这里"）；
                // REF 格与自身不高亮。只遍历 Grid 兄弟 cell，代价极小。
                var g2 = cell.parent
                if (g2) {
                    for (var ci = 0; ci < g2.children.length; ++ci) {
                        var ch2 = g2.children[ci]
                        if (!ch2 || ch2 === cell) continue
                        if (typeof ch2.playerIdx === "undefined" || ch2.playerIdx < 0) continue
                        var isOver = false
                        if (!ch2._isRefLane) {
                            var p2 = ch2.mapToItem(null, 0, 0)
                            isOver = (gp.x >= p2.x && gp.x < p2.x + ch2.width
                                      && gp.y >= p2.y && gp.y < p2.y + ch2.height)
                        }
                        ch2._dropTarget = isOver
                    }
                }
            }
        }
        onClicked: function(mouse) {
            if (mouse.button === Qt.LeftButton && !cell._laneDragging && !_justDragged) {
                Engine.activeIndex = cell.playerIdx
                viewRoot.selectedIdx = cell.playerIdx
                viewRoot.focusVideoArea()
            }
            // 右键单击由 onReleased 处理（需区分是否拖拽）
        }
        onReleased: function(mouse) {
            if (mouse.button === Qt.LeftButton && cell._laneDragging) {
                cellMouse._justDragged = true
                cell._endLaneDrag(cell._dragLastX, cell._dragLastY)
            }
            if (mouse.button === Qt.RightButton && !_rMoved) {
                // 与 V 快捷键 / 设置菜单完全一致：都 toggle 同一个全局开关，
                // 按一次打开、再按一次回去。不再有「局部 || 全局」两套开关取或，
                // 否则 V 只动全局、右键只动局部，右键打开后 V 再按也关不掉
                // （local 残留 true 使 infoVisible 恒真）。
                if (viewRoot) {
                    if (viewRoot.fullscreenSuppressInfo) {
                        viewRoot.fullscreenSuppressInfo = false
                        viewRoot.globalInfoVisible = true
                    } else {
                        viewRoot.globalInfoVisible = !viewRoot.globalInfoVisible
                    }
                }
            }
        }
        onDoubleClicked: function(mouse) {
            // 仅在「单路悬停控制条」开关开启时，双击才切换该路暂停。
            if (mouse.button === Qt.LeftButton
                    && viewRoot && viewRoot.singleControlsHoverEnabled) {
                Engine.togglePauseAt(cell.playerIdx)
            }
        }

        // Ctrl + 左键双击 → 复位所有路视图变换。
        TapHandler {
            acceptedButtons: Qt.LeftButton
            acceptedModifiers: Qt.ControlModifier
            onDoubleTapped: Engine.resetViewTransform()
        }
    }

    // 单一开关：V 快捷键 / 右键 / 设置菜单都 toggle globalInfoVisible，
    // 三者行为完全一致（按一次打开、再按一次回去）。不再有局部/全局取或，
    // 避免「右键打开后 V 按两次也关不掉」的状态分裂。
    readonly property bool infoVisible: viewRoot ? viewRoot.effectiveInfoVisible : false

    // ─── 右键视频信息面板 ──────────────────────────────────
    // 固定显示在 cell 左上角（序号徽标下方），右键再次点击关闭。
    // 每次 positionChanged 时自动刷新帧号/帧类型/pts。
    Rectangle {
        id: infoPanel
        anchors.left: hudBox.left
        anchors.top: hudBox.top
        anchors.leftMargin: 6
        anchors.topMargin: 34   // 序号徽标(22px) + 6px margin + 6px gap
        width: infoPanelCol.implicitWidth + 20
        height: infoPanelCol.implicitHeight + 16
        radius: 6
        color: "#dd0d0d10"
        border.color: "#33ffffff"
        border.width: 1
        z: 20
        visible: cell.infoVisible
        clip: true

        // 每次 position 变化时刷新动态信息（帧号/帧类型/pts）
        property var info: ({})
        property var audio: ({})
        function refreshInfo() {
            info = Engine.videoInfoAt(cell.playerIdx)
            audio = Engine.audioInfoAt(cell.playerIdx)
        }
        Connections {
            target: Engine
            function onPositionChanged() {
                if (infoPanel.visible) infoPanel.refreshInfo()
            }
        }
        // 面板变为可见时立刻刷新一次
        onVisibleChanged: { if (visible) refreshInfo() }

        ColumnLayout {
            id: infoPanelCol
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.leftMargin: 10
            anchors.topMargin: 8
            spacing: 3

            // 标题行
            Text {
                text: "视频信息"
                color: "#ffffff"
                font.pixelSize: 11
                font.bold: true
                opacity: 0.9
            }
            // 分隔线
            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: "#44ffffff"
                Layout.rightMargin: 10
            }

            // 信息行组件（复用）
            component InfoRow: RowLayout {
                property string label: ""
                property string value: ""
                spacing: 6
                Text {
                    text: label + ":"
                    color: "#9a9aa8"
                    font.pixelSize: 11
                    Layout.minimumWidth: 52
                }
                Text {
                    text: value
                    color: "#e8e8ec"
                    font.pixelSize: 11
                    font.family: "Menlo, Monaco, Courier New, monospace"
                }
            }

            InfoRow {
                label: "编解码"
                value: {
                    var name = (infoPanel.info.codec || "—").toUpperCase()
                    var tag  = infoPanel.info.codecTag || ""
                    return tag ? name + " (" + tag + ")" : name
                }
            }
            InfoRow {
                label: "分辨率"
                value: (infoPanel.info.width && infoPanel.info.height)
                       ? (infoPanel.info.width + " × " + infoPanel.info.height)
                       : "—"
            }
            InfoRow {
                label: "FPS"
                value: infoPanel.info.fps
                       ? infoPanel.info.fps.toFixed(3)
                       : "—"
            }
            InfoRow {
                label: "帧类型"
                value: infoPanel.info.frameType || "—"
            }
            InfoRow {
                label: "像素格式"
                value: infoPanel.info.pixFmt || "—"
            }
            InfoRow {
                label: "色彩空间"
                value: infoPanel.info.colorSpace || "—"
            }
            InfoRow {
                label: "色彩范围"
                value: infoPanel.info.colorRange || "—"
            }
            InfoRow {
                label: "解码器"
                value: infoPanel.info.decoder || "—"
            }
            InfoRow {
                label: "硬件加速"
                value: infoPanel.info.hwAccel === undefined
                       ? "—"
                       : (infoPanel.info.hwAccel ? "是 (VideoToolbox)" : "否")
            }
            // 音频信息（简约）：无音轨显示"无"，有音轨显示编解码/采样率/声道
            InfoRow {
                label: "音频"
                value: {
                    if (!infoPanel.audio.hasAudio) return "无"
                    var c = (infoPanel.audio.codec || "").toUpperCase()
                    var sr = infoPanel.audio.sampleRate || 0
                    var ch = infoPanel.audio.channels || 0
                    var chName = ch === 1 ? "单声道" : (ch === 2 ? "立体声" : (ch + "声道"))
                    return c + " · " + (sr / 1000).toFixed(1) + "kHz · " + chName
                }
            }

            // 底部提示
            Text {
                text: "右键关闭"
                color: "#555560"
                font.pixelSize: 10
                Layout.topMargin: 2
                Layout.rightMargin: 10
            }
        }
    }

    // 用 HoverHandler 检测整个 cell 的 hover 状态：
    // 它不会被子项（ToolButton/Slider）的 hover 截获，
    // 鼠标在 cell 任何位置（包含按钮上）都稳定为 true，彻底消除闪烁。
    HoverHandler {
        id: cellHover
        // 默认作用范围 = parent（即 cell），无需额外配置
    }

    // ─── 单路悬浮控制条 ────────────────────────────────────
    // 鼠标进入 cell 或工具条本身时浮现；离开淡出。
    // 所有控制只作用于 cell.playerIdx 对应的单路。
    Rectangle {
        id: cellBar
        anchors.left: hudBox.left
        anchors.right: hudBox.right
        anchors.bottom: hudBox.bottom
        anchors.margins: 6
        height: 68
        radius: 6
        color: "#cc101014"
        border.color: "#22ffffff"
        border.width: 1
        clip: true   // 防止窄 cell 下子项溢出越界绘制
        z: 10

        // hover 联动：使用 HoverHandler.hovered，
        // 鼠标在 cell 任意位置（包含工具条/按钮上）都稳定为 true。
        //
        // 全局开关：viewRoot.singleControlsHoverEnabled = false（默认）时，
        // 即便鼠标悬停也保持隐藏——避免在多路对比时遮挡画面。用户可在
        // 顶部「设置 → 单路悬停控制条」开启。
        property bool hovered: cellHover.hovered
                               && (viewRoot ? viewRoot.singleControlsHoverEnabled : false)
        opacity: hovered ? 1.0 : 0.0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: 150 } }

        ColumnLayout {
            anchors.fill: parent
            anchors.leftMargin: 8
            anchors.rightMargin: 8
            anchors.topMargin: 4
            anchors.bottomMargin: 4
            spacing: 4

            // 第一行：单路进度条 + 时间
            RowLayout {
                Layout.fillWidth: true
                Layout.preferredHeight: 24
                spacing: 8

                Slider {
                    id: cellSlider
                    Layout.fillWidth: true
                    from: 0
                    to: Math.max(0.001, cell._dur())
                    // 不用 `value: pressed ? value : cell._pos()` 这种自引用三元绑定 —— Slider
                    // 内部在用户拖动 / Tap 时会命令式写 value，会彻底打破属性绑定，导致播放
                    // 时滑块不再跟随 position 推进。改用 Connections 主动写入：仅当用户没
                    // 在拖动时才同步引擎位置，拖动期间完全不打扰用户。
                    Connections {
                        target: Engine
                        function onPositionChanged() {
                            if (!cellSlider.pressed) cellSlider.value = cell._pos()
                        }
                        function onDurationChanged() {
                            if (!cellSlider.pressed) cellSlider.value = cell._pos()
                        }
                    }
                    onMoved: Engine.seekAt(cell.playerIdx, value)

                    // 自绘轨道：左侧（已播放）= 亮白；右侧（未播放）= 暗灰
                    background: Rectangle {
                        x: cellSlider.leftPadding
                        y: cellSlider.topPadding + cellSlider.availableHeight / 2 - height / 2
                        implicitWidth: 200
                        implicitHeight: 4
                        width: cellSlider.availableWidth
                        height: implicitHeight
                        radius: 2
                        color: "#3a3a40"   // 未播放（右侧）暗灰
                        Rectangle {
                            width: cellSlider.visualPosition * parent.width
                            height: parent.height
                            color: "#f0f0f3"   // 已播放（左侧）亮白
                            radius: 2
                        }
                    }

                    handle: Rectangle {
                        x: cellSlider.leftPadding + cellSlider.visualPosition * (cellSlider.availableWidth - width)
                        y: cellSlider.topPadding + cellSlider.availableHeight / 2 - height / 2
                        implicitWidth: 14
                        implicitHeight: 14
                        radius: 7
                        color: cellSlider.pressed ? "#ffffff" : "#f0f0f3"
                        border.color: "#80000000"
                        border.width: 1
                    }
                }

                Label {
                    color: "#cfcfd2"
                    font.pixelSize: 11
                    text: Logic.fmtTime(cell._pos()) + " / " + Logic.fmtTime(cell._dur())
                }
            }

            // 第二行：按钮组
            // 注：按钮文本本身已足够直观（<< < ⏯ > >>），不再使用 ToolTip。
            // ToolTip 弹出层会覆盖在按钮之上 → 触发 hover 抖动闪烁，体验极差。
            // 使用 Item + RowLayout 包裹 + Layout.fillWidth + clip 防止在窄 cell 下溢出。
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 28
                clip: true
                RowLayout {
                    anchors.centerIn: parent
                    spacing: 4

                    FlatToolButton {
                        text: "<<"
                        implicitWidth: 32
                        // 首帧短路：不改变按钮视觉，仅阻断点击流水线避免解码器空跑
                        onClicked: {
                            if (cell._atFirstFrameLocal()) return
                            Engine.seekAt(cell.playerIdx,
                                    Math.max(0, cell._pos() - 5))
                        }
                    }
                    FlatToolButton {
                        text: "<"
                        implicitWidth: 28
                        onClicked: {
                            if (cell._atFirstFrameLocal()) return
                            Engine.stepFrameAt(cell.playerIdx, -1)
                        }
                    }
                    // 单路播放/暂停按钮：保持图标差异区分状态
                    FlatToolButton {
                        id: cellPlayBtn
                        text: cell._playing() ? "⏸" : "▶"
                        implicitWidth: 36
                        onClicked: Engine.togglePauseAt(cell.playerIdx)
                    }
                    FlatToolButton {
                        text: ">"
                        implicitWidth: 28
                        // 末帧短路：核心场景——不改按钮观感，只阻止连点造成的卡顿
                        onClicked: {
                            if (cell._atLastFrameLocal()) return
                            Engine.stepFrameAt(cell.playerIdx, 1)
                        }
                    }
                    FlatToolButton {
                        text: ">>"
                        implicitWidth: 32
                        onClicked: {
                            if (cell._atLastFrameLocal()) return
                            Engine.seekAt(cell.playerIdx,
                                    Math.min(cell._dur(), cell._pos() + 5))
                        }
                    }

                    // 与"快进/快退/帧步进"分组，避免误点。窄 cell 下也能保留这条线。
                    Rectangle {
                        Layout.preferredWidth: 1
                        Layout.preferredHeight: 16
                        Layout.leftMargin: 2
                        Layout.rightMargin: 2
                        color: "#2a2a30"
                    }

                    // 单路重置：把本路 seek 回 0。图标与底部全局重置 ⟲ 完全一致，
                    // 让"当前路重置 / 全部重置"在视觉语义上对齐。
                    // 仅复用既有 Engine.seekAt 接口，零新增后端代码。
                    FlatToolButton {
                        id: cellResetBtn
                        text: "⟲"
                        font.pixelSize: 14
                        implicitWidth: 28
                        enabled: cell._dur() > 0
                        onClicked: Engine.seekAt(cell.playerIdx, 0)

                        ToolTip.visible: hovered
                        ToolTip.delay: 600
                        ToolTip.timeout: 3000
                        ToolTip.text: "重置本路到开头（不影响其他路）"
                    }
                }
            }
        }
    }
}
