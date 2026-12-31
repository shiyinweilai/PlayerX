// ImageEditorLibrary.qml — 素材库（工作区左侧）
//
// 素材库就是图片模块的文件列表（由外层的图片视图保存）。
//   · 导入：打开文件 / 文件夹，或把文件从访达拖进来
//   · 每个素材显示缩略图、名称和时长；点击选中后右侧显示它的基本信息
//   · 加入时间线：双击、点缩略图上的 +，或按住拖到时间线上
//   · 右键素材：加入时间线、打开文件所在位置、复制文件路径、从素材库移除
//     （多选时右键点在选中的素材上，操作作用于所有选中的素材）
//   · 可按名称搜索，按类型（图片 / 视频）筛选，按时间、名称等排序
//   · 最左侧是一条细窄的左侧栏：最上面「主页」（回到主界面），其下「素材 / 文本」切换
//     （文本 = 常用文字样式，点击加一条文字），最下面「用户」（账号面板）
import QtQuick
import QtQuick.Controls
import PlayerX.ImageTools 1.0
import "ImageEd.js" as Ed

Item {
    id: lib
    property string filter: "all"      // all / image / video
    property string query: ""
    // 左侧窄栏当前类别：media = 素材，text = 文本
    property string railTab: "media"
    // 素材的查看方式：false = 网格，true = 列表
    property bool listMode: false
    onListModeChanged: ed.scheduleSave()
    onRailTabChanged: ed.scheduleSave()
    // 文字的几种常用样式：点击加到播放位置
    readonly property var textPresets: [
        { key: "default", name: "默认文本", sample: "输入文字", size: 48, bold: false, x: 0, y: 0, color: "#ffffff" },
        { key: "title",   name: "标题",     sample: "标题",     size: 96, bold: true,  x: 0, y: -0.3, color: "#ffffff" },
        { key: "caption", name: "字幕",     sample: "字幕",     size: 40, bold: false, x: 0, y: 0.38, color: "#ffffff" },
        { key: "note",    name: "片尾",     sample: "完",       size: 72, bold: true,  x: 0, y: 0, color: "#f2d24b" }
    ]

    // 在素材库任意位置按下时结束文字输入（输入框不再占用键盘）。只旁听按下，
    // 不拦截素材卡片、按钮自己的点击与拖动；搜索框内部按下由搜索框自己处理
    //（在搜索框里点一下是为了输入，不能把刚拿到的焦点又释放掉）
    TapHandler {
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        gesturePolicy: TapHandler.WithinBounds
        grabPermissions: PointerHandler.CanNotPassApproval
        onTapped: (eventPoint) => {
            const p = lib.mapFromItem(searchInput, 0, 0)
            const inSearch = eventPoint.position.x >= p.x - 27 && eventPoint.position.x <= p.x + searchInput.width + 28
                            && eventPoint.position.y >= p.y - 8 && eventPoint.position.y <= p.y + searchInput.height + 8
            if (!inSearch) ed.endTextEditing()
        }
    }

    // 当前显示的素材（按素材库的顺序过滤后）
    function shownPaths() {
        const out = []
        if (!ed.host) return out
        const all = ed.host.pendingFiles
        const q = query.trim().toLowerCase()
        for (let i = 0; i < all.length; ++i) {
            const p = all[i]
            if (q.length > 0 && Ed.baseName(p).toLowerCase().indexOf(q) < 0) continue
            if (filter === "video" && !ed.probeCached(p).isVideo) continue
            if (filter === "image" && ed.probeCached(p).isVideo) continue
            out.push(p)
        }
        return out
    }
    // 点击素材：交给外层处理选中（支持 Ctrl / Shift 多选），并清掉时间线上的选中
    function clickCell(path, mods) {
        if (!ed.host) return
        ed.selection = []
        ed.host._onFileClicked(ed.host.pendingFiles.indexOf(path), mods)
    }
    // 开始拖动时要带上的素材：被拖的素材在多选范围内时，整批一起拖
    function dragPaths(path) {
        if (!ed.host) return [path]
        const sel = ed.host._selectedPaths()
        return sel.indexOf(path) >= 0 ? sel : [path]
    }
    // 右键素材：弹出菜单。右键点在没选中的素材上时，先像单击一样选中它；
    // 点在已选中的素材上时保留当前的多选，菜单里的操作作用于所有选中的素材
    function rightClickCell(path, source, mx, my) {
        if (!ed.host) return
        if (!ed.host._selectedFiles[path]) clickCell(path, Qt.NoModifier)
        cellMenu.paths = dragPaths(path)
        const p = source.mapToItem(lib, mx, my)
        cellMenu.popup(p.x, p.y)
    }
    // 把文字复制到剪贴板（与其它模块相同的做法：用一个隐藏的输入框执行复制）
    function copyToClipboard(text) {
        clipHelper.text = (text === undefined || text === null) ? "" : String(text)
        clipHelper.selectAll()
        clipHelper.copy()
        clipHelper.deselect()
        clipHelper.text = ""
    }
    TextEdit { id: clipHelper; visible: false; width: 0; height: 0 }

    Rectangle { anchors.fill: parent; color: Ed.cPanel }
    Rectangle { anchors.top: parent.top; anchors.right: parent.right; width: 1; height: parent.height; color: Ed.cLine }

    // ── 细窄的左侧栏（参考 VS Code 的活动栏）──
    // 最上面：主页（回到主界面）；其下：素材 / 文本 两个类别图标；最下面：用户（账号面板）。
    // 图标只画图形、不配文字，悬停时显示名称，所以栏可以做得很窄（44）。
    readonly property int railW: 44
    readonly property int railHomeH: 50      // 主页图标占的高度（图标 40 + 上边距 6 + 下边距 4）
    Rectangle {
        id: rail
        anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom
        width: lib.railW; color: Ed.cPanel2
        // 与右侧内容区的分隔线
        Rectangle { anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
            width: 1; color: Ed.cLine }

        Item {
            id: railHome
            anchors.top: parent.top; anchors.topMargin: 6
            width: rail.width; height: 40
            MouseArea {
                id: railHomeMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: ed.backRequested()
            }
            Rectangle { anchors.fill: parent; radius: 4
                color: railHomeMa.containsMouse ? Ed.cHover : "transparent"
                visible: railHomeMa.containsMouse }
            Canvas {
                anchors.centerIn: parent
                width: 20; height: 20
                property color iconColor: railHomeMa.containsMouse ? Ed.cText : Ed.cDim
                onIconColorChanged: requestPaint()
                onPaint: {
                    var ctx = getContext("2d")
                    ctx.reset()
                    ctx.lineWidth = 1.6
                    ctx.strokeStyle = iconColor
                    ctx.lineCap = "round"
                    ctx.lineJoin = "round"
                    ctx.beginPath(); ctx.moveTo(2.6, 8.2); ctx.lineTo(10, 2.2); ctx.lineTo(17.4, 8.2); ctx.stroke()
                    ctx.beginPath(); ctx.moveTo(4.6, 7.2); ctx.lineTo(4.6, 17.4); ctx.lineTo(15.4, 17.4); ctx.lineTo(15.4, 7.2); ctx.stroke()
                    ctx.strokeRect(8.3, 11.8, 3.4, 5.6)
                }
            }
            Rectangle {
                visible: railHomeMa.containsMouse
                z: 100
                anchors.left: parent.right; anchors.leftMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                width: railHomeTip.implicitWidth + 14; height: 22; radius: 4
                color: "#f0101012"; border.color: Ed.cLine2
                Text { id: railHomeTip; anchors.centerIn: parent; text: "返回主界面"; color: Ed.cText; font.pixelSize: 11 }
            }
        }

        // ── 素材 / 文本（在主页图标下方）──
        Column {
            anchors.top: parent.top; anchors.topMargin: lib.railHomeH + 4
            width: parent.width; spacing: 4
            Repeater {
                model: [{ icon: "image", name: "素材", tab: "media" }, { icon: "text", name: "文本", tab: "text" }]
                Item {
                    id: railTab
                    required property var modelData
                    readonly property bool active: lib.railTab === railTab.modelData.tab
                    width: rail.width; height: 40
                    // 选中项左侧的竖条
                    Rectangle { anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom
                        width: 2; color: railTab.active ? Ed.cText : "transparent" }
                    ImageEdIcon { name: railTab.modelData.icon; size: 20; anchors.centerIn: parent
                        color: railTab.active ? Ed.cText : (railTabMa.containsMouse ? Ed.cText : Ed.cDim) }
                    MouseArea {
                        id: railTabMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: lib.railTab = railTab.modelData.tab
                    }
                    // 悬停提示（名称）
                    Rectangle {
                        visible: railTabMa.containsMouse && !railTab.active
                        z: 100
                        anchors.left: parent.right; anchors.leftMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: railTabTip.implicitWidth + 14; height: 22; radius: 4
                        color: "#f0101012"; border.color: Ed.cLine2
                        Text { id: railTabTip; anchors.centerIn: parent; text: railTab.modelData.name
                            color: Ed.cText; font.pixelSize: 11 }
                    }
                }
            }
        }

        // ── 底部：用户 ──
        Item {
            id: railUser
            readonly property string userName: (typeof Rating !== "undefined")
                                              ? String(Rating.currentUser || "").trim() : ""
            readonly property bool loggedIn: userName.length > 0
            readonly property bool highlight: false
            anchors.bottom: parent.bottom; anchors.bottomMargin: 8
            width: rail.width; height: 40
            Rectangle { anchors.fill: parent; radius: 4; color: railUserMa.containsMouse ? Ed.cHover : "transparent"
                visible: railUserMa.containsMouse }
            Canvas {
                anchors.centerIn: parent
                width: 20; height: 20
                property color iconColor: railUserMa.containsMouse ? Ed.cText : (railUser.loggedIn ? Ed.cText : Ed.cDim)
                onIconColorChanged: requestPaint()
                onPaint: {
                    var ctx = getContext("2d")
                    ctx.reset()
                    ctx.lineWidth = 1.6
                    ctx.strokeStyle = iconColor
                    ctx.lineCap = "round"
                    ctx.lineJoin = "round"
                    ctx.beginPath(); ctx.arc(10, 6.5, 3.6, 0, Math.PI * 2); ctx.stroke()
                    ctx.beginPath(); ctx.arc(10, 21, 8.5, Math.PI * 1.17, Math.PI * 1.83); ctx.stroke()
                }
            }
            MouseArea {
                id: railUserMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: ed.accountRequested()
            }
            Rectangle {
                visible: railUserMa.containsMouse
                z: 100
                anchors.left: parent.right; anchors.leftMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                width: railUserTip.implicitWidth + 14; height: 22; radius: 4
                color: "#f0101012"; border.color: Ed.cLine2
                Text { id: railUserTip; anchors.centerIn: parent
                    text: railUser.loggedIn ? railUser.userName : "登录"
                    color: Ed.cText; font.pixelSize: 11 }
            }
        }
    }

    // ── 文本：常用样式，点击加到时间线 ──
    Item {
        id: textPane
        anchors.left: rail.right; anchors.right: parent.right
        anchors.top: parent.top; anchors.bottom: parent.bottom
        visible: lib.railTab === "text"
        Text {
            id: textPaneTitle
            anchors.top: parent.top; anchors.topMargin: 20
            anchors.left: parent.left; anchors.leftMargin: 14
            text: "文本"; color: Ed.cText; font.pixelSize: 13; font.bold: true
        }
        Text {
            id: textPaneHint
            anchors.top: textPaneTitle.bottom; anchors.topMargin: 6
            anchors.left: parent.left; anchors.leftMargin: 14; anchors.right: parent.right; anchors.rightMargin: 14
            text: "点击样式，在播放位置加一条文字；内容、字号、颜色和位置在右侧修改"
            color: Ed.cDim2; font.pixelSize: 11; wrapMode: Text.Wrap
        }
        Grid {
            anchors.top: textPaneHint.bottom; anchors.topMargin: 14
            anchors.left: parent.left; anchors.leftMargin: 12; anchors.right: parent.right; anchors.rightMargin: 12
            columns: 2
            columnSpacing: 8; rowSpacing: 8
            Repeater {
                model: lib.textPresets
                Rectangle {
                    id: presetTile
                    required property var modelData
                    required property int index
                    width: (textPane.width - 32) / 2
                    height: 74
                    radius: 6
                    color: presetMa.containsMouse ? Ed.cHover : Ed.cPanel2
                    border.color: Ed.cLine2
                    // 样式预览：按比例缩小后的文字
                    Text {
                        anchors.centerIn: parent
                        text: presetTile.modelData.sample
                        color: presetTile.modelData.color
                        font.pixelSize: Ed.clamp(presetTile.modelData.size * 0.3, 11, 30)
                        font.bold: presetTile.modelData.bold === true
                    }
                    Text {
                        anchors.left: parent.left; anchors.leftMargin: 6
                        anchors.bottom: parent.bottom; anchors.bottomMargin: 4
                        text: presetTile.modelData.name
                        color: Ed.cDim; font.pixelSize: 10
                    }
                    ImageEdIcon { name: "plus"; size: 12
                        anchors.right: parent.right; anchors.rightMargin: 6
                        anchors.top: parent.top; anchors.topMargin: 6
                        color: presetMa.containsMouse ? Ed.cText : Ed.cDim2 }
                    MouseArea {
                        id: presetMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: ed.addText(presetTile.modelData)
                    }
                }
            }
        }
    }

    // ── 顶部：导入、搜索、排序 ──
    // 两行：第一行「导入 / 文件夹 / 搜索」，第二行「全部 / 图片 / 视频 / 查看方式 / 排序」。
    // 只在素材页显示；文本页没有这些内容，文本的标题直接从顶部第一行的位置开始，
    // 两页的顶部留白一致，切换素材 / 文本时内容不会上下跳动。
    Item {
        id: head
        anchors.left: rail.right; anchors.right: parent.right; anchors.top: parent.top
        height: 78
        Row {
            id: headRow
            visible: lib.railTab === "media"
            anchors.top: parent.top; anchors.topMargin: 10
            anchors.left: parent.left; anchors.leftMargin: 10; anchors.right: parent.right; anchors.rightMargin: 10
            spacing: 6
            ImageEdButton {
                icon: "import"; text: "导入"; flat: false; tip: "打开图片或视频文件"
                onClicked: if (ed.host) ed.host._openFile()
            }
            ImageEdButton { icon: "folder"; flat: false; tip: "打开文件夹，导入其中的图片"
                onClicked: if (ed.host) ed.host._openFolder() }
            // 搜索框
            Rectangle {
                width: Math.max(60, headRow.width - 132); height: 28; radius: 4
                color: Ed.cPanel2; border.color: searchMa.containsMouse || searchInput.activeFocus ? Ed.cDim2 : Ed.cLine2
                border.width: 1
                ImageEdIcon { name: "search"; size: 14; anchors.left: parent.left; anchors.leftMargin: 7
                    anchors.verticalCenter: parent.verticalCenter; color: Ed.cDim }
                TextInput {
                    id: searchInput
                    anchors.left: parent.left; anchors.leftMargin: 27
                    anchors.right: clearBtn.left; anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: Ed.cText; font.pixelSize: 12
                    clip: true; selectByMouse: true
                    selectionColor: "#66ffffff"
                    // 输入框获得焦点后，键盘输入会一直进入这里、剪辑快捷键全部失效。
                    // 所以焦点只在输入框内保留：按 Esc、或鼠标在输入框以外按下时释放焦点
                    //（释放后快捷键恢复；搜索条件保持不变）
                    Keys.onEscapePressed: { searchInput.focus = false; searchInput.text = "" }
                    Text { anchors.fill: parent; visible: searchInput.text.length === 0 && !searchInput.activeFocus
                        text: "搜索素材"; color: Ed.cDim2; font.pixelSize: 12; verticalAlignment: Text.AlignVCenter }
                    onTextChanged: lib.query = text
                    MouseArea { id: searchMa; anchors.fill: parent
                        onPressed: (m) => { searchInput.forceActiveFocus(); searchInput.cursorPosition = searchInput.positionAt(m.x) } }
                }
                ImageEdButton {
                    id: clearBtn
                    visible: searchInput.text.length > 0
                    icon: "close"; size: 20
                    anchors.right: parent.right; anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    onClicked: { searchInput.text = "" }
                }
            }
        }
        // 筛选 + 排序（只在素材页显示；文本页没有素材可筛选）
        Row {
            visible: lib.railTab === "media"
            anchors.top: headRow.bottom; anchors.topMargin: 8
            anchors.left: parent.left; anchors.leftMargin: 6; anchors.right: parent.right; anchors.rightMargin: 6
            spacing: 2
            // 素材 / 文本的切换在左侧栏；这一行只管素材的类型筛选
            ImageEdButton { text: "全部"; size: 24; checked: lib.filter === "all"
                onClicked: lib.filter = "all" }
            ImageEdButton { text: "图片"; size: 24; checked: lib.filter === "image"
                onClicked: lib.filter = "image" }
            ImageEdButton { text: "视频"; size: 24; checked: lib.filter === "video"
                onClicked: lib.filter = "video" }
            Item { width: 4; height: 1 }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: grid.count + " 项"; color: Ed.cDim2; font.pixelSize: 11
            }
            Item { width: 6; height: 1 }
            ImageEdButton {
                icon: lib.listMode ? "grid" : "list"
                tip: lib.listMode ? "切换为网格查看" : "切换为列表查看"
                onClicked: lib.listMode = !lib.listMode
            }
            Item { width: 6; height: 1 }
            // 排序入口只放图标（当前排序方式见悬停提示），给左侧的筛选按钮留出空间
            ImageEdButton {
                icon: "more"; tip: "排序方式（当前：" + (ed.host ? ed.host._sortLabel() : "") + "）"
                onClicked: if (ed.host && ed.host.sortMenuPopup) ed.host.sortMenuPopup.popup(this, 0, height + 4)
            }
        }
    }

    // ── 素材网格 ──
    GridView {
        id: grid
        visible: lib.railTab === "media" && !lib.listMode
        anchors.top: head.bottom; anchors.bottom: parent.bottom
        anchors.left: rail.right; anchors.right: parent.right
        anchors.margins: 8
        clip: true
        // 隐藏时（列表查看）不再保留卡片
        model: visible ? lib.shownPaths() : 0
        readonly property int columns: Math.max(2, Math.round(width / 108))
        cellWidth: width / columns
        cellHeight: cellWidth * 0.72 + 38
        boundsBehavior: Flickable.StopAtBounds
        delegate: cellComp
    }
    // ── 列表查看 ──
    ListView {
        id: list
        objectName: "libList"
        visible: lib.railTab === "media" && lib.listMode
        anchors.top: head.bottom; anchors.bottom: parent.bottom
        anchors.left: rail.right; anchors.right: parent.right
        anchors.margins: 8
        clip: true
        model: visible ? lib.shownPaths() : 0
        boundsBehavior: Flickable.StopAtBounds
        delegate: listRow
    }
    Component {
        id: listRow
        Item {
            id: row
            required property string modelData
            readonly property bool selected: !!(ed.host && ed.host._selectedFiles[row.modelData])
            readonly property bool isVideo: ed.probeCached(row.modelData).isVideo
            readonly property bool missing: !Fs.fileExists(row.modelData)
            // 鼠标是否在这一行上，包括停在行上的加号上的情况（加号铺在这一行的鼠标区域之上）
            readonly property bool hovered: rowMa.containsMouse || addRow.hovered
            readonly property var info: ed.host && ed.host._probeCache[row.modelData] ? ed.host._probeCache[row.modelData] : ({})
            width: list.width
            height: 46
            opacity: row.missing ? 0.45 : 1
            Rectangle {
                anchors.fill: parent; anchors.margins: 1
                radius: 4
                color: row.selected ? Ed.cActive : (row.hovered ? Ed.cHover : "transparent")
                border.width: 1
                border.color: row.selected ? Ed.cSel : "transparent"
            }
            Rectangle {
                id: rowThumb
                x: 8; anchors.verticalCenter: parent.verticalCenter
                width: 54; height: 40; radius: 4; color: Ed.cPanel2; clip: true
                ImageDisplayItem {
                    anchors.fill: parent; anchors.margins: 2
                    visible: row.isVideo && ed._thumbs[row.modelData] !== undefined
                    image: { const v = ed._thumbVer; return ed.mediaEngine.thumbImage(row.modelData) }
                    renderMode: "smooth"
                }
                ImageDisplayItem {
                    anchors.fill: parent; anchors.margins: 2
                    visible: !row.isVideo && !row.missing
                    Component.onCompleted: if (!row.missing) image = ImageBridge.thumbnail(row.modelData, 160)
                    renderMode: "smooth"
                }
                Component.onCompleted: if (row.isVideo && !row.missing) ed.requestVideoThumb(row.modelData)
            }
            Column {
                anchors.left: rowThumb.right; anchors.leftMargin: 10
                anchors.right: addRow.left; anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Text {
                    width: parent.width
                    text: Ed.baseName(row.modelData)
                    color: row.selected ? "#ffffff" : Ed.cText; font.pixelSize: 12
                    elide: Text.ElideMiddle
                }
                Text {
                    width: parent.width
                    text: {
                        if (row.missing) return "文件不存在"
                        const info = row.info
                        if (row.isVideo)
                            return "视频 · " + info.width + " × " + info.height + " · " + Ed.secText(info.duration || 0) + (row.info.fileSize ? " · " + ed.host._formatFileSize(row.info.fileSize) : "")
                        return "图片 · " + (info.width > 0 ? info.width + " × " + info.height : "") + (info.fileSize ? " · " + ed.host._formatFileSize(info.fileSize) : "")
                    }
                    color: Ed.cDim; font.pixelSize: 10
                    elide: Text.ElideRight
                }
            }
            // 这一行的鼠标区域。它先于加号声明，所以铺在加号下面：点加号时由加号处理；
            // 右键，以及点在行的其它位置时，由它处理
            MouseArea {
                id: rowMa
                objectName: "libCell"
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: Qt.PointingHandCursor
                // 按住左键拖动：把素材拖向时间线（与网格视图相同）
                property bool dragging: false
                property real pressX: 0
                property real pressY: 0
                // 不让列表的滚动抢走鼠标，否则往下拖动一开始就会被取消（与网格视图相同）
                preventStealing: true
                onPressed: (m) => {
                    const p = rowMa.mapToItem(ed, m.x, m.y)
                    pressX = p.x; pressY = p.y
                    dragging = false
                }
                onPositionChanged: (m) => {
                    // 只有按住左键移动才是把素材拖向时间线；右键不拖动
                    if (!(pressedButtons & Qt.LeftButton)) return
                    const p = rowMa.mapToItem(ed, m.x, m.y)
                    if (!dragging) {
                        if (Math.hypot(p.x - pressX, p.y - pressY) < 8 || row.missing) return
                        dragging = true
                        const paths = lib.dragPaths(row.modelData)
                        const first = ed.probeCached(paths[0])
                        ed.beginLibraryDrag(paths, !first.isVideo && paths.length === 1 ? ImageBridge.thumbnail(paths[0], 160) : undefined,
                                            first.isVideo)
                    }
                    ed.updateDrag(p.x, p.y)
                }
                onReleased: { if (dragging) ed.endDrag(); dragging = false }
                onCanceled: { if (dragging) ed.cancelDrag(); dragging = false }
                onClicked: (m) => {
                    if (m.button === Qt.RightButton) lib.rightClickCell(row.modelData, rowMa, m.x, m.y)
                    else lib.clickCell(row.modelData, m.modifiers)
                }
                onDoubleClicked: (m) => { if (m.button === Qt.LeftButton && !row.missing) ed.addFromLibrary([row.modelData]) }
            }
            // 悬停时的「加入时间线」按钮
            ImageEdButton {
                id: addRow
                objectName: "libAdd"
                icon: "plus"
                anchors.right: parent.right; anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                visible: !row.missing && (row.hovered || row.selected)
                enabled: !row.missing
                onClicked: ed.addFromLibrary([row.modelData])
            }
        }
    }

    // ── 素材框选（橡皮筋多选）──
    // 在网格 / 列表的空白处按住左键拖动：画一个选择框，框到的素材实时全选；
    // 在素材上按下时事件放行给素材本身（单击选中 / 拖动到时间线 / 双击加入）。
    // 点击空白处清除选择。与时间线的框选、访达等文件管理器的习惯一致。
    function _bandPaths(isGrid, x, y, w, h) {
        const paths = lib.shownPaths()
        const out = []
        const vx = w >= 0 ? x : x + w, vw = Math.abs(w)
        const vy = h >= 0 ? y : y + h, vh = Math.abs(h)
        for (let i = 0; i < paths.length; ++i) {
            let ix, iy, iw, ih
            if (isGrid) {
                iw = grid.cellWidth; ih = grid.cellHeight
                ix = (i % grid.columns) * iw
                iy = Math.floor(i / grid.columns) * ih - grid.contentY
            } else {
                iw = list.width; ih = 46
                ix = 0
                iy = i * ih - list.contentY
            }
            if (vx < ix + iw && ix < vx + vw && vy < iy + ih && iy < vy + vh) out.push(paths[i])
        }
        return out
    }
    function _setSelectedPaths(paths) {
        if (!ed.host) return
        const m = {}
        for (let i = 0; i < paths.length; ++i) m[paths[i]] = true
        ed.selection = []
        ed.host._selectedFiles = m
        ed.host._anchorIndex = -1
        ed.host._selectAllChecked = ed.host._isAllSelected()
    }
    // 框选到上下边缘时让列表自动滚动，滚动后按新位置刷新框选
    Timer {
        id: bandScroll
        interval: 16; repeat: true
        property var view: null
        property var ma: null
        property real dir: 0
        onTriggered: {
            if (!view || !ma || dir === 0) { stop(); return }
            view.contentY = Ed.clamp(view.contentY + dir * 12, 0, Math.max(0, view.contentHeight - view.height))
            ma.applyBand(ma.curX, ma.curY)
        }
    }
    MouseArea {
        id: gridBandMa
        anchors.fill: grid
        enabled: grid.visible
        acceptedButtons: Qt.LeftButton
        hoverEnabled: false
        property bool banding: false
        property real ax: 0
        property real ayC: 0
        property real curX: 0
        property real curY: 0
        Rectangle {
            id: gridBand
            visible: false
            color: "#33ffffff"; border.color: "#ffffff"; border.width: 1; z: 90
        }
        // 素材上按下：放行给素材（单击选中 / 拖动到时间线 / 双击加入）
        onPressed: (m) => {
            if (grid.indexAt(m.x, m.y + grid.contentY) >= 0) { m.accepted = false; return }
            banding = true
            ax = m.x; ayC = m.y + grid.contentY
            curX = m.x; curY = m.y
            gridBand.visible = true
            gridBand.x = m.x; gridBand.y = m.y; gridBand.width = 0; gridBand.height = 0
            lib._setSelectedPaths([])
        }
        onPositionChanged: (m) => {
            if (!banding) return
            curX = m.x; curY = m.y
            applyBand(m.x, m.y)
            const d = m.y < 20 ? -Math.min(1, (20 - m.y) / 20) : m.y > height - 20 ? Math.min(1, (m.y - (height - 20)) / 20) : 0
            bandScroll.view = grid; bandScroll.ma = gridBandMa; bandScroll.dir = d
            if (d !== 0 && !bandScroll.running) bandScroll.restart()
            else if (d === 0 && bandScroll.running) bandScroll.stop()
        }
        function applyBand(px, py) {
            const bx = Math.min(ax, px), bw = Math.abs(px - ax)
            const by = ayC - grid.contentY
            const byv = Math.min(by, py), bh = Math.abs(py - by)
            gridBand.x = bx; gridBand.y = byv; gridBand.width = bw; gridBand.height = bh
            lib._setSelectedPaths(lib._bandPaths(true, bx, byv, bw, bh))
        }
        onReleased: {
            bandScroll.stop()
            if (banding && gridBand.width < 4 && gridBand.height < 4 && ed.host) ed.host._clearSelection()
            banding = false; gridBand.visible = false
        }
        onCanceled: { bandScroll.stop(); banding = false; gridBand.visible = false }
    }
    MouseArea {
        id: listBandMa
        anchors.fill: list
        enabled: list.visible
        acceptedButtons: Qt.LeftButton
        hoverEnabled: false
        property bool banding: false
        property real ax: 0
        property real ayC: 0
        property real curX: 0
        property real curY: 0
        Rectangle {
            id: listBand
            visible: false
            color: "#33ffffff"; border.color: "#ffffff"; border.width: 1; z: 90
        }
        onPressed: (m) => {
            if (list.indexAt(m.x, m.y + list.contentY) >= 0) { m.accepted = false; return }
            banding = true
            ax = m.x; ayC = m.y + list.contentY
            curX = m.x; curY = m.y
            listBand.visible = true
            listBand.x = 0; listBand.y = m.y; listBand.width = list.width; listBand.height = 0
            lib._setSelectedPaths([])
        }
        onPositionChanged: (m) => {
            if (!banding) return
            curX = m.x; curY = m.y
            applyBand(m.x, m.y)
            const d = m.y < 20 ? -Math.min(1, (20 - m.y) / 20) : m.y > height - 20 ? Math.min(1, (m.y - (height - 20)) / 20) : 0
            bandScroll.view = list; bandScroll.ma = listBandMa; bandScroll.dir = d
            if (d !== 0 && !bandScroll.running) bandScroll.restart()
            else if (d === 0 && bandScroll.running) bandScroll.stop()
        }
        function applyBand(px, py) {
            const by = ayC - list.contentY
            const byv = Math.min(by, py), bh = Math.abs(py - by)
            listBand.y = byv; listBand.height = bh
            lib._setSelectedPaths(lib._bandPaths(false, 0, byv, list.width, bh))
        }
        onReleased: {
            bandScroll.stop()
            if (banding && listBand.height < 4 && ed.host) ed.host._clearSelection()
            banding = false; listBand.visible = false
        }
        onCanceled: { bandScroll.stop(); banding = false; listBand.visible = false }
    }

    // 纵向滚动指示
    Rectangle {
        visible: lib.railTab === "media" && !lib.listMode && grid.contentHeight > grid.height + 2
        anchors.right: parent.right; anchors.rightMargin: 2
        anchors.top: grid.top; anchors.bottom: grid.bottom
        width: 3; radius: 1.5; color: Ed.cLine
        Rectangle {
            width: parent.width; radius: parent.height / 2; color: Ed.cDim2
            height: Math.max(24, parent.height * grid.height / grid.contentHeight)
            y: (parent.height - height) * (grid.contentY / Math.max(1, grid.contentHeight - grid.height))
        }
    }

    // 空状态
    Item {
        anchors.fill: grid
        visible: lib.railTab === "media" && !lib.listMode && grid.count === 0
        ImageEdIcon { name: "import"; size: 40; anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter; anchors.verticalCenterOffset: -34; color: Ed.cDim2 }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter; anchors.verticalCenterOffset: 6
            text: ed.host && ed.host.pendingFiles.length > 0 ? "没有符合筛选条件的素材" : "导入素材，开始你的大作吧~"
            color: Ed.cDim; font.pixelSize: 12
        }
        ImageEdButton {
            visible: !(ed.host && ed.host.pendingFiles.length > 0)
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter; anchors.verticalCenterOffset: 40
            text: "导入素材"; accent: true
            onClicked: if (ed.host) ed.host._openFile()
        }
    }

    // 接收从访达拖入的文件
    DropArea {
        anchors.fill: parent
        onEntered: (drag) => { drag.accepted = (drag.urls && drag.urls.length > 0) || drag.hasText }
        onDropped: (drop) => {
            if (!ed.host) return
            if (drop.urls && drop.urls.length > 0) ed.host._importPaths(drop.urls)
            else if (drop.hasText) ed.host._importPaths(drop.text.split("\n"))
        }
        Rectangle {
            anchors.fill: parent; anchors.margins: 4; radius: 6
            visible: parent.containsDrag
            color: "#33101012"; border.color: Ed.cText; border.width: 1
            Text { anchors.centerIn: parent; text: "松开，导入到素材库"; color: Ed.cText; font.pixelSize: 13 }
        }
    }

    // ── 素材卡片 ──
    Component {
        id: cellComp
        Item {
            id: cell
            required property string modelData
            required property int index
            readonly property bool selected: !!(ed.host && ed.host._selectedFiles[modelData])
            readonly property bool isVideo: ed.probeCached(modelData).isVideo
            readonly property bool missing: !Fs.fileExists(modelData)
            // 鼠标是否在这张卡片上。加号铺在卡片的鼠标区域之上：鼠标移到加号上时，卡片的鼠标区域
            // 会认为鼠标已经离开卡片。所以要把两者合起来判断，加号的显示和卡片的边框都用它，
            // 否则加号会不停闪烁（显示后鼠标落在加号上、卡片以为鼠标离开、加号隐藏、再显示）
            readonly property bool hovered: cellMa.containsMouse || addMa.containsMouse
            readonly property var info: ed.probeCached(modelData)
            readonly property string thumbKey: modelData
            width: grid.cellWidth - 8
            height: grid.cellHeight - 8
            opacity: missing ? 0.45 : 1

            // 缩略图
            // 缩略图整体放在卡片的鼠标区域之上，这样它上面的「加入时间线」按钮才能被点到；
            // 缩略图本身不接收鼠标，点在图片上仍然由卡片的鼠标区域处理
            Rectangle {
                id: thumb
                z: 1
                anchors.top: parent.top; anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width; height: width * 0.72
                radius: 5
                color: Ed.cPanel2
                border.width: cell.selected ? 2 : 1
                border.color: cell.selected ? Ed.cSel : (cell.hovered ? Ed.cDim : "transparent")
                clip: true
                ImageDisplayItem {
                    anchors.fill: parent; anchors.margins: 3
                    id: videoThumb
                    visible: cell.isVideo && ed._thumbs[cell.modelData] !== undefined
                    renderMode: "smooth"
                    // 缩略图由底层直接提供；还没有时保持隐藏
                    image: { const v = ed._thumbVer; return ed.mediaEngine.thumbImage(cell.modelData) }
                }
                ImageDisplayItem {
                    anchors.fill: parent; anchors.margins: 3
                    visible: !cell.isVideo && !cell.missing
                    renderMode: "smooth"
                    Component.onCompleted: if (!cell.missing) image = ImageBridge.thumbnail(cell.modelData, 240)
                }
                // 时长角标
                Rectangle {
                    visible: !cell.missing && cell.width > 50
                    anchors.right: parent.right; anchors.bottom: parent.bottom; anchors.margins: 4
                    width: badgeText.implicitWidth + 8; height: 15; radius: 3
                    color: "#c0101012"
                    Text {
                        id: badgeText
                        anchors.centerIn: parent
                        text: cell.isVideo ? Ed.secText(cell.info.duration || 0) : (cell.info.width > 0 ? cell.info.width + "×" + cell.info.height : "图片")
                        color: Ed.cText; font.pixelSize: 9
                    }
                }
                // 文件已不在原位置
                Rectangle {
                    visible: cell.missing
                    anchors.centerIn: parent
                    width: missText.implicitWidth + 12; height: 18; radius: 3; color: "#e0101012"
                    Text { id: missText; anchors.centerIn: parent; text: "文件不存在"; color: Ed.cText; font.pixelSize: 10 }
                }
                // 「加入时间线」按钮：悬停或选中时出现
                Rectangle {
                    visible: !cell.missing && (cell.hovered || cell.selected || addMa.pressed)
                    anchors.centerIn: parent
                    width: 30; height: 30; radius: 15
                    color: addMa.pressed ? "#cfcfd4" : "#f2f3f3f5"
                    ImageEdIcon { name: "plus"; size: 16; anchors.centerIn: parent; color: "#111114" }
                    MouseArea {
                        id: addMa; anchors.fill: parent; hoverEnabled: true
                        objectName: "libAdd"
                        cursorShape: Qt.PointingHandCursor
                        onClicked: ed.addFromLibrary([cell.modelData])
                    }
                }
            }
            // 名称
            Text {
                anchors.top: thumb.bottom; anchors.topMargin: 4
                anchors.left: parent.left; anchors.right: parent.right
                text: Ed.baseName(cell.modelData)
                color: cell.selected ? "#ffffff" : Ed.cDim
                font.pixelSize: 11
                elide: Text.ElideMiddle
                horizontalAlignment: Text.AlignHCenter
            }

            MouseArea {
                id: cellMa
                objectName: "libCell"
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: Qt.PointingHandCursor
                // 不让素材列表的滚动抢走鼠标：素材库在时间线上方，把素材拖向时间线必然要往下拖，
                // 一开始拖动就会被滚动取消，素材加不到时间线上。列表仍然可以用触控板、滚轮滚动
                preventStealing: true
                property bool dragging: false
                property real pressX: 0
                property real pressY: 0
                onPressed: (m) => {
                    const p = cellMa.mapToItem(ed, m.x, m.y)
                    pressX = p.x; pressY = p.y
                    dragging = false
                }
                onPositionChanged: (m) => {
                    // 只有按住左键移动才是把素材拖向时间线；右键不拖动
                    if (!(pressedButtons & Qt.LeftButton)) return
                    const p = cellMa.mapToItem(ed, m.x, m.y)
                    if (!dragging) {
                        if (Math.hypot(p.x - pressX, p.y - pressY) < 8 || cell.missing) return
                        dragging = true
                        const paths = lib.dragPaths(cell.modelData)
                        const first = ed.probeCached(paths[0])
                        ed.beginLibraryDrag(paths, !first.isVideo && paths.length === 1 ? ImageBridge.thumbnail(paths[0], 160) : undefined,
                                            first.isVideo)
                    }
                    ed.updateDrag(p.x, p.y)
                }
                onReleased: { if (dragging) ed.endDrag(); dragging = false }
                onCanceled: { if (dragging) ed.cancelDrag(); dragging = false }
                onClicked: (m) => {
                    if (m.button === Qt.RightButton) lib.rightClickCell(cell.modelData, cellMa, m.x, m.y)
                    else lib.clickCell(cell.modelData, m.modifiers)
                }
                onDoubleClicked: (m) => { if (m.button === Qt.LeftButton && !cell.missing) ed.addFromLibrary([cell.modelData]) }
            }
            // 视频缩略图：进入视野时再取
            Component.onCompleted: if (cell.isVideo && !cell.missing) ed.requestVideoThumb(cell.modelData)
        }
    }

    // ── 素材的右键菜单 ──
    // 自绘的深色菜单，与剪辑界面的黑白配色一致。菜单放在素材库这一层（不放在卡片里），
    // 这样「从素材库移除」把卡片删掉时，菜单本身不受影响。
    // 菜单里的操作作用于 cellMenu.paths 里的素材，由 rightClickCell 设置。
    component LibMenuItem: MenuItem {
        id: libMenuItem
        height: 28
        contentItem: Text {
            text: libMenuItem.text
            color: libMenuItem.enabled ? Ed.cText : Ed.cDim2
            font.pixelSize: 12
            leftPadding: 12
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            color: libMenuItem.enabled && libMenuItem.hovered ? Ed.cHover : "transparent"
            radius: 4
        }
    }
    component LibMenuSeparator: MenuSeparator {
        height: 1; topPadding: 4; bottomPadding: 4
        contentItem: Rectangle { color: Ed.cLine2; implicitHeight: 1 }
        background: Rectangle { color: "transparent" }
    }
    // 右键菜单是否正开着（剪辑界面的 Esc 快捷键在菜单开着时不生效，Esc 只用来关菜单）
    readonly property bool menuOpen: cellMenu.visible
    Menu {
        id: cellMenu
        objectName: "libMenu"
        // 菜单里的操作作用于这些素材
        property var paths: []
        readonly property bool single: paths.length === 1
        // 选中的素材里还有能找到的文件时，才能加入时间线
        readonly property bool anyPresent: {
            for (let i = 0; i < paths.length; ++i) if (Fs.fileExists(paths[i])) return true
            return false
        }
        // 只选了一个素材、并且文件还在时，才能在访达里定位它
        readonly property bool singlePresent: single && Fs.fileExists(paths[0])

        width: 188
        topPadding: 6; bottomPadding: 6; leftPadding: 4; rightPadding: 4; spacing: 0
        background: Rectangle {
            implicitWidth: 188; implicitHeight: 32
            color: "#fa17171a"; border.color: Ed.cLine2; border.width: 1; radius: 6
        }

        LibMenuItem {
            objectName: "libMenuAdd"
            text: cellMenu.paths.length > 1 ? "加入时间线（" + cellMenu.paths.length + " 个素材）" : "加入时间线"
            enabled: cellMenu.anyPresent
            onTriggered: ed.addFromLibrary(cellMenu.paths)
        }
        LibMenuSeparator {}
        LibMenuItem {
            objectName: "libMenuReveal"
            text: "打开文件所在位置"
            enabled: cellMenu.singlePresent
            onTriggered: Fs.revealInFileManager(cellMenu.paths[0])
        }
        LibMenuItem {
            objectName: "libMenuCopyPath"
            text: "复制文件路径"
            enabled: cellMenu.paths.length > 0
            onTriggered: {
                lib.copyToClipboard(cellMenu.paths.join("\n"))
                ed.showNotice(cellMenu.paths.length > 1 ? "已复制 " + cellMenu.paths.length + " 个文件路径" : "已复制文件路径")
            }
        }
        LibMenuSeparator {}
        LibMenuItem {
            objectName: "libMenuRemove"
            text: cellMenu.paths.length > 1 ? "从素材库移除（" + cellMenu.paths.length + " 个素材）" : "从素材库移除"
            enabled: cellMenu.paths.length > 0
            onTriggered: {
                // 先取出要移除的素材：移除过程中选区会变，不能让 paths 跟着变
                const paths = cellMenu.paths.slice()
                for (let i = 0; i < paths.length; ++i) ed.host._removeFromLibrary(paths[i])
                ed.showNotice(paths.length > 1 ? "已从素材库移除 " + paths.length + " 个素材" : "已从素材库移除")
            }
        }
    }
}
