import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import QtQuick.Window
import PlayerX 1.0

MenuBar {
    id: appMenuBar
    property var root: null
    property var shortcutsAboutDialogs: null
    property var updateDialog: null
    property var restoreDefaultConfirmDialog: null
    property var clearHistoryConfirmDialog: null
    property var addDialog: null
    property var multiGroupDialog: null
    property var ratingsDialog: null
    property var imageView: null
    property var yuvView: null
    // 导出设置浮层面板（由带省略号的菜单项打开，参数一屏可见）
    property var composeExportPanel: null
    property var compareExportPanel: null

    // ─── Windows 标题栏模式 ────────────────────────────────────────
    // 窗口为无边框自绘（FramelessWindowHint）：menuBar 被布局在窗口 y=0，
    // 充当应用标题栏（32px）。左侧是菜单，右侧从右到左依次是：
    // 窗口三键（关闭 / 最大化 / 最小化）、右侧栏切换、导出（仅剪辑页显示）。
    // 标题栏不放个人中心按钮：账号入口在左侧栏底部的用户图标。
    // 菜单项垂直居中。macOS / Linux 保持原 26px 经典菜单栏。
    readonly property bool inTitleBar: Qt.platform.os === "windows"

    // ─── 顶层菜单清单（登录项不入栏）───────────────────────────────
    // 顶部此前同时出现两个登录入口：loginMenu（显示评分人名字）+
    // 标题栏右侧个人中心按钮。两个平台都已有右侧按钮 → 顶部菜单项去掉。
    // 只去掉它的"布局"，对象/信号/内部 DarkMenuItem 全部保留（未删除定义），
    // 避免 C++ installLoginMenuSuppressor 等既有链路出现悬空引用。
    // 【为什么用 menus 而不是 visible】MenuBar 忽略顶层 Menu 的 visible，
    // 仍会为它生成按钮（实测仍显示、仍可点开"个人信息…"）。
    // 唯有从 menus 列表移除才真正不生成。
     menus: [fileMenu, playCompareMenu, yuvMenu, imageMenu, streamMenu, generalMenu, helpMenu]

    // 供导出弹窗内的「设置」按钮调用：打开「播放对比」模块设置菜单。
    // Windows 自绘 MenuBar 可直接 popup；macOS 原生 NSMenu 用 Qt 的 MenuBar 接口兜底。
    function openPlayCompareSettings() {
        if (inTitleBar && playCompareMenu) {
            playCompareMenu.popup()
        } else if (contentItem && contentItem.itemAt) {
            // macOS 原生菜单栏：找到「播放对比」按钮并触发
            for (var i = 0; i < contentItem.count; ++i) {
                var it = contentItem.itemAt(i)
                if (it && it.text === qsTr("播放对比")) {
                    if (it.clicked) it.clicked()
                    break
                }
            }
        }
    }
    // 显式 height（不用 implicitHeight）：实测 implicitHeight 赋值在某些
    // 场景下不生效（menuBar 高度变 0 → 子项居中错位/不可见），显式 height 最稳。
    height: inTitleBar ? 32 : 26
    topPadding: inTitleBar ? 3 : 0       // (32 - 26) / 2，菜单项与系统按钮垂直对齐
    leftPadding: inTitleBar ? 8 : 0      // 菜单左对齐，仅避开左上角圆角
    // 右侧按钮区的实际宽度（导出按钮只在剪辑页显示，宽度随之变化）。
    // 直接读取右侧按钮行的真实宽度（capRow），导出按钮显示与隐藏时留白随之变化。
    readonly property real rightControlsW: capRow.width
    rightPadding: inTitleBar ? Math.ceil(rightControlsW) : 0   // 给右侧按钮留位

    Component.onCompleted: {
        // 标题栏模式：内部 ListView 不再拦截空白区鼠标事件，
        // 让事件穿透到 background 上的拖拽 / 双击处理器
        if (inTitleBar && contentItem && contentItem.interactive !== undefined)
            contentItem.interactive = false
    }

    // ─── MenuBar 下拉菜单样式 ───────────────────────────────────────
    // Windows/Linux：使用同目录下的 DarkMenu / DarkMenuItem / DarkMenuSeparator
    // 三件套，呈现半透明深色 + 白字 + 蓝底 hover，与全局 ToolTip / 通知
    // 卡片 / phoneAspectPopup 一致。
    // macOS：MenuBar 走系统全局菜单（NSMenu），会自动忽略上述自定义
    // 组件对 background / contentItem 的覆盖，继续显示原生外观。
    //
    // 【重要】Qt 6.x Menu.delegate 只对"动态创建"的项生效，对源码里
    // inline 的 MenuItem 不生效 —— 所以必须把 MenuItem 逐一换成
    // DarkMenuItem（组件内已在自身层面覆盖 contentItem/background 等）。

    background: Rectangle {
        implicitHeight: 26
        // 标题栏模式与窗口底色一致，系统三键浮在上面看不出接缝
        color: appMenuBar.inTitleBar ? "#101012" : "#1a1a1d"

        // ─── 标题栏模式（Windows 无边框）：空白处按住拖动窗口、双击最大化/还原 ───
        // 事件来源：菜单项以外的空白（内部 ListView 已设 interactive:false，
        // 事件穿透到这里）；自绘三键区域有各自 MouseArea，不会误触拖拽。
        DragHandler {
            enabled: appMenuBar.inTitleBar
            target: null
            onActiveChanged: if (active) root.startSystemMove()
        }
        TapHandler {
            enabled: appMenuBar.inTitleBar
            // 单击标题栏空白 = 点击了非通道窗口区域 → 取消通道选中着色。
            // 与下面的双击最大化互不冲突：双击时单击回调最多多跑一次，
            // 而它只是把 selectedIdx 置 -1，无副作用。
            onTapped: {
                if (root.currentTab === "play" && root.selectedIdx >= 0)
                    root.selectedIdx = -1
            }
            onDoubleTapped: {
                root.visibility = (root.visibility === Window.Maximized)
                                  ? Window.Windowed : Window.Maximized
            }
        }

        // ─── 无边框标题栏内容（仅 Windows）：自绘窗口控制三键（右侧） ───
            Row {
                id: capRow
                visible: appMenuBar.inTitleBar
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                z: 10
                spacing: 4

                Row {
                    visible: appMenuBar.root && (appMenuBar.root._editorShown || appMenuBar.root._mediaShown)
                    spacing: 4
                    height: parent.height

                // ─── 返回主界面（仅媒体分析，最左）──
                Item {
                    visible: appMenuBar.root && appMenuBar.root._titleBarMediaBackShown
                    width: 26; height: parent.height
                    Rectangle {
                        anchors.centerIn: parent
                        width: 16; height: 16; color: backMa.containsMouse ? "#2a2e38" : "transparent"; radius: 3
                        Canvas {
                            anchors.centerIn: parent; width: 16; height: 16
                            property color c: backMa.containsMouse ? "#e8e8ec" : "#c8c8d0"
                            onCChanged: requestPaint()
                            onPaint: {
                                const ctx = getContext("2d"); ctx.reset()
                                ctx.lineWidth = 1.4; ctx.strokeStyle = c; ctx.lineCap = "round"; ctx.lineJoin = "round"
                                ctx.beginPath(); ctx.moveTo(1.2, 7.2); ctx.lineTo(8, 0.8); ctx.lineTo(14.8, 7.2); ctx.stroke()
                                ctx.beginPath(); ctx.moveTo(3.0, 6.6); ctx.lineTo(3.0, 14.8); ctx.lineTo(13.0, 14.8); ctx.lineTo(13.0, 6.6); ctx.stroke()
                            }
                        }
                        MouseArea {
                            id: backMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: { if (appMenuBar.root) appMenuBar.root._onTitleBarMediaBack() }
                        }
                    }
                }

                // ─── 全屏按钮（媒体分析：同时收回所有侧栏；剪辑：切换沉浸）──
                Item {
                    width: 26; height: parent.height
                    readonly property bool im: appMenuBar.root && appMenuBar.root._editorImmersive
                    Rectangle {
                        visible: !parent.im
                        anchors.centerIn: parent
                        width: 14; height: 14
                        color: "transparent"
                        Rectangle { x: 0; y: 0; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 0; y: 0; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; y: 0; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; y: 0; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { x: 0; anchors.bottom: parent.bottom; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 0; anchors.bottom: parent.bottom; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; anchors.bottom: parent.bottom; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; anchors.bottom: parent.bottom; width: 1.4; height: 5; color: "#e8e8ec" }
                    }
                    Rectangle {
                        visible: parent.im
                        anchors.centerIn: parent
                        width: 14; height: 14
                        color: "transparent"
                        Rectangle { x: 5; y: 0; width: 9; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 5; y: 0; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { x: 0; y: 5; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 0; y: 5; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { x: 0; anchors.bottom: parent.bottom; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 0; anchors.bottom: parent.bottom; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; y: 5; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; y: 5; width: 1.4; height: 5; color: "#e8e8ec" }
                    }
                    MouseArea {
                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: { if (appMenuBar.root) appMenuBar.root._onTitleBarFullscreenToggle() }
                    }
                }

                // ─── 左侧栏收起/展开（仅媒体分析）──
                Item {
                    visible: appMenuBar.root && appMenuBar.root._analysisExportShown
                    width: 26; height: parent.height
                    readonly property bool libOpen: appMenuBar.root && !appMenuBar.root._editorLibraryCollapsed
                    Rectangle {
                        anchors.centerIn: parent
                        width: 16; height: 16; radius: 2.5
                        color: "transparent"; border.color: "#e8e8ec"; border.width: 1.4
                    }
                    Rectangle {
                        visible: parent.libOpen
                        anchors.centerIn: parent
                        width: 16; height: 16; radius: 2.5
                        color: "#e8e8ec"; clip: true
                        Rectangle { anchors.top: parent.top; anchors.bottom: parent.bottom
                            anchors.left: parent.left; width: 4; color: "#e8e8ec" }
                    }
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        x: parent.width / 2 - 5.4
                        width: 1.4; height: 13.6
                        color: "#e8e8ec"
                    }
                    MouseArea {
                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: { if (appMenuBar.root) appMenuBar.root._onTitleBarLibraryToggle() }
                    }
                }

                // ─── 右侧栏图标按钮（与 macOS 原生标题栏同款同序）──
                // 左到右：面板开关（方框+靠右竖线，右侧栏打开时右半填充）、沉浸切换（四角括号）、导出（白底最右）
                // 只在剪辑页显示；播放对比只显示导出按钮，其他模块完全不受影响
                Item {
                    width: 26; height: parent.height
                    readonly property bool panelOpen: appMenuBar.root && !appMenuBar.root._editorPanelCollapsed
                    Rectangle {
                        anchors.centerIn: parent
                        width: 16; height: 16; radius: 2.5
                        color: "transparent"; border.color: "#e8e8ec"; border.width: 1.4
                    }
                    // 右侧栏打开时：右侧（竖线右边）白色填充，随圆角裁切
                    Rectangle {
                        visible: parent.panelOpen
                        anchors.centerIn: parent
                        width: 16; height: 16; radius: 2.5
                        color: "#e8e8ec"
                        clip: true
                        Rectangle {
                            anchors.top: parent.top; anchors.bottom: parent.bottom
                            anchors.right: parent.right
                            width: 4
                            color: "#e8e8ec"
                        }
                    }
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        x: parent.width / 2 + 4
                        width: 1.4; height: 13.6
                        color: "#e8e8ec"
                    }
                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { if (appMenuBar.root) appMenuBar.root._onTitleBarEditorPanel() }
                    }
                }
                Item {
                    width: 26; height: parent.height
                    readonly property bool im: appMenuBar.root && appMenuBar.root._editorImmersive
                    Rectangle {
                        visible: !parent.im
                        anchors.centerIn: parent
                        width: 14; height: 14
                        color: "transparent"
                        Rectangle { x: 0; y: 0; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 0; y: 0; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; y: 0; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; y: 0; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { x: 0; anchors.bottom: parent.bottom; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 0; anchors.bottom: parent.bottom; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; anchors.bottom: parent.bottom; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; anchors.bottom: parent.bottom; width: 1.4; height: 5; color: "#e8e8ec" }
                    }
                    Rectangle {
                        visible: parent.im
                        anchors.centerIn: parent
                        width: 14; height: 14
                        color: "transparent"
                        Rectangle { x: 5; y: 0; width: 9; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 5; y: 0; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { x: 0; y: 5; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 0; y: 5; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { x: 0; anchors.bottom: parent.bottom; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { x: 0; anchors.bottom: parent.bottom; width: 1.4; height: 5; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; y: 5; width: 5; height: 1.4; color: "#e8e8ec" }
                        Rectangle { anchors.right: parent.right; y: 5; width: 1.4; height: 5; color: "#e8e8ec" }
                    }
                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { if (appMenuBar.root) appMenuBar.root._onTitleBarEditorImmersive() }
                    }
                }

                }

                // ─── 导出按钮（三个剪辑按钮中最右，紧邻窗口控制键）──
            // 只在剪辑页显示；与 macOS 系统标题栏的导出按钮、剪辑页的导出入口共用
            // editorView.requestExport()。时间线上没有片段时置灰不可点。
            // 点击不再向下传递，避免触发外层标题栏的拖动 / 双击最大化。
            Rectangle {
                id: capExportBtn
                visible: appMenuBar.root && appMenuBar.root._titleBarExportShown
                readonly property bool exportEnabled: appMenuBar.root ? appMenuBar.root._titleBarExportEnabled : false
                width: 46; height: 22
                anchors.verticalCenter: parent.verticalCenter
                radius: 4
                color: exportEnabled ? "#ffffff" : Qt.rgba(1, 1, 1, 0.28)
                MouseArea {
                    id: capExportMa
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: capExportBtn.exportEnabled
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (appMenuBar.root) appMenuBar.root._onTitleBarEditorExport()
                    }
                }
                Text {
                    anchors.centerIn: parent
                    text: qsTr("导出")
                    color: "#111114"
                    font.pixelSize: 12
                    font.weight: Font.Medium
                }
            }

            // 个人中心按钮已从标题栏移除：账号入口统一放在左侧栏底部的用户图标
            //（主界面在左侧导航栏底部，剪辑页在左侧栏底部），见 LeftNavBar.qml /
            // ImageEditorLibrary.qml。

            // 最小化
            Rectangle {
                id: capMinBtn
                width: 32
                height: parent.height
                color: capMinMa.containsMouse ? "#2a2a32" : "transparent"
                Rectangle { width: 10; height: 1.5; anchors.centerIn: parent; color: "#cfcfd2" }
                MouseArea { id: capMinMa; anchors.fill: parent; hoverEnabled: true; onClicked: root.showMinimized() }
            }
            // 最大化 / 还原
            Rectangle {
                id: capMaxBtn
                width: 32
                height: parent.height
                color: capMaxMa.containsMouse ? "#2a2a32" : "transparent"
                // 最大化图标：单方框
                Rectangle {
                    visible: root.visibility !== Window.Maximized
                    width: 10; height: 10; anchors.centerIn: parent
                    color: "transparent"; border.color: "#cfcfd2"; border.width: 1.2
                }
                // 还原图标：前后双方框（后框右上、前框左下）
                // 坐标按 width=32 居中：9 宽图标中心 x=16 → 后框 x=15、前框 x=11
                Rectangle {
                    visible: root.visibility === Window.Maximized
                    x: 14; y: 8; width: 9; height: 9
                    color: capMaxBtn.color; border.color: "#cfcfd2"; border.width: 1.2
                }
                Rectangle {
                    visible: root.visibility === Window.Maximized
                    x: 10; y: 12; width: 9; height: 9
                    color: capMaxBtn.color; border.color: "#cfcfd2"; border.width: 1.2
                }
                MouseArea { id: capMaxMa; anchors.fill: parent; hoverEnabled: true
                    onClicked: root.visibility = (root.visibility === Window.Maximized) ? Window.Windowed : Window.Maximized }
            }
            // 关闭
            Rectangle {
                id: capCloseBtn
                width: 32
                height: parent.height
                color: capCloseMa.containsMouse ? "#e81123" : "transparent"
                Rectangle { width: 12; height: 1.5; anchors.centerIn: parent; rotation: 45;  color: capCloseMa.containsMouse ? "#ffffff" : "#cfcfd2" }
                Rectangle { width: 12; height: 1.5; anchors.centerIn: parent; rotation: -45; color: capCloseMa.containsMouse ? "#ffffff" : "#cfcfd2" }
                MouseArea { id: capCloseMa; anchors.fill: parent; hoverEnabled: true; onClicked: root.close() }
            }
        }


        // ─── 无边框：窗口顶边 + 顶部左右角的缩放条（其余边在 root 层） ───
        ResizeEdge { root: root; edges: Qt.TopEdge; anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top; anchors.leftMargin: 10; anchors.rightMargin: 10; height: 5; z: 20; visible: appMenuBar.inTitleBar }
        ResizeEdge { root: root; edges: Qt.TopEdge | Qt.LeftEdge;  anchors.left: parent.left;  anchors.top: parent.top; width: 10; height: 10; z: 21; visible: appMenuBar.inTitleBar }
        ResizeEdge { root: root; edges: Qt.TopEdge | Qt.RightEdge; anchors.right: parent.right; anchors.top: parent.top; width: 10; height: 10; z: 21; visible: appMenuBar.inTitleBar }

        // 底部 1px 细分隔线，与下方内容区过渡
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1
            color: "#2c2c32"
        }
    }

    // ─── 标题栏公告（仅 Windows 无边框模式；macOS 走原生 overlay）─────────
    // 【为什么放这里而不是 background 里】background 的 parent 不是 MenuBar
    // 本身，写 parent.width 取到的宽度/坐标系都不对（实测公告跑到最左边、
    // 压住"文件"菜单项）。挂在 MenuBar 根层级，用 appMenuBar.width 定位才准。
    // 显隐：仅「播放对比」tab（与 macOS 端 NoticeBar 桥同一语义）。
    // 行为：放得下居中静止；放不下左右往复滚动，两端各停 1.2s。
    Item {
        id: titleNotice
        visible: appMenuBar.inTitleBar && appMenuBar.root
                 && appMenuBar.root.currentTab === "play"
        enabled: false                        // 鼠标穿透：不影响拖拽/双击最大化
        parent: appMenuBar                    // 明确挂在 MenuBar 根上
        anchors.top: appMenuBar.top
        height: appMenuBar.height
        // 【左右双锚，不做任何宽度计算】此前无论 x 计算还是 horizontalCenter+width，
        // 都依赖 width 在窗口尺寸变化时同步重算；最大化/还原时该重算不同步
        // （表现为最大化后不居中、还原也不回正，只有重启才对）。
        // 改成 left/right 双锚后，宽度由布局系统在每次尺寸变化时自动推导，
        // 天然居中且永不漂移。
        anchors.left: parent.left
        anchors.leftMargin: 190               // 避开左侧菜单项
        anchors.right: parent.right
        anchors.rightMargin: appMenuBar.rightControlsW + 12   // 避开右侧按钮区（导出 / 右侧栏 / 个人中心 / 窗口三键，宽度自动计算）
        clip: true

        readonly property string text: "打分原则: 相对分更重要，完全符合提示词无物理问题五分，三个视频中更差的要多扣更多分，体现出好坏。"
        readonly property int textW: noticeTxt.implicitWidth
        readonly property bool scrolling: textW > width
        property real offset: 0
        property bool dirRight: false
        property bool paused: false
        // ─── 呼吸相位：与 mac 端同一套算法，保证两端观感一致 ───
        // 2.6 秒一个明暗循环；由 breathTimer 推进，文字颜色随之插值。
        property real phase: 0
        readonly property real breathK: (Math.sin(phase) + 1) * 0.5   // 0…1
        // 亮黄 ⇄ 琥珀橙插值（同 mac：r .72→1.0, g .45→.835, b .10→.29）
        readonly property color breathColor: Qt.rgba(0.72 + 0.28 * breathK,
                                                     0.45 + 0.385 * breathK,
                                                     0.10 + 0.19 * breathK, 1)
        // 静止时让文字自身居中：offset = (容器宽 - 文字宽)/2。
        // 【上一版 bug】静止时 offset 置 0 → 文字贴容器左边缘，看着像"没居中"。
        readonly property real restOffset: Math.max(0, (width - textW) / 2)

        onWidthChanged: {
            // 尺寸突变（最大化/还原）时重置滚动状态，
            // 否则旧的 offset/dirRight 会基于旧宽度继续跑，看起来"没居中"。
            dirRight = false
            paused = false
            recompute()
        }
        Component.onCompleted: recompute()
        function recompute() {
            offset = scrolling ? (dirRight ? (width - textW) : restOffset) : restOffset
        }

        Text {
            id: noticeTxt
            anchors.verticalCenter: parent.verticalCenter
            x: titleNotice.offset
            text: titleNotice.text
            font.pixelSize: 13
            font.weight: Font.Medium
            // 呼吸色：随 phase 在亮黄与琥珀橙之间往复（同 mac 端）
            color: titleNotice.breathColor
            // 极轻投影：暗相位下不糊进深色标题栏，仅作可读性保底
            style: Text.Raised
            styleColor: Qt.rgba(0, 0, 0, 0.35)
            elide: Text.ElideNone
        }

        // 呼吸驱动：20fps 推进相位（与 mac 端 tick 同频）。
        // 只在可见且处于播放对比 tab 时运行，切走即停，不空耗 CPU。
        Timer {
            interval: 50
            running: titleNotice.visible
            repeat: true
            onTriggered: {
                titleNotice.phase += (1.0 / 20.0) / 2.6 * 2.0 * Math.PI
                if (titleNotice.phase > 2.0 * Math.PI)
                    titleNotice.phase -= 2.0 * Math.PI
            }
        }

        Timer {
            interval: 30
            running: titleNotice.scrolling && titleNotice.visible && !titleNotice.paused
            repeat: true
            onTriggered: {
                if (!titleNotice.dirRight) {
                    titleNotice.offset -= 1
                    // 向左滚到末尾：文字右端与容器右端对齐
                    if (titleNotice.offset <= titleNotice.width - titleNotice.textW) {
                        titleNotice.offset = titleNotice.width - titleNotice.textW
                        titleNotice.dirRight = true
                        titleNotice.paused = true
                        pauseTimer.restart()
                    }
                } else {
                    titleNotice.offset += 1
                    // 回滚到起点：恢复居中位置（原来写死 0 → 会跳到左边缘）
                    if (titleNotice.offset >= titleNotice.restOffset) {
                        titleNotice.offset = titleNotice.restOffset
                        titleNotice.dirRight = false
                        titleNotice.paused = true
                        pauseTimer.restart()
                    }
                }
            }
        }
        Timer {
            id: pauseTimer
            interval: 1200
            repeat: false
            onTriggered: titleNotice.paused = false
        }
    }

    delegate: MenuBarItem {
        id: mbItem
        implicitHeight: 26
        padding: 0
        // 调试：标题栏菜单输入可达性（Windows 无边框排查用）
        onPressed: console.log("[TitleBar] 菜单按钮按下:", mbItem.text)
        leftPadding: 5                       // 标题栏模式收紧（原 10）：给中间公告腾出宽度
        rightPadding: 5
        topPadding: 0
        bottomPadding: 0

        // 【禁止悬停切换下拉】Qt 的 MenuBar 内部连接了
        // hoveredChanged → onItemHovered：一旦有菜单展开，鼠标滑过相邻项
        // 就会自动切换下拉。把 hoverEnabled 关掉后该链路失效，
        // 展开/收起/切换完全由点击驱动（C++ triggered → onItemTriggered）。
        // 视觉 hover 反馈由下方自有 HoverHandler 提供，不受影响。
        hoverEnabled: false
        HoverHandler { id: mbHover }

        // 登录项特判：点击直接弹登录/个人信息对话框（其下拉在 loginMenu 的
        // aboutToShow 中被即时收起，永不展示）。
        // 其余菜单【不要】手动 toggle：C++ MenuBar 已连接
        // triggered → onItemTriggered 负责展开/收起；QML 再手动 open/close
        // 会双重触发，表现为"点击后菜单立即缩回去"（Windows 实测）。
        // 【macOS 保护】本 delegate 只在 Windows 自绘菜单栏下生效（inTitleBar=true）。
        // macOS 顶部菜单栏走系统 NSMenu，MenuBarItem.onClicked 永远不会被触发；
        // 但加 !inTitleBar 守卫避免 macOS 误触任何菜单的回调。
        onClicked: {
            if (mbItem.menu === loginMenu && inTitleBar)
                root._toggleLoginDialog()
        }

        contentItem: Text {
            text: mbItem.text
            color: mbItem.highlighted || mbHover.hovered ? "#ffffff" : "#cfcfd2"
            font.pixelSize: 12
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            // 去掉 Qt 默认的 "&" 助记键下划线样式带来的视觉噪点
            textFormat: Text.PlainText
            renderType: Text.NativeRendering
        }

        background: Rectangle {
            implicitHeight: 26
            // highlighted = 当前 Menu 已展开；mbHover.hovered = 鼠标悬停
            //（hoverEnabled 已关闭，视觉悬停改走自有 HoverHandler）
            color: mbItem.highlighted ? "#3a3a45"
                   : mbHover.hovered  ? "#2a2a32"
                                      : "transparent"
            radius: 3
        }
    }

    DarkMenu {
        id: fileMenu
        title: qsTr("文件")
        DarkMenuItem {
            id: miQuit
            text: qsTr("退出 PlayerX")
            onTriggered: Qt.quit()
        }
    }

    // 顶部菜单按模块平铺（每个模块一个顶级 DarkMenu，最深两级）：
    //   文件 / 播放对比 / YUV 分析 / 码流分析 / 通用（开发者模式 + 自动更新） / 帮助 / 登录
    // 系统菜单为原生 NSMenu / Win32 菜单渲染，不接受自定义深色 delegate —— 这是
    // macOS 标准外观，与系统其他应用一致。

    // ═══ 播放对比（模块设置 + 打开入口 + 评分数据）═══════════════════════════════
    DarkMenu {
        id: playCompareMenu
        title: qsTr("播放对比")

        // 打开视频文件（多路视频，进入播放对比）
        DarkMenuItem {
            id: miOpenFile
            text: qsTr("打开文件…")
            enabled: Engine.fileCount < 9
            onTriggered: addDialog.open()
        }
        // 合并入口：单入口同时支持"打开文件夹"（勾选1路）和"多组对比"（勾选≥2路）
        DarkMenuItem {
            id: miOpenFolder
            text: qsTr("打开文件夹…")
            onTriggered: multiGroupDialog.showAndRefresh()
        }
        DarkMenuSeparator {}

        // ── 布局 ▶ ──（4 种多路布局，互斥单选）
        // 不用 Repeater：macOS 全局菜单对动态实例化的 MenuItem 支持不稳定，
        // 显式声明每一项最稳，且和 multiLayoutNames/Values（[1,2,3,4]）一一对应。
        DarkMenu {
            title: qsTr("布局")
            DarkMenuItem {
                text: qsTr("1×N 横排")
                checked: Engine.layoutMode === 1
                onTriggered: { Engine.layoutMode = 1; root.lastMultiLayout = 1 }
            }
            DarkMenuItem {
                text: qsTr("2×2")
                checked: Engine.layoutMode === 2
                onTriggered: { Engine.layoutMode = 2; root.lastMultiLayout = 2 }
            }
            DarkMenuItem {
                text: qsTr("2×3")
                checked: Engine.layoutMode === 3
                onTriggered: { Engine.layoutMode = 3; root.lastMultiLayout = 3 }
            }
            DarkMenuItem {
                text: qsTr("3×3")
                checked: Engine.layoutMode === 4
                onTriggered: { Engine.layoutMode = 4; root.lastMultiLayout = 4 }
            }
        }

        // ── 画面靠拢 ▶ ──（多路竖屏对比时压缩画面之间的黑边，默认关闭）
        // 黑边是"保持宽高比不失真"的正确结果，所以做成可选开关而非改布局：
        // 只把各路画面整体朝网格中心平移，不改 cell 尺寸/比例/间距，
        // 与手机比例锁定、评分、拖拽重排、选中框等既有逻辑完全正交。
        DarkMenu {
            title: qsTr("画面靠拢")
            DarkMenuItem {
                text: qsTr("关闭（默认）")
                checked: root.gatherStrength <= 0
                onTriggered: root.gatherStrength = 0
            }
            DarkMenuSeparator {}
            DarkMenuItem {
                text: qsTr("适度 (0.5)")
                checked: Math.abs(root.gatherStrength - 0.5) < 1e-3
                onTriggered: root.gatherStrength = 0.5
            }
            DarkMenuItem {
                text: qsTr("贴紧 (1.0)")
                checked: Math.abs(root.gatherStrength - 1.0) < 1e-3
                onTriggered: root.gatherStrength = 1.0
            }
            DarkMenuSeparator {}
            DarkMenuItem {
                text: qsTr("逐级靠拢 ( Shift+[ )")
                enabled: root.gatherStrength < 1.0
                onTriggered: root.gatherStrength = Math.min(1.0, root.gatherStrength + 0.25)
            }
            DarkMenuItem {
                text: qsTr("逐级散开 ( Shift+] )")
                enabled: root.gatherStrength > 0
                onTriggered: root.gatherStrength = Math.max(0, root.gatherStrength - 0.25)
            }
        }

        // ── 导出对比视频… ──（单入口，点击弹出设置浮层面板）
        // 导出是「多参数组合 + 配好再一次性执行」：方式、滑动速度、参考图，
        // 将来还有编号/水印/码率。用逐级展开的 NSMenu 表达会导致点一项菜单
        // 就关、看不到当前参数组合、连续参数被迫离散化、每加一项设置多一层。
        // 故菜单里只留这一个带省略号的入口，参数全部收敛到浮层面板。
        DarkMenuItem {
            text: qsTr("导出对比视频…")
            enabled: Engine.fileCount > 0
            onTriggered: root.openCompareExportPanel()
        }

        // ── 播放速度 ▶ ──（5 个常用档位 + 减速/加速/重置）
        // 同样不用 Repeater，原因同上。
        DarkMenu {
            title: qsTr("播放速度")
            DarkMenuItem {
                text: qsTr("0.25x")
                checked: Math.abs(Engine.speed - 0.25) < 1e-3
                enabled: Engine.fileCount > 0
                onTriggered: Engine.setSpeed(0.25)
            }
            DarkMenuItem {
                text: qsTr("0.5x")
                checked: Math.abs(Engine.speed - 0.5) < 1e-3
                enabled: Engine.fileCount > 0
                onTriggered: Engine.setSpeed(0.5)
            }
            DarkMenuItem {
                text: qsTr("1.0x （正常）")
                checked: Math.abs(Engine.speed - 1.0) < 1e-3
                enabled: Engine.fileCount > 0
                onTriggered: Engine.setSpeed(1.0)
            }
            DarkMenuItem {
                text: qsTr("1.5x")
                checked: Math.abs(Engine.speed - 1.5) < 1e-3
                enabled: Engine.fileCount > 0
                onTriggered: Engine.setSpeed(1.5)
            }
            DarkMenuItem {
                text: qsTr("2.0x")
                checked: Math.abs(Engine.speed - 2.0) < 1e-3
                enabled: Engine.fileCount > 0
                onTriggered: Engine.setSpeed(2.0)
            }
            DarkMenuSeparator {}
            DarkMenuItem {
                text: qsTr("减速 ( - )")
                enabled: Engine.fileCount > 0
                onTriggered: Engine.adjustSpeed(-1)
            }
            DarkMenuItem {
                text: qsTr("加速 ( = )")
                enabled: Engine.fileCount > 0
                onTriggered: Engine.adjustSpeed(+1)
            }
            DarkMenuItem {
                text: qsTr("重置为 1.0x ( 0 )")
                enabled: Engine.fileCount > 0
                onTriggered: Engine.resetSpeed()
            }
        }

        // ── 测试配置 ▶ ──（评分测试相关配置）
        //  · 自定义：功能待定，先占位（置灰不可点）；
        //  · 恢复默认：把当前模式远程"接受"来的临时覆盖清掉，
        //    回到跟随软件的内置默认配置（Resources/default_configs/<mode>.json），
        //    带二次确认对话框，确认后右下角 toast 反馈。
        DarkMenu {
            title: qsTr("测试配置")
            DarkMenuItem {
                text: qsTr("自定义")
                enabled: false   // 功能待定义，先占位
            }
            DarkMenuItem {
                text: qsTr("恢复默认")
                enabled: (typeof Rating !== "undefined") && Rating.currentMode && Rating.currentMode !== "off"
                onTriggered: restoreDefaultConfirmDialog.open()
            }
            DarkMenuSeparator {}
            // 清空「播放对比 / 多组对比」记住的全部文件夹历史（所有模式），
            // 避免历史堆积到上限后新导入的路被静默丢弃。带二次确认。
            DarkMenuItem {
                text: qsTr("清除多路历史记录")
                onTriggered: clearHistoryConfirmDialog.open()
            }
        }

        DarkMenuSeparator {}

        // ── 滑动对比（仅 2 路视频可用，B 快捷键联动）──
        DarkMenuItem {
            text: qsTr("滑动对比 (B)")
            checked: root.compareSliderActive
            enabled: root.compareSliderAvailable || root.compareSliderActive
            onTriggered: RatingLogic._toggleCompareSlider()
        }

        // ── 通道信息显示（C 快捷键联动）──
        DarkMenuItem {
            text: qsTr("通道信息 (C)")
            checked: root.globalChannelVisible
            onTriggered: {
                if (root.fullscreenSuppressChannel) {
                    root.fullscreenSuppressChannel = false
                    root.globalChannelVisible = true
                } else {
                    root.globalChannelVisible = !root.globalChannelVisible
                }
            }
        }

        // ── 视频信息显示（V 快捷键联动）──
        DarkMenuItem {
            text: qsTr("视频信息 (V)")
            checked: root.globalInfoVisible
            onTriggered: {
                if (root.fullscreenSuppressInfo) {
                    root.fullscreenSuppressInfo = false
                    root.globalInfoVisible = true
                } else {
                    root.globalInfoVisible = !root.globalInfoVisible
                }
            }
        }

        // ── 单路悬停控制条（与下方自绘菜单同步，无快捷键）──
        DarkMenuItem {
            text: qsTr("单路悬停控制条")
            checked: root.singleControlsHoverEnabled
            onTriggered: root.singleControlsHoverEnabled = !root.singleControlsHoverEnabled
        }

        // ── 自动重播（播放结束后无缝从头继续）──
        // 默认开启；关闭时回退到旧行为：播放结束停在最后一帧。
        DarkMenuItem {
            text: qsTr("自动重播")
            checked: Engine.loopEnabled
            onTriggered: Engine.loopEnabled = !Engine.loopEnabled
        }

        DarkMenuSeparator {}

        // 评分数据：查看/导出/清空本地 CSV（播放对比模块的评测数据）
        DarkMenuItem {
            id: miRatings
            text: qsTr("评分数据…")
            onTriggered: ratingsDialog.open()
        }
    }

    // ═══ YUV 分析（模块打开入口 + 设置）══════════════
    DarkMenu {
        id: yuvMenu
        title: qsTr("YUV 分析")
        // 打开 .yuv / .y4m 裸数据文件（带分辨率/格式参数，进入 YUV 分析）
        DarkMenuItem {
            text: qsTr("打开 YUV 文件…")
            onTriggered: root.openYuvFileDialog()
        }
        // 打开文件夹并递归扫描 .yuv / .y4m
        DarkMenuItem {
            text: qsTr("打开 YUV 文件夹…")
            onTriggered: root.openYuvFolderDialog()
        }
        DarkMenuSeparator {}

        // ── 块大小 ▶ ──（像素块统计 / 悬浮矩阵的对齐块大小，16/32/64 互斥）
        DarkMenu {
            title: qsTr("块大小")
            DarkMenuItem {
                text: qsTr("16×16")
                checked: YuvBridge.blockSize === 16
                onTriggered: YuvBridge.blockSize = 16
            }
            DarkMenuItem {
                text: qsTr("32×32")
                checked: YuvBridge.blockSize === 32
                onTriggered: YuvBridge.blockSize = 32
            }
            DarkMenuItem {
                text: qsTr("64×64")
                checked: YuvBridge.blockSize === 64
                onTriggered: YuvBridge.blockSize = 64
            }
        }

        DarkMenuSeparator {}

        // ── 内嵌操作 ▶ ──（渲染区底部内嵌控制条的可见性开关）
        // 默认不勾选 = 隐藏内嵌控制条（避免遮挡画面），让用户专注分析；
        // 勾选后，hover 画面时控制条淡入显示。
        // （语义：checked = "悬浮控制条可见"，与设置项 inlineControlsHidden 取反）
        DarkMenuItem {
            text: qsTr("内嵌悬浮控制条")
            checked: !YuvBridge.inlineControlsHidden
            onTriggered: YuvBridge.inlineControlsHidden = YuvBridge.inlineControlsHidden ? false : true
        }

        // ── 路径信息 ──（画面左上角序号+文件名+帧号，V / C 切换）
        DarkMenuItem {
            text: qsTr("路径信息 (V)")
            checked: YuvBridge.slotInfoVisible
            onTriggered: YuvBridge.requestToggleSlotInfo()
        }

        // ── YUV 值面板 ──（hover 视频时弹出的像素矩阵浮窗 + avg/min/max 统计）
        // 默认勾选 = 显示；V 与路径信息一同切换。
        DarkMenuItem {
            text: qsTr("YUV 值面板 (V)")
            checked: YuvBridge.pixelInfoVisible
            onTriggered: YuvBridge.pixelInfoVisible = YuvBridge.pixelInfoVisible ? false : true
        }

        // ── 差异检测 ──（仅两路时生效；检测到差异自动暂停并在底部栏提示）
        // 默认勾选 = 开启；仅两路 YUV 对比时有意义。
        DarkMenuItem {
            text: qsTr("差异检测")
            checked: YuvBridge.diffDetectEnabled
            onTriggered: YuvBridge.diffDetectEnabled = !YuvBridge.diffDetectEnabled
        }

        // ── 色度插值 ▶ ──（4:2:0/4:2:2 色度上采样算法，3 档互斥单选）
        // 默认 Nearest Neighbor = 像素级分析标准（展示编码器实际存储的原始色度值）
        DarkMenu {
            title: qsTr("色度插值")
            DarkMenuItem {
                text: qsTr("Nearest Neighbor")
                checked: YuvBridge.chromaInterpolation === 0
                onTriggered: YuvBridge.chromaInterpolation = 0
            }
            DarkMenuItem {
                text: qsTr("Bilinear")
                checked: YuvBridge.chromaInterpolation === 1
                onTriggered: YuvBridge.chromaInterpolation = 1
            }
            DarkMenuItem {
                text: qsTr("Bicubic")
                checked: YuvBridge.chromaInterpolation === 2
                onTriggered: YuvBridge.chromaInterpolation = 2
            }
        }

        // ── 颜色转换 ▶ ──（YUV→RGB 色彩矩阵与值域范围，6 档互斥单选）
        // 默认 ITU-R BT.709 limited range = 现代高清标准
        DarkMenu {
            title: qsTr("颜色转换")
            DarkMenuItem {
                text: qsTr("ITU-R BT.709")
                checked: YuvBridge.colorConversion === 0
                onTriggered: YuvBridge.colorConversion = 0
            }
            DarkMenuItem {
                text: qsTr("ITU-R BT.709 Full Range")
                checked: YuvBridge.colorConversion === 1
                onTriggered: YuvBridge.colorConversion = 1
            }
            DarkMenuItem {
                text: qsTr("ITU-R BT.601")
                checked: YuvBridge.colorConversion === 2
                onTriggered: YuvBridge.colorConversion = 2
            }
            DarkMenuItem {
                text: qsTr("ITU-R BT.601 Full Range")
                checked: YuvBridge.colorConversion === 3
                onTriggered: YuvBridge.colorConversion = 3
            }
            DarkMenuItem {
                text: qsTr("ITU-R BT.2020")
                checked: YuvBridge.colorConversion === 4
                onTriggered: YuvBridge.colorConversion = 4
            }
            DarkMenuItem {
                text: qsTr("ITU-R BT.2020 Full Range")
                checked: YuvBridge.colorConversion === 5
                onTriggered: YuvBridge.colorConversion = 5
            }
        }

        // ── 多通道同步帧率 ▶ ──（多路同时播放时的统一渲染帧率，互斥单选）
        // 多路分辨率/帧率不同时，用固定帧率 + 预解码缓冲保证同步推进；
        // 单通道播放不受影响（按文件自身 fps）。
        DarkMenu {
            title: qsTr("多通道同步帧率")
            DarkMenuItem {
                text: qsTr("15 fps")
                checked: YuvBridge.syncFps === 15
                onTriggered: YuvBridge.syncFps = 15
            }
            DarkMenuItem {
                text: qsTr("24 fps")
                checked: YuvBridge.syncFps === 24
                onTriggered: YuvBridge.syncFps = 24
            }
            DarkMenuItem {
                text: qsTr("25 fps")
                checked: YuvBridge.syncFps === 25
                onTriggered: YuvBridge.syncFps = 25
            }
            DarkMenuItem {
                text: qsTr("30 fps（默认）")
                checked: YuvBridge.syncFps === 30
                onTriggered: YuvBridge.syncFps = 30
            }
            DarkMenuItem {
                text: qsTr("60 fps")
                checked: YuvBridge.syncFps === 60
                onTriggered: YuvBridge.syncFps = 60
            }
        }

        // ── 布局方式 ──（多路 YUV 的排列模式，互斥单选）
        DarkMenu {
            title: qsTr("布局方式")
            DarkMenuItem {
                text: qsTr("自动（自适应网格，默认）")
                checked: yuvView && yuvView.layoutMode === "auto"
                onTriggered: { if (yuvView) yuvView.layoutMode = "auto" }
            }
            DarkMenuItem {
                text: qsTr("轮播（单通道，Ctrl+↑↓ 切换）")
                checked: yuvView && yuvView.layoutMode === "carousel"
                onTriggered: { if (yuvView) yuvView.layoutMode = "carousel" }
            }
            DarkMenuItem {
                text: qsTr("横排（水平排列）")
                checked: yuvView && yuvView.layoutMode === "horizontal"
                onTriggered: { if (yuvView) yuvView.layoutMode = "horizontal" }
            }
            DarkMenuItem {
                text: qsTr("网格（块状排列）")
                checked: yuvView && yuvView.layoutMode === "grid"
                onTriggered: { if (yuvView) yuvView.layoutMode = "grid" }
            }

            DarkMenuSeparator {}

            // 网格列数设置（仅对网格模式有效，0=自动）
            DarkMenu {
                title: qsTr("网格列数")
                DarkMenuItem {
                    text: qsTr("自动（2路2列，3路3列，4路2列…）")
                    checked: yuvView && yuvView.gridColumns === 0
                    onTriggered: { if (yuvView) yuvView.gridColumns = 0 }
                }
                DarkMenuItem {
                    text: qsTr("2 列")
                    checked: yuvView && yuvView.gridColumns === 2
                    onTriggered: { if (yuvView) yuvView.gridColumns = 2 }
                }
                DarkMenuItem {
                    text: qsTr("3 列")
                    checked: yuvView && yuvView.gridColumns === 3
                    onTriggered: { if (yuvView) yuvView.gridColumns = 3 }
                }
                DarkMenuItem {
                    text: qsTr("4 列")
                    checked: yuvView && yuvView.gridColumns === 4
                    onTriggered: { if (yuvView) yuvView.gridColumns = 4 }
                }
            }
        }
    }

    // ═══ 媒体剪辑（模块打开入口 + 设置）══════════════
    DarkMenu {
        id: imageMenu
        title: qsTr("媒体剪辑")
        // 打开图片文件
        DarkMenuItem {
            text: qsTr("打开图片 / 视频文件…")
            onTriggered: root.openImageFileDialog()
        }
        // 打开文件夹并递归扫描图片
        DarkMenuItem {
            text: qsTr("打开图片文件夹…")
            onTriggered: root.openImageFolderDialog()
        }

        DarkMenuSeparator {}

        // ── 内嵌信息条 ──（画面内侧绝对路径+分辨率 overlay，C 快捷键也可切换）
        // 默认勾选 = 显示
        // 注意：checkable MenuItem 在 onTriggered 触发前已自动翻转 checked，
        // 所以不能用 !checked（会翻回原值），必须直接用 imageView.imageInfoVisible 取反。
        DarkMenuItem {
            text: qsTr("内嵌信息条")
            checked: imageView.imageInfoVisible
            onTriggered: imageView.imageInfoVisible = !imageView.imageInfoVisible
        }

        // ── 渲染模式 ──（顶部下拉切换，默认 standard = 物理像素级渲染）
        DarkMenu {
            title: qsTr("渲染模式")
            DarkMenuItem {
                text: qsTr("标准（物理像素级，默认）")
                checked: imageView.renderMode === "standard"
                onTriggered: imageView.renderMode = "standard"
            }
            DarkMenuItem {
                text: qsTr("平滑（双三次插值）")
                checked: imageView.renderMode === "smooth"
                onTriggered: imageView.renderMode = "smooth"
            }
            DarkMenuItem {
                text: qsTr("像素级（最近邻，逐像素分析）")
                checked: imageView.renderMode === "pixel"
                onTriggered: imageView.renderMode = "pixel"
            }
        }

        // ── 查看布局 ▶ ──（原底部「更多」面板的排列方式，互斥单选）
        // 切换查看布局的同时也决定导出拼图的行列。
        DarkMenu {
            title: qsTr("查看布局")
            DarkMenuItem {
                text: qsTr("自动")
                checked: imageView.layoutMode === "auto"
                onTriggered: imageView.layoutMode = "auto"
            }
            DarkMenuItem {
                text: qsTr("网格")
                checked: imageView.layoutMode === "grid"
                onTriggered: imageView.layoutMode = "grid"
            }
            DarkMenuItem {
                text: qsTr("横排")
                checked: imageView.layoutMode === "horizontal"
                onTriggered: imageView.layoutMode = "horizontal"
            }
            DarkMenuItem {
                text: qsTr("轮播")
                checked: imageView.layoutMode === "carousel"
                onTriggered: imageView.layoutMode = "carousel"
            }
            DarkMenuSeparator {}
            DarkMenuItem {
                text: qsTr("自由画布（默认，可拖动/吸附/对齐）")
                checked: imageView.layoutMode === "canvas"
                onTriggered: imageView.layoutMode = "canvas"
            }
        }

        // ── 网格列数 ▶ ──（auto / grid 模式下同时决定查看网格与拼图列数）
        DarkMenu {
            title: qsTr("网格列数")
            DarkMenuItem {
                text: qsTr("自动（默认）")
                checked: imageView.gridColumns === 0
                onTriggered: imageView.gridColumns = 0
            }
            DarkMenuItem {
                text: qsTr("2 列")
                checked: imageView.gridColumns === 2
                onTriggered: imageView.gridColumns = 2
            }
            DarkMenuItem {
                text: qsTr("3 列")
                checked: imageView.gridColumns === 3
                onTriggered: imageView.gridColumns = 3
            }
            DarkMenuItem {
                text: qsTr("4 列")
                checked: imageView.gridColumns === 4
                onTriggered: imageView.gridColumns = 4
            }
        }

        DarkMenuSeparator {}

        // ── 拼图导出… ──（单入口，点击弹出设置浮层面板）
        // 与「导出对比视频…」同一套交互：菜单只留带省略号的入口，间距 Slider、
        // 编号、导出格式全部收敛到面板一屏可见，面板保留可反复改参数再导。
        DarkMenuItem {
            text: qsTr("拼图导出…")
            enabled: ImageBridge.slotCount > 0
            onTriggered: root.openComposeExportPanel()
        }
    }

    // ═══ 码流分析（暂未实现，仅留占位提示）══════════════
    DarkMenu {
        id: streamMenu
        title: qsTr("码流分析")
        DarkMenuItem {
            text: qsTr("暂未实现")
            enabled: false
        }
    }

    // ═══ 通用（跨模块：关闭视频 + 日志 + 开发者模式 + 自动更新）══════════════
    DarkMenu {
        id: generalMenu
        title: qsTr("通用")

        // 一次性关闭所有视频（与单路 ✕ 一致；已去除二次确认，直接清空）
        DarkMenuItem {
            id: miCloseAll
            text: qsTr("关闭所有视频")
            enabled: Engine.fileCount > 0
            onTriggered: Engine.closeAll()
        }
        // 打开日志目录（排查问题用：每次启动在 <CacheLocation>/logs/ 下生成日志）
        DarkMenuItem {
            text: qsTr("打开日志目录")
            onTriggered: Fs.revealInFileManager(Fs.appLogDir())
        }
        DarkMenuSeparator {}

        // ── 开发者模式 ──（每次启动一律不勾选，不记忆）
        // 勾选后：模式选择菜单 / 评分数据面板 Tab 中显示「测试模式」；
        // 不勾选：测试模式隐藏。仅本次会话有效，重启恢复不勾选。
        DarkMenuItem {
            text: qsTr("开发者模式")
            checked: root.developerMode
            onTriggered: root._setDeveloperMode(!root.developerMode)
        }

        // ── 自动更新 ──（默认不勾选）
        // 勾选：重启软件后自动检测并下载安装新版本，全程无需点击；
        // 不勾选：维持原逻辑 —— 右上角胶囊提醒，用户手动选择更新。
        DarkMenuItem {
            text: qsTr("自动更新")
            checked: root.autoUpdate
            onTriggered: root._setAutoUpdate(!root.autoUpdate)
        }
    }

    DarkMenu {
        id: helpMenu
        title: qsTr("帮助")
        // 动态首项：仅在检测到新版本时显示，作为"系统全局菜单"下的兜底入口
        // —— macOS 顶端原生菜单不允许塞自定义控件，所以这里给一份纯 MenuItem。
        DarkMenuItem {
            id: miUpdateAvailable
            visible: Updater.updateAvailable
            height: visible ? implicitHeight : 0
            text: qsTr("⬆ 安装新版本 %1…").arg(Updater.latestVersion)
            onTriggered: updateDialog.open()
        }
        DarkMenuSeparator { visible: miUpdateAvailable.visible }
        DarkMenuItem {
            text: qsTr("检查更新…")
            onTriggered: { updateDialog.userInitiated = true; Updater.checkForUpdates(false) }
        }
        DarkMenuSeparator {}
        DarkMenuItem {
            text: qsTr("快捷键…")
            onTriggered: shortcutsAboutDialogs.openShortcuts()
        }
        DarkMenuSeparator {}
        DarkMenuItem {
            text: qsTr("教程…")
            // 占位 URL 见 root.tutorialUrl；点击后用系统默认浏览器打开
            onTriggered: {
                if (!Qt.openUrlExternally(root.tutorialUrl)) {
                    console.warn("[Help] 无法打开教程链接：", root.tutorialUrl)
                }
            }
        }
        DarkMenuSeparator {}
        DarkMenuItem {
            text: qsTr("关于 PlayerX")
            onTriggered: shortcutsAboutDialogs.openAbout()
        }
    }

    // ─── 登录（已停用，保留定义）───────────────────────────────────
    // 【当前状态】本菜单项已从上方的 menus 列表移除，不再生成顶部按钮。
    // 账号入口：macOS 有系统标题栏右侧的个人中心按钮（PXProfileBtnView）；
    // Windows 顶栏的自绘个人中心按钮已移除，两个平台的账号入口都在左侧栏底部的用户图标。
    // 【为什么保留而不删】定义保留、零成本：内部 DarkMenuItem 与
    // root._toggleLoginDialog 的连线完整，将来任一端入口失效可一行接回；
    // 同时避免 C++ 侧（installLoginMenuSuppressor 按标题匹配登录菜单）
    // 出现悬空引用。未登录显示「登录」，已登录显示评分人名字。
        //
        // 【Windows 隐藏，macOS 保留】顶部此前同时出现两个登录入口：
        // 本菜单项（显示评分人名字）+ 右侧的个人中心按钮。
        // 二者调用同一逻辑（root._toggleLoginDialog / _openLoginDialogFromNative）。
        // 只隐藏本项的"布局"，逻辑全部保留：
        //   · Windows（inTitleBar）：入口在左侧栏底部的用户图标 → 本项隐藏；
        //   · macOS：自绘区不显示，本菜单项是唯一登录入口 → 必须保留，
        //     否则 macOS 无法登录（C++ installLoginMenuSuppressor 也依赖它）。
        DarkMenu {
            id: loginMenu
            title: root._loggedIn ? Rating.currentUser : qsTr("登录")
        // Windows/Linux（QML 菜单）：C++ MenuBar 点击菜单项时会无条件 popup
        // 本菜单，这里在 aboutToShow 阶段立即收起 → 永不出现下拉，
        // 与 macOS 原生 NSMenuDelegate cancelTracking 拦截同语义。
        // aboutToShow 于弹窗实际显示前发出，此时收起不会产生可见闪烁。
        onAboutToShow: close()
        DarkMenuItem {
            text: root._loggedIn ? qsTr("个人信息…") : qsTr("登录…")
            onTriggered: root._toggleLoginDialog()
        }
    }
}
