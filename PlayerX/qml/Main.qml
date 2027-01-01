// Main.qml — PlayerX 第 2 阶段：多路视频 + 主时钟同步
//
// 功能：
//   - 顶部工具栏：Open（支持多选）/ Add / 播放暂停 / 帧步进 / Layout 切换 / 时间
//   - 视频区根据 Engine.layoutMode 与 Engine.fileCount 自动布局
//   - 每路视频窗口：序号徽标、单击聚焦（蓝边框 = activeIndex）、双击切换该路暂停
//   - 全局快捷键：Space 全局暂停 / ←→ 全局 ±5s / , . 全局帧步进 / F 全局 / S 切多路 layout
//                  数字键 1..9 切到 Single 模式并聚焦该路（只显示该请求序号的请求）//   - 底部进度条作用于全局主时钟
//
// 注意：仍保留 Engine 为 contextProperty（C++ 端 setContextProperty）。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import QtQuick.Window
import PlayerX 1.0
import "common/MainLogic.js" as Logic
import "playback/RatingLogic.js" as RatingLogic

ApplicationWindow {
    id: root
    width: 1440
    height: 900
    visible: true
    title: "PlayerX"
    color: "#101012"

    // 【Windows 标题栏一体化】无边框全自绘（FramelessWindowHint，VS Code 在 Windows 同款路线）。
    // 注：曾尝试 Qt 6.9 ExpandedClientAreaHint，但 Windows QPA 把标题栏条内输入
    // 全部按 HTCAPTION（拖拽）处理，菜单等交互控件收不到鼠标事件 → 改全自绘：
    // 图标 / 菜单 / 自绘三键 / 拖拽 / 边缘缩放全在 QML（见 menuBar 块与下方），
    // DWM 阴影与 Win11 圆角在 WinTitleBar.cpp 补回。macOS / Linux 不加此 flag。
    flags: Qt.Window | (Qt.platform.os === "windows" ? Qt.FramelessWindowHint : 0)


    // Windows 无边框：边缘缩放由 C++ 原生路线接管（WinTitleBar.cpp 补回
    // WS_THICKFRAME + 拦截 WM_NCHITTEST，系统自行缩放）。这里的 ResizeEdge
    // 已是 enabled:false 的空壳（见 common/ResizeEdge.qml），不拦截鼠标，
    // 仅保留声明兼容。位置用 anchors 即可，不参与任何逻辑。
    ResizeEdge { root: root; edges: Qt.LeftEdge;   anchors.left: parent.left;   anchors.top: parent.top; anchors.bottom: parent.bottom; width: 5;  z: 998 }
    ResizeEdge { root: root; edges: Qt.RightEdge;  anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom; width: 5;  z: 998 }
    ResizeEdge { root: root; edges: Qt.BottomEdge; anchors.left: parent.left;   anchors.right: parent.right; anchors.bottom: parent.bottom; height: 5; z: 998 }
    ResizeEdge { root: root; edges: Qt.BottomEdge | Qt.LeftEdge;  anchors.left: parent.left;  anchors.bottom: parent.bottom; width: 12; height: 12; z: 999 }
    ResizeEdge { root: root; edges: Qt.BottomEdge | Qt.RightEdge; anchors.right: parent.right; anchors.bottom: parent.bottom; width: 12; height: 12; z: 999 }

    // ─── 全局 ToolTip 主题（深色半透明 + 浅字 + 圆角，统一观感）──────────────
    // Qt 的 ToolTip.attached 共享同一个全局 popup 实例（QQuickToolTipAttached.sharedTip）。
    // 因此只要在窗口创建时一次性修改其 background.color 与 contentItem.color，
    // 后续 50+ 处的 `ToolTip.text/visible` 附加属性都会自动套用此暗色主题，
    // 不需要逐处改写 background/contentItem，最大限度避免破坏既有功能。
    // 兜底：某些平台（Windows）Component.onCompleted 可能延迟或不触发
    // 用 Component.onDestruction 的反面——在对象创建时立即注册 root 到 Qt 对象
    // QML 中 property 绑定是惰性求值，所以改用 Component.onCompleted 的 Timer 0ms 立即执行
    Timer {
        id: _rootRegisterTimer
        interval: 0
        repeat: false
        running: true
        onTriggered: {
            Qt._playerXRoot = root
            console.log("[Init] Qt._playerXRoot 已注册（Timer 0ms）")
        }
    }

    Component.onCompleted: {
        // 立即注册 root 到 Qt 对象（供 MainLogic.js 自动初始化）
        Qt._playerXRoot = root
        // 标题栏公告初始显隐（默认 tab = play，故初始可见）
        root.syncNoticeBar()
        console.log("[Init] Qt._playerXRoot 已注册（Component.onCompleted）")
        Logic._init({
            root: root,
            updateToast: updateToast,
            testSourceDownloadDialog: testSourceDownloadDialog,
            testSourceGroupDialog: testSourceGroupDialog,
            testSourceRedownloadDialog: testSourceRedownloadDialog,
            multiGroupDialog: multiGroupDialog,
            dimReloadTimer: _dimReloadTimer,
            ratingsDialog: ratingsDialog,
            ratingToast: videoArea.ratingToast
        })
        RatingLogic._initRating({
            root: root,
            multiGroupDialog: multiGroupDialog,
            ratingsDialog: ratingsDialog,
            ratingToast: videoArea.ratingToast,
            dimReloadTimer: _dimReloadTimer
        })
        try {
            var tip = ToolTip.toolTip
            if (tip) {
                if (tip.background) {
                    tip.background.color = "#cc1a1a1f"           // 半透明深色（伪毛玻璃）
                    if (tip.background.border !== undefined) {
                        tip.background.border.color = "#33ffffff"
                        tip.background.border.width = 1
                    }
                    tip.background.radius = 6
                }
                if (tip.contentItem) {
                    tip.contentItem.color = "#e8e8ec"            // 浅色文字
                    // 允许个别 tooltip 用 <font color> 做局部着色（如"评分规则"悬浮提示）。
                    // 已排查：现有全部 tooltip 文本不含 < / &，开 RichText 不影响纯文本渲染。
                    tip.contentItem.textFormat = Text.RichText
                }
            }
        } catch (e) {
            console.log("[ToolTip][theme] init failed:", e)
        }
        RatingLogic._boot()
    }

    // 教程文档链接（占位 URL，后续替换为正式地址即可，无需改任何调用方）
    // 用法：菜单「帮助 → 教程…」点击时，会通过 Qt.openUrlExternally(tutorialUrl) 打开默认浏览器
    property url tutorialUrl: "https://iwiki.woa.com/p/4020492089"

    // ─── 左侧主导航当前选中的 Tab ──────────────────────────────────────
    // 取值：home(首页) / play(播放对比) / media(媒体分析，独立界面) / image(剪辑，独立界面)
    // 默认停留在「播放」tab，与旧版主界面行为一致；设置入口保留在顶栏菜单。
    // 各内容区（refSidebar/videoArea/csvBottomBar/mediaView/imageView/homeView）
    // 以及底部工具栏（footer topBar）都据此决定是否显示，逻辑互不侵入。
    property string currentTab: "play"
    // 回到首页时，右侧栏没有对应内容，自动收起，避免露出空白面板。
    onCurrentTabChanged: {
        if (root.currentTab === "home") root.rightSidebarOpen = false
        // 播放对比 tab：空态（未启动对比）默认展开右侧栏的快捷键速查；
        // 已在播放中则保持用户当前侧栏状态不变（由 fileCount 跃迁逻辑管理）。
        if (root.currentTab === "play" && Engine.fileCount <= 0)
            root.rightSidebarOpen = true
        // 媒体分析：未加载内容时右侧栏默认收起，不继承播放 tab 空态的快捷键速查状态。
        if (root.currentTab === "media" && YuvBridge.slotCount === 0 && StreamBridge.slotCount === 0)
            root.rightSidebarOpen = false
        // 切到媒体分析时同步右侧栏状态到 YuvBridge
        if (root.currentTab === "media") {
            YuvBridge.rightSidebarOpen = root.rightSidebarOpen
        }
        // 标题栏公告只在「播放对比」tab 显示（打分原则提示，其它模块无关）
        root.syncNoticeBar()
    }

    // 标题栏公告（macOS 原生 overlay）显隐：仅播放对比 tab 可见。
    // 同时同步标题栏右上角「导出」按钮：媒体剪辑、播放对比两个界面都显示，
    // 其余界面不显示。媒体剪辑、播放对比、YUV 分析共用同一个白底导出胶囊，
    // 点击按当前模块分流。图标按钮按模块显示：剪辑=折叠+沉浸，YUV=折叠，播放对比=无图标。
    readonly property bool _editorShown: root.currentTab === "image"
    readonly property bool _compareExportShown: root.currentTab === "play"
    // 媒体分析：渲染阶段（已加载文件）显示标题栏按钮
    readonly property bool _mediaShown: root.currentTab === "media"
    readonly property bool _analysisExportShown: _mediaShown
    readonly property bool _titleBarExportShown: _editorShown || _compareExportShown || _mediaShown
    readonly property bool _titleBarExportEnabled: _editorShown
        ? (imageViewComp.editorView.editing && imageViewComp.editorView.clips.length > 0)
        : (_compareExportShown ? Engine.fileCount > 0 : true)
    // 标题栏图标按钮模式：0=折叠+沉浸（剪辑）；1=仅导出（播放对比）；3=返回主界面+左侧栏+右侧栏+全屏（媒体分析）
    readonly property int _titleBarIconMode: _editorShown ? 0 : (_mediaShown ? 3 : 1)
    // 剪辑页右侧属性面板 / 沉浸模式状态：同步到标题栏图标按钮
    // 媒体分析：右侧栏打开 = 按钮右侧填充；收起 = 不填充
    readonly property bool _editorPanelCollapsed: _editorShown
        ? imageViewComp.editorView.inspectorHidden
        : (_analysisExportShown ? !rightSidebarOpen : true)
    readonly property bool _editorLibraryCollapsed: _mediaShown
        ? (mediaAnalysisView && mediaAnalysisView.libraryCollapsed) : false
    readonly property bool _titleBarMediaBackShown: _mediaShown
    readonly property bool _editorImmersive: _editorShown && imageViewComp.editorView.immersive
    on_TitleBarExportShownChanged: root.syncNoticeBar()
    on_TitleBarExportEnabledChanged: root.syncNoticeBar()
    on_TitleBarIconModeChanged: root.syncNoticeBar()
    on_EditorPanelCollapsedChanged: root.syncNoticeBar()
    on_EditorLibraryCollapsedChanged: root.syncNoticeBar()
    on_EditorImmersiveChanged: root.syncNoticeBar()
    on_TitleBarMediaBackShownChanged: root.syncNoticeBar()
    function syncNoticeBar() {
        if (typeof NoticeBar === "undefined" || !NoticeBar) return
        NoticeBar.setVisible(root.currentTab === "play")
        NoticeBar.setEditorButtons(root._titleBarExportShown, root._titleBarExportEnabled,
                                   root._editorPanelCollapsed, root._editorImmersive,
                                   root._titleBarIconMode, root._editorLibraryCollapsed,
                                   root._titleBarMediaBackShown)
    }

    // 标题栏「导出」按钮：按当前模块分流，媒体剪辑走导出弹窗，播放对比走原导出设置弹窗，
    // 媒体分析按当前 YUV / 码流子视图路由
    function _onTitleBarEditorExport() {
        if (!root._titleBarExportEnabled) return
        if (root._compareExportShown) { root.openCompareExportPanel(); return }
        if (root._analysisExportShown) {
            if (mediaAnalysisView && mediaAnalysisView.activeKind === "stream") return
            root.openYuvStatsExport(); return
        }
        imageViewComp.editorView.requestExport()
    }
    // 媒体分析：标题栏「导出」转发到右侧统计面板的导出按钮（打开导出参数弹窗）
    function openYuvStatsExport() {
        const p = yuvStatsPanelItem()
        if (p) { p.openExportPopup(); return }
        // 右侧栏收起时先展开再打开（面板此时可能还没实例化）
        if (root.currentTab === "media" && !root.rightSidebarOpen) {
            root.rightSidebarOpen = true
            Qt.callLater(function() {
                const p2 = yuvStatsPanelItem()
                if (p2) p2.openExportPopup()
            })
        }
    }
    function yuvStatsPanelItem() {
        const l = rightSidebarLoader
        return (l.item && l.sourceComponent === yuvStatsPanelComp) ? l.item : null
    }
    // 标题栏「展开/收起面板」按钮：剪辑页 = 切换右侧属性面板；
    // 媒体分析 = 切换右侧统计栏收起/展开（样式与剪辑同款，功能对应右栏）
    function _onTitleBarEditorPanel() {
        if (root._analysisExportShown) { root.rightSidebarOpen = !root.rightSidebarOpen; return }
        if (!root._editorShown) return
        imageViewComp.editorView.toggleInspector()
    }
    // 标题栏「放大预览区/恢复面板」按钮：切换剪辑页沉浸模式
    function _onTitleBarEditorImmersive() {
        if (!root._editorShown) return
        imageViewComp.editorView.immersive = !imageViewComp.editorView.immersive
    }
    // 标题栏「返回主界面」按钮：媒体分析工作区
    function _onTitleBarMediaBack() {
        root.currentTab = "home"
    }
    // 标题栏「展开/收起左侧栏」按钮：媒体分析工作区左侧素材库
    function _onTitleBarLibraryToggle() {
        if (root._analysisExportShown && mediaAnalysisView)
            mediaAnalysisView.toggleLibrary()
    }
    // 标题栏「全屏」按钮：媒体分析同时收回所有侧栏；剪辑页切沉浸
    function _onTitleBarFullscreenToggle() {
        if (root._analysisExportShown && mediaAnalysisView) {
            mediaAnalysisView.toggleFullscreen()
            return
        }
        if (root._editorShown)
            imageViewComp.editorView.immersive = !imageViewComp.editorView.immersive
    }

    // ─── 沉浸模式 ───────────────────────────────────────────────────────
    // true 表示已进入"独立子界面"：左右导航栏 / 参考图栏 全部隐藏，
    // 对应内容区（videoArea / yuvView / imageView / streamView）与 CSV 底栏铺满整个
    // contentItem，真正满屏。
    // 触发条件：
    //   · 播放 tab 加载了视频
    //   · YUV tab 已加载文件（render 阶段）—— setup 阶段（参数输入）不沉浸，
    //     保留左侧导航栏方便用户在 tab 间顺畅切换
    //   · 码流分析 tab
    // 图片分析 tab 不进入沉浸模式：它是一个完整的剪辑工作区，左侧导航栏始终可见，
    // 时间线上有没有片段都可以直接切到其它模块。
    // 退出方式：播放 tab 用底部"×关闭"清空视频；YUV / 码流分析 tab 用"← 返回"。
    //   · 剪辑（图片分析模块）：它是一个独立界面，进入后占满整个窗口，
    //     用剪辑页左侧栏最上面的「主页」图标回到主界面
    readonly property bool immersive:
        (root.currentTab === "play" && Engine.fileCount > 0)
        || (root.currentTab === "media")
        || (root.currentTab === "image")

    // ─── 系统菜单栏（macOS 全局菜单 / Windows 窗口菜单） ──────────────────
    // 仅作为系统级入口，与现有 ToolBar 上的"打开 ▾ / ⚙ 设置 ▾"按钮共存。
    // macOS：自动适配为顶部全局菜单栏（系统原生样式，不接受自定义 background）。
    // Windows / Linux：在窗口标题栏下方显示一行经典菜单栏。
    // 设计原则：MenuBar 承担全部高频入口（打开/退出/设置/关于）。
    menuBar: AppMenuBar {
        id: appMenuBar
        root: root
        shortcutsAboutDialogs: shortcutsAboutDialogs
        updateDialog: updateDialog
        restoreDefaultConfirmDialog: restoreDefaultConfirmDialog
        clearHistoryConfirmDialog: clearHistoryConfirmDialog
        addDialog: fileDialogs.addDialog
        multiGroupDialog: multiGroupDialog
        ratingsDialog: ratingsDialog
        imageView: imageViewComp
        yuvView: mediaAnalysisView.yuvView
    }

    // 登录态：评分人已设置（Rating.currentUser 非空）
    readonly property bool _loggedIn: (typeof Rating !== "undefined")
                                      && String(Rating.currentUser || "").trim().length > 0

    // 登录态变化：左侧导航栏底部的登录入口直接绑定 Rating.currentUser，会自动刷新
    //（名字 ↔ 「登录」）。这里保留一个监听占位，便于以后需要时扩展。
    Connections {
        target: typeof Rating !== "undefined" ? Rating : null
        function onCurrentUserChanged() {}
    }

    function _logout() {
        if (typeof Rating !== "undefined") Rating.currentUser = ""
        console.log("[Login] 已退出登录")
        updateToast.text = "已退出登录"
        updateToast.open()
    }

    // 登录面板开关切换：所有入口（macOS 原生拦截回调 / Windows delegate 特判 /
    // 菜单兜底项）统一走这里 —— 再次点击入口即关闭面板
    function _toggleLoginDialog() {
        if (loginDialog.visible) loginDialog.close()
        else loginDialog.open()
    }

    // macOS 原生菜单拦截回调入口（C++ menuWillOpen 阶段触发）
    function _openLoginDialogFromNative() {
        root._toggleLoginDialog()
    }

    // 标题栏侧栏开关回调：仅在图片剪辑界面生效，切换右侧属性面板的收起/展开；
    // 其他模块（播放对比等）不受影响。
    function _onTitleBarSidebarToggle() {
        if (root.currentTab !== "image") return
        imageViewComp.editorView.toggleInspector()
    }
    // macOS 原生标题栏空白处左键点击（由 C++ 的 NSEvent 本地监听器转发）。
    // 标题栏属系统原生区域，QML 收不到鼠标事件，因此需要这条旁路：
    // 点一下标题栏空白 = 「点击了非通道窗口区域」→ 清掉通道选中着色。
    // 只动 selectedIdx，不碰 Engine.activeIndex，与其它空白点击行为一致。
    function _onTitleBarBlankClick() {
        if (root.currentTab === "play" && root.selectedIdx >= 0)
            root.selectedIdx = -1
            // 靠拢是手动的临时视图调整，不跨"重新导入 / 翻组"记忆：
            // 只要文件列表变化，一律回到原来的方式（不靠拢），
            // 避免上一组 9 路贴紧的状态套到新导入的 2 路上导致画面偏到左侧。
            // 与上面的 selectedIdx 复位同类，覆盖所有 Engine.openFiles 入口。
            root.gatherStrength = 0
    }
    property bool rightSidebarOpen: true
    // 启动对比（fileCount 0→N）/ 回到空态（N→0）跃迁前的 fileCount 快照：
    // 用于区分"启动对比时默认收起侧栏"与"用户播放中手动开关侧栏"，
    // 单路关闭/替换等 N→N-1 场景不打扰用户当前侧栏状态。
    property int _prevFileCount: 0
    // 右侧栏展开/收起时同步到 YuvBridge，控制播放期间是否实时计算帧级统计。
    // 右侧栏展开 → 播放时也计算统计（兼顾实时渲染直方图）
    // 右侧栏收起 → 播放时跳过统计（保证最大帧率）
    onRightSidebarOpenChanged: {
        if (root.currentTab === "media") {
            YuvBridge.rightSidebarOpen = root.rightSidebarOpen
        }
        // 标题栏右侧栏按钮的填充状态跟随右侧栏打开/收起
        root.syncNoticeBar()
    }
    // 登录/个人信息对话框开关状态：供 Windows 自绘按钮绑定填色状态。
    property bool loginDialogOpen: loginDialog.visible

    // ── 顶部菜单「YUV 分析 ▸ 打开 YUV 文件/文件夹」的桥接入口 ──
    // 先切到媒体分析工作区，再触发 YuvSetupView 的对话框。
    function openYuvFileDialog() {
        root.currentTab = "media"
        mediaAnalysisView.importFileDialog.open()
    }
    function openYuvFolderDialog() {
        root.currentTab = "media"
        mediaAnalysisView.importFolderDialog.open()
    }

    // ── 顶部菜单「图片分析 ▸ 打开图片文件/文件夹」的桥接入口 ──
    function openImageFileDialog() {
        root.currentTab = "image"
        imageViewComp.openFileDialog()
    }
    function openImageFolderDialog() {
        root.currentTab = "image"
        imageViewComp.openFolderDialog()
    }

    // ─── 用户中心下拉面板 ──────────────────────────────────────────
    // 已登录：账户列表（当前账户高亮，点击其它账户直接切换）；
    // 未登录：+ 添加账号表单。账户的 name/url/token 持久化在
    // QSettings（Rating.savedAccounts），退出不清资料、切换即恢复。
    LoginDialog {
        id: loginDialog
        root: root
        updateToast: updateToast
    }

    // 注：Windows 标题栏左上角曾尝试放窗口图标（bg 内 / parent:appMenuBar /
    // parent:root.contentItem 三种挂载），日志显示 Image 创建成功且位置正确，
    // 但 Windows 场景图始终不发起绘制（status 永远 Null），决定放弃该图标。
    // 菜单直接左对齐，主界面空状态本身有图标，辨识度不受影响。

    // ─── "更新可用"胶囊按钮已迁移到底部工具栏（参考图按钮右侧），
    //      避免浮在右上角遮挡视频画面/控制条。具体实现见 RowLayout 内 refUpdateBtn。

    // ─── 启动自检策略：500ms 首次尝试，失败后 3s 自动重试一次 ──────────────
    // 设计：首次 500ms 发起（UI 已渲染完成），若网络未就绪导致失败，
    //       retryTimer 会在 3s 后补发一次；成功或用户手动触发后不再重试。
    property bool _autoCheckRetried: false   // 是否已重试过，防止无限重试

    Timer {
        id: updateAutoCheckTimer
        interval: 500
        running: true
        repeat: false
        onTriggered: {
            // 开发者 override（dev-upload.conf / PLAYERX_UPLOAD_URL_DEV）激活时跳过
            // 自动更新：否则 dev 构建会被 CDN 新版静默替换（开发中的 .app 直接被
            // 删了换掉，实测反复发生）；手动「帮助 → 检查更新…」不受影响。
            if (typeof Rating !== "undefined" && Rating.uploadUrlOverridden) {
                console.log("[Updater] 开发者 override 激活，跳过自动更新检查")
                return
            }
            Updater.checkForUpdates(true)
        }
    }

    // 首次失败后的重试定时器（仅触发一次）
    Timer {
        id: updateRetryTimer
        interval: 3000
        running: false
        repeat: false
        onTriggered: {
            if (typeof Rating !== "undefined" && Rating.uploadUrlOverridden) return
            root._autoCheckRetried = true
            Updater.checkForUpdates(true)
        }
    }

    Connections {
        target: Updater
        // 状态切换到 available 时，如果是手动触发的检查则自动弹窗；
        // 如果是静默自检，则只显示右上角胶囊按钮，不打扰用户。
        function onStateChanged() {
            if (Updater.state === "available" && updateDialog.userInitiated) {
                updateDialog.open()
            }
            // 【自动更新】勾选（默认）且为启动静默自检发现新版本：
            // 直接弹进度窗并自动开始下载安装，全程无需用户点击；
            // 未勾选 → 维持原逻辑（仅显示右上角胶囊，用户点击后才更新）。
            if (Updater.state === "available" && !updateDialog.userInitiated && root.autoUpdate) {
                console.log("[Updater] 自动更新开启，静默发现新版本 → 直接下载安装 v" + Updater.latestVersion)
                updateDialog.open()
                Updater.downloadAndApply()
            }
            if (Updater.state === "error" && updateDialog.userInitiated) {
                updateDialog.open()
            }
        }
        // 已是最新版 / 网络错误：仅在用户手动点了"检查更新"时弹 toast；
        // 静默自检失败且尚未重试过 → 启动重试定时器
        function onCheckFailed(reason) {
            if (updateDialog.userInitiated) {
                updateToast.text = reason
                updateToast.open()
            } else if (!root._autoCheckRetried) {
                // 静默首次失败，3s 后重试一次
                updateRetryTimer.restart()
            }
        }
        // 远端 latest.json 下发了新的客户端上传配置 → 静默更新本地存储
        function onClientConfigChanged() {
            if (typeof Rating === "undefined") return
            // 【开发者本地 override 生效时，忽略远端下发】
            //   PLAYERX_UPLOAD_URL_DEV 命中后，进程期内 uploadServerUrl/uploadToken 由
            //   环境变量决定，远端 latest.json 的 clientConfig 不应再回写本地。
            //   （即使这里调 setUploadServerUrl，C++ 端 setter 也会被 override 短路，
            //    这里提前 return 只是为了避免在日志里制造"看起来在切换"的噪音。）
            if (Rating.uploadUrlOverridden === true) {
                console.log("[UploadCfg] 开发者 override 生效，忽略远端 clientConfig 下发")
                return
            }
            var newUrl   = Updater.clientUploadUrl
            var newToken = Updater.clientToken
            if (!newUrl || newUrl.trim().length === 0) return
            // 只在有实际变化时才写入，避免无意义的持久化触发
            if (newUrl.trim()   !== (Rating.uploadServerUrl || "").trim() ||
                newToken.trim() !== (Rating.uploadToken     || "").trim()) {
                Rating.uploadServerUrl = newUrl.trim()
                Rating.uploadToken     = newToken.trim()
            }
        }
    }

    // 平台修饰键显示文本：mac 显示 ⌘，其它显示 Ctrl+。
    // 用于欢迎页速览 / 快捷键对话框中的显示拼接，不影响 Shortcut 实际绑定
    //（QtQuick 的 Shortcut 会自动把 Ctrl 在 mac 映射为 ⌘）。
    readonly property string _modKey: Qt.platform.os === "osx" ? "⌘" : "Ctrl+"

    // ── 开发者模式（默认不勾选）──────────────────────────────────────
    // 勾选后：模式选择菜单 / 评分数据面板 Tab 中显示「测试模式」；
    // 不勾选（默认）：测试模式隐藏。
    // 状态持久化到 QSettings（ui/developerMode），重启保持。
    property bool developerMode: false

    // 自动更新（默认不勾选）：勾选时启动静默自检发现新版本后直接自动下载安装，
    // 全程无需用户点击；不勾选则维持原逻辑（右上角胶囊提醒，手动更新）。
    // 持久化 QSettings（ui/autoUpdate），重启保持。
    property bool autoUpdate: false
    function _setAutoUpdate(on) {
        if (root.autoUpdate === on) return
        root.autoUpdate = on
        try { Rating.saveString("ui/autoUpdate", on ? "1" : "0") } catch (e) {}
        console.log("[ConfigLoad] 自动更新 =", on)
    }
    function _setDeveloperMode(on) {
        if (root.developerMode === on) return
        root.developerMode = on
        // 不持久化：仅本次会话有效，重启后一律恢复不勾选（见启动处）
        // 取消勾选开发者模式时，若当前正处于测试模式，立即回退为「关闭评分」
        if (!on && typeof Rating !== "undefined" && Rating.currentMode === "test") {
            console.log("[DevMode] 开发者模式关闭，当前模式为 test → 回退为 off")
            Rating.currentMode = "off"
        }
        console.log("[DevMode] 开发者模式:", on ? "勾选（显示测试模式）" : "未勾选（隐藏测试模式）")
    }

    // ─── 顶层快捷键（与 MenuBar 解耦） ────────────────────────────────
    // QtQuick.Controls 的 MenuItem 没有 shortcut 属性，必须用独立 Shortcut。
    // 这些快捷键是窗口级（context: ApplicationShortcut），无论焦点在哪都可触发。
    Shortcut {
        sequences: [StandardKey.Open]                 // macOS: ⌘O / Win: Ctrl+O
        context: Qt.ApplicationShortcut
        enabled: Engine.fileCount < 9
        onActivated: fileDialogs.addDialog.open()
    }
    Shortcut {
        sequence: "Ctrl+Shift+O"                      // 打开文件夹 / 多组对比（统一入口）
        context: Qt.ApplicationShortcut
        onActivated: multiGroupDialog.showAndRefresh()
    }
    Shortcut {
        sequence: "Ctrl+M"                            // 打开文件夹 / 多组对比（别名快捷键）
        context: Qt.ApplicationShortcut
        onActivated: multiGroupDialog.showAndRefresh()
    }
    // 关闭所有视频：⌘W / Ctrl+W（行业惯例的"关闭文档"键，对我们等价于清空所有路）
    // 直接清空，不再二次确认（用户明确要求）
    Shortcut {
        sequences: [StandardKey.Close]
        context: Qt.ApplicationShortcut
        enabled: Engine.fileCount > 0
        onActivated: Engine.closeAll()
    }
    Shortcut {
        sequences: [StandardKey.Quit]                 // macOS: ⌘Q / Win: Ctrl+Q
        context: Qt.ApplicationShortcut
        onActivated: Qt.quit()
    }

    // F1 / ? 全局打开「快捷键」对话框（行业惯例：F1 = Help，? = 速查）
    Shortcut {
        sequence: "F1"
        context: Qt.ApplicationShortcut
        onActivated: shortcutsAboutDialogs.openShortcuts()
    }
    Shortcut {
        sequence: "?"
        context: Qt.ApplicationShortcut
        onActivated: shortcutsAboutDialogs.openShortcuts()
    }

    // ScRow / ScSection 组件已拆分至 ScRow.qml / ScSection.qml


    // ─── 快捷键 + 关于对话框（拆分至 ShortcutsAboutDialogs.qml） ──────
    ShortcutsAboutDialogs {
        id: shortcutsAboutDialogs
        anchors.fill: parent
    }

    // ─── 应用自动更新：深色面板（与 aboutDialog 风格一致） ─────────────────
    //   状态机驱动 UI：
    //     idle / checking      → 顶部"正在检查更新…"
    //     available            → 显示新版本号 + 释放说明 + [稍后/立即更新] 按钮
    //     downloading          → 实时进度条 + 速率/剩余时间 + [取消]
    //     verifying / ready    → "校验中…" / "即将重启…"
    //     error                → 红字错误 + [关闭/重试]
    //
    //   userInitiated 标志：区分手动触发与启动后静默自检：
    //     · 手动：弹出对话框 + "已是最新版本"toast；
    //     · 静默：不打扰，仅刷新右上角胶囊按钮的可见性。
    UpdateDialog {
        id: updateDialog
        root: root
    }

    // 播放对比「导出对比视频」成功弹窗（仅成功时弹出，独立模态，不占工具栏）
    ExportResultDialog {
        id: exportResultDialog
    }

    // ── 导出设置对话框（顶部菜单带省略号的入口打开）──────────────────
    // 居中模态、带遮罩、不透明底，与 ExportResultDialog 同风格；参数一屏可见，
    // 对话框保留可反复导出。两者共用 common/ExportPanelFrame.qml 骨架，互斥显示。
    ImageComposeExportPanel {
        id: composeExportPanel
        panelVisible: root.composeExportPanelVisible && root.currentTab === "image"
                     && ImageBridge.slotCount > 0
        composeGap: imageViewComp.composeGap
        composeTight: imageViewComp.composeTight
        composeLabel: imageViewComp.composeLabel
        exportFormat: imageViewComp.exportFormat
        exportStatus: imageViewComp.exportStatus
        exportPath: imageViewComp._lastExportPath
        onGapSelected: function(gap) { imageViewComp.composeGap = Math.round(gap) }
        onTightSelected: function(tight) { imageViewComp.composeTight = tight }
        onLabelSelected: function(mode) { imageViewComp.composeLabel = mode }
        onFormatSelected: function(fmt) { imageViewComp.exportFormat = fmt }
        onCloseRequested: root.composeExportPanelVisible = false
        onExportRequested: {
            imageViewComp._exportCompose()
            if (imageViewComp.exportStatus.length > 0) {
                updateToast.text = imageViewComp.exportStatus
            } else {
                updateToast.text = "拼图已导出到 Downloads/" + imageViewComp._fileBasename(imageViewComp._lastExportPath)
            }
            updateToast.open()
        }
    }

    CompareVideoExportPanel {
        id: compareExportPanel
        panelVisible: root.compareExportPanelVisible && root.currentTab === "play"
                     && Engine.fileCount > 0
        slideAvailable: root._compareExportSlide
        refsAvailable: root._compareExportWithRefs
        windowDesc: root._compareExportWindowDesc
        autoSlide: root._compareExportSlide
        autoWithRefs: root._compareExportWithRefs
        allImages: root._compareAllImages
        collagePaths: {
            var out = []
            if (!root._compareAllImages) return out
            for (var i = 0; i < Engine.fileCount; ++i) {
                var p = String(Engine.filePathAt(i) || "")
                if (p.length > 0) out.push(p)
            }
            return out
        }
        settingsVisible: root._compareExportShown
        canExport: CompareExport.ffmpegAvailable() && !CompareExport.exporting
                   && Engine.fileCount > 0
        exporting: CompareExport.exporting
        exportProgress: CompareExport.progress
        onCloseRequested: root.compareExportPanelVisible = false
        onExportRequested: root.doCompareExport()
        // 面板内改参数同步回 root（root 是 session 内记忆的默认档）
        onSlideSpeedChanged: root.compareSlideSpeed = slideSpeed
    }

    // 简易 toast：右下角短暂提示（用于"已是最新版本"等轻量信息）
    UpdateToast {
        id: updateToast
        root: root
    }

    // 画布导出结果的居中大提示：成功 / 失败都在屏幕正中央显示，
    // 停留片刻自动消失，点击任意位置可立即关闭。
    ExportResultToast {
        id: canvasExportToast
    }

    // ─── 任务更新通知卡片 ─────────────────────────────────────────────
    // 后台检测到远程配置有更新时浮现，用户点击后逐条应用，不阻塞任何操作。
    // 位置：左下角，常驻按钮上方。

    // 全窗透明遮罩：卡片展开时点击卡片外任意位置即收起。
    // 实现说明：Popup 在 overlay 层渲染，永远高于普通内容；该 MouseArea 以高 z
    // 盖住窗口内其它元素（含铃铛按钮，避免"按下关闭→onClicked 又重开"的打架），
    // 但始终位于 Popup 之下——点卡片内部正常交互，点外部任意处关闭。
    // 滚轮事件 MouseArea 不处理，自然穿透到下层。
    TaskUpdateDismissArea {
        id: taskUpdateDismissArea
        root: root
    }

    TaskUpdateCard {
        id: taskUpdateCard
        root: root
        updateToast: updateToast
        testSourceDownloadDialog: testSourceDownloadDialog
        testSourceGroupDialog: testSourceGroupDialog
        testSourceRedownloadDialog: testSourceRedownloadDialog
        dimReloadTimer: _dimReloadTimer
        ratingsDialog: ratingsDialog
        ratingToast: videoArea.ratingToast
    }


    // ─── 测试源下载弹窗 ──────────────────────────────────────────────────────
    //  · 应用配置后若携带 testSource 对象，自动化流水线弹出此弹窗展示进度：
    //    下载 → 解压 → 导入 → 进入打分（全程自动，完成后自动收起）
    TestSourceDownloadDialog {
        id: testSourceDownloadDialog
        root: root
    }


    // ─── 关闭全部视频：已取消二次确认（点击 ✕ 返回 / 菜单 / ⌘W 直接调 Engine.closeAll）──

    // ─── 恢复默认配置确认对话框 ─────────────────────────────────────────
    // 触发源：顶部菜单【设置 ▸ 测试配置 ▸ 恢复默认】。
    // 确认后清掉当前模式的远程临时覆盖（dimsByMode / checklistByMode /
    // tagByMode 中该模式条目），回到跟随软件的内置默认配置
    // （Resources/default_configs/<mode>.json）；成功后右下角 toast 轻量反馈。
    RestoreDefaultConfirmDialog {
        id: restoreDefaultConfirmDialog
        root: root
        updateToast: updateToast
    }

    ClearHistoryConfirmDialog {
        id: clearHistoryConfirmDialog
        root: root
        updateToast: updateToast
        multiGroupDialog: multiGroupDialog
    }

    // ─── 统一的扁平按钮 / 工具按钮 ──────────────────────────────────────
    // 完全用 Rectangle + MouseArea 自绘，不依赖 Qt Quick Controls 的全局
    // 风格设置（macOS 上 setStyle("Basic") 在某些 Qt 版本下不生效，会
    // fallback 到 native 风格，导致 background/contentItem 委托失效）。
    // 这里直接自绘可保证 hover/pressed 反馈在所有平台一致可见。
    // FlatButton 组件已拆分至 FlatButton.qml


    // FlatToolButton 组件已拆分至 FlatToolButton.qml


    // ─── 工具：把秒数格式化为 HH:MM:SS ───────────────────────────────────

    // ─── 子组件透传接口（为 VideoCellDelegate 等抽离组件提供稳定入口） ──
    //   抽离子组件后，子组件通过 viewRoot.* 访问 Main 内部 id。这里把
    //   "替换本路 / slot→player 索引 / 视频区抢焦点" 三个最常用的内部
    //   交互封装成纯函数，避免子组件直接依赖 videoArea / replaceDialog 这些
    //   Main 私有 id。新增图片模式 / 其他媒体模式时复用同一组接口即可。
    function openReplaceFor(idx) {
        // 等价于原 delegate 内的两步：root.pendingReplaceIdx = idx; fileDialogs.replaceDialog.open()
        pendingReplaceIdx = idx
        fileDialogs.replaceDialog.open()
    }
    function slotPlayerIndex(slot) {
        // 等价于原 delegate 内 videoArea.slotPlayerIndex(index)
        return videoArea.slotPlayerIndex(slot)
    }
    // 【通道拖拽重排】cell 拖拽落点交换显示槽位（透传 videoArea.swapLaneOrder）
    function swapLaneOrder(slotA, slotB) {
        videoArea.swapLaneOrder(slotA, slotB)
    }
    function focusVideoArea() {
        // 等价于原 delegate 内 videoArea.forceActiveFocus()
        videoArea.forceActiveFocus()
    }

    // Layout 名称：与 EngineBridge::LayoutMode 同序
    //   0 = Single、1 = SideBySide(1×N 横排，默认)、2 = 2x2、3 = 2x3、4 = 3x3
    // Single 模式不在 ComboBox 里选择（通过数字键 1..9 进入）。
    readonly property var layoutNames: ["Single", "1×N 横排", "2×2", "2×3", "3×3"]
    // ComboBox 限定选项（不包含 Single）
    readonly property var multiLayoutNames: ["1×N 横排", "2×2", "2×3", "3×3"]
    readonly property var multiLayoutValues: [1, 2, 3, 4]

    // 记住上一次使用的"多路布局"，让按下 0 键可以准确回到该布局。
    // 默认 SideBySide=1。仅在 ComboBox 交互、S 键循环、打开多个文件后同步。
    property int lastMultiLayout: 1

    // 全局"显示所有视频信息"开关（设置菜单 / 快捷键 V 控制）。
    // V 快捷键、右键、设置菜单共用这一个开关，行为完全一致。
    property bool globalInfoVisible: false

    // 全局"通道信息"开关（设置菜单 / 快捷键 C 控制）。
    // 控制每个窗口左上角的序号徽标 + 右上角的文件名。默认 true。
    property bool globalChannelVisible: true

    // 全局"单路悬停控制条"开关（设置菜单控制，无快捷键）。
    // 默认 false：鼠标悬停在某路视频上时，**不**显示该路自己的悬浮播放
    // 控制条（避免在多路对比时遮挡画面）。仅在用户主动开启此开关后，
    // VideoCellDelegate 内的 cellBar（单路 ◀▶/进度条/帧步/重置）才会
    // 在 hover 时浮现。底部的全局控制条不受此开关影响。
    property bool singleControlsHoverEnabled: false

    // 全屏抑制：按 F 进入全屏后，V/C 对应的叠加元素默认隐藏，但仍可
    // 再按 V/C 售起。本质是一个"临时抑制"标志，被Pick V/C 按下时会被清除。
    // 退出全屏时也会被清除。
    property bool fullscreenSuppressInfo:    false
    property bool fullscreenSuppressChannel: false

    // 实际是否显示：全局开关 且 不处于全屏抑制状态。
    readonly property bool effectiveInfoVisible:    globalInfoVisible    && !fullscreenSuppressInfo
    readonly property bool effectiveChannelVisible: globalChannelVisible && !fullscreenSuppressChannel

    // ─── 滑动对比模式（仅在恰好两路视频时可启用）────────────────────
    // 完全独立于 Grid 视图：开启时隐藏 Grid，显示 SliderCompareView；
    // 所有播放控制（空格/方向键/数字键/底部进度/cell 工具条）继续走
    // Engine.* 接口，不会因为切到滑动模式而改变行为。
    property bool compareSliderActive: false
    readonly property bool compareSliderAvailable: Engine.fileCount === 2

    // ─── 播放器"首末帧守卫"派生属性 ──────────────────────────────────────
    // 用途：底部工具栏 `<<`/`<`/`>`/`>>` 与键盘 ←/→/,/. 判断是否已到首/末帧，
    //       到达时把对应按钮置灰、快捷键短路，避免用户连按导致解码器空跑卡顿。
    // 单帧时长 fd：优先取 C++ 侧 Engine.frameDuration()（多路取最小值，与
    //   rbStepFrame 内部推进步长同一口径）；未打开视频时兜底 1/30 秒。
    // 阈值取半帧（fd*0.5）：视频末帧的 PTS 是 duration - fd，若严格用 duration
    //   判断会把最后一帧永远视为"未到末尾"。用半帧容差刚好覆盖 PTS 精度误差，
    //   同时不会误伤中间任意一帧。
    // 依赖变化：Engine.position / Engine.duration / Engine.fileCount。这些 property
    //   的信号都会正常触发本 readonly property 重算，无需手动 emit。
    readonly property real _playerFrameDur: {
        if (Engine.fileCount <= 0) return 1.0 / 30.0
        var fd = (typeof Engine.frameDuration === "function") ? Engine.frameDuration() : 0
        return (fd && fd > 0) ? fd : (1.0 / 30.0)
    }
    readonly property bool _atFirstFrame:
        Engine.fileCount > 0
        && Engine.duration > 0
        && Engine.position <= root._playerFrameDur * 0.5
    readonly property bool _atLastFrame:
        Engine.fileCount > 0
        && Engine.duration > 0
        && (Engine.duration - Engine.position) <= root._playerFrameDur * 0.5

    // 点击/快捷键守卫用的"即时判定"函数：
    // 属性绑定 _atFirstFrame/_atLastFrame 在极少数场景（例如 seek 后 QML 端
    // 属性重求值稍有滞后、或多路独立时钟场景下派生依赖没及时刷新）可能出现
    // "视觉已回退但 _atLastFrame 仍为 true"的窗口，导致快退后立刻点"下一帧"
    // 又被短路，用户体验成"卡死了"。这里在每次点击/快捷键触发时【当场】重新
    // 读取 Engine.position / duration / frameDuration()，绕开任何属性缓存/
    // 绑定链，保证只要用户看到位置已经回退，"下一帧/快进"就能立刻恢复可用。

    // cell 右上角 🔁 "替换本路"按钮 ↔ replaceDialog 的中转变量：
    // FileDialog 是全局只一份，不能随 cell 上下文变化；点按钮时先写入该值，
    // 对话框 onAccepted 里读取它去调 Engine.replaceAt(idx, url)。初值 -1 表示未选中。
    property int pendingReplaceIdx: -1

    // ── 视频评分（纯 UI/会话级，不入引擎）────────────────────────────
    // 用 var 数组，按 playerIdx 索引存 1-5 分；0 / undefined 视为未评分。
    // 关闭某路（fileCount 减少）时简单地把数组裁到当前 fileCount，避免序号
    // 收拢后评分错位串到下一路。打开新文件时也清掉残留。
    // 注意：本数据完全游离于 Engine 之外，关闭再打开同名文件评分会丢失，
    //       这是当前最小实现的明确取舍——后续若要持久化再扩展即可。
    property var cellRatings: []

    // 【checklist 勾选变更计数】checklist 勾选存在 QSettings（Rating.saveString），
    // 不是 QML 属性，绑定无法感知它的变化。这里用一个自增计数器当"变更信号"：
    // 每次勾选 / 取消勾选后 +1，任何需要读 checklist 的绑定显式读一下本属性，
    // 就能在勾选后立刻重算（例如 cell 里"已打星但未勾检查项"的提醒行）。
    property int checklistRevision: 0

    // 「评分模式」全局开关（UI 层）。
    // 真值由 Rating.currentMode 派生：mode != "off" 即为评分态；
    // 这里通过 readonly + 访问 Rating.currentMode 让顶部胶囊条 channelBar
    // 能根据它决定是否常驻显示星条（未开启 → 隐藏；已开启 → 直接把星条挂在
    // #帧号 · 时间戳 旁边，所有 cell 一眼可见）。
    // 默认 false：不打扰只看视频、不评分的常规使用。
    readonly property bool reviewMode:
        (typeof Rating !== "undefined") && Rating.currentMode !== "off"
    // 当前评分模式的星级上限（UI 渲染与快捷键均依赖它）。
    // off 模式 maxStars=0，但本处仅供UI使用；UI 上 reviewMode=false 会隐藏星条。
    readonly property int reviewMaxStars:
        (typeof Rating !== "undefined") ? Rating.maxStars : 5

    // ── 多维评分（multi_dim）专用 ──
    // 是否处于多维评分模式
    readonly property bool isMultiDimMode:
        (typeof Rating !== "undefined") && Rating.currentMode === "multi_dim"
    // 维度列表（启动时从服务器/本地文件动态加载，初始为空）
    property var reviewDimensions: []
    // 每次维度更新时递增，供 VideoCellDelegate 内层 Repeater 强制重新求值
    property int reviewDimensionsVersion: 0
    // checklist 列表（来自配置 checklists 字段，多维评分模式下打完总分后弹出）
    property var reviewChecklist: []
    // checklist 互斥 key（exclusive_key 字段，勾选后自动取消其他选项）
    property string reviewChecklistExclusiveKey: ""

    // ── checklist 互斥 key 解析（兼容两种配置落盘形态）────────────────
    // 现行管理端（"互斥"徽标 / 选项编辑弹窗）会同时写
    //   checklist_config.exclusive_key = "<key>" 和 checklists[i].exclusive = true；
    // 但旧版管理端 / 手工编辑的 JSON 只会在选项上标 exclusive: true，
    // 此时 checklist_config 整个缺失，若只认 exclusive_key 就会导致
    // "后台明配置了互斥，弹窗里却能全部勾选"。因此两种形态都认：
    // 优先 exclusive_key，缺省时取 checklists 里第一个 exclusive === true 的选项。

    // ── 同步"当前模式合法 checklist keys"到 C++（用于导出/上传 CSV 时按白名单过滤）──
    // 【问题背景】checklist 勾选数据存 QSettings 的 "checklist:<filePath>" key，
    //   跨模式共享（不带 mode 前缀）。用户先在 A 模式勾选后切到 B 模式重新评分，
    //   B 模式的配置里若没有对应 checklist，导出 CSV 时旧勾选会被带出去（图1 的
    //   "测试模式却上传了 physics_issue" 就是这样来的）。
    // 【修复方式】QML 侧在每次 reviewChecklist 变化时（模式切换 / 应用远程配置 /
    //   加载持久化），把当前模式的合法 keys 集合同步给 C++；C++ 导出时按此白名单
    //   过滤 checklist 列。空数组 = 当前模式无 checklist，CSV 里 checklist 列全部为空。
    // 【为什么用 active=true 而不是 clear】：切换到"没有 checklist 的模式"时
    //   reviewChecklist 是 []，我们要显式过滤成空字符串输出——而不是恢复到
    //   "不过滤"（那样又会串回旧数据）。因此这里始终 active=true，仅用 keys 长度
    //   区分"过滤成空" vs "过滤保留特定 keys"。
    onReviewChecklistChanged: Logic._syncChecklistWhitelist()
    property real _bootT0: 0
    // quality_slide 模式下：reviewDimensions[1] 专用于滑动对比，不在 cell 评分条中显示；
    // 其余维度（第 1 维 + 第 3 维起的全部维度）都进 cell 评分条。
    // 其他模式下与 reviewDimensions 完全一致。
    readonly property var cellReviewDimensions: {
        if (!isQualitySlideMode || !reviewDimensions || reviewDimensions.length < 2)
            return reviewDimensions
        var out = []
        for (var i = 0; i < reviewDimensions.length; ++i) {
            if (i === 1) continue // 跳过滑动对比专用维度
            out.push(reviewDimensions[i])
        }
        return out
    }
    // 按 mode 缓存各自的维度列表，避免多 mode 应用时互相覆盖
    property var _dimsByMode: ({})
    // 按 mode 缓存各自的 checklist（checklists + checklist_config），模式切换时同步更新 reviewChecklist
    // 没有 checklist 的模式存 null，切换时会清空 reviewChecklist，避免旧模式数据残留
    property var _checklistByMode: ({})

    // ── 内置默认配置（出厂配置，跟随软件发布，永远在）────────────────────
    // 每模式一份 JSON：Resources/default_configs/<mode>.json，结构与服务端配置一致
    // （{ type, tag, task, scale, dimensions, checklists, checklist_config }）。
    // 运行时拆成三张内置表；查询配置统一走 _dimsForMode/_checklistForMode/_tagForMode，
    // 规则是"远程覆盖层优先、内置默认兜底"：
    //   - _dimsByMode/_checklistByMode/_tagByMode 是【覆盖层】，只存远程"接受"来的
    //     临时配置（持久化在 dimsByMode.json / checklistByMode.json / tagByMode.json）；
    //   - 内置表只读、永不落盘 → 任何时刻都能 _restoreDefaultConfig 回到出厂状态；
    //   - 升级软件即拿到最新内置默认（启动时 _pruneOverridesEqualToBuiltin 会把
    //     覆盖层里"内容等于旧默认"的僵尸条目清掉，避免遮蔽新默认）。
    property var _builtinDimsByMode: ({})
    property var _builtinChecklistByMode: ({})
    property var _builtinTagByMode: ({})


    // 生效配置查询：覆盖层优先、内置默认兜底

    // 把某模式的生效配置（覆盖层优先、内置兜底）应用到当前 UI。
    // 仅在 mode === Rating.currentMode 的场景调用（启动恢复 / 恢复默认）。

    // 恢复某模式为内置默认配置：清掉远程"接受"留下的临时覆盖层并立即生效。
    // 覆盖层文件里只保留真正的远程覆盖，因此恢复后重启也依旧是默认配置。

    // 规范化序列化（忽略 starCount 等运行时注入字段），用于判断覆盖层条目与内置默认是否内容一致

    // 启动时清理：覆盖层里与内置默认内容完全一致的条目（历史版本落盘的旧默认）直接删除，
    // 否则旧默认会永远遮蔽新版本软件携带的新内置默认。

    // 【按 mode 独立持久化】把 _dimsByMode 整体写入 Resources/dimsByMode.json，
    // 供下次启动加载。这是保证多 mode 配置互不覆盖的关键落盘。

    // 【按 mode 独立持久化 checklist】与 tagByMode.json 完全平行

    // 【按 mode 独立缓存 tag】各评分模式对应各自远程配置的 tag（如 "0.0.8_subj_0714"）。
    // 之所以必须"按 mode 分"：Rating.uploadTag 是全局单值，如果多个 mode 都往它/_remoteTag
    // 上写，最后加载的那个 mode 会覆盖前面所有 mode 的 tag，导致 RatingsDialog 右上角
    // 输入框、上传逻辑无法区分各 mode 各自的 tag。
    // 持久化文件：Resources/tagByMode.json，形如 { "multi_dim": "0.0.8_subj_0714", ... }。
    property var _tagByMode: ({})


    // 【统一入口】把某个 mode 的 tag 写入按 mode 缓存并落盘。
    // 使用深拷贝赋值以确保 property var 的响应式通知（与 _dimsByMode 保持一致的写法）。

    // 远程激活配置的 tag（加载维度时同步写入，供上传时校验用）
    // 【语义】始终等于"当前 Rating.currentMode 对应的 tag"（跟随 mode 切换而变化），
    // 由 _tagByMode + onCurrentModeChanged 保证。上传时 RatingStore 读的是 Rating.uploadTag，
    // 我们在切 mode 时也同步刷新 Rating.uploadTag，保证 UI/上传/校验三者一致。
    property string _remoteTag: ""

    // 标志位：_applyRemoteConfigItem 正在处理维度，onCurrentModeChanged 应跳过，避免两处竞争
    property bool _applyingConfig: false

    // 【默认配置 flag】纯内存变量，重启后始终重置为 false。
    // false = 使用内置 default_configs（手动打开文件夹场景，默认行为）；
    // true  = 本次运行内用户点击过"接受"，切换为远程配置覆盖层，直到下次重启。
    property bool _useRemoteConfig: false

    // 【强制维度刷新】暂存待生效的维度数组，Timer 触发时赋值
    property var _pendingDimsToApply: null
    property string _pendingTagToApply: ""

    // 【强制维度刷新】两阶段刷新 Timer：先清空 reviewDimensions（销毁所有星星 delegate），
    // 延迟一小段时间后再赋新值（重建全部 delegate，从新的 modelData 读 starCount）。
    // 这是解决"数量不变但 starCount 变化时 Repeater 不重建"的最可靠方式。
    Timer {
        id: _dimReloadTimer
        interval: 60
        repeat: false
        onTriggered: {
            var dims = root._pendingDimsToApply
            // 【QML 陷阱修复】不能用 !Array.isArray(dims) 早退：
            // property var 里存的数组读回来常被包装成 QVariantList/QJSValue，
            // Array.isArray() 返回 false，导致这里静默 return —— 维度永远不恢复，
            // 于是 hasDims=false，星级全空（而 checklist 不依赖维度，故仍正常显示），
            // 表现为"重启后 checklist 还在、星星却空了"。
            // 改用 length duck-typing 判定，并转成纯 JS 数组。
            if (!dims || typeof dims.length !== "number" || dims.length <= 0) {
                console.warn("[DimReload] ⚠️ 待应用维度无效，放弃重建。reason=Timer")
                root._applyingConfig = false
                return
            }
            var _pure = []
            for (var _k = 0; _k < dims.length; ++_k) _pure.push(dims[_k])
            dims = _pure
            root.reviewDimensions = dims
            root.reviewDimensionsVersion = root.reviewDimensionsVersion + 1
            if (root._pendingTagToApply && typeof Rating !== "undefined") {
                Rating.uploadTag = root._pendingTagToApply
            }
            root._remoteTag = root._pendingTagToApply || ""
            root._applyingConfig = false
            console.log("[DimReload] 强制重建完成，维度：",
                dims.map(function(d){return d.key + "(" + (d.starCount || (d.levels && d.levels.length) || 5) + "星)"}).join(", "))
            // 【关键修复】维度到位后，若已有文件加载，主动重跑一次评分回填。
            //   原因：启动 / 应用远程配置期间会经历「reviewDimensions = []」的空
            //   窗期（阶段 1 → Timer 阶段 2 之间约 60ms）。如果这段时间用户刚好
            //   打开了文件夹（onFilesChanged 触发），回填逻辑会走 !hasDims 分支，
            //   cellRatings 结构错误（标量而非对象），星星显示全空。
            //   到这里 reviewDimensions 已经重建完毕，重跑一次幂等回填即可修正 UI。
            if (typeof Engine !== "undefined" && Engine.fileCount > 0) {
                Logic._rebuildCellRatingsFromCsv("dimReload")
                // 【二次保险】维度刚赋值的这一帧，Repeater 未必已重建完 delegate。
                // 再排一帧重跑一次回填，确保星级从"兜底值"刷新为按 slide_type
                // 精确匹配的真实值（幂等，无副作用）。
                Qt.callLater(function() {
                    if (typeof Engine !== "undefined" && Engine.fileCount > 0)
                        Logic._rebuildCellRatingsFromCsv("dimReload-post")
                })
            }
        }
    }

    // 【评分回填】用当前 reviewDimensions 从 CSV 重建 cellRatings + 滑动评分。
    //   幂等：多次调用结果一致；不触碰 selectedIdx，避免干扰用户选中状态。
    //   两个调用点：
    //     · onFilesChanged（翻组 / 切宫格 / 打开文件）
    //     · _dimReloadTimer.onTriggered（远程配置应用完成后 / 启动首次加载完成后）

    // 【强制维度刷新】外部统一入口：先清空 → 定时器触发 → 赋新值
    // dims:      维度数组（必须已预注入 starCount）
    // tag:       远程 tag（可选）
    // forMode:   本次刷新面向的 mode（可选，二重防线：与 Rating.currentMode 不同则拒绝执行）
    // reason:    调用来源标签（日志用）

    // 监听 Rating.currentMode 变化：自动从 _dimsByMode 加载对应 mode 的维度
    // 这样无论是通知卡片应用、手动切换 mode，reviewDimensions 都能跟随 mode 正确切换
    Connections {
        target: Rating
        function onCurrentModeChanged() {
            // _applyRemoteConfigItem 正在处理，跳过（由它统一负责维度更新）
            if (root._applyingConfig) return
            var mode = Rating.currentMode
            if (!mode || mode === "off") return
            // 【checklist 跟随 mode 切换】从 _checklistByMode 读取新 mode 的 checklist，
            // 没有配置（null / 空数组）则清空，避免旧模式的 checklist 残留导致所有模式都弹窗。
            // 【QML 陷阱】property var 里的数组读出来 Array.isArray() 返回 false，必须用 length duck-typing
            var _ckForMode = Logic._checklistForMode(mode)
            var _hasCkMode = _ckForMode && _ckForMode.items
                    && typeof _ckForMode.items.length === "number"
                    && _ckForMode.items.length > 0
            if (_hasCkMode) {
                var _plainCkMode = []
                for (var _cki = 0; _cki < _ckForMode.items.length; _cki++) _plainCkMode.push(_ckForMode.items[_cki])
                root.reviewChecklist = _plainCkMode
                root.reviewChecklistExclusiveKey = _ckForMode.exclusiveKey || ""
                console.log("[ChecklistModeChange] mode=", mode, "同步 checklist 条数:", _plainCkMode.length)
            } else {
                root.reviewChecklist = []
                root.reviewChecklistExclusiveKey = ""
                console.log("[ChecklistModeChange] mode=", mode, "无 checklist，已清空")
            }
            // 【tag 跟随 mode 切换】先把该 mode 对应的 tag 灌回 _remoteTag + Rating.uploadTag，
            // 这样 RatingsDialog 显示的备注 tag、上传时的 tag 都能正确反映            // 若该 mode 还没缓存 tag（历史遗留 / 未同步过），沿用旧 _remoteTag 兜底，避免误清空。
            var tagForMode = Logic._tagForMode(mode)
            if (tagForMode.length > 0) {
                root._remoteTag = tagForMode
                if (typeof Rating !== "undefined" && Rating.uploadTag !== tagForMode) {
                    Rating.uploadTag = tagForMode
                }
            }
            // 【group 跟随】把最近一次接受任务时识别到的组别同步到 Rating.uploadGroup，
            // 后端文件名用此值取代旧的时间戳段（未识别到组别时为空，后端兜底为 gx）。
            if (typeof Rating !== "undefined") {
                Rating.uploadGroup = root._tsLastGroup || ""
            }
            var cachedRaw = Logic._dimsForMode(mode)
            // 【关键】QML property var 里的数组读出来可能是 QJSValue/QVariantList，Array.isArray=false。
            // 用 length 做 duck-typing 判断，并转成纯 JS 数组再传给 _forceApplyDimensions，
            // 避免函数入口的 Array.isArray 校验静默拒绝。
            if (cachedRaw && typeof cachedRaw.length === "number" && cachedRaw.length > 0) {
                var cached = []
                for (var _k = 0; _k < cachedRaw.length; _k++) cached.push(cachedRaw[_k])
                // 【强制两阶段刷新】切换 mode 时也强制清空后重建，保证 starCount 生效
                Logic._forceApplyDimensions(cached, root._remoteTag, mode, "modeChange")
                console.log("[DimSync] mode 切换到", mode, "，_dimsByMode 全部 keys:",
                    Object.keys(root._dimsByMode).join(","),
                    "，本 mode 加载维度：",
                    cached.map(function(d){return d.key + "(" + d.starCount + "星)"}).join(", "))
            } else {
                console.log("[DimSync] mode 切换到", mode, "，但 _dimsByMode[", mode, "] 为空/未设置，keys:",
                    Object.keys(root._dimsByMode).join(","))
            }
        }
    }

    // ── 任务后台差异检测 ──────────────────────────────────────────────
    // 设计：启动时先用本地缓存初始化（零延迟），后台静默拉取远程配置做指纹对比。
    // 有差异时弹出通知卡片，用户主动点击后才应用远程配置，不阻塞任何操作。
    // 轮询间隔：5 分钟（软件运行期间持续检测）。

    // 本地已应用配置的指纹映射 { mode -> fingerprint }（用于与远程对比）
    property var    _localConfigFingerprint: ({})
    // 待应用的远程配置列表（检测到差异时暂存，等用户点击通知卡片后才应用）
    // 每项：{ mode, obj, configName }
    property var    _pendingRemoteConfig: null
    // 【手动应用】远程当前绑定的全部配置（含已是最新的），结构同 _pendingRemoteConfig。
    // 由 _checkRemoteConfigUpdate 在 onAllDone 里填充（无论有无差异）；
    // 卡片用它展示完整列表，每条带"应用"按钮，让用户能主动选远程配置作为启动项。
    property var    _remoteAllConfigs: []
    // 卡片标题状态标志：true=有更新（"远程有新任务"），false=无更新但展示全部（"远程任务"）
    property bool   _remoteHasUpdate: false
    // 【手动应用】卡片真正展示的合并列表：
    //   · 优先放 _pendingRemoteConfig（有差异的，标注"有更新"）；
    //   · 再把 _remoteAllConfigs 里有、但不在 pending 的配置补进来（标注"当前最新"）。
    //   用 mode:configName 去重，避免同一条显示两次。
    //   过滤规则：
    //     ① 非开发者模式：隐藏「测试模式」（mode === "test"）的任务；
    //     ② 非开发者模式：含 testSource 的「测试源自动化任务」，若其组别映射
    //        （ts.groups / ts.groupMap）中没有当前登录用户，过滤掉（免打扰）；
    //     ③ 开发者模式：上述两条均跳过，可看全部任务。
    readonly property var _remoteConfigCardList: {
        var pending = Array.isArray(root._pendingRemoteConfig) ? root._pendingRemoteConfig : []
        var all = Array.isArray(root._remoteAllConfigs) ? root._remoteAllConfigs : []
        var out = []
        var seen = {}
        function _key(it) { return (it.mode || "") + ":" + (it.configName || "") }
        pending.forEach(function(it) { var k = _key(it); seen[k] = true; out.push(it) })
        all.forEach(function(it) {
            var k = _key(it)
            if (!seen[k]) { seen[k] = true; out.push(it) }
        })
        if (!root.developerMode) {
            // 当前登录的评分人（与上传署名一致；未登录则视为空，命中不到任何映射 → 全部隐藏）
            var rater = ""
            try {
                if (typeof Rating !== "undefined") {
                    rater = String(Rating.currentUser || "").trim()
                    if (rater.length === 0 && typeof Rating.systemUserName === "function")
                        rater = String(Rating.systemUserName() || "").trim()
                }
            } catch (e) {}
            // 含 testSource 的任务是否对当前评分人可见
            function _isTestSourceVisibleForRater(it) {
                var obj = (it && it.obj) || {}
                var ts = obj.testSource
                if (!ts || typeof ts !== "object") return true   // 非测试源任务，不过滤
                // 新格式：{ groupName: [rater, ...] }
                var gs = ts.groups
                if (gs && typeof gs === "object" && !Array.isArray(gs)) {
                    for (var name in gs) {
                        var arr = gs[name]
                        if (Array.isArray(arr) && rater.length > 0 && arr.indexOf(rater) >= 0) return true
                    }
                }
                // 旧格式：字符串 "rater1:groupA\nrater2:groupB"
                var raw = String(ts.groupMap || "").trim()
                if (raw.length > 0) {
                    var entries = raw.split(/[,，;；\n]+/)
                    for (var i = 0; i < entries.length; ++i) {
                        var kv = entries[i].split(/[:：]/)
                        if (kv.length >= 2 && kv[0].trim() === rater) return true
                    }
                }
                return false   // 含 testSource 但当前评分人不命中 → 隐藏
            }
            out = out.filter(function(it) {
                if (it.mode === "test") return false       // 规则 ①
                return _isTestSourceVisibleForRater(it)   // 规则 ②
            })
        }
        return out
    }
    // 【铃铛入口专用】_pendingRemoteConfig 中按"对当前用户可见"规则过滤后的项数。
    // 与 _remoteConfigCardList 共用同一套过滤语义，保证铃铛角标 / tooltip /
    // 点击展开判断与卡片实际渲染三者严格一致。
    readonly property int _visiblePendingCount: {
        var pend = Array.isArray(root._pendingRemoteConfig) ? root._pendingRemoteConfig : []
        if (root.developerMode) return pend.length
        // 非开发者模式：按可见性逐一过滤。逻辑与 _remoteConfigCardList 保持完全一致。
        var rater = ""
        try {
            if (typeof Rating !== "undefined") {
                rater = String(Rating.currentUser || "").trim()
                if (rater.length === 0 && typeof Rating.systemUserName === "function")
                    rater = String(Rating.systemUserName() || "").trim()
            }
        } catch (e) {}
        var n = 0
        for (var i = 0; i < pend.length; ++i) {
            var it = pend[i]
            if (!it) continue
            if ((it.mode || "") === "test") continue   // 隐藏「测试模式」
            var obj = (it && it.obj) || {}
            var ts = obj.testSource
            if (!ts || typeof ts !== "object") { n++; continue }  // 非测试源任务：计 1
            // 含 testSource：必须命中当前评分人
            var hit = false
            var gs = ts.groups
            if (gs && typeof gs === "object" && !Array.isArray(gs)) {
                for (var name in gs) {
                    var arr = gs[name]
                    if (Array.isArray(arr) && rater.length > 0 && arr.indexOf(rater) >= 0) { hit = true; break }
                }
            }
            if (!hit) {
                var raw = String(ts.groupMap || "").trim()
                if (raw.length > 0) {
                    var entries = raw.split(/[,，;；\n]+/)
                    for (var j = 0; j < entries.length && !hit; ++j) {
                        var kv = entries[j].split(/[:：]/)
                        if (kv.length >= 2 && kv[0].trim() === rater) hit = true
                    }
                }
            }
            if (hit) n++
        }
        return n
    }
    // 通知卡片是否可见
    property bool   _taskUpdateVisible: false

    // 计算配置指纹：全量 JSON 序列化，任何字段变化都能检测到

    // 手动点🔔后可见列表为空时的轻提示（右下角 toast）：
    //   · hiddenCount > 0：服务器有任务但全是「测试模式」且未开开发者模式 → 引导开启
    //   · hiddenCount = 0：服务器确实没有任务
    // 避免弹出一张空卡片让用户以为"点了没反应"。

    // 后台静默检测所有模式的远程配置是否有更新（不影响当前已加载的配置）
    // 流程：先拉 /api/active-config 获取所有模式绑定，再并发请求每个配置内容，
    //       任意一个模式与本地指纹不同，就弹出通知卡片。
    // openCardOnNoUpdate：无差异时是否打开卡片展示全部远程配置。
    //   · 后台静默轮询/启动装载：默认 false（不打扰用户，仅静默刷新 _remoteAllConfigs 数据）
    //   · 用户手动点 🔔 按钮检测：传 true（弹出卡片展示完整列表 + 应用按钮）

    // ─── 测试源全自动流水线（点「接受」后一键就绪）────────────────────────────
    // 评分配置 JSON 中新增 testSource 对象字段：
    //   "testSource": {
    //     "url":          "https://.../bench_xxx.zip",  // 必填：测试源压缩包地址
    //     "workDir":      "~/Downloads",                 // 可选：下载+解压目录（默认系统 Downloads；支持 ~ 开头）
    //     "rootDir":      "bench_xxx",                   // 可选：内容根目录（相对 workDir，"/" 开头
    //                                                    //   视为绝对路径；即 zip 内的顶层目录名）
    //     "laneDirs":     ["A", "B"],                    // 必填：参与对比的子目录（按顺序对应第 1..N 路）
    //     "referenceDirs":["refpic1","refpic2"],          // 可选：参考图目录（相对内容根，最多 2 个，
    //                                                    //   按顺序对应侧栏两个参考图窗口；旧写法 referenceDir 单串仍兼容）
    //     "promptCsv":    "prompt.csv"                   // 可选：提示词 CSV（相对内容根）
    //   }
    // 流水线：下载（复用下载弹窗显示进度）→ 解压（Fs.extractZipAsync）→
    //         按配置定位内容根（纯配置驱动，不做目录探测）→ 绑定参考图/提示词 →
    //         multiGroupDialog.loadFolders 导入并直接启动 → 进入打分界面。
    // _tsAuto 非空表示流水线进行中（同时是下面两组 Connections 的使能开关）。
    property var _tsAuto: null
    // 测试源"重新下载"强制重置进度标记：
    //   true = 本次自动化来自"重新下载"路径，导入后直接重置进度+启动，跳过"继续评分？"弹窗；
    //   false = 正常路径（"直接开始"/首次下载），走原有 _startWithResumeCheck 逻辑。
    property bool _tsForceResetProgress: false


    // ── 重复下载检测 ──
    // 判重依据（三重条件同时满足才允许"跳过下载"）：
    //   ① 归一化后的 testSource 配置与上次完全一致（url/workDir/rootDir/laneDirs/referenceDirs/promptCsv）；
    //   ② 上次的 zip 仍在磁盘上；
    //   ③ 上次解压出的内容根目录仍在。
    // 满足则弹「直接开始 / 重新下载 / 取消」；任一不满足（配置变了 / 产物被删）→ 静默走完整下载。


    // 内容根绝对路径（与 _tsImportAndStart 的解析规则一致）

    // 解析测试源 url：
    //   · 绝对地址（http/https，如 COS 外链）→ 原样使用；
    //   · 相对路径（/testsrc/xxx.zip）→ 按当前配置服务器的 origin 拼接 ——
    //     配置可原样拷贝迁移服务器，url 永远不用手改；
    //   · 其他形态（file:// 等）→ 原样交给下载器。


    // 真正开始下载（普通路径与「重新下载」强制路径共用）

    // 解压完成后：定位测试源根目录 → 绑定参考图/提示词 → 导入多路并启动。
    // 返回 "" 表示成功；非空为错误描述（显示在下载弹窗上）。

    // 暂存目录名（workDir 内）：测试源先解压到这里，校验/适配后再原子换名到位
    readonly property string _tsStagingName: ".playerx_ts_staging"

    // ─── 组别（g1/g2 二级目录）─────────────────────────────────────
    // 选组挂起时的上下文（st + extractTarget）；用户最近选择的组（会话内记忆）
    property var    _tsGroupCtx: null
    property string _tsLastGroup: ""

    // 检测内容根下的「组别」子目录：包含全部 laneDirs 的二级目录（如 g1/g2）。
    // 返回组名数组（仅名字）。__MACOSX 等杂质目录天然不含 laneDirs，自动排除。

    // 解析「评分人→组别」映射，命中返回组别名，否则返回 ""。
    // 新结构：ts.groups 为对象 {"g1": ["张三","李四"], "g2": []}（空组 = 空数组）；
    // 旧结构：ts.groupMap 为 "张三:g1, 李四:g2" 字符串（老后台/老配置写入），
    // 两种格式自动识别，老客户端读新结构时查不到映射则安全降级为手动选组。

    // 组别门：内容根下检测到组别目录时，弹窗让用户选择要导入的组，
    // 选定后由 _tsOnGroupChosen 继续原导入流程。
    // 返回 true = 已挂起等用户选择（调用方应直接 return）；false = 无需选组。

    // 选组确认：把所选组挂到 st 上，继续原导入流程（错误回显到下载弹窗）



    // 把暂存目录里的解压结果放到最终内容根目录（extractTarget/rootDir）。
    // 适配规则：
    //   ① staging/rootDir 存在 → 正常路径（zip 结构与配置一致）；
    //   ② 不存在但 staging 里只有 1 个顶层目录 → zip 被改过名（内部顶层目录名
    //      与 rootDir 配置不一致），自动把该目录当内容根并改名为 rootDir；
    //   ③ 其他 → 报错并列出实际解压出的顶层目录，引导修正配置。
    // 就位前才清理旧内容根（护栏：必须严格位于 extractTarget 内部），
    // 因此解压/适配失败时旧内容原样保留，不会像"先删再解"那样丢内容。
    // 返回 "" 成功；非空为错误描述。

    // ── 测试源自动化：下载完成 → 解压 ──
    Connections {
        target: (typeof Downloader !== "undefined") ? Downloader : null
        enabled: root._tsAuto !== null
        function onFinished(ok, savePath, errorMsg) {
            var st = root._tsAuto
            if (!st) return
            if (!ok) {
                testSourceDownloadDialog._status = "error"
                testSourceDownloadDialog._statusText = "下载失败：" + (errorMsg || "网络错误")
                root._tsAuto = null
                return
            }
            testSourceDownloadDialog._progress = 1.0
            testSourceDownloadDialog._status = "downloading"   // 保持进度条满格可见
            testSourceDownloadDialog._statusText = "下载完成，正在解压…"
            // rootDir 为非空相对路径（常规）：先解压到暂存目录，由 onZipExtracted
            // 校验/适配后原子换名到位 —— zip 文件名随便改不影响（按 zip 内实际
            // 顶层目录适配），且 ditto/Expand-Archive 的"合并覆盖"不会再残留污染；
            // 解压失败时旧内容根目录原样保留。
            // rootDir 为空 / 绝对路径（少见）：保持旧行为直接解压到 workDir。
            var _rootRel = String(st.ts.rootDir || "").trim()
            var _dest = st.extractTarget
            if (_rootRel.length > 0 && _rootRel.charAt(0) !== "/") {
                _dest = st.extractTarget + "/" + root._tsStagingName
                if (Fs.isDirectoryPath(_dest)) Fs.removeDirRecursively(_dest)
            }
            Fs.extractZipAsync(st.zipPath, _dest)
        }
    }

    // ── 测试源自动化：解压完成 → 导入 + 绑定 + 启动 ──
    Connections {
        target: (typeof Fs !== "undefined") ? Fs : null
        enabled: root._tsAuto !== null
        function onZipExtracted(ok, destDir, errorMsg) {
            var st = root._tsAuto
            if (!st) return
            root._tsAuto = null
            if (!ok) {
                root._tsForceResetProgress = false   // 清除标记，避免残留影响后续操作
                testSourceDownloadDialog._status = "error"
                testSourceDownloadDialog._statusText = "解压失败：" + (errorMsg || "无法解压 zip")
                return
            }
            testSourceDownloadDialog._statusText = "解压完成，正在导入…"
            // 走了暂存目录的，先把内容校验/适配并换名到最终内容根目录
            var _suffix = "/" + root._tsStagingName
            if (destDir.slice(-_suffix.length) === _suffix) {
                var _placeErr = Logic._tsPlaceStagedContent(st, destDir)
                if (_placeErr.length > 0) {
                    testSourceDownloadDialog._status = "error"
                    testSourceDownloadDialog._statusText = _placeErr
                    return
                }
            }
            // 组别门：内容根下含 g1/g2 等组别时，先弹窗让用户选组再继续
            if (Logic._tsGateGroup(st, st.extractTarget)) return
            var err = Logic._tsImportAndStart(st, st.extractTarget)
            if (err.length > 0) {
                testSourceDownloadDialog._status = "error"
                testSourceDownloadDialog._statusText = err
                return
            }
            // 记录本次产物（配置指纹 + zip 路径 + 解压目标），供下次「跳过下载」判重
            Logic._tsSaveLastAuto(st)
            // 成功：静默关闭下载弹窗（直接进入打分界面）；
            // 弹窗只保留给下载/解压/导入过程和失败场景。
            testSourceDownloadDialog.close()
        }
    }

    // ─── 测试源组别选择对话框 ─────────────────────────────────────────
    // 测试源内容根下检测到多个组别（g1/g2…）时，接受后弹出让用户选择要导入的一组，
    // 选定后按该组继续原流程；取消则中止本次自动化。
    TestSourceGroupDialog {
        id: testSourceGroupDialog
        root: root
    }

    // ─── 测试源重复下载确认对话框 ─────────────────────────────────────
    // 同一份 testSource 配置且 zip/解压产物都在时弹出：
    //   [直接开始] 跳过下载/解压，直接绑定 + 导入 + 进入打分；
    //   [重新下载] 强制走完整流水线（服务端内容更新时用）；
    //   [取消]     什么都不做。
    // 打开后启动 5 秒倒计时：期间点「重新下载」/「取消」中断；
    // 倒计时归零自动走「直接开始」（不打断用户的连续工作流）。
    TestSourceRedownloadDialog {
        id: testSourceRedownloadDialog
        root: root
        testSourceDownloadDialog: testSourceDownloadDialog
        testSourceGroupDialog: testSourceGroupDialog
        multiGroupDialog: multiGroupDialog
        updateToast: updateToast
    }

    // 用户点击通知卡片后，应用所有待更新的远程配置
    // 应用单条远程配置，并自动切换到对应评分模式
    // 【关键】用户点应用时【现拉一次】远程最新数据，用最新 obj 而不是差异检测阶段缓存的 item.obj
    // 保证"远程是啥，本地就是啥"
    // onDone：应用流程结束（成功/失败/兜底）后的回调，用于复位按钮的"应用中"状态


    // 启动后立即触发第一次差异检测。
    // 【无感启动优化】interval=0 表示"下一 event loop tick 立即触发"，比原来 500ms 快很多：
    //   - QML 就绪瞬间 → 立刻发起 /api/active-config + /api/configs/* 两轮 HTTP 请求；
    //   - 用户从"看到主窗口"到"选完文件夹点开始对比"通常要几秒，
    //     这几秒里远程配置往返早已完成，_dimsByMode 也已回填；
    //   - 于是"打开对比 → 星星立即渲染"，不会再有"过一会儿才弹出星星"的钝感。
    // 之所以敢去掉 500ms 缓冲：本地指纹用 EngineBridge 异步读文件（自己会等就绪），
    // Rating 模块的属性是 QQmlEngine 注册时就已经就绪的单例属性，不需要额外等待。
    // _checkRemoteConfigUpdate 内部对 Logic._dimApiUrl() 为空也做了 return 守护，
    // 即便极端时序下 Rating.uploadServerUrl 尚未就绪，也只是这一次跳过，
    // 后续 5s 的 configPollTimer 会自然把它补回来，不会破坏功能。
    // 【启动不再主动拉取远程配置】
    // 新模型：内置默认配置（Resources/default_configs/）跟随软件、永远在；
    // 远程配置只在用户手动点 🔔 检测、并在通知卡片上点"接受"时才临时覆盖本地。
    // 因此启动时这里只加载本地持久化指纹（供手动检测时做差异对比），不发起网络请求。
    Timer {
        id: configInitCheckTimer
        interval: 0
        repeat: false
        running: true
        onTriggered: {
            Logic._loadFingerprintFromFile()
        }
    }

    // 【后台轮询已停用】与"启动不主动拉取"同一策略：远程配置不再自动弹卡片打扰，
    // 完全由用户手动点 🔔 触发 _checkRemoteConfigUpdate。保留定时器定义便于以后需要时打开。
    Timer {
        id: configPollTimer
        interval: 5 * 1000
        repeat: true
        running: false
        onTriggered: Logic._checkRemoteConfigUpdate()
    }

    // ── 维度配置网络加载 ──────────────────────────────────────────────────

    // 推导本地 Resources 目录路径（与 Component.onCompleted 逻辑一致）

    // 持久化指纹到本地文件，重启后仍能检测绑定切换

    // 从本地文件加载指纹（启动时调用，callback 在加载完成后触发）
    //
    // 【钝感优化 · 方案A】
    //   实测日志显示：启动时用 XMLHttpRequest 读本地 file:// 的
    //   config_fingerprint.json，从触发到 readyState===DONE 之间会耗时
    //   ~5 秒（疑似 Qt 网络栈对本地 file scheme 的某种超时/调度），
    //   直接把首拉后置了 5 秒，导致星星要 5s 之后才弹出。
    //
    //   优化：优先用 FsUtils 暴露给 QML 的 Fs.readTextFile 做「同步」读取
    //   （底层就是 QFile.readAll，几十 KB 的 JSON 是毫秒级）。
    //   同步成功 → 立即 callback，让 _checkRemoteConfigUpdate 紧接着起飞；
    //   同步失败（Fs 未注册 / 抛异常等极端场景）→ 保底回退原异步 XHR 路径，
    //   行为与老代码完全等价，不影响任何现有功能。

    // 从任意 URL（file:// 或 https://）加载维度配置并热重载，无需重启
    // callback(ok: bool) 在请求完成后调用（成功或失败均调用，ok 表示是否成功更新了维度）
    // 【重要】增加 forMode 参数（可选）：
    //   - 若传入且 _dimsByMode[forMode] 已有缓存，直接使用缓存，跳过网络请求（避免服务端返回反覆盖本地已应用的配置）
    //   - 若传入且拿到远程数据，会校验 forMode === Rating.currentMode，否则不动 UI

    // 从 Rating.uploadServerUrl 推导维度 API 地址（去掉路径，拼上 /api/dimensions）

    // ── 当前模式绑定的评分配置名 ──────────────────────────────
    // 与 MultiGroupDialog 中的 _boundConfigName 实现一致：
    //   优先从 _localConfigFingerprint["__bindings__"] 反查（JSON: mode -> configName）
    //   兜底：遍历指纹 key（格式 "mode:configName"）取最后一个匹配。
    // 用途：底部工具栏"评分规则"按钮据此判断当前 mode 是否有可查规则，并构造跳转 URL。

    // ── 构造后端规则页面 URL：origin + /#tasks/ + encodeURIComponent(configName) ──
    // 与 MultiGroupDialog._rulesPageUrl 一致；无绑定配置或服务器地址为空时返回 ""。

    // 切换到多维模式或维度配置变化时，重新初始化 cellRatings
    // 有维度配置（不限于 multi_dim）时初始化为对象数组；无维度时恢复为数字数组
    // quality_slide 模式下：reviewDimensions[0] 给左右对比，reviewDimensions[1] 给滑动对比
    // cellRatings 只使用第一个维度，避免滑动对比维度混入普通打分界面
    onIsMultiDimModeChanged: {
        // 切换 mode 时：重建 cellRatings 结构 + 立即从 CSV 回填当前维度评分。
        // 不能只清零（_rebuildCellRatingsForDims），否则切模式后需要再手动翻组 / 重开
        // 文件夹才能看到历史评分。
        Logic._rebuildCellRatingsFromCsv("isMultiDimModeChanged")
    }
    onReviewDimensionsChanged: {
        // 维度配置更新时（启动装载 / 远程配置应用 / 模式切换后异步加载维度）：
        //   直接调 _rebuildCellRatingsFromCsv 用当前 reviewDimensions 从 CSV 回填。
        //   【重要】曾经这里调的是 _rebuildCellRatingsForDims，它只会把 cellRatings
        //   全部清零，不读 CSV。结果是：用户打开文件夹后，只要 reviewDimensions 又
        //   被赋值一次（例如"无更新"轮询里的静默同步），历史评分就会被清零，
        //   造成"重启后星星全空、跳过再切回来才修好"的体感 bug。
        var _wn = (reviewDimensions && typeof reviewDimensions.length === "number") ? reviewDimensions.length : -1
        var _wstk = ""
        try { _wstk = (new Error()).stack || "" } catch(e) { _wstk = "nostack" }
        console.log("[DiagDims][WATCH] reviewDimensions 变化 -> len=", _wn, " stack=", _wstk)
        Logic._rebuildCellRatingsFromCsv("reviewDimensionsChanged")
    }
    //   · 实时写入 ratings_quality_slide_slide.csv（与普通打分文件完全隔离）
    //   · 与普通 quality 评分（cellRatings）解耦，互不覆盖
    //   · 切到下一组后必须清空（_resetSlideRatings），下一组重新进入再评
    readonly property bool isQualitySlideMode:
        (typeof Rating !== "undefined") && Rating.currentMode === "quality_slide"
    // quality_slide 模式下，第二个维度（reviewDimensions[1]）专用于滑动对比评分
    // 其他模式或维度不足 2 个时为 null，兜底使用 2 星制
    readonly property var slideDimension:
        (isQualitySlideMode && reviewDimensions && reviewDimensions.length >= 2)
        ? reviewDimensions[1] : null
    readonly property int  slideMaxStars:
        (slideDimension && slideDimension.levels && slideDimension.levels.length > 0)
        ? slideDimension.levels.length : 2
    readonly property string slideDimLabel:
        (slideDimension && slideDimension.name) ? slideDimension.name : ""
    property bool slideEnteredOnce: false   // 本组中是否进入过滑动对比
    property int  slideRatingL: 0           // 滑动模式左侧评分（0=未打，1..slideMaxStars）
    property int  slideRatingR: 0           // 滑动模式右侧评分（0=未打，1..slideMaxStars）
    // 切换到新一组后，从 CSV 恢复该组已有的滑动评分（避免循环切组时评分被清零）

    // -1 表示未选中——默认就是 -1，避免一打开应用就有一路被高亮，造成视觉干扰。
    // 设计动机：Engine.activeIndex 是底层渲染状态（Single 模式靠它选画面、数字键
    // toggle 也依赖它），不能轻易置 -1，否则会破坏既有逻辑。所以这里另起一个
    // QML 端属性，专门表达「用户主动选中了哪一路」：
    //   - 鼠标点击 cell  → 同时设置 selectedIdx 和 Engine.activeIndex（保留原行为）
    //   - 鼠标点击空白    → 仅清 selectedIdx（不动 Engine.activeIndex）
    //   - 数字键 1..9     → 二者同步
    //   - [ / ]            → 仅在 selectedIdx ≥ 0 时切换；为 -1 时按下 ] 进入 0
    //   - Shift+数字 评分 → 必须 selectedIdx ≥ 0 才生效（fileCount==1 时自动用 0）
    property int selectedIdx: -1

    // ─── 参考图侧边栏（左侧 Drawer 风格的常驻栏）─────────────────────
    // 设计目的：AI 生成视频常以同一张参考图为基准，或一组参考图按"对比组"切换。
    // 两种绑定模式（由 ReferenceStore 维护）：
    //   · image  ：一张固定图，整组对比始终显示这张；
    //   · folder ：一个图片文件夹，按"当前视频在其文件夹中的索引"取同序号图片，
    //              切到下一组（下一段视频）时自动跟着切到下一张参考图。
    // 与播放内核完全解耦：仅依赖 Engine.filePathAt / Reference.* 的 Q_INVOKABLE。
    property bool refSidebarVisible: false
    // 用户拖拽后的侧边栏宽度（仅在 refSidebarVisible 为 true 时生效）
    // 限制 [200, 600]：太窄会让图1/图2 缩成一团；太宽会挤压视频区
    property int refSidebarUserWidth: 320
    readonly property int refSidebarWidth: refSidebarVisible ? refSidebarUserWidth : 0
    // 用户拖拽后的底栏（提示词）展开高度，仅在 csvBottomBarExpanded 时生效
    // 限制 [60, 280]：低于 60 看不见文字；高于 280 视频区太矮
    property int csvBottomBarUserHeight: 88

    // 触发器：Reference.referenceChanged / 文件切换时 ++，让下面的 readonly 重算
    property int _refTick: 0
    Connections {
        target: typeof Reference !== "undefined" ? Reference : null
        function onReferenceChanged(folder)     { root._refTick++ }
        function onReferenceTextChanged(folder) { root._refTick++ }
        function onReference2Changed(folder)    { root._refTick++ }
        function onReferenceSlotChanged(folder, slot) { root._refTick++ }
    }
    Connections {
        target: Engine
        // 只在「换下一组对比」时刷新；
        // activeIndexChanged（数字键 1/2 切换聚焦）不再影响侧边栏图文。
        function onFilesChanged() { root._refTick++ }
    }

    // 取「当前对比组」的代表视频索引：
    //   设计目标：同一对比组里所有通道共享同一份"参考图 + 参考文本"，
    //   按数字键 1/2 切换聚焦、或鼠标点选某一通道时，侧边栏图文都不应变化。
    //   故这里永远返回该组的第一个有效视频索引（index 0），
    //   只有"换下一组对比"（Engine.filesChanged）才会重新计算。
    // 当前焦点视频的绝对路径（folder 模式下，参考图按它的文件夹序号同步切换）
    readonly property string refCurrentVideo: {
        _refTick;
        var i = Logic._refTargetIdx()
        if (i < 0) return ""
        return Engine.filePathAt(i) || ""
    }
    // 当前焦点视频所在文件夹（写入参考图绑定时用作 key）
    readonly property string refCurrentFolder: {
        _refTick;
        return Logic._refDirOf(root.refCurrentVideo)
    }
    // ─── 参考图：用户手动浏览偏移量 ───────────────────────────────────
    // 在 folder 模式下，◀ ▶ 按钮可临时偏离"自动同步"的索引。
    //   · 仅 folder 模式有意义；image 模式忽略。
    //   · 切到下一组对比时（filesChanged → _refTick++）自动归零，避免越过组边界。
    property int _refImgOffset: 0
    // 实际渲染用的图片 URL：
    //   · image 模式：固定图（offset 无效）；
    //   · folder 模式：按 refCurrentVideo 的同序号 + _refImgOffset 取图（C++ 端做边界裁剪）。
    readonly property url refCurrentUrl: {
        _refTick;
        if (typeof Reference === "undefined") return ""
        if (root.refCurrentVideo.length === 0) return ""
        return Reference.referenceUrlForVideoOffset(root.refCurrentVideo, root._refImgOffset)
    }
    readonly property bool refHasCurrent: String(root.refCurrentUrl).length > 0
    // "image" / "folder" / ""（未绑定）
    readonly property string refCurrentMode: {
        _refTick;
        if (typeof Reference === "undefined") return ""
        if (root.refCurrentFolder.length === 0) return ""
        return Reference.kindOf(root.refCurrentFolder)
    }
    // folder 模式下 "N / M" 的进度文本；image 模式 / 未绑定时为空
    readonly property string refProgressText: {
        _refTick;
        if (typeof Reference === "undefined") return ""
        if (root.refCurrentVideo.length === 0) return ""
        return Reference.referenceProgressForVideoOffset(root.refCurrentVideo, root._refImgOffset)
    }
    // folder 模式下参考图总数；image / 未绑定时为 0
    readonly property int refImageCount: {
        _refTick;
        if (typeof Reference === "undefined") return 0
        if (root.refCurrentVideo.length === 0) return 0
        return Reference.referenceImageCountForVideo(root.refCurrentVideo)
    }
    // ◀ ▶ / Lightbox 「可翻页」语义：
    //   folder 模式：能在同一文件夹里翻图；
    //   grouped 模式：能在「长队列」里跨组递归翻图（主要需求）。
    //   image / 未绑定：不可翻。
    readonly property bool refCanNav: (root.refCurrentMode === "folder"
                                       || root.refCurrentMode === "grouped")
    // 当前在参考图文件夹里的真实索引（0-based），用于 ◀ ▶ 按钮可用性判断
    readonly property int refCurrentImageIndex: {
        var t = root.refProgressText
        if (!t || t.length === 0) return -1
        var slash = t.indexOf("/")
        if (slash < 0) return -1
        var n = parseInt(t.substring(0, slash).trim(), 10)
        return isNaN(n) ? -1 : (n - 1)
    }
    // 切组时归零偏移
    Connections {
        target: Engine
        function onFilesChanged() {
            root._refImgOffset = 0
            root._refTextOffset = 0
            root._refImgOffset2 = 0
            // N 槽位版：全部槽位偏移归零；窗口数回落到已绑定槽位数
            for (var s = 0; s < root._refSlotOffsets.length; ++s)
                root._refSlotOffsets[s] = 0
            root._refSlotUiCount = 1
        }
    }

    // ─── 参考图：N 槽位状态（v4）───────────────────────────────────
    // 每槽位独立的手动浏览偏移（index = slot-1）；切组归零。
    // _refSlotUiCount：侧栏当前展开的窗口数（用户点「＋」增加；切组回落）。
    // 侧栏实际窗口数 = max(已绑定槽位数, _refSlotUiCount)，见 RefSidebar。
    property var _refSlotOffsets: [0, 0, 0, 0, 0, 0, 0, 0, 0]
    property int _refSlotUiCount: 1

    function _refSlotOffset(slot) {
        var i = slot - 1
        if (i < 0 || i >= _refSlotOffsets.length) return 0
        return _refSlotOffsets[i]
    }
    // ◀▶ / Lightbox 翻图：推进某槽位偏移
    function _refBumpSlotOffset(slot, delta) {
        var i = slot - 1
        if (i < 0 || i >= _refSlotOffsets.length) return
        _refSlotOffsets[i] += delta
        _refSlotOffsetsChanged()
    }
    // 「＋ 添加参考图」：展开一个新窗口（新槽位）
    function _refAddSlotWindow() {
        var target = Math.min(Reference.maxSlots(),
                              Math.max(_refBoundSlotCount(), _refSlotUiCount) + 1)
        _refSlotUiCount = target
    }
    // 当前文件夹已绑定的槽位数（0 起算用 slotCountOf）
    function _refBoundSlotCount() {
        if (!refCurrentFolder || refCurrentFolder.length === 0) return 0
        return Reference.slotCountOf(refCurrentFolder)
    }
    // 每槽位状态汇总（供 RefLightbox slotStateProvider）
    function _refSlotState(slot) {
        var u = ""
        var has = false
        var cnt = 0
        var idx = -1
        var canNav = false
        if (refCurrentVideo && refCurrentVideo.length > 0) {
            u = Reference.referenceUrlForVideoOffsetAt(refCurrentVideo, _refSlotOffset(slot), slot)
            has = String(u).length > 0
            cnt = Reference.referenceImageCountForVideoAt(refCurrentVideo, slot)
            var mode = ""
            if (refCurrentFolder && refCurrentFolder.length > 0)
                mode = Reference.kindOfAt(refCurrentFolder, slot)
            canNav = (mode === "folder" || mode === "grouped")
        }
        if (has) {
            // 从进度文本反解当前索引（"N / M"）
            var t = Reference.referenceProgressForVideoOffsetAt(refCurrentVideo, _refSlotOffset(slot), slot)
            if (t && t.length > 0) {
                var slash = t.indexOf("/")
                if (slash > 0) {
                    var n = parseInt(t.substring(0, slash).trim(), 10)
                    if (!isNaN(n)) idx = n - 1
                }
            }
        }
        return { url: u, has: has, count: cnt, index: idx, canNav: canNav, offset: _refSlotOffset(slot) }
    }

    // ─── 参考图（槽位 2）─────────────────────────────────────────────
    // 与槽位 1 完全镜像，作为下半区的独立参考图。
    // 持久化由 Reference.kindOf2 / setReference*2 / clearReference2 提供。
    property int _refImgOffset2: 0
    readonly property url refCurrentUrl2: {
        _refTick;
        if (typeof Reference === "undefined") return ""
        if (root.refCurrentVideo.length === 0) return ""
        return Reference.referenceUrlForVideoOffset2(root.refCurrentVideo, root._refImgOffset2)
    }
    readonly property bool refHasCurrent2: String(root.refCurrentUrl2).length > 0
    readonly property string refCurrentMode2: {
        _refTick;
        if (typeof Reference === "undefined") return ""
        if (root.refCurrentFolder.length === 0) return ""
        return Reference.kindOf2(root.refCurrentFolder)
    }
    readonly property string refProgressText2: {
        _refTick;
        if (typeof Reference === "undefined") return ""
        if (root.refCurrentVideo.length === 0) return ""
        return Reference.referenceProgressForVideoOffset2(root.refCurrentVideo, root._refImgOffset2)
    }
    readonly property int refImageCount2: {
        _refTick;
        if (typeof Reference === "undefined") return 0
        if (root.refCurrentVideo.length === 0) return 0
        return Reference.referenceImageCountForVideo2(root.refCurrentVideo)
    }
    // 跳 nav 语义（槽位 2）
    readonly property bool refCanNav2: (root.refCurrentMode2 === "folder"
                                        || root.refCurrentMode2 === "grouped")
    readonly property int refCurrentImageIndex2: {
        var t = root.refProgressText2
        if (!t || t.length === 0) return -1
        var slash = t.indexOf("/")
        if (slash < 0) return -1
        var n = parseInt(t.substring(0, slash).trim(), 10)
        return isNaN(n) ? -1 : (n - 1)
    }

    // ─── 参考文本（CSV）─────────────────────────────────────────────
    // 与参考图同样按"当前视频在其文件夹中的索引"取 csv 第 N 行。
    //   refTextData : { image, zh, en, raw, row, total }
    //   refTextLang : "zh" / "en"，UI 偏好（持久化在 Settings 里，session 内共享）
    property string refTextLang: "zh"
    property int refTextFontSize: 16   // CSV 提示词显示字号，A-/A+ 按钮调节，不随切组重置

    // ─── 视频显示比例 / 固定尺寸锁定（手机屏预览，类浏览器调试器）──────────
    // 三种状态（优先级：fixed > ratio > 关闭）：
    //   1) phoneFixedWidth>0 && phoneFixedHeight>0  → 固定像素尺寸模式：
    //      cell 内视频显示区按 (W,H) 像素显示；若 cell 装不下则等比缩放至 cell 内。
    //   2) phoneAspectRatio>0                       → 仅锁定宽高比模式（旧行为）。
    //   3) 全部 = 0                                 → 关闭，视频按原宽高比铺满 cell。
    //
    // 仅 session 内生效，切换对比组不重置（与字号一致）。
    //
    // 常用尺寸预设见 phonePresetModel（点击预设会同时写入 W/H 与 ratio）。
    property real phoneAspectRatio: 0
    property int  phoneFixedWidth: 0    // 0=未启用固定尺寸
    property int  phoneFixedHeight: 0   // 0=未启用固定尺寸

    // ─── 画面靠拢（多路竖屏对比时压缩画面之间的黑边）─────────────────────
    // 黑边来源：宫格列等宽，竖屏画面在宽 cell 里居中（videoBox contain 适配），
    // 于是相邻两路的画面各自居中、中间出现双倍黑边，肉眼上"离得很远"。
    // 靠拢只平移 videoBox（HUD 全部锚定它，会一起移动），不改 cell/Grid 列宽、
    // 不改 spacing、不改画面自身尺寸与宽高比，因此与手机比例锁定、评分、拖拽
    // 重排、选中框、滑动对比等既有逻辑完全正交。
    //   0    = 关闭（默认，行为与改造前 100% 一致，videoBox 仍 centerIn）
    //   0~1  = 靠拢强度：1 表示画面贴到组内分隔线（相邻两路画面仅剩 grid.spacing）
    // 语义是「按本 cell 在网格中的列位置，向整个网格的水平中心偏移」，
    // 所有通道联动，单路 / 单行 1×N 同样适用。session 内生效，切组不重置。
    property real gatherStrength: 0
    // ─── 导出对比视频配置 ────────────────────────────────────────────────
    // 导出完全按当前播放窗口状态自适应，不再让用户选高保真 / 完整还原：
    //   · 全为静态图片通道 → 按当前网格拼成图片（拼图导出），不走视频编码；
    //   · 处于滑动对比（2 路）→ 导出滑动视频；
    //   · 参考图侧栏未折叠且有可用参考图 → 整个播放窗口（含参考图）；
    //   · 其余 → 普通并排画面。
    property real   compareSlideSpeed: 5.0       // 滑动单程耗时（秒）

    readonly property bool _compareExportSlide: compareSliderActive && Engine.fileCount === 2
    readonly property bool _compareExportWithRefs: !_compareExportSlide
                                                   && root.refSidebarVisible
                                                   && _currentRefImages().length > 0
    readonly property bool _compareAllImages: {
        if (Engine.fileCount <= 0) return false
        for (var i = 0; i < Engine.fileCount; ++i) {
            var p = String(Engine.filePathAt(i) || "")
            if (!p || !Fs.isImageFile(p)) return false
        }
        return true
    }
    readonly property string _compareExportWindowDesc: {
        if (Engine.fileCount <= 0) return "请先加载对比视频或图片"
        if (_compareAllImages) return "当前窗口：" + Engine.fileCount + " 张图片 → 导出拼图"
        if (_compareExportSlide) return "当前窗口：滑动对比（2 路）→ 导出滑动视频"
        if (_compareExportWithRefs) return "当前窗口：参考图侧栏展开 → 导出整个播放窗口（含参考图）"
        return "当前窗口：普通并排 → 导出并排画面（不含参考图）"
    }

    property bool composeExportPanelVisible: false
    property bool compareExportPanelVisible: false
    function openComposeExportPanel() {
        // macOS 原生 NSMenu 关闭过程中同步改 UI（切 tab / 弹面板）容易被
        // 菜单 tracking session 吞掉，延后到下一个事件循环再执行最稳。
        Qt.callLater(function() {
            root.currentTab = "image"
            compareExportPanelVisible = false
            composeExportPanelVisible = true
        })
    }
    function openCompareExportPanel() {
        Qt.callLater(function() {
            root.currentTab = "play"
            composeExportPanelVisible = false
            compareExportPanel.slideSpeed = compareSlideSpeed
            compareExportPanelVisible = true
        })
    }

    // 收集当前侧栏里实际显示的参考图本地路径（按槽位 1..N 顺序）。
    // 与「含参考图」导出档配套：这些静帧会被拼成输出画面左侧的一列。
    function _currentRefImages() {
        var out = []
        if (!root.refSidebarVisible || !root.refCurrentVideo) return out
        var maxSlots = Reference.maxSlots()
        for (var slot = 1; slot <= maxSlots; ++slot) {
            var u = Reference.referenceUrlForVideoOffsetAt(
                        root.refCurrentVideo, root._refSlotOffset(slot), slot)
            var s = String(u)
            if (s.length === 0) continue
            out.push(decodeURIComponent(s.replace(/^file:\/\//, "")))
        }
        return out
    }

    // 是否有可用的参考图（供菜单项 enabled 判断）
    readonly property bool hasRefImages: _currentRefImages().length > 0

    // 由菜单调用：按当前网格拼好路径与行列，落到 CompareExport。
    // mode 可选：传入某一档时按该档导出并把它记为默认；不传则用当前默认档。
    // 之所以允许「点方式项直接导出」：macOS 走系统 NSMenu，点任意项后菜单
    // 由导出面板调用：参数（方式 / 滑动速度）从面板属性读取，配好后一次性执行。
    // 面板会保留，方便改参数再导；菜单里不再摊任何导出子菜单。
    function doCompareExport() {
        if (CompareExport.exporting || !CompareExport.ffmpegAvailable()) return
        var paths = []
        for (var i = 0; i < Engine.fileCount; ++i) {
            var p = Engine.filePathAt(i)
            if (p && p.length > 0) paths.push(p)
        }
        var cols = 1
        switch (Engine.layoutMode) {
        case 1: cols = paths.length; break       // SideBySide 1×N
        case 2: cols = 2; break                 // 2x2
        case 3: cols = 3; break                 // 2x3 / 3x3
        case 4: cols = 3; break
        default: cols = 1; break                // Single
        }
        var rows = Math.max(1, Math.ceil(paths.length / Math.max(1, cols)))
        var speed = compareExportPanel ? compareExportPanel.slideSpeed : compareSlideSpeed
        var quality = compareExportPanel ? compareExportPanel.exportMode : "hq"
        // 窗口是什么样就导出什么样：内部直接判断图片/滑动/参考图折叠状态
        var slide = _compareExportSlide
        var refs = _compareExportWithRefs ? _currentRefImages() : []
        var allImages = _compareAllImages
        var lossless = (quality === "lossless") && !slide && refs.length === 0 && !allImages
        compareSlideSpeed = speed
        if (allImages) {
            // 全为图片通道：直接拼成一张图片（保持各图原始比例，边界紧贴，不编码视频）
            Qt.callLater(function() {
                var imgs = []
                for (var k = 0; k < paths.length; ++k) {
                    var q = ImageBridge.thumbnail(paths[k], 8192)
                    if (q) imgs.push(q)
                }
                var result = ImageCompose.compose(imgs, rows, cols, 0, "#0a0a0e", 0, true)
                var out = ImageCompose.exportToDownloads(result, "png")
                if (out.length > 0) {
                    CompareExport.notifyExternalFinished(true, out)
                } else {
                    CompareExport.notifyExternalFinished(false, "图片拼图导出失败")
                }
            })
            return
        }
        CompareExport.startExport(paths, rows, cols, Engine.duration,
                                  lossless, slide, speed, refs)
    }
    // 显示器校准系数：所有手机模式下的渲染尺寸 = phoneFixedWidth × phoneDisplayScale。
    //   预设值（如 iPhone 17 Pro Max = 440×956）保留 CSS px 标准口径，不被污染；
    //   每台显示器的物理 PPI 不同（macOS Retina 不同型号有差异），用一次校准把蓝框
    //   屏显大小拉到接近真机即可。
    //   合法范围 0.1 ~ 5.0（外接低 PPI 显示器可能需要明显大于 1.0）；<=0 视为无效，回退到 1.0。
    //
    // 自动跟随 macOS 系统设置 → 显示器 → 缩放档位（更大字体 / … / 默认 / … / 更多空间）：
    //   不同档位下 Screen.width（逻辑 px）会变，用查表得到对应校准系数。
    //   表内未命中则取最近邻；用户一旦在校准框手动输入，关闭自动跟随。
    property real phoneDisplayScale: 1.0
    property bool phoneScaleAutoTrack: true
    // 校准预设：按显示器名归类，每张表条目为 [逻辑宽 px, 校准系数]。
    //   不同显示器物理 PPI 不同，仅靠 logicalWidth 不足以唯一确定校准值
    //   （例如内建屏 1728 与某些外接屏的逻辑宽度可能重叠）。因此用 Screen.name 选表。
    //
    //   内建（16" MBP, 内建视网膜显示器）实测 5 档：
    //     1168=更大字体 / 1312 / 1496 / 1728=默认 / 2056=更多空间
    //   外接（PHL 278B1, 27" 4K）实测 5 档：
    //     1920=更大字体 / 2560 / 3008 / 3360=默认 / 3840=更多空间
    //
    //   未匹配到的显示器走 _phoneScalePresetsDefault（同内建表，按最近邻取值）。
    readonly property var _phoneScalePresetsByScreen: ({
        "内建视网膜显示器": [
            [1168, 0.60],
            [1312, 0.68],
            [1496, 0.77],
            [1728, 0.88],
            [2056, 1.06]
        ],
        "PHL 278B1": [
            [1920, 0.57],
            [2560, 0.76],
            [3008, 0.90],
            [3360, 1.00],
            [3840, 1.14]
        ]
    })
    // 默认表：未在 _phoneScalePresetsByScreen 命中的显示器走这里，按 Screen.width
    // 最近邻取值。
    //   · 这 5 项来自 macOS 内建视网膜显示器实测，是历史校准值，**不要改**。
    //   · Windows 的实测点不放这里 —— Windows 上 Qt 的 Screen.width 是
    //     "物理像素 / dpr"，同一台显示器切换缩放档位会让逻辑宽落到完全不同
    //     的数值（如 2560×1440 物理屏：100%→2560，125%→2048，150%→1707），
    //     单纯按 Screen.width 一维近邻无法区分"低分高缩放"和"高分低缩放"
    //     的两种状态。Windows 实测点见下方 _phoneScalePresetsWindows，按
    //     (物理宽, dpr) 二元组精确匹配。
    readonly property var _phoneScalePresetsDefault: [
        [1168, 0.60],
        [1312, 0.68],
        [1496, 0.77],
        [1728, 0.88],
        [2056, 1.06]
    ]
    // ─── Windows 实测校准表（按物理屏列基准）───────────────────────────
    // 关键观察（用户实测得出）：同一台物理显示器，切换系统缩放档位时
    //   scale(dpr=x) = baseScale × baseDpr / x
    // 严格成立。物理意义：物理屏宽是常量，物理像素也是常量，逻辑宽 =
    // 物理像素宽 / dpr 反比于 dpr，要让"蓝框 ~77.7mm"恒定，scale 必然反
    // 比于 dpr。
    //
    // 因此 Windows 表只需要每台物理屏一行"基准记录"（统一归一到 dpr=1.0
    // 即 100% 档位下的系数），任意其它缩放档位都用上面公式反推。这避免
    // 了用户给的 (分辨率, 推荐缩放%) 散点实际上是同一物理屏的不同采样、
    // 但 200% / 125% 等档位没采样到时表查不到、再退化到不可靠的 Qt
    // physicalDotsPerInch 公式的链路（实测 3840×2160@200% 会错算成 0.28，
    // 正确值 0.57，差了一个 dpr=2 因子）。
    //
    // 字段：[物理宽, 基准dpr=1.0, 基准scale@100%档]
    // 物理宽匹配容差 ±8 px（OEM EDID 四舍五入）。
    readonly property var _phoneScalePresetsWindows: [
        // [物理宽, 基准dpr, 基准scale@100%, 备注]
        [1920, 1.00, 0.57],   // 1920×1080 物理屏（@100%=0.57，@150%=0.38，@200%=0.285）
        [2560, 1.00, 0.76],   // 2560×1440 物理屏（@100%=0.76）
        [3008, 1.00, 0.90],   // 3008×1692 物理屏（@100%=0.90）
        [3360, 1.00, 1.00],   // 3360×1890 物理屏（@100%=1.00）
        [3840, 1.00, 1.14],   // 3840×2160 物理屏（@100%=1.14，@150%=0.76，@200%=0.57）
        [3200, 1.00, 0.945],  // 3200×1800 物理屏（@150%=0.63 → 归一 ×1.5 = 0.945）
        [3072, 1.00, 0.90],   // 3072×1728 物理屏（@125%=0.72 → 归一 ×1.25 = 0.90）
        [2048, 1.00, 0.80],   // 2048×1536 物理屏（@125%=0.64 → 归一 ×1.25 = 0.80）
        [3120, 1.00, 1.80]    // 3120×2080 物理屏（@200%=0.90 → 归一 ×2.0 = 1.80）
    ]
    // 公式自适应目标：让"手机蓝框"在屏幕上的物理宽度恒为 ~77.7mm（iPhone 17 Pro Max
    // 实测物理宽 77.6mm，与已校准的内建/PHL 5 档预设完全吻合，误差 < 0.5mm）。
    //
    //   phoneDisplayScale = TARGET_MM / (phoneFixedWidth × mmPerLogicalPx)
    //
    // 其中 mmPerLogicalPx 由 QML Screen 的 pixelDensity（物理像素/mm）和 devicePixelRatio
    // 反推：mmPerLogicalPx = devicePixelRatio / pixelDensity。
    // 该公式与显示器型号无关——任何 macOS / Windows 显示器、任何缩放档位都成立。
    readonly property real _phoneTargetPhysicalMm: 77.7
    // Windows 单维查表 + dpr 反比反推：
    //   1) 按物理宽（±8 容差）匹配到一行基准记录 [物理宽, baseDpr, baseScale]；
    //   2) 当前档位系数 = baseScale × baseDpr / curDpr。
    // 这覆盖任何缩放档位（100/125/150/175/200/250%…），不再依赖逐档采样。
    // 命中返回反推后的系数；未命中（陌生物理屏）返回 -1，让上层走公式 →
    // 默认表兜底。
    // 手动微调系数（被尺寸弹窗里 ▲/▼ 步进按钮调用）。
    //   · delta 通常是 ±0.01；
    //   · 用 Math.round(v*100)/100 抹掉浮点抖动（0.77+0.01=0.7800000000000001）；
    //   · 严格夹紧到 [0.1, 5.0] —— 与 phoneScaleInput 的 DoubleValidator 一致；
    //   · 自动关闭 phoneScaleAutoTrack，防止下次屏幕参数变化把刚校准的值覆盖。
    Connections {
        target: Screen
        function onWidthChanged()  { Logic._applyAutoPhoneScale() }
        function onHeightChanged() { Logic._applyAutoPhoneScale() }
        function onNameChanged()   { Logic._applyAutoPhoneScale() }
        function onPixelDensityChanged() { Logic._applyAutoPhoneScale() }
        function onDevicePixelRatioChanged() { Logic._applyAutoPhoneScale() }
    }
    // ─── 外接显示器切换缩放档位的兜底刷新 ────────────────────────────────
    //   背景：在 macOS 上切换"系统设置 → 显示器 → 缩放档位"时：
    //     · 内建屏：Screen.* 一系列 changed 信号正常发 → 上面 Connections
    //       触发 _applyAutoPhoneScale → 自适应 OK；
    //     · 外接屏（如 PHL 278B1）：Qt 在 macOS 上长期存在"QScreen 不发
    //       physicalDotsPerInchChanged / geometryChanged"丢信号问题，
    //       QML 端 Screen.* 的 changed 信号也不会触发 → _applyAutoPhoneScale
    //       不会被调用 → 蓝框尺寸"卡"在切档位前的旧值。
    //
    //   主修复路径（事件驱动）：C++ 端 ScreenProbe 通过订阅 macOS 系统级
    //     NSApplicationDidChangeScreenParametersNotification
    //   通知，转发为 Qt 信号 screenParamsChanged() —— 用户只要在系统设置里
    //   切了任何一台显示器的档位/分辨率/接拔显示器，QML 这里都能立刻收到。
    //   ScreenProbe.currentForWindow() 内部直接走 NSScreen 原生 API，与 Qt
    //   QScreen 缓存路径独立，能正确反映最新值。
    //
    //   兜底 1：窗口本身的 screenChanged / 尺寸变化（跨屏 / 拖动 / 档位变化
    //          导致窗口逻辑尺寸变化时也会触发）。
    //   兜底 2：低频轮询（2s）—— 极端情况下（系统通知未发或窗口未激活）的
    //          最后一道保险。开销可忽略。
    Connections {
        target: ScreenProbe
        function onScreenParamsChanged() {
            // 通知抵达时 NSScreen 数值已是最新；callLater 让本帧渲染先完成
            // 再重算（避免与 Qt 内部正在进行的 screen 更新交叉）。
            Qt.callLater(Logic._applyAutoPhoneScale)
        }
    }

    onScreenChanged: {
        Logic._applyAutoPhoneScale()
        Qt.callLater(Logic._applyAutoPhoneScale)
    }
    onWidthChanged: {
        if (root.phoneScaleAutoTrack) Qt.callLater(Logic._applyAutoPhoneScale)
    }
    onHeightChanged: {
        if (root.phoneScaleAutoTrack) Qt.callLater(Logic._applyAutoPhoneScale)
    }

    // 轮询兜底：直接对比 ScreenProbe 实时快照，发现任一关键字段变化就强制
    // 重算。注意"上次快照"也存 ScreenProbe 给的值（不是 QML Screen.*），
    // 这样即使 QML Screen 缓存永不更新，比较也能准确发现差异。
    property real    _lastScreenW:    -1
    property real    _lastScreenH:    -1
    property real    _lastScreenPd:   -1
    property real    _lastScreenDpr:  -1
    property string  _lastScreenName: ""
    Timer {
        id: _screenPollTimer
        interval: 2000
        running: true
        repeat: true
        onTriggered: {
            var w, h, pd, dpr, nm
            var got = false
            if (typeof ScreenProbe !== "undefined") {
                var st = ScreenProbe.currentForWindow(root)
                if (st && st.width > 0) {
                    w   = st.width
                    h   = st.height
                    pd  = st.pixelDensity
                    dpr = st.devicePixelRatio
                    nm  = st.name
                    got = true
                }
            }
            if (!got) {
                w   = Screen.width
                h   = Screen.height
                pd  = Screen.pixelDensity
                dpr = Screen.devicePixelRatio
                nm  = Screen.name
            }
            if (w   !== root._lastScreenW   ||
                h   !== root._lastScreenH   ||
                pd  !== root._lastScreenPd  ||
                dpr !== root._lastScreenDpr ||
                nm  !== root._lastScreenName) {
                root._lastScreenW    = w
                root._lastScreenH    = h
                root._lastScreenPd   = pd
                root._lastScreenDpr  = dpr
                root._lastScreenName = nm
                Logic._applyAutoPhoneScale()
            }
        }
    }

    // 切换手机尺寸预设（440×956 / 402×874 …）时，若仍在自动跟随，重算系数
    onPhoneFixedWidthChanged: Logic._applyAutoPhoneScale()
    readonly property bool phoneFixedActive: phoneFixedWidth > 0 && phoneFixedHeight > 0
    readonly property string phoneAspectLabel: {
        if (root.phoneFixedActive) {
            return root.phoneFixedWidth + "×" + root.phoneFixedHeight
        }
        var r = root.phoneAspectRatio
        if (r <= 0) return "原始"
        if (Math.abs(r - 9/19.5) < 0.001) return "9:19.5"
        if (Math.abs(r - 9/16)   < 0.001) return "9:16"
        if (Math.abs(r - 3/4)    < 0.001) return "3:4"
        return r.toFixed(3)
    }
    // 文本端    // 文本端"手动浏览"偏移：与参考图 _refImgOffset 一一对应。
    //   ◀ ▶ 在自动同步行的基础上 ±1（C++ 端做边界裁剪）；
    //   切换对比组（onFilesChanged）时归零，回到自动同步状态。
    property int _refTextOffset: 0
    readonly property var refTextData: {
        _refTick;
        if (typeof Reference === "undefined") return ({})
        if (root.refCurrentVideo.length === 0) return ({})
        return Reference.referenceTextForVideoOffset(root.refCurrentVideo, root._refTextOffset) || ({})
    }
    readonly property bool refTextHasCurrent: {
        var d = root.refTextData
        if (!d) return false
        var zh = d.zh || ""
        var en = d.en || ""
        return (zh.length > 0) || (en.length > 0)
    }
    readonly property string refTextKind: {
        _refTick;
        if (typeof Reference === "undefined") return ""
        if (root.refCurrentFolder.length === 0) return ""
        return Reference.textKindOf(root.refCurrentFolder)
    }
    readonly property string refTextProgress: {
        _refTick;
        if (typeof Reference === "undefined") return ""
        if (root.refCurrentVideo.length === 0) return ""
        return Reference.textProgressForVideoOffset(root.refCurrentVideo, root._refTextOffset)
    }
    // csv 模式下文本总行数（用于 ◀ ▶ 边界判断）
    readonly property int refTextRowCount: {
        _refTick;
        if (typeof Reference === "undefined") return 0
        if (root.refCurrentVideo.length === 0) return 0
        return Reference.textRowCountForVideo(root.refCurrentVideo)
    }
    // 当前展示行号（0-based）：解析 refTextProgress 里的 "N / M"，无则返回 -1
    readonly property int refTextCurrentRow: {
        var t = root.refTextProgress
        if (!t || t.length === 0) return -1
        var slash = t.indexOf("/")
        if (slash < 0) return -1
        var n = parseInt(t.substring(0, slash).trim(), 10)
        return isNaN(n) ? -1 : (n - 1)
    }
    // 当前展示的纯文本：按 refTextLang 优先，失败回退另一语言
    readonly property string refTextDisplay: {
        var d = root.refTextData
        if (!d) return ""
        var zh = d.zh || ""
        var en = d.en || ""
        if (root.refTextLang === "en") return en.length > 0 ? en : zh
        return zh.length > 0 ? zh : en
    }
    // 是否同时有中英两份（用于决定切换按钮可见）
    readonly property bool refTextHasBothLangs: {
        var d = root.refTextData
        if (!d) return false
        return (d.zh || "").length > 0 && (d.en || "").length > 0
    }

    // 评分提示 Toast（屏幕中央浮层）。HUD 由底部 Item 渲染；这里只放数据。
    //   - ratingToastText  : 主文本（星星 / 提示语）
    //   - ratingToastKind  : "score" / "clear" / "warn"，决定背景 & 边框色
    //   - ratingToastScore : 1～5（kind=="score" 时有意义），决定主色调
    property string ratingToastText: ""
    // 可选第二行（与第一行异色：第一行白、第二行用 kind 主色），空串=单行
    property string ratingToastText2: ""
    property string ratingToastKind: "score"
    property int    ratingToastScore: 0
    // durationMs：可选显示时长（默认快闪 880ms；长文案提示传入更长时长）
    // fontPx：可选字号（默认 22；两行提示建议 18）
    // text2：可选第二行（与第一行异色：第一行浅白、第二行警示橙）
    // sticky：可选，true = 不自动消失，显示「知道了」按钮手动关闭

    Connections {
        target: Engine
        function onFileCountChanged() {
            // 简单裁剪：fileCount 缩小后，保留前 N 项；扩大无需处理
            if (root.cellRatings.length > Engine.fileCount) {
                root.cellRatings = root.cellRatings.slice(0, Engine.fileCount)
            }
            // ── 播放 tab 侧栏跟随"是否启动对比"自动展开/收起 ──
            //   · 0→N（启动对比）  ：默认收起侧栏，把画面空间全部让给视频；
            //     用户随后手动打开的侧栏状态不受后续 N→N±1（关路/换路/翻组）影响。
            //   · N→0（关闭全部）  ：回到主界面空态，自动展开侧栏的快捷键速查。
            if (root.currentTab === "play") {
                if (Engine.fileCount > 0 && root._prevFileCount <= 0
                        && root.rightSidebarOpen)
                    root.rightSidebarOpen = false
                else if (Engine.fileCount <= 0 && root._prevFileCount > 0)
                    root.rightSidebarOpen = true
            }
            root._prevFileCount = Engine.fileCount
            // 重新导入（文件数发生变化）时，布局一律回到原来的方式 = 1×N 横排。
            // 布局模式是手动的临时视图选择，不跨导入记忆：否则 9 路时选的 3×3
            // 残留到新导入的 2 路，gridCols() 仍为 3，两个 cell 只占左边 2/3。
            // 放在 onFileCountChanged：翻组（数量不变）不触发，不影响同组内对比。
            if (Engine.layoutMode !== 1)
                Engine.layoutMode = 1
        }
        // 翻组 / 切宫格 / 重新打开文件后，按新文件路径重建 cellRatings —
        // 避免上一组的评分残留到下一组（同一 idx 但 path 已变）。
        // 具体回填逻辑抽到 Logic._rebuildCellRatingsFromCsv（供 _dimReloadTimer 复用）。
        function onFilesChanged() {
            // 【内置配置兜底】手动打开文件夹时，若 reviewDimensions 仍为空，
            // 直接同步读内置维度赋值，不走 _applyModeConfigToUI（其内部先清空再 60ms 后重建，
            // 会导致紧接着的 _rebuildCellRatingsFromCsv 在维度到达前就跑，hasDims=false）。
            var _curMode = (typeof Rating !== "undefined") ? Rating.currentMode : ""
            console.log("[DiagDims] onFilesChanged 入口 mode=", _curMode,
                "root.reviewDimensions=", root.reviewDimensions,
                "len=", (root.reviewDimensions ? root.reviewDimensions.length : "nil"),
                "Logic._rootIsSame=", (Logic._diagRootRef ? Logic._diagRootRef() === root : "nofn"))
            if (_curMode && _curMode !== "off"
                    && (!root.reviewDimensions || root.reviewDimensions.length === 0)) {
                var _builtinDimsRaw = Logic._dimsForMode(_curMode)
                if (_builtinDimsRaw && typeof _builtinDimsRaw.length === "number" && _builtinDimsRaw.length > 0) {
                    var _builtinDims = []
                    for (var _bi = 0; _bi < _builtinDimsRaw.length; _bi++) {
                        var _d = _builtinDimsRaw[_bi]
                        var _sc = (_d && _d.levels && typeof _d.levels.length === "number" && _d.levels.length > 0)
                                  ? _d.levels.length : 5
                        _builtinDims.push(Object.assign({}, _d, { starCount: _sc }))
                    }
                    root.reviewDimensions = _builtinDims
                    root.reviewDimensionsVersion++
                    console.log("[DefaultCfg] onFilesChanged 同步注入内置维度，mode=", _curMode,
                        "dims=", _builtinDims.map(function(d){return d.key+"("+d.starCount+"星)"}).join(","))
                }
            }
            Logic._rebuildCellRatingsFromCsv("filesChanged")
            // 切换文件 / 翻组 / 改宫格后，主动复位 selectedIdx，避免上一组的
            // 选中（蓝边）残留误导。用户若需要再选中，单击或 [ / ] 即可。
            // （注意 selectedIdx 复位不放进 _rebuildCellRatingsFromCsv：远程配置
            //  应用完成后的重跑不应该干扰用户当前选中状态。）
            root.selectedIdx = -1
            // 靠拢是手动的临时视图调整，不跨"重新导入 / 翻组"记忆：
            // 只要文件列表变化，一律回到原来的方式（不靠拢），
            // 避免上一组 9 路贴紧的状态套到新导入的 2 路上导致画面偏到左侧。
            // 与上面的 selectedIdx 复位同类，覆盖所有 Engine.openFiles 入口。
            root.gatherStrength = 0
            // 全部关闭回到主界面（fileCount 归零）：自动收起参考图侧栏 + 底部提示词栏，
            // 等价于点一次左下角「图片」按钮（两者显隐都跟随 refSidebarVisible）
            if (Engine.fileCount <= 0 && root.refSidebarVisible)
                root.refSidebarVisible = false
        }
    }

    // 切换函数：仅在 fileCount === 2 时允许进入；离开 2 路场景时强制关闭
    // fileCount 变化时若不再满足 2 路条件，自动退出滑动模式
    Connections {
        target: Engine
        function onFileCountChanged() {
            if (root.compareSliderActive && Engine.fileCount !== 2)
                root.compareSliderActive = false
        }
    }

    // ─── 文件 / 文件夹 选择 ──────────────────────────────────────────
    // 下拉菜单合并后只保留两个入口：「添加文件」/「添加文件夹」。
    //   - fileCount == 0 时，主按钮文案为 "打开"，此时"添加"与「打开」语义一致；
    //   - fileCount > 0 时，主按钮文案为 "新打开"，点进去还是「添加」。
    //   - 要重新载入一组 → 在各 cell 右上角 ✕ 关闭后再添加。
    // 文件夹路径在 QML 侧用 Fs.scanVideoFolder 展开为文件列表后再调。
    FileDialogs {
        id: fileDialogs
        root: root
        multiGroupDialog: multiGroupDialog
    }

    // ─── 底部工具栏 ──────────────────────────────────────────────────────
    // 自绘 background：深色填充 + 顶部 1px 分隔线，与视频区在视觉上彻底
    // 切开。原先 ToolBar 用系统主题色，与视频黑底界限模糊，按钮按下时还
    // 会引起整体重绘抖动。
    // 放在 footer：Windows 上避免"菜单栏 + 工具栏"的双顶栏观感；每路视频
    // 有各自的 OSD 进度条，这里承载的是全局播放控制（快进/快退/帧步进/
    // 播放暂停/重置/多组切换/倍速徽标），放到窗口底部更符合主流播放器习惯。
    footer: TopBar {
        id: topBar
        root: root
        updateDialog: updateDialog
        multiGroupDialog: multiGroupDialog
        quickUploadConfirmDialog: quickUploadConfirmDialog
        updateToast: updateToast
        testSourceDownloadDialog: testSourceDownloadDialog
        testSourceGroupDialog: testSourceGroupDialog
        testSourceRedownloadDialog: testSourceRedownloadDialog
        dimReloadTimer: _dimReloadTimer
        ratingsDialog: ratingsDialog
        ratingToast: videoArea.ratingToast
        exportResultDialog: exportResultDialog
        toggleCompareSliderFn: function() { RatingLogic._toggleCompareSlider() }
    }

    GlobalShortcuts {
        id: globalShortcuts
        root: root
        multiGroupDialog: multiGroupDialog
        ratingToast: videoArea.ratingToast
        imageView: imageViewComp
        yuvView: mediaAnalysisView.yuvView
    }

    // ─── 参考图侧边栏 ───────────────────────────────────────────────
    // 锚定：左侧贴边、上下与 videoArea 一致；宽度 = refSidebarWidth（折叠时 0）。
    // 折叠态完全不占位，且通过 visible 控制让其内部 binding 不参与求值，零开销。
    RefSidebar {
        id: refSidebar
        root: root
        refSidebarFileDlg: fileDialogs.refSidebarFileDlg
        refSidebarDirDlg: fileDialogs.refSidebarDirDlg
        refSidebarGroupedDlg: fileDialogs.refSidebarGroupedDlg
        refLightbox: refLightbox
        leftNavBar: leftNavBar
    }

    // ─── 全局 CSV 文本底栏 ────────────────────────────────────────────
    //
    // 设计动机：
    //   把原侧边栏「下半区 CSV 文本」搬到窗口最底（位于 videoArea 之下、
    //   ApplicationWindow 底部）。原因有三：
    //     1) prompt 是横向长文本，窄竖侧栏不适合阅读，横向底栏天然适配；
    //     2) 看视频时希望 prompt 与画面"始终同步可见"，底栏不与视频争空间；
    //     3) 与窗口底部其他全局元素对齐，符合常见编辑器/查看器布局。
    //
    // 折叠机制：
    //   csvBottomBarExpanded 控制展开/折叠：
    //     · 展开：完整显示 prompt + 中/英 / ◀▶ / 重置 / CSV / 清除按钮（约 88px 高）
    //     · 折叠：仅显示一行高度的标题条（含展开箭头 + 进度，约 24px 高）
    //   都没绑定 CSV / 没视频时整个底栏隐藏，零占位。
    //   注：当前为 session 内状态（重启后回到默认展开），保持轻量；
    //       后续如需持久化可加 Qt.labs.settings 模块。
    property bool csvBottomBarExpanded: true

    CsvBottomBar {
        id: csvBottomBar
        root: root
        refSidebar: refSidebar
        refSidebarCsvDlg: fileDialogs.refSidebarCsvDlg
        videoArea: videoArea
    }

    // ─── 可拖拽分隔条：竖向（拖动调整左侧参考栏宽度）──────────────────
    // 设计要点：
    //   1) 仅当 refSidebarVisible 为 true 时显示并接收事件，关闭后零占位；
    //   2) 与视频/播放内核完全解耦——只通过 root.refSidebarUserWidth 一个属性
    //      与 refSidebar.width 联动，videoArea 的左边界本来就 anchors 跟随；
    //   3) z:100 抬到视频上方，避免被 GridView 的 cell 抢走鼠标事件；
    //   4) 双击复位到 320 默认宽度。
    RefSidebarHSplitter {
        id: refSidebarHSplitter
        root: root
        refSidebar: refSidebar
        csvBottomBar: csvBottomBar
    }

    // ─── 可拖拽分隔条：横向（拖动调整底部提示词栏高度）─────────────────
    // 仅当 csvBottomBar 处于"展开 + 有内容"状态时显示；折叠或无视频时隐藏。
    CsvBottomVSplitter {
        id: csvBottomVSplitter
        root: root
        csvBottomBar: csvBottomBar
    }

    // ─── 全局「点击空白处取消通道选中」兜底层 ──────────────────────────
    // 背景：VideoArea 内部已有一层 z:-1 的 MouseArea，能处理落在视频区内的
    // 空白点击（cell 之间的 4px 间距、letterbox 之外等）；但视频区以外的区域
    // （顶部公告条、底部提示词栏、左侧参考图栏空白、左右导航空白、底栏空隙…）
    // 没有任何一处会清 selectedIdx，导致选中通道后点了别处仍是着色状态。
    //
    // 实现要点：
    //   · 铺满整个窗口（contentItem），z 压到极低 —— 纯兜底，绝不抢上层控件的
    //     事件：任何按钮 / cell 内 cellMouse / Flickable 都会先消费自己的点击，
    //     只有"谁都没接"的空白点击才会落到这里；
    //   · 仅在播放 tab 且确实有选中时才 enabled，无选中时完全失效，零干扰
    //     （disabled 的 MouseArea 不接收任何事件，连滚轮都不挡）；
    //   · 只清 selectedIdx，不动 Engine.activeIndex —— 与既有设计一致：
    //     取消选中只是去掉着色边框，不改变底层播放/渲染聚焦。
    MouseArea {
        anchors.fill: parent
        z: -1000
        acceptedButtons: Qt.LeftButton
        enabled: root.currentTab === "play" && root.selectedIdx >= 0
        onClicked: root.selectedIdx = -1
    }

    // ─── 视频网格容器 ────────────────────────────────────────────────────
    // 顶部留 2px 余白，避免与 ToolBar 视觉粘连；同时让 cell 的 2px 选中边
    // 框不被 ToolBar 阴影/分隔线压住。
    // 播放 tab 下再额外让出顶部公告条高度，避免视频网格被公告条盖住。
    VideoArea {
        id: videoArea
        root: root
        noticeBarRef: noticeBar
        shortcutsAboutDialogs: shortcutsAboutDialogs
        addDialog: fileDialogs.addDialog
        refSidebar: refSidebar
        csvBottomBar: csvBottomBar
        multiGroupDialog: multiGroupDialog
        ratingsDialog: ratingsDialog
        leftNavBar: leftNavBar
        setSlideRatingFn: function(side, score) { Logic.setSlideRating(side, score) }
    }

    // ─── 右侧栏（标题栏按钮控制，按 currentTab 路由内容） ─────────
    // 每个模块的右侧栏内容不同：yuv → 直方图统计；image → 无（「图片信息」已并入图片剪辑工作区自己的右侧面板）；play → 视频信息（画面靠拢 / 导出对比视频归入顶部「播放对比」菜单）；
    // stream → 码流分析（占位）；home → 空（隐藏）。
    Loader {
        id: rightSidebarLoader
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        // 底部避让策略按 tab 分别处理，避免底部按钮栏下方露出空白：
        //   · play / stream：避开底部 TopBar（44px）；不避开 = 右侧栏盖住播放按钮
        //   · yuv        ：避开 YUV 渲染区内嵌控制条（36px）
        //   · home       ：不显示右栏（visible=false），bottomMargin 不影响
        anchors.bottomMargin: {
            // 注意：ApplicationWindow 的子项 anchors.bottom: parent.bottom 实际指
            // contentItem.bottom（已自动避开 footer TopBar 44px），无需再加 44。
            // · play：videoArea 延伸到 contentItem.bottom（footer 顶部），无内嵌控制条，bottomMargin=0
            // · yuv：YUV 视频区内嵌控制条 36px 高，需避开
            if (root.currentTab === "media") return 36
            // stream：StreamView 底部有 36px 全局总控栏（进度条+播放按钮），需避开
            
            return 0
        }
        // 宽度策略：
        //   · stream tab：读 root.streamSidebarUserWidth（左边缘可拖拽调整、双击复位 320）；
        //   · 其他 tab ：固定 320，与参考侧栏（refSidebarUserWidth）保持视觉对齐；
        // 不随窗口剩余宽度变化，避免挤压视频内容。
        width: root.streamSidebarEffectiveW
        visible: root.rightSidebarOpen
        z: 200
        sourceComponent: {
            if (mediaAnalysisView && mediaAnalysisView.activeKind === "stream") return streamPanelComp
            if (root.currentTab === "media") return yuvStatsPanelComp
            if (root.currentTab === "play") return playComparePanelComp
            
            return null
        }
    }

    // ─── 右侧栏滚轮事件拦截层 ───
    // 与 rightSidebarLoader 同区域，z:199 位于侧栏(z:200)下方、ImageView(默认z)上方。
    // 侧栏 Flickable 优先处理滚轮：能滚动时消费事件；到边界不消费时，
    // 事件传播到此拦截层被 accept，阻止继续穿透到 ImageView 触发缩放。
    // acceptedButtons: Qt.NoButton → 不拦截任何点击，仅拦截滚轮。
    MouseArea {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.bottomMargin: {
            if (root.currentTab === "media") return 36
            
            return 0
        }
        width: root.streamSidebarEffectiveW
        z: 199
        visible: root.rightSidebarOpen
                 && root.currentTab !== "image"
                 && !((mediaAnalysisView && mediaAnalysisView.activeKind === "stream" && root.streamSidebarFloating)
                      || (mediaAnalysisView && mediaAnalysisView.activeKind === "yuv" && root.yuvSidebarFloating))
        acceptedButtons: Qt.NoButton  // 不拦截任何点击，透传给下方
        onWheel: function(wheel) {
            // 消费滚轮事件，阻止穿透到 ImageView
            wheel.accepted = true
        }
    }

    // ─── 码流分析右侧栏 · 左边缘水平拖拽调整宽度（仅 stream tab）───────
    // 设计要点：
    //   · 参照底栏 StreamHierarchyChart 的把手：拖拽用「屏幕全局坐标」计算位移，
    //     避免把手随 sidebar 宽度变化后 mouse.x 反馈引起抖动。
    //   · 6px 宽命中区居中在 sidebar 左边缘上（视觉上 sidebar 左缘约 3px 左侧、3px 右侧）；
    //     水平方向再各扩 2px 命中区，方便鼠标抓取。
    //   · 双击复位到 320。宽度限制 [streamSidebarMinW, streamSidebarMaxW]。
    //   · 仅腾位模式显示（悬浮模式下 sidebar 覆盖视频，不适合原地拖拽）。
    //   · z: 201 位于 sidebar(200) 之上，保证鼠标始终能命中。
    Rectangle {
        id: streamSidebarHSplitter
        anchors.top: rightSidebarLoader.top
        anchors.bottom: rightSidebarLoader.bottom
        // 命中区中心与 sidebar 左边缘对齐
        x: rightSidebarLoader.x - 3
        width: 6
        visible: root.currentTab === "media"
                 && root.rightSidebarOpen
                 && !((mediaAnalysisView && mediaAnalysisView.activeKind === "stream") ? root.streamSidebarFloating
                                                  : root.yuvSidebarFloating)
        z: 201
        color: streamSidebarSplitterMA.pressed
               ? "#42A5FF"
               : (streamSidebarSplitterMA.containsMouse ? "#2a3f5a" : "transparent")

        // 中线小提示（3 个圆点），仅在命中/拖拽时提示视觉锚点
        Column {
            anchors.centerIn: parent
            spacing: 4
            visible: streamSidebarSplitterMA.containsMouse || streamSidebarSplitterMA.pressed
            Repeater {
                model: 3
                Rectangle { width: 3; height: 3; radius: 1.5; color: "#5a5a66" }
            }
        }

        // 拖拽中显示的实时宽度提示
        Rectangle {
            visible: streamSidebarSplitterMA.pressed
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            anchors.topMargin: 12
            width: hintText.implicitWidth + 12
            height: hintText.implicitHeight + 6
            radius: 3
            color: "#1a1d22"
            border.color: "#42A5FF"
            border.width: 1
            Text {
                id: hintText
                anchors.centerIn: parent
                text: root.streamSidebarEffectiveW + " px"
                color: "#42A5FF"
                font.pixelSize: 10
            }
        }

        MouseArea {
            id: streamSidebarSplitterMA
            anchors.fill: parent
            // 命中区左右各扩 2px，方便抓取
            anchors.leftMargin: -2
            anchors.rightMargin: -2
            hoverEnabled: true
            preventStealing: true
            cursorShape: Qt.SplitHCursor

            property real startGlobalX: 0
            property int startW: 0
            onPressed: function(mouse) {
                startGlobalX = mapToGlobal(mouse.x, mouse.y).x
                startW = root.streamSidebarEffectiveW
                mouse.accepted = true
            }
            onPositionChanged: function(mouse) {
                if (!pressed) return
                // sidebar 锚右边缘：向左拖（dx<0）= 变宽
                const dx = mapToGlobal(mouse.x, mouse.y).x - startGlobalX
                let nw = startW - dx
                // 量化到 2px，减少重排次数
                nw = Math.round(nw / 2) * 2
                // 上限还需保证视频区最小可视宽度（至少 400px）
                const maxByWin = Math.max(root.streamSidebarMinW, root.width - 400)
                const maxW = Math.min(root.streamSidebarMaxW, maxByWin)
                const clamped = Math.max(root.streamSidebarMinW, Math.min(maxW, nw))
                if (mediaAnalysisView && mediaAnalysisView.activeKind === "stream")
                    root.streamSidebarUserWidth = clamped
                else
                    root.yuvSidebarUserWidth = clamped
            }
            onDoubleClicked: {
                if (mediaAnalysisView && mediaAnalysisView.activeKind === "stream")
                    root.streamSidebarUserWidth = 320
                else
                    root.yuvSidebarUserWidth = 320
            }
        }
    }

    // ── YUV 统计面板（直方图 + 统计摘要）────────────────────────
    Component {
        id: yuvStatsPanelComp
        YuvStatsPanel {
            floating: root.yuvSidebarFloating
            onFloatingChanged: root.yuvSidebarFloating = floating
        }
    }

    // ── 播放对比面板 ────────────────────────────────────────
// 展示当前 player 列表，让用户在右侧栏切换查看哪一路的视频元信息。
// 单路时：直接显示该路信息。
// 多路时：顶部加一行「通道 N / 通道 N+1 ...」切换按钮（pill 样式）。
// 完全独立：yuvStatsPanelComp / streamPanelComp 不受影响。
Component {
    id: playComparePanelComp
    Rectangle {
        id: panelRoot
        color: "#141419"

        // 左侧 1px 分隔线（与 YUV/Stream 面板风格一致）
        Rectangle {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: 1
            color: "#26262e"
        }

        // ── 悬浮/挤占模式切换（右上角，与 YuvStatsPanel 的 ◫/▣ 一致）──
        // 挤占（默认）：侧栏直接占窗口宽度，视频区右缘让位；
        // 悬浮：侧栏浮在画面上层，画面铺满整行。
        Rectangle {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: 8
            anchors.rightMargin: 8
            width: 22
            height: 22
            radius: 4
            z: 10
            color: playFloatMa.pressed ? "#2a3f5a" : "#1a1d22"
            border.color: "#2a2e33"
            border.width: 1
            Text {
                anchors.centerIn: parent
                text: root.playSidebarFloating ? "◫" : "▣"
                color: "#9aa0a6"
                font.pixelSize: 12
            }
            MouseArea {
                id: playFloatMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.playSidebarFloating = !root.playSidebarFloating
                ToolTip.visible: containsMouse
                ToolTip.delay: 400
                ToolTip.text: root.playSidebarFloating
                              ? "切换为挤占模式（视频区让出右侧栏）"
                              : "切换为悬浮模式（浮于画面上层）"
            }
        }

        // 当前面板要显示哪一路：用户主动选择；默认跟随 Engine.activeIndex
        // 多路时显示切换器；单路时无切换器直接显示。
        property int selectedIdx: Engine.activeIndex >= 0 && Engine.activeIndex < Engine.fileCount
                                   ? Engine.activeIndex : 0
        // Engine 切换 activeIndex / fileCount 变化时回退到 activeIndex（避免选中已删除的路）
        Connections {
            target: Engine
            function onActiveIndexChanged() {
                if (Engine.activeIndex >= 0 && Engine.activeIndex < Engine.fileCount)
                    panelRoot.selectedIdx = Engine.activeIndex
            }
            function onFileCountChanged() {
                if (panelRoot.selectedIdx >= Engine.fileCount)
                    panelRoot.selectedIdx = Math.max(0, Engine.fileCount - 1)
            }
        }

        // 显示用的文件路径（绝对路径）
        property string selectedPath: (panelRoot.selectedIdx >= 0
                                       && panelRoot.selectedIdx < Engine.fileCount)
                                       ? Engine.filePathAt(panelRoot.selectedIdx) : ""

        // 用 Item 而非 Column 作为容器：让"通道切换器" + "视频信息块"通过 anchors
        // 显式分配纵向空间（顶部 fixed-height + 底部 fill），避免 Column 的
        // 子节点高度求和循环导致信息块只占内容自然高度、不撑满到面板底部。
        Item {
            id: panelBody
            anchors.fill: parent
            anchors.topMargin: 8
            anchors.bottomMargin: 8

            // ── 顶部 Tips 强提醒卡片（评分中断恢复指引）──
            // 黄橙高亮 + 左侧色条 + ⚠ 图标：醒目但不用红色（避免误读为错误提示），
            // 无渐变无闪烁，关键操作词（铃铛接受 / 直接开始 / 重新下载）纯色高亮。
            // 【统一水平网格】右栏所有区块左右统一 12px：tips 卡片 / 通道 pill /
            // 视频信息 / 空态速查 / 两张设置卡片内容左边缘全部对齐到同一竖线；
            // 卡片类区块的色条贴自身左边缘（margins:1），故黄/蓝色条 x 相同。
            Rectangle {
                id: tipsCard
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                height: tipsCol.implicitHeight + 22
                radius: 6
                color: "#211d10"
                border.color: "#4d3f17"
                border.width: 1

                // 左侧高亮色条（视觉锚点，强化"这是提示"的第一印象）
                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.margins: 1
                    width: 3
                    radius: 2
                    color: "#f5a623"
                }

                Column {
                    id: tipsCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    anchors.topMargin: 10
                    spacing: 6

                    Text {
                        text: "⚠  评分中断提示"
                        color: "#ffc04d"
                        font.pixelSize: 15
                        font.bold: true
                    }
                    Text {
                        Layout.fillWidth: true
                        width: tipsCard.width - 24
                        textFormat: Text.RichText
                        wrapMode: Text.WordWrap
                        color: "#c8c8d0"
                        font.pixelSize: 13
                        lineHeight: 1.25
                        text: "如果评分中断，请直接重新点击左下角 " +
                              "<b style=\"color:#ffc04d\">🔔 铃铛 接受任务</b>，" +
                              "弹出后点击<b style=\"color:#ffc04d\">「直接开始」</b>继续评分；" +
                              "<b style=\"color:#ffc04d\">切勿点击「重新下载」</b>，会重置评分进度。"
                    }
                }
            }

            // ── 多路时显示通道切换器（pill 风格）──
            Item {
                id: laneSwitcherBox
                anchors.top: tipsCard.bottom
                anchors.topMargin: 8
                anchors.left: parent.left
                anchors.right: parent.right
                height: Engine.fileCount > 1 ? 28 : 0
                visible: height > 0

                Flickable {
                    anchors.fill: parent
                    contentWidth: laneRow.implicitWidth
                    contentHeight: height
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Row {
                        id: laneRow
                        spacing: 6
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: 12
                        Repeater {
                            // 按显示顺序遍历：laneOrderBump 变化时重排 pill 顺序
                            model: Engine.fileCount
                            delegate: Rectangle {
                                required property int index
                                // 显示槽位 index 对应的 player 索引（跟随拖拽重排）
                                readonly property int playerIdx: root.slotPlayerIndex(index)
                                property bool isSel: panelRoot.selectedIdx === playerIdx
                                radius: 11
                                height: 22
                                implicitWidth: laneLabel.implicitWidth + 18
                                color: isSel ? "#2a5fc0"
                                      : (laneMa.containsMouse ? "#2a2a30" : "#1d1d22")
                                border.color: isSel ? "#3d7adf" : "#33333a"
                                border.width: 1
                                Label {
                                    id: laneLabel
                                    anchors.centerIn: parent
                                    text: "通道 " + (playerIdx + 1)
                                    color: parent.isSel ? "#ffffff" : "#c8c8d0"
                                    font.pixelSize: 11
                                }
                                MouseArea {
                                    id: laneMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: panelRoot.selectedIdx = playerIdx
                                }
                            }
                        }
                    }
                }
            }

            // ── 视频信息 / 空态速查：统一放进可滚动的 Flickable ──────────────
            // 顶部 tipsCard / laneSwitcherBox 固定，其下所有内容随右栏一起滚动，
            // 小窗口也不会把内容挤出可视区。信息块给固定高度（内容约 10 行）。
            // 画面靠拢 / 导出对比视频已归入顶部「播放对比」菜单，不再占右栏。
            Flickable {
                id: playPanelFlick
                anchors.top: laneSwitcherBox.bottom
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                contentWidth: width
                contentHeight: playPanelCol.implicitHeight + 8
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                ColumnLayout {
                    id: playPanelCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    spacing: 0

                    // 视频信息面板（独立可复用面板块）：有视频时显示
                    VideoInfoBlock {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 300
                        visible: Engine.fileCount > 0
                        playerIdx: panelRoot.selectedIdx
                        title: "视频信息"
                        showCloseHint: false       // 右侧栏不需要"右键关闭"提示
                        showFileName: true
                        filePath: panelRoot.selectedPath
                        hasContent: true
                    }

                    // 空态：快捷键速查面板（无视频时占上方）
                    // 高度由内容 implicitHeight 撑开，不设固定 height，避免与
                    // Flickable 的 contentHeight 计算不一致导致文字重叠。
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: Engine.fileCount <= 0
                        spacing: 10

                        Text {
                            text: "快捷键速查"
                            color: "#e8e8ec"
                            font.pixelSize: 13
                            font.bold: true
                        }
                        Text {
                            text: "按 F1 可随时打开此速查弹窗"
                            color: "#7a7f86"
                            font.pixelSize: 11
                        }

                        GridLayout {
                            Layout.fillWidth: true
                            columns: 1
                            columnSpacing: 0
                            rowSpacing: 12

                            ScSection {
                                Layout.fillWidth: true
                                title: qsTr("播放")
                                ScRow { keys: "Space";    desc: qsTr("暂停 / 继续") }
                                ScRow { keys: "←  /  →";  desc: qsTr("后退 / 前进 5 秒") }
                                ScRow { keys: ",  /  .";  desc: qsTr("上一帧 / 下一帧") }
                                ScRow { keys: "R";        desc: qsTr("回到开头") }
                            }
                            ScSection {
                                Layout.fillWidth: true
                                title: qsTr("视图")
                                ScRow { keys: "F"; desc: qsTr("切换全屏") }
                                ScRow { keys: "V"; desc: qsTr("切换视频信息叠加") }
                                ScRow { keys: "C"; desc: qsTr("切换通道信息叠加（序号 + 文件名）") }
                                ScRow { keys: "S"; desc: qsTr("多路视频时切换布局如1xN / 2x2 / 3x3") }
                                ScRow { keys: "B"; desc: qsTr("滑动对比模式（仅 2 路）") }
                            }
                            ScSection {
                                Layout.fillWidth: true
                                title: qsTr("倍速")
                                ScRow { keys: "-";        desc: qsTr("减速一档") }
                                ScRow { keys: "=  /  +";  desc: qsTr("加速一档") }
                                ScRow { keys: "0";        desc: qsTr("复位为 1.0×") }
                            }
                            ScSection {
                                Layout.fillWidth: true
                                title: qsTr("单路 / 多路")
                                ScRow { keys: "1 … 9"; desc: qsTr("切到第 N 路单路；再次按下回到上次的多路布局") }
                                ScRow { keys: "⤢ / ⤡"; desc: qsTr("放大 / 还原本路（每路 hover 工具栏，等同数字键）") }
                                ScRow { keys: "⋯";     desc: qsTr("替换本路视频（hover 显示完整路径）") }
                                ScRow { keys: "✕";     desc: qsTr("关闭本路视频") }
                            }
                            ScSection {
                                Layout.fillWidth: true
                                title: qsTr("多组对比（仅当多组对比窗口激活时）")
                                ScRow { keys: "Ctrl+↑"; desc: qsTr("上一组") }
                                ScRow { keys: "Ctrl+↓"; desc: qsTr("下一组") }
                            }
                            ScSection {
                                Layout.fillWidth: true
                                title: qsTr("视图缩放 / 平移（所有路同步）")
                                ScRow { keys: qsTr("鼠标滚轮");    desc: qsTr("以鼠标位置为锚点缩放（0.2× ~ 8×）") }
                                ScRow { keys: qsTr("右键拖拽");    desc: qsTr("同步平移所有路（画面跟随鼠标方向）") }
                                ScRow { keys: qsTr("Ctrl+双击");   desc: qsTr("视图复位（缩放/平移归零）") }
                                ScRow { keys: "⊙";              desc: qsTr("底部工具栏 视图复位按钮") }
                            }
                        }

                        Item {
                            Layout.fillWidth: true
                            implicitHeight: 18
                            Text {
                                id: scLink
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: "查看全部快捷键 →   (F1)"
                                color: scLinkMA.containsMouse ? "#6aa8ff" : "#7a7f86"
                                font.pixelSize: 12
                                font.underline: scLinkMA.containsMouse
                            }
                            MouseArea {
                                id: scLinkMA
                                anchors.fill: scLink
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: shortcutsAboutDialogs.openShortcuts()
                            }
                        }
                    }

                }
            }
        }
    }
}

    // ── 码流分析面板（StreamInfoCard.qml）────────────────────────
    // 跟随 StreamView.currentSlot 切换查看哪一路的统计。
    // 仅当 currentTab === "stream" 且右侧栏打开时显示。
    // floating=true 时卡片悬浮在画面上层，StreamView 不腾位（z 更高）；
    // floating=false 时为腾位栏，StreamView 右缘左移 streamSidebarUserWidth 让出空间。
    property bool streamSidebarFloating: false
    property bool yuvSidebarFloating: false
    // ── 播放对比右侧栏（快捷键速查 / 视频信息）──
    //   floating=false（默认，挤占模式）：videoArea/csvBottomBar 右缘让出侧栏宽度；
    //   floating=true（悬浮模式）：侧栏浮在画面上层，画面铺满整行（旧行为）。
    property bool playSidebarFloating: false
    // ── 右侧栏宽度（stream / yuv 腾位时画面右缘锚到侧栏左缘）────────
    property int streamSidebarUserWidth: 320
    property int yuvSidebarUserWidth: 320
    readonly property int streamSidebarMinW: 260
    readonly property int streamSidebarMaxW: 640
    readonly property int streamSidebarEffectiveW: {
        if (mediaAnalysisView && mediaAnalysisView.activeKind === "stream") return root.streamSidebarUserWidth
        if (root.currentTab === "media") return root.yuvSidebarUserWidth
        return 320
    }
    Component {
        id: streamPanelComp
        StreamInfoCard {
            slot: (mediaAnalysisView && mediaAnalysisView.streamHost
                   && mediaAnalysisView.streamHost.item
                   && mediaAnalysisView.streamHost.item.effectiveSlot !== undefined)
                  ? mediaAnalysisView.streamHost.item.effectiveSlot : 0
            pinnedBlock: (mediaAnalysisView && mediaAnalysisView.streamHost && mediaAnalysisView.streamHost.item)
                         ? mediaAnalysisView.streamHost.item.pinnedBlock : null
            floating: root.streamSidebarFloating
            onFloatingChanged: root.streamSidebarFloating = floating
        }
    }

    // ─── 多组对比模式配置面板（独立窗口，默认隐藏）──────────
    // 只有用户在 "打开 ▾" 菜单点 "多组对比模式…" 才会 show()。
    // 未 show 时完全不会调用 Engine 任何接口 → 与旧逻辑零交互。
    MultiGroupDialog {
        id: multiGroupDialog
        visible: false
        // 作为给 root 的子窗口，关闭主窗时一起退出
        transientParent: root
        // 开发者模式：勾选时模式选择菜单显示「测试模式」
        developerMode: root.developerMode

        // ── 翻组被拦 → 未完成通道窗口提示 ──────────────────
        // 纯视觉转发：MultiGroupDialog 判定本组还有未评分/未勾检查项的通道时
        // 抛 unratedBlocked(missing)，这里原样交给 VideoArea，由各 cell 自行
        // 判断是否命中：命中则抖一下（即时反馈），并在弹窗关闭前持续呼吸描边
        // （持续指认是哪几路没完成）。
        // 不参与任何评分判定，也不改变翻组拦截行为。
        onUnratedBlocked: function(missing) {
            videoArea.flashUnratedChannels(missing)
        }

        // ── 评分模式回调注入 ───────────────────────────────────
        // 由 dlg 内部在 reviewMode=true 时调用，决定当前组未评分的通道索引列表。
        // 这里复用主窗 cellRatings + Engine.fileCount，安全且零侵入。
        unratedChecker: function() {
            var miss = []
            var n = Engine.fileCount
            // REF 参考视频通道（lane 目录名为 REF，或目录 === 多组对比面板配置的
            // 参考视频目录 refVideoPath）只显示不评分：跳过所有评分完整性检查
            function _isRefLaneIdx(idx) {
                try {
                    var fp = Engine.filePathAt(idx) || ""
                    var dir = fp.substring(0, fp.lastIndexOf("/"))
                    if (dir.length > 0 && dir.split("/").pop() === "REF") return true
                    var rp = (multiGroupDialog && multiGroupDialog.refVideoPath) || ""
                    if (rp.length > 0 && dir === rp) return true
                } catch (e) {}
                return false
            }
            var dims = root.reviewDimensions
            // quality_slide 模式下只检查第一个维度（第二个维度是滑动对比专用）
            if (root.isQualitySlideMode && dims && dims.length >= 2)
                dims = [dims[0]]
            var hasDims = dims && dims.length > 0
            if (hasDims) {
                // 有维度配置时（不限于 multi_dim 模式）：每个通道的所有维度都 > 0 才算已评分
                for (var i = 0; i < n; ++i) {
                    if (_isRefLaneIdx(i)) continue  // REF 参考视频通道不参与评分校验
                    var v = root.cellRatings[i]
                    var allDone = true
                    if (typeof v !== "object" || v === null) {
                        allDone = false
                    } else {
                        for (var d = 0; d < dims.length; ++d) {
                            if (!(v[dims[d].key] > 0)) { allDone = false; break }
                        }
                    }
                    if (!allDone) miss.push(i)
                }
            } else {
                for (var j = 0; j < n; ++j) {
                    if (_isRefLaneIdx(j)) continue  // REF 参考视频通道不参与评分校验
                    if (RatingLogic.ratingAt(j) <= 0) miss.push(j)
                }
            }
            // 【Checklist 校验】仅当有 checklist 配置时才检查：
            // 每个通道必须至少勾选一项 checklist，否则视为未评分完成。
            // 已经因为维度未打分被加入 miss 的通道无需重复添加。
            var hasChecklist = root.reviewChecklist
                    && typeof root.reviewChecklist.length === "number"
                    && root.reviewChecklist.length > 0
            if (hasChecklist && typeof Rating !== "undefined") {
                for (var k = 0; k < n; ++k) {
                    if (miss.indexOf(k) >= 0) continue  // 已在 miss 里，跳过
                    if (_isRefLaneIdx(k)) continue     // REF 参考视频通道不参与评分校验
                    var fp = ""
                    try { fp = Engine.filePathAt(k) || "" } catch (e) { fp = "" }
                    if (fp.length === 0) { miss.push(k); continue }
                    var raw = Rating.loadString("checklist:" + fp, "")
                    var checkedCount = 0
                    if (raw && raw.length > 0) {
                        try {
                            var arr = JSON.parse(raw)
                            if (arr && typeof arr.length === "number") checkedCount = arr.length
                        } catch (e) { checkedCount = 0 }
                    }
                    if (checkedCount === 0) miss.push(k)
                }
            }
            // quality_slide：仅当 fileCount===2 时滑动对比才有意义；
            // 多于 2 路的场景退化回普通 quality 校验，避免误拦。
            // 【关键修复】滑动检测必须在 hasDims/无维度 两种情况下都生效——
            // quality_slide 模式恰好是 hasDims=true（第一维度"并排"），
            // 之前把这段放在 else 里，导致 quality_slide 永远不检查滑动 L/R，
            // 切下一组时滑动没打也放行。
            if (root.isQualitySlideMode && Engine.fileCount === 2) {
                if (root.slideRatingL <= 0) miss.push(-2)
                if (root.slideRatingR <= 0) miss.push(-3)
            }
            return miss
        }
        // 提示弹窗用：把 idx 转成"通道 N · 文件名"展示
        getCellLabel: function(idx) {
            // quality_slide 引入的负值 sentinel：渲染为友好提示
            if (idx === -2) return "⇆ 滑动 L · 待打分（请进入滑动对比后打分）"
            if (idx === -3) return "⇆ 滑动 R · 待打分（请进入滑动对比后打分）"
            var name = ""
            try { name = Engine.fileNameAt(idx) || "" } catch (e) { name = "" }
            return "通道 " + (idx + 1) + (name ? " · " + name : "")
        }
        // 用户点"去评分"时：关闭对话框后聚焦主窗，方便立即按 Shift+1~5 评分
        onGoToRate: function() {
            // 主窗在最前 → 快捷键能直接命中
            try { root.requestActivate() } catch (e) {}
        }
        // 多组对比面板配置了参考图 / 提示词并成功启动 → 展开左侧参考图侧栏 + 底部提示词栏。
        // 与测试源自动化 _tsImportAndStart 的行为一致（等价手动点左下角「图片」按钮），
        // 修复"绑定成功但侧栏收起导致看不到参考图"的问题。
        onRefResourcesBound: function() {
            root.refSidebarVisible = true
        }
        // 提醒弹窗内联评分写入：复用主窗 _writeRating，自动持久化 + Toast 反馈也走同一条路。
        setRatingAt: function(idx, score, dimKey) {
            try { RatingLogic._writeRating(idx, score, dimKey) } catch (e) {}
        }
        // 获取指定通道当前评分（用于弹窗打开时预填已有评分）
        getCellRating: function(idx) {
            if (idx < 0 || idx >= root.cellRatings.length) return null
            return root.cellRatings[idx]
        }
        // 多维评分模式注入
        isMultiDimMode: root.isMultiDimMode
        reviewDimensions: root.cellReviewDimensions
        reviewDimensionsVersion: root.reviewDimensionsVersion
        dimsByMode: root._dimsByMode
        // 内置默认维度：历史记录可能属于其它评分模式，统计进度时按该记录自己的
        // 模式取维度（远程覆盖层缺失时用内置默认兜底）
        builtinDimsByMode: root._builtinDimsByMode
        // quality_slide 模式下第二维度 key，供 allGroupsRated 判断滑动打分是否完整
        slideDimKey: (root.slideDimension && root.slideDimension.key) ? root.slideDimension.key : ""
        // Checklist 配置：非空时 allGroupsRated 会额外校验每个文件是否至少勾选一项
        reviewChecklist: root.reviewChecklist
        // 点击「启动对比」时，先从网络加载当前模式对应的激活配置，完成后再启动
        onDimLoadNeeded: function(mode, callback) {
            var base = Logic._dimApiUrl()
            if (base.length > 0) {
                var url = base + (mode ? ("?mode=" + encodeURIComponent(mode)) : "")
                console.log("[DimLoad] 启动对比触发 → mode:", mode, "url:", url)
                // 传入 mode，让 loadDimensionsFromUrl 走"缓存优先"路径，
                // 并对返回数据做 forMode === currentMode 二重校验，杜绝跨模式污染
                Logic.loadDimensionsFromUrl(url, callback, mode)
            } else {
                // 未配置服务器地址，直接用本地缓存维度启动
                console.warn("[DimLoad] 未配置服务器地址，跳过远程加载")
                if (typeof callback === "function") callback(false)
            }
        }
        // 后端服务器地址 + 本地配置指纹：用于「查看规则」按钮构造跳转 URL
        uploadServerUrl: (typeof Rating !== "undefined" && Rating.uploadServerUrl) ? Rating.uploadServerUrl : ""
        localConfigFingerprint: root._localConfigFingerprint
    }

    // dlg.reviewMode 现在是 readonly 并从 Rating.currentMode 直接派生，
    // 主窗 root.reviewMode 也从 Rating.currentMode 直接派生，不再需要 Binding 中转。

    // ─── 评分数据查看 / 导出 / 清空面板 ───────────────────────
    // 仅在「文件 ▸ 评分数据…」时 open()；与播放完全解耦。
    RatingsDialog {
        id: ratingsDialog
        visible: false
        transientParent: root
        remoteTag: root._remoteTag
        // 开发者模式：勾选时模式切换 Tab 显示「测试模式」
        developerMode: root.developerMode
        // 让 RatingsDialog 能区分"哪个 slide_type 属于滑动打分（第二维度）"，
        // 从而正确分到"滑动对比打分"分组。非 quality_slide 模式或维度不足时为 ""。
        slideDimKey: (root.slideDimension && root.slideDimension.key) ? root.slideDimension.key : ""
        // 当前模式的 checklist 配置：用于"文件夹是否评完"判定；空数组时完全不启用。
        reviewChecklist: root.reviewChecklist
        // 远程任务列表：供上传前的用户权限校验（防止串账号上传）。
        remoteTaskList: root._remoteAllConfigs
        // 参考视频目录（多组对比面板配置）：该目录不参与上传完整性校验
        refVideoPath: multiGroupDialog.refVideoPath

        // ── 外部"一键上传"的结果路由 ──
        // 目的：让"评分数据"按钮 → 二次确认 → 直接上传，全程不需要打开评分数据面板。
        //   评分数据面板是独立 Window，其内部 Popup 需要 Window 可见才能显示，
        //   所以 RatingsDialog 把三种上传结果通过 signal 抛出来，由主窗顶层
        //   对话框接手展示。
        onQuickUploadFinished: function(ok, message, archivedBatch) {
            if (ok) {
                quickUploadConfirmDialog.onSuccess(message, archivedBatch)
            } else {
                quickUploadConfirmDialog.onFailure(message)
            }
        }
        onQuickUploadConflict: function(message) {
            quickUploadConfirmDialog.onConflict(message)
        }
        onQuickUploadNetError: function(message) {
            quickUploadConfirmDialog.onFailure(message)
        }
    }

    // ─── 快速上传·单一面板（确认 / 冲突 / 上传中 / 成功 / 失败 全部就地切换）──
    QuickUploadConfirmDialog {
        id: quickUploadConfirmDialog
        root: root
        ratingsDialog: ratingsDialog
    }

    // 把 Rating.cloudRecordChecked 信号转发给面板（面板打开时的云端预检结果）
    Connections {
        target: (typeof Rating !== "undefined") ? Rating : null
        function onCloudRecordChecked(hasRecord, message) {
            quickUploadConfirmDialog.onCloudRecordChecked(hasRecord, message)
        }
    }

    // 全局进度条已移除：多路场景下各路独立播放控制，全局进度条语义
    // 不明。进度跳转请使用各路 cell 悬浮工具条上的单路进度条。

    // ─── 参考图放大查看 Lightbox（拆分至 RefLightbox.qml） ──────────
    RefLightbox {
        id: refLightbox
        anchors.fill: parent
        slotStateProvider: function(slot) { return root._refSlotState(slot) }
        refCurrentUrl: root.refCurrentUrl
        refCurrentUrl2: root.refCurrentUrl2
        refHasCurrent: root.refHasCurrent
        refHasCurrent2: root.refHasCurrent2
        refImageCount: root.refImageCount
        refImageCount2: root.refImageCount2
        refCurrentImageIndex: root.refCurrentImageIndex
        refCurrentImageIndex2: root.refCurrentImageIndex2
        refCanNav: root.refCanNav
        refCanNav2: root.refCanNav2
        onRefImgOffsetChanged: root._refImgOffset = refImgOffset
        onRefImgOffset2Changed: root._refImgOffset2 = refImgOffset2
        onBumpSlotOffset: function(slot, delta) { root._refBumpSlotOffset(slot, delta) }
    }

    // ── YUV slot 数变 0（关闭全部 / 点 ← 返回）时，若仍在 YUV tab，
    //    直方图面板无画面可统计，自动收起右侧栏。
    //    反向：开始渲染（0→N）时自动展开右侧栏显示统计；之后的 N→N±1
    //    （加/关路）不打扰用户手动开关的侧栏状态，与播放 tab 行为一致。──
    property int _prevYuvSlots: 0
    Connections {
        target: YuvBridge
        function onSlotCountChanged() {
            if (root.currentTab === "media" && (!mediaAnalysisView || mediaAnalysisView.activeKind === "yuv")) {
                if (YuvBridge.slotCount === 0 && root.rightSidebarOpen)
                    root.rightSidebarOpen = false
                else if (YuvBridge.slotCount > 0 && root._prevYuvSlots <= 0
                         && !root.rightSidebarOpen)
                    root.rightSidebarOpen = true
            }
            root._prevYuvSlots = YuvBridge.slotCount
        }
    }
    // ── StreamBridge 同上：码流文件全关时收起右侧统计卡片；
    //    开始分析（0→N）时展开。──
    property int _prevStreamSlots: 0
    Connections {
        target: StreamBridge
        function onSlotCountChanged() {
            if (root.currentTab === "media" && mediaAnalysisView && mediaAnalysisView.activeKind === "stream") {
                if (StreamBridge.slotCount === 0 && root.rightSidebarOpen)
                    root.rightSidebarOpen = false
                else if (StreamBridge.slotCount > 0 && root._prevStreamSlots <= 0
                         && !root.rightSidebarOpen)
                    root.rightSidebarOpen = true
            }
            root._prevStreamSlots = StreamBridge.slotCount
        }
    }
    // 图片分析模块不再使用这里的右侧栏：图片通道数量变化时不改动右侧栏的开关状态。

    // ══════════════ 媒体分析视图（独立工作区，拆分至 MediaAnalysisView.qml）══════════════
    // 左侧混合历史素材库（YUV / 码流），中间按类型复用 YuvSetupView / StreamView，
    // 右侧沿用 rightSidebarLoader（YuvStatsPanel / streamPanelComp）。
    MediaAnalysisView {
        id: mediaAnalysisView
        anchors.fill: parent
        visible: root.currentTab === "media"
    }

    // ══════════════ 左侧主导航栏 ══════════════
    // 常驻最左，纵向排列 5 个功能 Tab：首页 / 播放对比 / YUV 分析 / 剪辑 / 码流分析。
    // 设置入口保留在顶栏菜单（settingsTopMenu），不占用导航位。
    // 内容区（videoArea/refSidebar/homeView/yuvView/streamView）均通过
    // anchors 避开本栏；本栏 z 高于内容区，确保永不遮挡。
    // 剪辑是独立界面（进入后占满整个窗口、本栏隐藏），用剪辑页左侧栏最上面的「主页」图标回到主界面。
    LeftNavBar {
        id: leftNavBar
        root: root
    }

    // ══════════════ 首页（拆分至 HomeView.qml） ══════════════
    HomeView {
        id: homeStreamView
        anchors.left: leftNavBar.right
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        visible: root.currentTab === "home"
        currentTab: root.currentTab
        onSwitchTab: function(tab) { root.currentTab = tab }
        onRequestOpenFile: fileDialogs.addDialog.open()
        onRequestMultiGroup: multiGroupDialog.showAndRefresh()
    }

    // ════════════ 图片分析模块（拆分至 ImageView.qml） ══════════════
    // 剪辑（图片分析模块）是一个独立界面：进入后占满整个 contentItem，
    // 左侧导航栏隐藏；用剪辑页左侧栏最上面的「主页」图标回到主界面
    //（macOS 标题栏与 Windows 顶栏都不再放返回按钮）。
    // 它不使用主界面的右侧栏，「图片信息」在自己的右侧面板里。
    ImageView {
        id: imageViewComp
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        visible: root.currentTab === "image"
        onBackToHome: root.currentTab = "home"
        // 剪辑页左侧栏的用户图标：打开 / 关闭账号面板（面板从左下角弹出）
        onAccountRequested: root._toggleLoginDialog()
        // 自由画布导出结果：在屏幕正中央弹出大号提示（右下角小浮层太不显眼，
        // 用户反馈"根本注意不到"）。成功显示文件名与导出尺寸，失败显示原因；
        // 提示整体为黑白配色。
        onCanvasExportFinished: function(ok, path, message, sizeText) {
            canvasExportToast.ok = ok
            canvasExportToast.detail = message
            canvasExportToast.sizeText = ok ? sizeText : ""
            canvasExportToast.filePath = ok ? path : ""
            canvasExportToast.show()
        }
        // 高于普通子项但低于侧栏(200)/滚轮拦截层(199)：悬浮模式下拦截层自动
        // 隐藏，画面铺满整行时右侧区域不再被吞事件；挤占模式下画布已让出 320px。
        z: 198
        currentSlot: 0
        onSwitchTab: function(tab) { root.currentTab = tab }
    }
}
