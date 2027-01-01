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
    //   · 码流：始终只保留一个 slot。点任一码流先 closeAll 再打开该文件，
    //     底部不会出现 1/2/3/4 多槽位，依次单击即依次切换画面。
    //   · YUV：沿用多 slot 打开（最多 9 个）。
    function openSelected() {
        const sel = _selectedPaths()
        if (sel.length === 0) return
        const yuvs = [], streams = []
        for (let i = 0; i < sel.length; ++i) {
            if (kindOf(sel[i]) === "yuv") yuvs.push(sel[i])
            else streams.push(sel[i])
        }
        if (yuvs.length > 0) {
            ma.activeKind = "yuv"
            YuvBridge.openFiles(yuvs.slice(0, 9))
        }
        if (streams.length > 0) {
            ma.activeKind = "stream"
            const p = streams[0]
            // 只保留单 slot：先清掉旧的，再打开当前选中的第一个
            StreamBridge.closeAll()
            const slot = StreamBridge.openFile(p)
            if (slot >= 0) {
                if (streamHost.item) streamHost.item.currentSlot = slot
                else ma._pendingStreamSlot = slot
            }
        }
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
    property var _selectedFiles: ({})
    property int _anchorIndex: -1
    property int _pendingStreamSlot: -1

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
                Rectangle {
                    Layout.preferredWidth: 54; Layout.preferredHeight: 24; radius: 4
                    color: "#2a2a32"
                    Text { anchors.centerIn: parent; text: "全部"; color: "#e8e8ec"; font.pixelSize: 11 }
                }
                Text { text: ma.historyItems.length + " 项"; color: "#6a6f76"; font.pixelSize: 11 }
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
                model: {
                    const q = ma.query.trim().toLowerCase()
                    return q ? ma.historyItems.filter(it => ma.baseName(it.path).toLowerCase().indexOf(q) >= 0)
                             : ma.historyItems
                }
                cellWidth: width / 2
                cellHeight: cellWidth * 0.72 + 38
                boundsBehavior: Flickable.StopAtBounds
                delegate: Rectangle {
                    required property var modelData
                    required property int index
                    readonly property string p: String(modelData.path)
                    readonly property string kind: String(modelData.kind)
                    readonly property string thumb: String(ma._thumbCache[p] || "")
                    readonly property bool selected: !!ma._selectedFiles[p]
                    width: assetGrid.cellWidth - 8; height: assetGrid.cellHeight - 8
                    radius: 5; color: "#1e1e24"
                    border.width: selected ? 2 : 1
                    border.color: selected ? "#3a78c8" : "#2c2c34"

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
                    MouseArea {
                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                        onClicked: (m) => {
                            const ctrl = (m.modifiers & Qt.ControlModifier) !== 0
                            const shift = (m.modifiers & Qt.ShiftModifier) !== 0
                            let next = {}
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
                                next[p] = true
                                ma._anchorIndex = index
                                // 单击码流：直接切换到这一个（始终单 slot）
                                if (kind === "stream") {
                                    ma.activeKind = "stream"
                                    StreamBridge.closeAll()
                                    const slot = StreamBridge.openFile(p)
                                    if (slot >= 0) {
                                        if (streamHost.item) streamHost.item.currentSlot = slot
                                        else ma._pendingStreamSlot = slot
                                    }
                                }
                            }
                            ma._selectedFiles = next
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

        Loader {
            id: yuvHost; anchors.fill: parent
            active: ma.activeKind === "yuv" && YuvBridge.slotCount > 0
            source: "qrc:/yuv/YuvWindow.qml"
            onLoaded: { if (item && item.closeRequested) item.closeRequested.connect(function() { YuvBridge.closeAll() }) }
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
