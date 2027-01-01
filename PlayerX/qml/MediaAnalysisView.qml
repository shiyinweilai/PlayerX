// MediaAnalysisView.qml — 媒体分析独立工作区（YUV 分析 + 码流分析合并入口）
//
// 布局完全参照媒体剪辑左侧素材库，不复用 YUV/码流原 setup 头部，避免任何遮挡：
//   · 左侧栏：独立素材库（导入 / 文件夹 / 搜索素材 / 全部·项数 / 开始分析），
//     混合显示 YuvBridge.yuvFileList() 与 StreamBridge.streamFileList() 历史记录，
//     卡片用 YUV / 码流 标签区分，YUV 有真实首帧缩略图。
//   · 中间：实际渲染画面（YuvWindow / StreamView.render），仅开始后加载。
//   · 右侧：沿用 Main.qml 的 rightSidebarLoader（YuvStatsPanel / streamPanelComp）。
//   · 顶部返回主界面；左侧栏 / 右侧栏 / 全屏按钮统一在标题栏。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import PlayerX 1.0

Item {
    id: ma
    anchors.fill: parent

    property bool libraryCollapsed: false
    property bool fullscreenMode: false
    property string activeKind: "yuv"          // "yuv" | "stream"
    property string query: ""
    readonly property bool _rightOpen: root.rightSidebarOpen
    property alias importFileDialog: importFileDialog
    property alias importFolderDialog: importFolderDialog
    property alias yuvView: yuvHost.item
    property alias streamView: streamHost.item

    // 左侧栏历史（YUV + 码流混合，按路径去重）
    property var historyItems: []
    property var _thumbCache: ({})
    property int _thumbToken: 0

    function toggleLibrary() { ma.libraryCollapsed = !ma.libraryCollapsed }
    function toggleFullscreen() {
        ma.fullscreenMode = !ma.fullscreenMode
        if (ma.fullscreenMode) {
            ma.libraryCollapsed = true
            root.rightSidebarOpen = false
        } else {
            ma.libraryCollapsed = false
            root.rightSidebarOpen = true
        }
    }

    function baseName(p) {
        const s = String(p || "")
        const i = Math.max(s.lastIndexOf("/"), s.lastIndexOf("\\"))
        return i >= 0 ? s.substring(i + 1) : s
    }
    function normalizePath(u) {
        const s = String(u || "")
        if (s.indexOf("file://") === 0) return Fs.urlToLocalFile(s)
        return s
    }
    function kindOf(p) {
        const s = String(p || "").toLowerCase()
        return (s.endsWith(".yuv") || s.endsWith(".y4m")) ? "yuv" : "stream"
    }

    function refreshHistory() {
        const out = []
        const seen = new Set()
        const yuvs = YuvBridge.yuvFileList()
        for (let i = 0; i < yuvs.length; ++i) {
            const p = String(yuvs[i] || "")
            if (!p || seen.has(p)) continue
            seen.add(p)
            out.push({ path: p, kind: "yuv" })
        }
        const streams = StreamBridge.streamFileList()
        for (let i = 0; i < streams.length; ++i) {
            const p = String(streams[i] || "")
            if (!p || seen.has(p)) continue
            seen.add(p)
            out.push({ path: p, kind: "stream" })
        }
        historyItems = out
        requestThumbs()
    }
    function requestThumbs() {
        const paths = []
        for (let i = 0; i < historyItems.length; ++i) {
            const it = historyItems[i]
            if (it.kind === "yuv" && _thumbCache[it.path] === undefined) paths.push(it.path)
        }
        if (paths.length > 0) {
            _thumbToken++
            YuvBridge.requestYuvFileThumbs(paths, 240, _thumbToken)
        }
    }
    Connections {
        target: YuvBridge
        function onYuvFileThumbReady(path, pngBase64) {
            if (pngBase64 === "failed") ma._thumbCache = Object.assign({}, ma._thumbCache, { [path]: "failed" })
            else ma._thumbCache = Object.assign({}, ma._thumbCache, { [path]: pngBase64 })
        }
    }

    function addPaths(paths) {
        const yuvs = [], streams = []
        for (let i = 0; i < paths.length; ++i) {
            const p = normalizePath(paths[i])
            if (!p) continue
            if (kindOf(p) === "yuv") yuvs.push(p)
            else streams.push(p)
        }
        if (yuvs.length > 0) {
            const cur = YuvBridge.yuvFileList()
            const merged = yuvs.filter(p => cur.indexOf(p) < 0).concat(cur)
            YuvBridge.setYuvFileList(merged)
        }
        if (streams.length > 0) {
            const cur = StreamBridge.streamFileList()
            const merged = streams.filter(p => cur.indexOf(p) < 0).concat(cur)
            StreamBridge.setStreamFileList(merged)
        }
        refreshHistory()
    }

    // 激活选中的文件：
    //   · 普通单击：只打开/切换到这一个（YUV / 码流一致，单 slot）。
    //   · Ctrl/Shift 多选后点「开始分析」：YUV 一次打开全部选中文件（最多 9 个）；
    //     码流仍只保留单 slot，避免出现 1/2/3/4。
    function openSelected() {
        const sel = _selectedPathsOfKind(ma.activeKind)
        if (sel.length === 0) return
        if (ma.activeKind === "yuv") {
            YuvBridge.closeAll()
            YuvBridge.openFiles(sel.slice(0, 9))
        } else {
            const p = sel[0]
            StreamBridge.closeAll()
            const slot = StreamBridge.openFile(p)
            if (slot >= 0) {
                if (streamHost.item) streamHost.item.currentSlot = slot
                else ma._pendingStreamSlot = slot
            }
        }
    }
    function visibleItems() {
        const q = ma.query.trim().toLowerCase()
        return ma.historyItems.filter(function(it) {
            if (ma.activeKind && it.kind !== ma.activeKind) return false
            return !q || ma.baseName(it.path).toLowerCase().indexOf(q) >= 0
        })
    }
    function _selectedPaths() {
        const out = []
        for (let i = 0; i < historyItems.length; ++i) {
            const p = historyItems[i].path
            if (_selectedFiles[p] && (!query || baseName(p).toLowerCase().indexOf(query.toLowerCase()) >= 0))
                out.push(p)
        }
        return out
    }
    function _selectedPathsOfKind(kind) {
        const out = []
        const items = visibleItems()
        for (let i = 0; i < items.length; ++i) {
            const it = items[i]
            if (it.kind === kind && _selectedFiles[it.path]) out.push(it.path)
        }
        return out
    }
    function isKindOpen(kind) {
        if (kind === "yuv") return YuvBridge.slotCount > 0
        return StreamBridge.slotCount > 0
    }
    function finishDrag(path, rootX, rootY) {
        const inCenter = ma._dragInCenter
        ma._manualDragging = false
        ma._dragInCenter = false
        ma._draggingPath = ""
        if (inCenter) ma.addToOpen(path)
    }
    function addToOpen(path) {
        const k = kindOf(path)
        if (k === "yuv") {
            const paths = []
            for (let s = 0; s < YuvBridge.slotCount; ++s) {
                const p = YuvBridge.filePath(s)
                if (p && p.length > 0) paths.push(p)
            }
            if (paths.indexOf(path) >= 0) return
            if (paths.length >= 9) return
            paths.push(path)
            YuvBridge.openFiles(paths)
            ma.activeKind = "yuv"
        } else {
            for (let s = 0; s < StreamBridge.slotCount; ++s) {
                if (StreamBridge.hasFile(s) && StreamBridge.filePath(s) === path) {
                    ma.activeKind = "stream"
                    if (streamHost.item) streamHost.item.currentSlot = s
                    return
                }
            }
            const slot = StreamBridge.openFile(path)
            if (slot >= 0) {
                ma.activeKind = "stream"
                if (streamHost.item) streamHost.item.currentSlot = slot
                else ma._pendingStreamSlot = slot
            }
        }
    }
    property var _selectedFiles: ({})
    property int _anchorIndex: -1
    property int _pendingStreamSlot: -1
    property string _draggingPath: ""
    property string _suppressClickPath: ""
    property bool _manualDragging: false
    property bool _dragInCenter: false
    property real _dragX: 0
    property real _dragY: 0

    Component.onCompleted: refreshHistory()
    Timer {
        interval: 1000; repeat: true; running: ma.visible
        onTriggered: ma.refreshHistory()
    }

    // 独立文件 / 文件夹对话框
    FileDialog {
        id: importFileDialog; title: "导入媒体文件"; fileMode: FileDialog.OpenFiles
        nameFilters: ["YUV / 视频 / 码流文件 (*.yuv *.y4m *.mp4 *.mov *.mkv *.h264 *.h265 *.264 *.265 *.vvc *.av1 *.ts)", "所有文件 (*)"]
        onAccepted: { const arr = []; for (let i = 0; i < selectedFiles.length; ++i) arr.push(selectedFiles[i]); ma.addPaths(arr) }
    }
    FolderDialog {
        id: importFolderDialog; title: "导入文件夹"
        onAccepted: {
            const found = Fs.scanVideoFolderPath(ma.normalizePath(selectedFolder), true) || []
            ma.addPaths(found)
        }
    }

    // ═══════════ 左侧素材库（完全参考媒体剪辑 ImageEditorLibrary）═══════════
    Item {
        id: libraryPanel
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: ma.libraryCollapsed ? 0 : 300
        visible: !ma.libraryCollapsed
        clip: true

        Rectangle { anchors.fill: parent; color: "#141419"; border.color: "#26262e"; border.width: 1 }

        ColumnLayout {
            anchors.fill: parent
            anchors.leftMargin: 10; anchors.rightMargin: 10; anchors.topMargin: 10; anchors.bottomMargin: 8
            spacing: 8

            // 第一行：导入 / 文件夹 / 搜索素材
            RowLayout {
                Layout.fillWidth: true; Layout.preferredHeight: 28; spacing: 6
                Rectangle {
                    Layout.preferredWidth: 74; Layout.preferredHeight: 28; radius: 4
                    color: "#23232b"; border.color: "#3a3a44"; border.width: 1
                    Text { anchors.centerIn: parent; text: "导入"; color: "#e8e8ec"; font.pixelSize: 12 }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: importFileDialog.open() }
                }
                Rectangle {
                    Layout.preferredWidth: 32; Layout.preferredHeight: 28; radius: 4
                    color: "#23232b"; border.color: "#3a3a44"; border.width: 1
                    Text { anchors.centerIn: parent; text: "📁"; font.pixelSize: 12 }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: importFolderDialog.open() }
                }
                Rectangle {
                    Layout.fillWidth: true; Layout.preferredHeight: 28; radius: 4
                    color: "#18181e"; border.color: "#3a3a44"; border.width: 1
                    Text {
                        anchors.left: parent.left; anchors.leftMargin: 8; anchors.verticalCenter: parent.verticalCenter
                        text: "搜索素材"; color: "#6a6f76"; font.pixelSize: 12
                        visible: !searchInput.activeFocus && searchInput.text.length === 0
                    }
                    TextInput {
                        id: searchInput; anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 6
                        color: "#e8e8ec"; font.pixelSize: 12; clip: true; selectByMouse: true
                        onTextChanged: ma.query = text
                        Keys.onEscapePressed: { searchInput.text = ""; searchInput.focus = false }
                    }
                }
            }

            // 第二行：全部 / 项数 / 开始分析
            RowLayout {
                Layout.fillWidth: true; Layout.preferredHeight: 28; spacing: 6
                // 顶部 tab：YUV / 码流
                Rectangle {
                    Layout.preferredWidth: 52; Layout.preferredHeight: 24; radius: 4
                    color: ma.activeKind === "yuv" ? "#2a2a32" : "transparent"
                    Text { anchors.centerIn: parent; text: "YUV"; color: ma.activeKind === "yuv" ? "#e8e8ec" : "#8a8a96"; font.pixelSize: 11; font.bold: ma.activeKind === "yuv" }
                    Rectangle { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom; height: 2; color: ma.activeKind === "yuv" ? "#3b8ef2" : "transparent" }
                    MouseArea {
                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                        onClicked: ma.activeKind = "yuv"
                    }
                }
                Rectangle {
                    Layout.preferredWidth: 52; Layout.preferredHeight: 24; radius: 4
                    color: ma.activeKind === "stream" ? "#2a2a32" : "transparent"
                    Text { anchors.centerIn: parent; text: "码流"; color: ma.activeKind === "stream" ? "#e8e8ec" : "#8a8a96"; font.pixelSize: 11; font.bold: ma.activeKind === "stream" }
                    Rectangle { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom; height: 2; color: ma.activeKind === "stream" ? "#3b8ef2" : "transparent" }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: ma.activeKind = "stream" }
                }
                Text { text: ma.visibleItems().length + " 项"; color: "#6a6f76"; font.pixelSize: 11 }
                Item { Layout.fillWidth: true }
                Rectangle {
                    Layout.preferredWidth: 76; Layout.preferredHeight: 26; radius: 5
                    color: "#2a5fc0"
                    Text { anchors.centerIn: parent; text: "开始分析"; color: "#fff"; font.pixelSize: 12; font.bold: true }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: ma.openSelected() }
                }
            }

            // 素材网格
            GridView {
                id: assetGrid
                Layout.fillWidth: true; Layout.fillHeight: true
                clip: true
                model: ma.visibleItems()
                cellWidth: width / 2
                cellHeight: cellWidth * 0.72 + 38
                boundsBehavior: Flickable.StopAtBounds
                delegate: Rectangle {
                    id: assetCard
                    required property var modelData
                    required property int index
                    readonly property string p: String(modelData.path)
                    readonly property string kind: String(modelData.kind)
                    readonly property string thumb: String(ma._thumbCache[p] || "")
                    readonly property bool selected: !!ma._selectedFiles[p]
                    property bool suppressClick: false
                    width: assetGrid.cellWidth - 8; height: assetGrid.cellHeight - 8
                    radius: 5; color: "#1e1e24"
                    border.width: selected ? 2 : 1
                    border.color: selected ? "#3a78c8" : "#2c2c34"

                    // 拖拽代理放在整个工作区根层（见下方 globalDragProxy），
                    // 避免被左侧栏 libraryPanel 的 clip 裁住。

                    Rectangle {
                        anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
                        height: width * 0.72; radius: 5; color: "#141418"; clip: true
                        Image {
                            anchors.fill: parent; anchors.margins: 2
                            visible: kind === "yuv" && thumb !== "" && thumb !== "failed"
                            source: visible ? "data:image/png;base64," + thumb : ""
                            fillMode: Image.PreserveAspectFit; cache: false; asynchronous: true
                        }
                        Text {
                            anchors.centerIn: parent
                            visible: !(kind === "yuv" && thumb !== "" && thumb !== "failed")
                            text: kind === "yuv" ? "YUV" : "码流"
                            color: "#5a5a68"; font.pixelSize: 14; font.bold: true
                        }
                        Rectangle {
                            anchors.left: parent.left; anchors.top: parent.top; anchors.margins: 4
                            width: kind === "yuv" ? 28 : 34; height: 16; radius: 3
                            color: kind === "yuv" ? "#2a3a55" : "#3a2d55"
                            Text { anchors.centerIn: parent; text: kind === "yuv" ? "YUV" : "码流"
                                color: kind === "yuv" ? "#cfe0ff" : "#e0d0ff"; font.pixelSize: 9; font.bold: true }
                        }
                    }
                    ColumnLayout {
                        anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
                        anchors.margins: 4; spacing: 0
                        Text { Layout.fillWidth: true; text: ma.baseName(p); color: "#e8e8ec"; font.pixelSize: 10; elide: Text.ElideRight }
                        Text { Layout.fillWidth: true; text: p; color: "#6a6f76"; font.pixelSize: 8; elide: Text.ElideMiddle }
                    }
                    // 拖拽参考媒体剪辑 ImageEditorLibrary：preventStealing + 手动跟随根层拖影，
                    // 避免 GridView 抢手势或 libraryPanel.clip 裁住拖影。
                    MouseArea {
                        id: cardDragMa
                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                        hoverEnabled: true
                        preventStealing: true
                        property bool dragging: false
                        property real pressX: 0
                        property real pressY: 0
                        onPressed: (m) => {
                            if (m.button === Qt.LeftButton) {
                                const pt = cardDragMa.mapToItem(ma, m.x, m.y)
                                pressX = pt.x; pressY = pt.y
                                dragging = false
                                ma._draggingPath = p
                            }
                        }
                        onPositionChanged: (m) => {
                            if (!(pressedButtons & Qt.LeftButton)) return
                            const pt = cardDragMa.mapToItem(ma, m.x, m.y)
                            if (!dragging) {
                                if (Math.hypot(pt.x - pressX, pt.y - pressY) < 8) return
                                dragging = true
                                ma._manualDragging = true
                                ma._suppressClickPath = p
                            }
                            ma._dragX = pt.x
                            ma._dragY = pt.y
                            const top = centerHost.mapToItem(ma, 0, 0)
                            ma._dragInCenter = pt.x >= top.x && pt.x <= top.x + centerHost.width
                                               && pt.y >= top.y && pt.y <= top.y + centerHost.height
                        }
                        onReleased: {
                            if (dragging) ma.finishDrag(p, ma._dragX, ma._dragY)
                            dragging = false
                        }
                        onCanceled: {
                            ma._manualDragging = false
                            ma._dragInCenter = false
                            ma._draggingPath = ""
                            dragging = false
                        }
                        onClicked: (m) => {
                            if (ma._suppressClickPath === p) {
                                ma._suppressClickPath = ""
                                return
                            }
                            const ctrl = (m.modifiers & Qt.ControlModifier) !== 0
                            const shift = (m.modifiers & Qt.ShiftModifier) !== 0
                            let next = {}
                            let shouldOpen = false
                            if (shift && ma._anchorIndex >= 0) {
                                next = Object.assign({}, ma._selectedFiles)
                                const lo = Math.min(ma._anchorIndex, index), hi = Math.max(ma._anchorIndex, index)
                                for (let i = lo; i <= hi && i < assetGrid.count; ++i)
                                    next[assetGrid.itemAtIndex(i).p] = true
                            } else if (ctrl) {
                                next = Object.assign({}, ma._selectedFiles)
                                if (next[p]) delete next[p]; else next[p] = true
                                ma._anchorIndex = index
                            } else {
                                next = { [p]: true }
                                ma._anchorIndex = index
                                shouldOpen = true
                            }
                            ma._selectedFiles = next
                            if (shouldOpen) {
                                ma.activeKind = kind
                                ma.openSelected()
                            }
                        }
                        onDoubleClicked: {
                            ma._selectedFiles = ({ [p]: true })
                            ma.openSelected()
                        }
                    }
                }
            }
        }
    }

    // ── 根层跟随拖影：与媒体剪辑一致，手动跟随鼠标，不受左栏 clip 或 GridView 抢手势影响 ──
    Rectangle {
        id: globalDragProxy
        width: 120; height: 76; radius: 6
        visible: ma._manualDragging
        z: 1000
        x: ma._dragX - width / 2
        y: ma._dragY - height / 2
        color: ma._dragInCenter ? "#cc2a5fc0" : "#cc2a3a55"
        border.color: ma._dragInCenter ? "#9fc4ff" : "#6ba3f7"; border.width: ma._dragInCenter ? 2 : 1
        Text {
            anchors.centerIn: parent; text: ma.baseName(ma._draggingPath)
            color: "#ffffff"; font.pixelSize: 11; elide: Text.ElideMiddle
        }
    }

    // ── 顶部工具条：仅返回主界面；侧栏/全屏按钮统一在标题栏 ──
    Rectangle {
        id: topBar
        anchors.left: libraryPanel.right; anchors.right: parent.right; anchors.top: parent.top
        height: 36; color: "#141419"; border.color: "#26262e"; border.width: 1
        RowLayout {
            anchors.fill: parent; anchors.leftMargin: 10
            Rectangle {
                Layout.preferredWidth: 24; Layout.preferredHeight: 24; radius: 4
                color: homeMa.containsMouse ? "#2a2e38" : "transparent"
                Canvas {
                    anchors.centerIn: parent; width: 16; height: 16
                    property color c: homeMa.containsMouse ? "#e8e8ec" : "#9aa0a6"
                    onCChanged: requestPaint()
                    onPaint: {
                        const ctx = getContext("2d"); ctx.reset()
                        ctx.lineWidth = 1.4; ctx.strokeStyle = c; ctx.lineCap = "round"; ctx.lineJoin = "round"
                        ctx.beginPath(); ctx.moveTo(2.2, 7.4); ctx.lineTo(8, 2.4); ctx.lineTo(13.8, 7.4); ctx.stroke()
                        ctx.beginPath(); ctx.moveTo(4, 6.8); ctx.lineTo(4, 13.8); ctx.lineTo(12, 13.8); ctx.lineTo(12, 6.8); ctx.stroke()
                    }
                }
                MouseArea {
                    id: homeMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                    onClicked: root.currentTab = "home"
                    ToolTip.visible: containsMouse; ToolTip.delay: 400; ToolTip.text: "返回主界面"
                }
            }
        }
    }

    // ── 中间：实际渲染画面（仅开始后加载）──
    Item {
        id: centerHost
        anchors.left: libraryPanel.right; anchors.right: parent.right
        anchors.top: topBar.bottom; anchors.bottom: parent.bottom
        anchors.rightMargin: ma._rightOpen && !ma.fullscreenMode
            ? (ma.activeKind === "yuv" ? root.yuvSidebarUserWidth : root.streamSidebarUserWidth) : 0

        // 手动拖拽进入中间预览区时显示提示；真正的新增打开由 finishDrag 判定
        Rectangle {
            anchors.fill: parent
            visible: ma._manualDragging && ma._dragInCenter
            z: 50
            color: "#1a2a5fc0"
            border.color: "#6ba3f7"; border.width: 2
            Text { anchors.centerIn: parent; text: "松开以新增打开"; color: "#ffffff"; font.pixelSize: 16; font.bold: true }
        }

        Loader {
            id: yuvHost; anchors.fill: parent
            active: ma.activeKind === "yuv" && YuvBridge.slotCount > 0
            source: "qrc:/yuv/YuvWindow.qml"
            onLoaded: { if (item && item.closeRequested) item.closeRequested.connect(function() { YuvBridge.closeAll() }) }
        }
        Binding {
            target: yuvHost.item
            property: "layoutMode"
            value: ma.yuvView ? ma.yuvView.layoutMode : "auto"
            when: yuvHost.item !== null
            restoreMode: Binding.RestoreNone
        }
        Binding {
            target: yuvHost.item
            property: "gridColumns"
            value: ma.yuvView ? ma.yuvView.gridColumns : 0
            when: yuvHost.item !== null
            restoreMode: Binding.RestoreNone
        }
        Binding {
            target: yuvHost.item
            property: "carouselIndex"
            value: ma.yuvView ? ma.yuvView.carouselIndex : 0
            when: yuvHost.item !== null
            restoreMode: Binding.RestoreNone
        }
        Loader {
            id: streamHost; anchors.fill: parent
            active: ma.activeKind === "stream" && StreamBridge.slotCount > 0
            sourceComponent: Component {
                StreamView { anchors.fill: parent; currentSlot: 0 }
            }
            onLoaded: {
                if (item && ma._pendingStreamSlot >= 0) {
                    item.currentSlot = ma._pendingStreamSlot
                    ma._pendingStreamSlot = -1
                }
            }
        }
    }
}
