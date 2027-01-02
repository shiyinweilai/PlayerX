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
import "image"

Item {
    id: ma
    anchors.fill: parent

    property bool libraryCollapsed: false
    property bool fullscreenMode: false
    property bool listMode: false              // 默认网格预览；可切列表模式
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
    function _anchorRange(anchor, clicked, count, currentSelected) {
        const next = Object.assign({}, currentSelected)
        const lo = Math.min(anchor, clicked), hi = Math.max(anchor, clicked)
        const items = visibleItems()
        for (let i = lo; i <= hi && i < count && i < items.length; ++i)
            next[items[i].path] = true
        return next
    }
    function onAssetClicked(p, kind, index, modifiers, viewCount, itemAtFn) {
        const ctrl = (modifiers & Qt.ControlModifier) !== 0
        const shift = (modifiers & Qt.ShiftModifier) !== 0
        let next = {}
        let shouldOpen = false
        if (shift && _anchorIndex >= 0) {
            next = Object.assign({}, _selectedFiles)
            const lo = Math.min(_anchorIndex, index), hi = Math.max(_anchorIndex, index)
            for (let i = lo; i <= hi && i < viewCount && i < visibleItems().length; ++i) {
                const it = itemAtFn ? itemAtFn(i) : visibleItems()[i]
                if (it) next[it] = true
            }
        } else if (ctrl) {
            next = Object.assign({}, _selectedFiles)
            if (next[p]) delete next[p]; else next[p] = true
            _anchorIndex = index
        } else {
            next = { [p]: true }
            _anchorIndex = index
            shouldOpen = true
        }
        _selectedFiles = next
        if (shouldOpen) {
            activeKind = kind
            openSelected()
        }
    }
    function onAssetDoubleClicked(p) {
        _selectedFiles = ({ [p]: true })
        openSelected()
    }

    // ── 右键菜单（恢复 YuvSetupView 原有能力，适配新左栏）──
    property var _ctxPaths: []
    property bool batchExporting: false
    property string batchExportStatus: ""
    property string batchExportPath: ""
    property bool batchExportOk: false
    property real batchExportRatio: 0
    property int batchExportFirstUi: 1
    property int batchExportLastUi: 0
    property int batchExportGopSize: 32
    property bool batchExpGop: true
    property bool batchExpHistSummary: true
    property bool batchExpHistBins: false
    property bool batchExpGradient: true
    property bool batchExpFeatures: true
    TextEdit { id: ctxClipHelper; visible: false; width: 0; height: 0 }
    function _copyPathsToClipboard(paths) {
        ctxClipHelper.text = paths.join("\n")
        ctxClipHelper.selectAll()
        ctxClipHelper.copy()
        ctxClipHelper.deselect()
        ctxClipHelper.text = ""
    }
    function rightClickAsset(p, maItem, mx, my) {
        console.log("[MEDIA RIGHT] reached, path:", p)
        _ctxPaths = _selectedFiles[p] ? _selectedPathsOfKind(kindOf(p)) : [p]
        const ov = typeof Overlay !== "undefined" && ma.Overlay ? ma.Overlay.overlay : null
        const base = ov || ma
        const gp = maItem.mapToItem(base, mx, my)
        if (ov) assetCtxMenu.parent = ov
        assetCtxMenu.x = Math.max(8, Math.min(gp.x, base.width - 204))
        assetCtxMenu.y = Math.max(8, Math.min(gp.y + 4, base.height - 196))
        console.log("[MEDIA RIGHT] open at", assetCtxMenu.x, assetCtxMenu.y, "ctx", _ctxPaths.length)
        Qt.callLater(function() { assetCtxMenu.open() })
    }
    function removePathsFromHistory(paths) {
        const yuvRemove = paths.filter(p => kindOf(p) === "yuv")
        const streamRemove = paths.filter(p => kindOf(p) === "stream")
        if (yuvRemove.length > 0) {
            const arr = YuvBridge.yuvFileList().filter(p => yuvRemove.indexOf(p) < 0)
            YuvBridge.setYuvFileList(arr)
        }
        if (streamRemove.length > 0) {
            const arr = StreamBridge.streamFileList().filter(p => streamRemove.indexOf(p) < 0)
            StreamBridge.setStreamFileList(arr)
        }
        const sel = Object.assign({}, _selectedFiles)
        for (let i = 0; i < paths.length; ++i) delete sel[paths[i]]
        _selectedFiles = sel
        refreshHistory()
    }
    function parseFilenameParams(filePath) {
        const name = baseName(filePath)
        const parts = name.replace(/\.[^.]+$/, "").split('_')
        let w = 0, h = 0, fps = 0, is10bit = false, whIdx = -1
        for (let i = 0; i < parts.length; ++i) {
            if (/^10bit$/i.test(parts[i])) { is10bit = true; continue }
            const m = parts[i].match(/^(\d+)[xX](\d+)$/)
            if (m && whIdx < 0) {
                const pw = parseInt(m[1]), ph = parseInt(m[2])
                if (pw >= 16 && pw <= 16384 && ph >= 16 && ph <= 16384) {
                    w = pw; h = ph; whIdx = i
                }
            }
        }
        if (whIdx >= 0 && whIdx + 1 < parts.length) {
            const f = parseFloat(parts[whIdx + 1])
            if (!isNaN(f) && f >= 1 && f <= 240) fps = f
        }
        return { width: w, height: h, fps: fps, is10bit: is10bit }
    }
    function resolveExportJob(path) {
        let w = 1920, h = 1080, fmt = "yuv420p", fps = 30.0
        const stored = YuvBridge.yuvFileParams(path)
        if (stored && stored.length > 0) {
            const parts = stored.split('|')
            const wh = parts[0].split('x')
            if (wh.length === 2) { w = parseInt(wh[0]) || 1920; h = parseInt(wh[1]) || 1080 }
            if (parts.length >= 2 && parts[1].length > 0) fmt = parts[1]
            if (parts.length >= 3) fps = parseFloat(parts[2]) || 30.0
        } else {
            const parsed = parseFilenameParams(path)
            if (parsed.width > 0) w = parsed.width
            if (parsed.height > 0) h = parsed.height
            if (parsed.fps > 0) fps = parsed.fps
            if (parsed.is10bit && fmt.indexOf("10") < 0) fmt = fmt + "10le"
            YuvBridge.setYuvFileParams(path, w + "x" + h + "|" + fmt + "|" + fps + "|" + (parsed.is10bit ? 10 : 8))
        }
        return { path: path, width: w, height: h, format: fmt, fps: fps }
    }
    function applyBatchExportRange() {
        const a = Math.max(1, parseInt(ma.batchExportFirstField.text) || 1)
        const lastTxt = ma.batchExportLastField.text ? ma.batchExportLastField.text.trim() : ""
        const b = lastTxt.length === 0 ? 0 : Math.max(1, parseInt(lastTxt) || 0)
        const g = Math.max(1, Math.min(4096, parseInt(ma.batchExportGopField.text) || 32))
        batchExportFirstUi = a; batchExportLastUi = b; batchExportGopSize = g
        ma.batchExportFirstField.text = String(a)
        if (b > 0) ma.batchExportLastField.text = String(b)
        return { a: a, b: b, g: g }
    }
    function startFeatureExport() {
        const paths = _ctxPaths.length > 0 ? _ctxPaths : _selectedPathsOfKind("yuv")
        const yuvPaths = paths.filter(p => kindOf(p) === "yuv")
        if (yuvPaths.length === 0) {
            batchExportStatus = "请选择要导出的 YUV 文件"
            return
        }
        const r = applyBatchExportRange()
        const jobs = yuvPaths.map(p => resolveExportJob(p))
        batchExporting = true
        batchExportOk = false
        batchExportPath = ""
        batchExportRatio = 0
        batchExportStatus = "正在导出 " + jobs.length + " 个序列…"
        YuvBridge.startExportFrameStatsBatch(jobs, {
            histSummary: batchExpHistSummary,
            histBins: batchExpHistBins,
            gradient: batchExpGradient,
            features: batchExpFeatures,
            gopSummary: batchExpGop,
            gopSize: r.g,
            firstFrame: r.a - 1,
            lastFrame: r.b > 0 ? (r.b - 1) : -1
        })
    }
    Connections {
        target: YuvBridge
        function onStatsExportProgress(message, ratio) {
            batchExporting = true
            batchExportStatus = message
            batchExportRatio = ratio
        }
        function onStatsExportFinished(ok, message, path) {
            batchExporting = false
            batchExportOk = ok
            batchExportStatus = message
            batchExportPath = path || ""
        }
    }

    function startAssetDrag(p) { ma._draggingPath = p }
    function updateAssetDrag(p, maItem, x, y) {
        if (!(maItem.pressedButtons & Qt.LeftButton)) return
        const pt = maItem.mapToItem(ma, x, y)
        if (!maItem.dragging) {
            if (Math.hypot(pt.x - maItem.pressX, pt.y - maItem.pressY) < 8) return
            maItem.dragging = true
            ma._manualDragging = true
            ma._suppressClickPath = p
        }
        ma._dragX = pt.x
        ma._dragY = pt.y
        const top = centerHost.mapToItem(ma, 0, 0)
        ma._dragInCenter = pt.x >= top.x && pt.x <= top.x + centerHost.width
                           && pt.y >= top.y && pt.y <= top.y + centerHost.height
    }
    function endAssetDrag(maItem) {
        if (maItem.dragging) ma.finishDrag(ma._draggingPath, ma._dragX, ma._dragY)
        maItem.dragging = false
    }
    function cancelAssetDrag(maItem) {
        ma._manualDragging = false
        ma._dragInCenter = false
        ma._draggingPath = ""
        maItem.dragging = false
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
                        Layout.preferredWidth: 28; Layout.preferredHeight: 26; radius: 4
                        color: viewModeMa.containsMouse ? "#2a2e38" : "transparent"
                        ImageEdIcon {
                            anchors.centerIn: parent
                            name: ma.listMode ? "grid" : "list"
                            size: 16
                            color: viewModeMa.containsMouse ? "#e8e8ec" : "#9aa0a6"
                        }
                        MouseArea {
                        id: viewModeMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: ma.listMode = !ma.listMode
                        ToolTip.visible: containsMouse; ToolTip.delay: 400
                        ToolTip.text: ma.listMode ? "切换为网格预览" : "切换为列表模式"
                    }
                }
                Rectangle {
                    Layout.preferredWidth: 76; Layout.preferredHeight: 26; radius: 5
                    color: "#2a5fc0"
                    Text { anchors.centerIn: parent; text: "开始分析"; color: "#fff"; font.pixelSize: 12; font.bold: true }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: ma.openSelected() }
                }
            }

            // 默认：网格预览
            GridView {
                id: assetGrid
                visible: !ma.listMode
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
                        acceptedButtons: Qt.LeftButton
                        property bool dragging: false
                        property real pressX: 0
                        property real pressY: 0
                        onPressed: (m) => {
                            const pt = cardDragMa.mapToItem(ma, m.x, m.y)
                            pressX = pt.x; pressY = pt.y
                            dragging = false
                            ma.startAssetDrag(p)
                        }
                        onPositionChanged: (m) => ma.updateAssetDrag(p, cardDragMa, m.x, m.y)
                        onReleased: ma.endAssetDrag(cardDragMa)
                        onCanceled: ma.cancelAssetDrag(cardDragMa)
                        onClicked: (m) => {
                            if (ma._suppressClickPath === p) {
                                ma._suppressClickPath = ""
                                return
                            }
                            ma.onAssetClicked(p, kind, index, m.modifiers, assetGrid.count,
                                              function(i) {
                                                  const it = assetGrid.itemAtIndex(i)
                                                  return it ? it.p : null
                                              })
                        }
                        onDoubleClicked: ma.onAssetDoubleClicked(p)
                    }
                    // 独立右键层：与原 YuvSetupView 一致，不 preventStealing，
                    // 避免拖拽手势吞掉 macOS 右键事件。
                    MouseArea {
                        id: cardRightMa
                        anchors.fill: parent
                        z: 2
                        acceptedButtons: Qt.RightButton
                        cursorShape: Qt.PointingHandCursor
                        onClicked: (m) => ma.rightClickAsset(p, cardRightMa, m.x, m.y)
                    }
                }
            }
            // 列表模式：紧凑行 + 缩略图 + 文件名/路径，复用同一套选择/拖拽逻辑
            ListView {
                id: assetList
                visible: ma.listMode
                Layout.fillWidth: true; Layout.fillHeight: true
                clip: true
                model: ma.visibleItems()
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                delegate: Rectangle {
                    id: assetRow
                    required property var modelData
                    required property int index
                    readonly property string p: String(modelData.path)
                    readonly property string kind: String(modelData.kind)
                    readonly property string thumb: String(ma._thumbCache[p] || "")
                    readonly property bool selected: !!ma._selectedFiles[p]
                    width: assetList.width
                    height: 44
                    radius: 4
                    color: selected ? "#1e2a3e" : (rowDragMa.containsMouse ? "#1e1e26" : "transparent")
                    border.width: selected ? 1 : 0
                    border.color: "#3a78c8"

                    Rectangle {
                        anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom
                        anchors.margins: 4; width: 44; radius: 3; color: "#141418"; clip: true
                        Image {
                            anchors.fill: parent; anchors.margins: 1
                            visible: kind === "yuv" && thumb !== "" && thumb !== "failed"
                            source: visible ? "data:image/png;base64," + thumb : ""
                            fillMode: Image.PreserveAspectFit; cache: false; asynchronous: true
                        }
                        Text {
                            anchors.centerIn: parent
                            visible: !(kind === "yuv" && thumb !== "" && thumb !== "failed")
                            text: kind === "yuv" ? "YUV" : "码流"
                            color: "#5a5a68"; font.pixelSize: 8; font.bold: true
                        }
                    }
                    ColumnLayout {
                        anchors.left: parent.left; anchors.leftMargin: 56; anchors.right: parent.right; anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter; spacing: 0
                        Text { Layout.fillWidth: true; text: ma.baseName(p); color: "#e8e8ec"; font.pixelSize: 11; elide: Text.ElideRight }
                        Text { Layout.fillWidth: true; text: p; color: "#6a6f76"; font.pixelSize: 8; elide: Text.ElideMiddle }
                    }
                    MouseArea {
                        id: rowDragMa
                        hoverEnabled: true
                        preventStealing: true
                        acceptedButtons: Qt.LeftButton
                        cursorShape: Qt.PointingHandCursor
                        property bool dragging: false
                        property real pressX: 0
                        property real pressY: 0
                        onPressed: (m) => {
                            const pt = rowDragMa.mapToItem(ma, m.x, m.y)
                            pressX = pt.x; pressY = pt.y
                            dragging = false
                            ma.startAssetDrag(p)
                        }
                        onPositionChanged: (m) => ma.updateAssetDrag(p, rowDragMa, m.x, m.y)
                        onReleased: ma.endAssetDrag(rowDragMa)
                        onCanceled: ma.cancelAssetDrag(rowDragMa)
                        onClicked: (m) => {
                            if (ma._suppressClickPath === p) {
                                ma._suppressClickPath = ""
                                return
                            }
                            ma.onAssetClicked(p, kind, index, m.modifiers, assetList.count,
                                              function(i) {
                                                  const it = assetList.itemAtIndex(i)
                                                  return it ? it.p : null
                                              })
                        }
                        onDoubleClicked: ma.onAssetDoubleClicked(p)
                    }
                    MouseArea {
                        id: rowRightMa
                        anchors.fill: parent
                        z: 2
                        acceptedButtons: Qt.RightButton
                        cursorShape: Qt.PointingHandCursor
                        onClicked: (m) => ma.rightClickAsset(p, rowRightMa, m.x, m.y)
                    }
                }
            }
        }
    }

    component AssetMenuItem: MenuItem {
        id: assetMenuItem
        height: 28
        contentItem: Text {
            text: assetMenuItem.text
            color: assetMenuItem.enabled ? "#e8e8ec" : "#6a6f76"
            font.pixelSize: 12
            leftPadding: 12
            verticalAlignment: Text.AlignVCenter
        }
        background: Rectangle {
            color: assetMenuItem.enabled && assetMenuItem.hovered ? "#2a3a55" : "transparent"
            radius: 4
        }
    }
    component AssetMenuSeparator: MenuSeparator {
        height: 1; topPadding: 4; bottomPadding: 4
        contentItem: Rectangle { color: "#2c2c34"; implicitHeight: 1 }
        background: Rectangle { color: "transparent" }
    }
    Menu {
        id: assetCtxMenu
        width: 196
        topPadding: 6; bottomPadding: 6; leftPadding: 4; rightPadding: 4; spacing: 0
        background: Rectangle {
            implicitWidth: 196; implicitHeight: 160
            color: "#fa17171a"; border.color: "#3a3a44"; border.width: 1; radius: 6
        }
        readonly property bool single: ma._ctxPaths.length === 1
        AssetMenuItem {
            text: "导出特征"
            enabled: ma._ctxPaths.length > 0 && !ma.batchExporting
            onTriggered: {
                const yuvs = ma._ctxPaths.filter(p => ma.kindOf(p) === "yuv")
                if (yuvs.length === 0) {
                    ma.batchExportStatus = "码流不支持导出特征"
                    return
                }
                ma.batchExportFirstUi = 1
                ma.batchExportLastUi = 0
                ma.batchExportStatus = ""
                ma.batchExportPath = ""
                ma.batchExportOk = false
                ma.batchExportRatio = 0
                ma.batchExportFirstField.text = "1"
                ma.batchExportLastField.text = ""
                ma.featureExportPopup.open()
            }
        }
        AssetMenuSeparator {}
        AssetMenuItem {
            text: "打开文件所在位置"
            enabled: assetCtxMenu.single
            onTriggered: Fs.revealInFileManager(ma._ctxPaths[0])
        }
        AssetMenuItem {
            text: "复制文件路径"
            enabled: ma._ctxPaths.length > 0
            onTriggered: ma._copyPathsToClipboard(ma._ctxPaths)
        }
        AssetMenuSeparator {}
        AssetMenuItem {
            text: ma._ctxPaths.length > 1
                  ? "从列表移除（" + ma._ctxPaths.length + " 个文件）" : "从列表移除"
            enabled: ma._ctxPaths.length > 0
            onTriggered: ma.removePathsFromHistory(ma._ctxPaths.slice())
        }
    }

    // 批量导出特征弹窗（与 YuvSetupView 右键「导出特征」完整一致）
    Popup {
        id: featureExportPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        padding: 0
        closePolicy: ma.batchExporting ? Popup.NoAutoClose : (Popup.CloseOnEscape | Popup.CloseOnPressOutside)
        background: Rectangle { color: "#16181d"; radius: 10; border.color: "#2c3138"; border.width: 1 }
        Column {
            width: 368
            Item {
                width: parent.width; height: 44
                Text { anchors.left: parent.left; anchors.leftMargin: 16; anchors.verticalCenter: parent.verticalCenter
                    text: "批量导出特征"; color: "#e8eaed"; font.pixelSize: 14; font.bold: true }
                Text { anchors.right: parent.right; anchors.rightMargin: 16; anchors.verticalCenter: parent.verticalCenter
                    text: ma._ctxPaths.filter(p => ma.kindOf(p) === "yuv").length + " 个序列"; color: "#7d848c"; font.pixelSize: 11 }
            }
            Rectangle { width: parent.width; height: 1; color: "#2c3138" }
            Column {
                width: parent.width; padding: 16; spacing: 12
                Text { width: parent.width - 32; wrapMode: Text.WordWrap; font.pixelSize: 10; color: "#6a7078"
                    text: "不必开始渲染。按保存参数（或文件名解析）打开每个选中序列，范围对每个文件各自截断。" }
                Row {
                    width: parent.width - 32; spacing: 16
                    Column {
                        spacing: 6
                        Text { text: "帧范围"; color: "#8b9198"; font.pixelSize: 11 }
                        Row {
                            spacing: 6
                            Rectangle {
                                width: 72; height: 28; radius: 5; color: "#0f1114"; border.color: "#2c3138"
                                TextField {
                                    id: batchExportFirstField
                                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                    text: "1"; color: "#e8eaed"; font.pixelSize: 12; font.family: "Menlo"
                                    selectByMouse: true; enabled: !ma.batchExporting
                                    verticalAlignment: Text.AlignVCenter; background: Item {}
                                    onEditingFinished: ma.applyBatchExportRange()
                                }
                            }
                            Text { anchors.verticalCenter: parent.verticalCenter; text: "–"; color: "#6a7078"; font.pixelSize: 12 }
                            Rectangle {
                                width: 72; height: 28; radius: 5; color: "#0f1114"; border.color: "#2c3138"
                                TextField {
                                    id: batchExportLastField
                                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                    placeholderText: "全部"; placeholderTextColor: "#5a6068"
                                    color: "#e8eaed"; font.pixelSize: 12; font.family: "Menlo"
                                    selectByMouse: true; enabled: !ma.batchExporting
                                    verticalAlignment: Text.AlignVCenter; background: Item {}
                                    onEditingFinished: ma.applyBatchExportRange()
                                }
                            }
                        }
                    }
                    Column {
                        spacing: 6
                        Text { text: "GOP 大小"; color: "#8b9198"; font.pixelSize: 11 }
                        Rectangle {
                            width: 88; height: 28; radius: 5; color: "#0f1114"; border.color: "#2c3138"
                            TextField {
                                id: batchExportGopField
                                anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                text: String(ma.batchExportGopSize); color: "#e8eaed"; font.pixelSize: 12; font.family: "Menlo"
                                selectByMouse: true; enabled: !ma.batchExporting
                                verticalAlignment: Text.AlignVCenter; background: Item {}
                                onEditingFinished: ma.applyBatchExportRange()
                            }
                        }
                    }
                }
                Column {
                    width: parent.width - 32; spacing: 6
                    Text { text: "逐帧列"; color: "#8b9198"; font.pixelSize: 11 }
                    Grid {
                        width: parent.width; columns: 2; columnSpacing: 6; rowSpacing: 6
                        Repeater {
                            model: [
                                { k: "batchExpHistSummary", t: "直方摘要", s: "均值 / 方差 / 极值" },
                                { k: "batchExpHistBins", t: "直方桶", s: "Y/U/V 整列" },
                                { k: "batchExpGradient", t: "梯度纹理", s: "四向 · Lap · Ten" },
                                { k: "batchExpFeatures", t: "帧级特征", s: "TI / 限幅 / 块方差" }
                            ]
                            delegate: Rectangle {
                                required property var modelData
                                width: 160; height: 40; radius: 6
                                color: ma[modelData.k] ? "#1c2430" : "#121417"
                                border.color: ma[modelData.k] ? "#3a6fd8" : "#2c3138"
                                Text { anchors.left: parent.left; anchors.leftMargin: 10; anchors.verticalCenter: parent.verticalCenter
                                    text: (ma[modelData.k] ? "✓  " : "    ") + modelData.t + "（" + modelData.s + "）"
                                    color: "#e0e3e7"; font.pixelSize: 11 }
                                MouseArea { anchors.fill: parent; enabled: !ma.batchExporting; cursorShape: Qt.PointingHandCursor
                                    onClicked: ma[modelData.k] = !ma[modelData.k] }
                            }
                        }
                    }
                }
                Text { visible: ma.batchExportStatus.length > 0; text: ma.batchExportStatus
                    color: ma.batchExportOk && !ma.batchExporting ? "#6fbf73" : "#9aa0a6"; font.pixelSize: 11; wrapMode: Text.WordWrap; width: parent.width - 32 }
                Row {
                    spacing: 8
                    Rectangle {
                        visible: ma.batchExportOk && ma.batchExportPath.length > 0 && !ma.batchExporting
                        width: 116; height: 28; radius: 5; color: "#252528"; border.color: "#3a3a44"
                        Text { anchors.centerIn: parent; text: "打开所在文件夹"; color: "#cccccc"; font.pixelSize: 12 }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                            onClicked: Fs.revealInFileManager(ma.batchExportPath) }
                    }
                    Rectangle {
                        width: 72; height: 28; radius: 5; color: ma.batchExporting ? "#807a2e2e" : "#2a5fc0"
                        Text { anchors.centerIn: parent; text: ma.batchExporting ? "停止" : "导出"; color: "#fff"; font.pixelSize: 12 }
                        MouseArea {
                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (ma.batchExporting) { YuvBridge.stopExportFrameStats(); return }
                                const r = ma.applyBatchExportRange()
                                const paths = ma._ctxPaths.filter(p => ma.kindOf(p) === "yuv")
                                if (paths.length === 0) { ma.batchExportStatus = "请先选择要导出的文件"; return }
                                const jobs = paths.map(p => ma.resolveExportJob(p))
                                ma.batchExporting = true; ma.batchExportOk = false; ma.batchExportPath = ""
                                ma.batchExportRatio = 0
                                ma.batchExportStatus = "正在导出 " + jobs.length + " 个序列…"
                                YuvBridge.startExportFrameStatsBatch(jobs, {
                                    histSummary: ma.batchExpHistSummary, histBins: ma.batchExpHistBins,
                                    gradient: ma.batchExpGradient, features: ma.batchExpFeatures,
                                    gopSummary: ma.batchExpGop, gopSize: r.g,
                                    firstFrame: r.a - 1, lastFrame: r.b > 0 ? (r.b - 1) : -1
                                })
                            }
                        }
                    }
                    Rectangle {
                        width: 72; height: 28; radius: 5; color: "#2a2a32"
                        Text { anchors.centerIn: parent; text: "关闭"; color: "#cccccc"; font.pixelSize: 12 }
                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                            onClicked: featureExportPopup.close() }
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

    // ── 中间：实际渲染画面（顶部不再占一行，返回主界面已移到标题栏右上角）──
    Item {
        id: centerHost
        anchors.left: libraryPanel.right; anchors.right: parent.right
        anchors.top: parent.top; anchors.bottom: parent.bottom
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
