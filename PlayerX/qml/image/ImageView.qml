// ImageView.qml — 图片分析视图（仿 StreamView / YuvSetupView 的两阶段结构）
//
// 阶段切换：
//   - setup 阶段：ImageBridge.slotCount === 0
//       · 让出左侧导航栏
//       · 显示「文件列表 + 添加/清空 + 当前选中文件信息」+「▶ 开始分析」按钮
//   - render 阶段：ImageBridge.slotCount > 0
//       · 沉浸满屏
//       · 顶部图片信息条 / 中部图片显示区 / 底部全局总控栏
//       · 2 路时支持滑动对比模式

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import PlayerX 1.0
import PlayerX.ImageTools 1.0

Item {
    id: imageView
    property int currentSlot: 0
    signal switchTab(string tab)
    // 自由画布导出结束：ok 是否成功、path 保存路径、message 可直接展示的文字、
    // sizeText 导出尺寸（如 "640 × 1706"）
    signal canvasExportFinished(bool ok, string path, string message, string sizeText)

    // ── 文件列表（setup 阶段用） ──────────────────────────────────
    property var pendingFiles: []
    property int pendingSelectedIndex: -1
    property string pendingStatus: ""
    property bool _pendingLoaded: false

    // ── 文件探测 ──
    property var _probeCache: ({})
    property var _probeData: ({})
    property bool _probing: false

    // ── 多选 ──
    property var _selectedFiles: ({})
    property bool _selectAllChecked: false
    property int _anchorIndex: -1

    // ── 滑动对比模式 ──
    property bool sliderCompareActive: false
    // 画布模式当前选中的图层 index（-1 = 无选中，底部按钮作用于全部图层）
    property int canvasSelectedIndex: -1
    property real splitRatio: 0.5

    // ── 内嵌信息条显隐（C 快捷键切换，默认显示）──
    property bool imageInfoVisible: true

    // ── 渲染模式（顶部菜单切换，默认"standard"=Mipmap+Smooth，最通用）──
    //   "standard"  → 整数倍放大 nearest-neighbor，缩小双三次（默认）
    //   "smooth"    → 始终双三次插值，放大柔和
    //   "pixel"     → 始终最近邻，像素精确，适合逐像素分析
    property string renderMode: "standard"

    // ── 布局模式（顶部菜单切换）──
    //   "auto"       → 自动：1路单显，多路网格
    //   "carousel"   → 轮播：单通道逐张显示，左右键切换
    //   "horizontal" → 横排：所有图片水平排列，可滚动
    //   "grid"       → 网格：块状排列，列数可调
    //   "canvas"     → 自由画布：图层自由拖动/吸附/对齐（默认，Compositor 能力模型）
    property string layoutMode: "canvas"
    property int gridColumns: 0      // 0=自动，>0=固定列数
    property int carouselIndex: 0    // 轮播当前位置
    // 切入轮播时把轮播位置对齐到当前选中的通道，避免切过去后跳到第一张
    onLayoutModeChanged: {
        if (layoutMode === "carousel" && ImageBridge.slotCount > 0)
            carouselIndex = Math.max(0, Math.min(currentSlot, ImageBridge.slotCount - 1))
    }

    // ── 拼图导出参数（配置入口已归入顶部「图片分析 ▸ 拼图导出」菜单）──
    property int composeGap: 0
    // 紧贴：按每行最大高 / 每列最大宽排布、图片左上对齐，尺寸不一致时
    // 不再出现"统一大单元格居中"造成的大块留白（像常见拼图一样）。
    property bool composeTight: false
    property int composeLabel: 0
    property string exportFormat: "png"
    property string exportStatus: ""

    // ── 逐通道变换状态（缩放/旋转/翻转/平移）──
    // 用对象存储，key = slot index，value = { scale, rotation, flipH, flipV, panX, panY }
    property var _transforms: ({})

    // ── 滚轮缩放累积量（参考 YuvWindow，凑满 120 才缩放一次）──
    property real _wheelAccum: 0

    // ── 排序 ──
    property string _sortMode: "default"
    property bool _dragHovering: false
    // render 阶段拖拽新图时的悬停提示状态（与 setup 的 _dragHovering 分开）
    property bool _renderDragHovering: false

    // ── 当前 slot 派生状态 ──
    readonly property int effectiveSlot: {
        if (ImageBridge.slotCount === 0) return 0
        // 轮播模式用独立的 carouselIndex 作为唯一数据源，
        // 不与网格/横排共用的 currentSlot 互相干扰。
        if (layoutMode === "carousel") {
            const n = ImageBridge.slotCount
            if (carouselIndex < 0 || carouselIndex >= n) return 0
            return ImageBridge.hasFile(carouselIndex) ? carouselIndex : 0
        }
        if (currentSlot >= 0 && currentSlot < ImageBridge.slotCount
            && ImageBridge.hasFile(currentSlot)) return currentSlot
        for (let i = 0; i < ImageBridge.slotCount; ++i) {
            if (ImageBridge.hasFile(i)) return i
        }
        return 0
    }
    readonly property bool slotActive: ImageBridge.slotCount > 0 && ImageBridge.hasFile(effectiveSlot)
    property int globalVer: 0

    // ── Alpha 分离视图（按通道独立控制）────────────────────────────
    // _alphaSlots 记录哪些 slot 正在看 Alpha 灰度图（key=slot index）。
    // 开启某 slot 后该 slot 的显示组件改取 ImageBridge.alphaImage(slot)
    // （不透明灰度图，白=不透明、黑=透明），其余 slot 仍显示原图，
    // 因此可以「只看其中一个通道的 alpha」。仅该 slot 含 alpha 时可开启。
    property var _alphaSlots: ({})
    property int _alphaVer: 0
    function _slotHasAlpha(slot) {
        const _ = globalVer
        return ImageBridge.hasFile(slot) && !!ImageBridge.imageInfo(slot).hasAlpha
    }
    function _slotAlphaView(slot) {
        const _ = _alphaVer
        return !!imageView._alphaSlots[slot]
    }
    function _toggleSlotAlpha(slot) {
        if (!imageView._slotHasAlpha(slot)) return
        var s = Object.assign({}, imageView._alphaSlots)
        if (s[slot]) delete s[slot]; else s[slot] = true
        imageView._alphaSlots = s
        imageView._alphaVer++
    }
    // 底部总控：是否存在任意含 alpha 的通道（决定按钮显隐）
    function _anySlotHasAlpha() {
        const _ = globalVer
        for (let i = 0; i < ImageBridge.slotCount; ++i)
            if (imageView._slotHasAlpha(i)) return true
        return false
    }
    // 底部总控：是否所有含 alpha 的通道都已开启 Alpha 视图
    function _allAlphaOn() {
        const _ = globalVer
        const __ = _alphaVer
        let has = false
        for (let i = 0; i < ImageBridge.slotCount; ++i) {
            if (!imageView._slotHasAlpha(i)) continue
            has = true
            if (!imageView._slotAlphaView(i)) return false
        }
        return has
    }
    // 底部总控：所有含 alpha 的通道统一切换（与同排 xxxAll 语义一致）。
    // 若当前已全部开启则全部关闭，否则把所有含 alpha 的通道都打开。
    function _toggleAllAlpha() {
        const _ = globalVer
        const __ = _alphaVer
        const n = ImageBridge.slotCount
        let has = false, allOn = true
        for (let i = 0; i < n; ++i) {
            if (!imageView._slotHasAlpha(i)) continue
            has = true
            if (!imageView._slotAlphaView(i)) allOn = false
        }
        if (!has) return
        var s = Object.assign({}, imageView._alphaSlots)
        for (let i = 0; i < n; ++i) {
            if (!imageView._slotHasAlpha(i)) continue
            if (allOn) delete s[i]; else s[i] = true
        }
        imageView._alphaSlots = s
        imageView._alphaVer++
    }
    // 所有显示组件的 image 绑定统一走这里，避免每个布局各写一份切换逻辑。
    function _slotImage(slot) {
        const _ = globalVer
        const __ = _alphaVer
        if (!ImageBridge.hasFile(slot)) return undefined
        return imageView._slotAlphaView(slot) ? ImageBridge.alphaImage(slot) : ImageBridge.image(slot)
    }
    // 关闭 slot / 换文件后清掉失效的 alpha 标记，避免显示空白。
    function _pruneAlphaSlots() {
        const _ = globalVer
        var s = Object.assign({}, imageView._alphaSlots)
        var changed = false
        for (var k in s) {
            if (!imageView._slotHasAlpha(Number(k))) { delete s[k]; changed = true }
        }
        if (changed) { imageView._alphaSlots = s; imageView._alphaVer++ }
    }
    Connections {
        target: ImageBridge
        function onSlotCountChanged() { imageView.globalVer++; imageView._pruneAlphaSlots() }
        function onFileOpened(s)       { imageView.globalVer++ }
        function onFileClosed(s)       { imageView.globalVer++; imageView._pruneAlphaSlots() }
        // 动图每切一帧都递增 globalVer，驱动所有显示组件重取 image()
        function onFrameChanged(s)     { imageView.globalVer++ }
    }

    Rectangle { anchors.fill: parent; color: "#101012" }

    Component.onCompleted: {
        const saved = ImageBridge.imageFileList()
        if (saved && saved.length > 0) {
            imageView.pendingFiles = saved
            imageView.pendingSelectedIndex = 0
            imageView._batchProbe()
            imageView._onFileSelected(0)
            imageView._selectedFiles = ({})
            imageView._selectedFiles[ordered[0]] = true
            imageView._anchorIndex = 0
            imageView._selectAllChecked = false
        }
        imageView._pendingLoaded = true
    }

    onPendingFilesChanged: {
        if (!imageView._pendingLoaded) return
        const seen = new Set()
        const clean = []
        for (let i = 0; i < imageView.pendingFiles.length; ++i) {
            const p = imageView.pendingFiles[i]
            if (!p || p.length === 0) continue
            if (seen.has(p)) continue
            seen.add(p)
            clean.push(p)
        }
        ImageBridge.setImageFileList(clean)
        var newSel = {}
        var changed = false
        for (var key in imageView._selectedFiles) {
            if (seen.has(key)) {
                newSel[key] = true
            } else {
                changed = true
            }
        }
        if (changed) {
            imageView._selectedFiles = newSel
            imageView._selectAllChecked = imageView._isAllSelected()
        }
    }

    // ═════════════════════════════════════════════════════════════════════
    // SETUP 阶段（slotCount === 0）
    // ═════════════════════════════════════════════════════════════════════
    Item {
        id: imageSetupView
        anchors.fill: parent
        visible: ImageBridge.slotCount === 0

        // 全局兜底：点击任意非交互区域都取消选中（对齐 Windows 文件夹行为）。
        // z=-1 作为 imageSetupView 最底层子项，所有卡片、按钮、文件行都是
        // 它的上层兄弟，点到它们时事件被正常消费；只有落到真正空白处的
        // 点击才穿透到这里。ListView 是 Flickable 会吞空白点击，另在其内部
        // 用 indexAt 做精确判断，见 blankListMa。
        MouseArea {
            z: -1
            anchors.fill: parent
            onClicked: imageView._clearSelection()
        }

        Menu {
            id: sortMenu
            width: 160
            background: Rectangle {
                implicitWidth: 160; implicitHeight: 32
                color: "#cc1a1a1f"; border.color: "#33ffffff"; border.width: 1; radius: 6
            }
            topPadding: 6; bottomPadding: 6; leftPadding: 4; rightPadding: 4; spacing: 0

            MenuItem {
                text: "时间 ↓（最新在前）"
                height: 28
                onTriggered: imageView._sortFiles("default")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "default" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
            MenuItem {
                text: "修改时间 ↓（新→旧）"
                height: 28
                onTriggered: imageView._sortFiles("modified_desc")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "modified_desc" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
            MenuItem {
                text: "修改时间 ↑（旧→新）"
                height: 28
                onTriggered: imageView._sortFiles("modified_asc")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "modified_asc" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
            MenuSeparator { height: 1; topPadding: 4; bottomPadding: 4
                contentItem: Rectangle { color: "#33ffffff"; implicitHeight: 1 }
                background: Rectangle { color: "transparent" }
            }
            MenuItem {
                text: "名称 ↑ (A→Z)"
                height: 28
                onTriggered: imageView._sortFiles("name_asc")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "name_asc" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
            MenuItem {
                text: "名称 ↓ (Z→A)"
                height: 28
                onTriggered: imageView._sortFiles("name_desc")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "name_desc" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
            MenuSeparator { height: 1; topPadding: 4; bottomPadding: 4
                contentItem: Rectangle { color: "#33ffffff"; implicitHeight: 1 }
                background: Rectangle { color: "transparent" }
            }
            MenuItem {
                text: "大小 ↓ (大→小)"
                height: 28
                onTriggered: imageView._sortFiles("size_desc")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "size_desc" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
            MenuItem {
                text: "大小 ↑ (小→大)"
                height: 28
                onTriggered: imageView._sortFiles("size_asc")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "size_asc" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
            MenuSeparator { height: 1; topPadding: 4; bottomPadding: 4
                contentItem: Rectangle { color: "#33ffffff"; implicitHeight: 1 }
                background: Rectangle { color: "transparent" }
            }
            MenuItem {
                text: "分辨率 ↓ (高→低)"
                height: 28
                onTriggered: imageView._sortFiles("resolution_desc")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "resolution_desc" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
            MenuItem {
                text: "分辨率 ↑ (低→高)"
                height: 28
                onTriggered: imageView._sortFiles("resolution_asc")
                contentItem: Text { text: parent.text; color: imageView._sortMode === "resolution_asc" ? "#3d7adf" : "#e8e8ec"; font.pixelSize: 12; leftPadding: 12; verticalAlignment: Text.AlignVCenter }
                background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 4 }
            }
        }

        // ── 主区：左侧文件列表 + 右侧文件信息面板 ──
        RowLayout {
            anchors.top: parent.top; anchors.bottom: parent.bottom
            anchors.left: parent.left; anchors.right: parent.right
            anchors.topMargin: 24; anchors.bottomMargin: 24
            anchors.leftMargin: 24; anchors.rightMargin: 24
            spacing: 16

            // 左：文件列表卡片
            Rectangle {
                Layout.fillWidth: true; Layout.fillHeight: true; Layout.minimumWidth: 400
                radius: 10
                color: imageView._dragHovering ? "#1a1a22" : "#16161b"
                border.color: imageView._dragHovering ? "#3a78c8" : "#2a2e33"
                border.width: imageView._dragHovering ? 2 : 1
                Behavior on border.color { ColorAnimation { duration: 120 } }
                Behavior on color { ColorAnimation { duration: 120 } }

                ColumnLayout {
                    anchors.fill: parent; anchors.margins: 0; spacing: 0

                    // ── 卡片头部操作栏 ──
                    RowLayout {
                        Layout.fillWidth: true; Layout.preferredHeight: 44
                        Layout.leftMargin: 12; Layout.rightMargin: 8; spacing: 8

                        // 操作栏空白区点击同样取消选中（z=-1 在按钮之下）
                        MouseArea { z: -1; anchors.fill: parent; onClicked: imageView._clearSelection() }

                        Rectangle {
                            width: 100; height: 28; radius: 6
                            color: startHeadMa.containsMouse ? "#3d7adf" : "#2a5fc0"
                            Text { anchors.centerIn: parent; text: "开始分析"; color: "#fff"; font.pixelSize: 12; font.bold: true }
                            MouseArea {
                                id: startHeadMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                onClicked: imageView._startAnalysis()
                            }
                        }
                        Text {
                            visible: imageView._selectedCount() > 0
                            text: "已选 " + imageView._selectedCount() + " 个"
                            color: "#6a6f76"; font.pixelSize: 11
                        }

                        // 顶部中间提示：按住 Ctrl / Shift 可多选（显眼黄色高亮）
                        Item {
                            Layout.fillWidth: true
                            Text {
                                anchors.centerIn: parent
                                visible: imageView.pendingFiles.length > 0
                                text: "按住 Ctrl / Shift 可选择多个文件"
                                color: "#f0b429"
                                font.pixelSize: 13
                                font.bold: true
                            }
                        }

                        StreamFlatButton { text: imageView._sortLabel() + " ▾"; enabled: imageView.pendingFiles.length > 0; onClicked: sortMenu.open() }
                        StreamFlatButton { text: "+ 添加"; onClicked: imageView._openFile() }
                        StreamFlatButton { text: "+ 文件夹"; onClicked: imageView._openFolder() }
                        StreamFlatButton {
                            text: "清空"
                            bgNormal: "#807a2e2e"; bgHover: "#809c3c3c"; bgDown: "#80b84848"; textColor: "#f5c6c6"
                            enabled: imageView.pendingFiles.length > 0
                            onClicked: {
                                imageView.pendingFiles = []
                                imageView.pendingSelectedIndex = -1
                                imageView.pendingStatus = ""
                                imageView._selectedFiles = ({})
                                imageView._selectAllChecked = false
                                imageView._anchorIndex = -1
                            }
                        }
                    }

                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#2a2e33" }

                    ListView {
                        id: fileListView
                        Layout.fillWidth: true; Layout.fillHeight: true; Layout.margins: 8
                        clip: true; model: imageView.pendingFiles
                        boundsBehavior: Flickable.StopAtBounds
                        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                        // 点击文件行以外的空白 → 取消选中。
                        // ListView 是 Flickable，空白区点击会被 viewport 吃掉，
                        // 所以这一层放在 delegate 之上（z 高），用 indexAt 精确
                        // 判断：落在文件行内则 mouse.accepted=false 让事件穿透给
                        // 该行的 rowMa（保持选中/多选逻辑）；行外空白直接取消选中。
                        MouseArea {
                            id: blankListMa
                            z: 10
                            width: fileListView.width
                            height: fileListView.height
                            y: fileListView.contentY
                            // 允许在 onClicked 里设 mouse.accepted=false 后，把
                            // click 传给位置重叠、z 更低的 rowMa（文件行内点击）。
                            propagateComposedEvents: true
                            onClicked: function(mouse) {
                                // MouseArea 自身 y=contentY，已是内容坐标系；
                                // indexAt 要的也是内容坐标，直接传 mouse.x/y。
                                const i = fileListView.indexAt(mouse.x, mouse.y)
                                if (i >= 0) { mouse.accepted = false; return }
                                imageView._clearSelection()
                            }
                        }

                        delegate: Rectangle {
                            required property int index
                            required property string modelData
                            width: ListView.view.width; height: 36; radius: 3
                            color: imageView._selectedFiles[modelData] ? "#2a3a55" : (rowMa.containsMouse ? "#1e1e24" : "transparent")
                            border.color: imageView._selectedFiles[modelData] ? "#3a78c8" : "transparent"
                            border.width: 1
                            RowLayout {
                                z: 1; anchors.fill: parent; anchors.leftMargin: 12; anchors.rightMargin: 10; spacing: 10
                                Text { text: String.fromCharCode(0x2460 + index); color: "#9aa0a6"; font.pixelSize: 12; Layout.preferredWidth: 20 }
                                Text { text: imageView._fileBasename(modelData); color: "#e8e8ec"; font.pixelSize: 13; Layout.fillWidth: true; elide: Text.ElideMiddle }
                                Text { text: imageView._fileDir(modelData); color: "#6a6f76"; font.pixelSize: 10; Layout.maximumWidth: 200; elide: Text.ElideLeft }
                                Text {
                                    text: {
                                        var info = imageView._probeCache[modelData]
                                        if (info && info.fileSize > 0) return imageView._formatFileSize(info.fileSize)
                                        return "—"
                                    }
                                    color: "#6a6f76"; font.pixelSize: 10; Layout.preferredWidth: 64; horizontalAlignment: Text.AlignRight
                                }
                                Text {
                                    text: {
                                        var info = imageView._probeCache[modelData]
                                        if (info && info.fileModified) return info.fileModified
                                        return "—"
                                    }
                                    color: "#6a6f76"; font.pixelSize: 10; Layout.preferredWidth: 140
                                }
                                Rectangle {
                                    Layout.preferredWidth: 22; Layout.preferredHeight: 22; radius: 3
                                    color: revealFileMa.containsMouse ? "#803a3a44" : "transparent"
                                    Canvas {
                                        anchors.centerIn: parent; width: 14; height: 14
                                        onPaint: {
                                            var ctx = getContext("2d"); ctx.reset()
                                            ctx.strokeStyle = revealFileMa.containsMouse ? "#e8e8ec" : "#9aa0a6"; ctx.lineWidth = 1.3; ctx.fillStyle = "transparent"
                                            ctx.beginPath(); ctx.moveTo(1, 4); ctx.lineTo(5, 4); ctx.lineTo(6.5, 5.5); ctx.lineTo(13, 5.5); ctx.lineTo(13, 12); ctx.lineTo(1, 12); ctx.closePath(); ctx.stroke()
                                        }
                                    }
                                    MouseArea { id: revealFileMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Fs.revealInFileManager(modelData) }
                                }
                                Rectangle {
                                    Layout.preferredWidth: 22; Layout.preferredHeight: 22; radius: 3
                                    color: delFileMa.containsMouse ? "#80b84848" : "transparent"
                                    Text { anchors.centerIn: parent; text: "×"; color: delFileMa.containsMouse ? "#fff" : "#9aa0a6"; font.pixelSize: 14 }
                                    MouseArea {
                                        id: delFileMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            var arr = imageView.pendingFiles.slice()
                                            const removedPath = arr[index]
                                            arr.splice(index, 1)
                                            imageView.pendingFiles = arr
                                            if (imageView.pendingSelectedIndex >= arr.length)
                                                imageView.pendingSelectedIndex = arr.length - 1
                                            if (removedPath && imageView._probeCache[removedPath])
                                                delete imageView._probeCache[removedPath]
                                            if (removedPath && imageView._selectedFiles[removedPath]) {
                                                var s = Object.assign({}, imageView._selectedFiles)
                                                delete s[removedPath]
                                                imageView._selectedFiles = s
                                                imageView._selectAllChecked = imageView._isAllSelected()
                                            }
                                            if (imageView.pendingSelectedIndex >= 0)
                                                imageView._onFileSelected(imageView.pendingSelectedIndex)
                                        }
                                    }
                                }
                            }
                            MouseArea { id: rowMa; anchors.fill: parent; hoverEnabled: true; onClicked: (mouse) => imageView._onFileClicked(index, mouse.modifiers) }
                        }

                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            visible: imageView.pendingFiles.length === 0
                            text: "拖拽图片到此处，或点右上「+ 添加」选择图片文件"
                            color: "#6a6f76"; font.pixelSize: 12
                        }
                    }

                    DropArea {
                        id: fileDropArea
                        anchors.fill: parent
                        onEntered: (drag) => { imageView._dragHovering = true; drag.accepted = true }
                        onExited: imageView._dragHovering = false
                        onDropped: (drop) => {
                            imageView._dragHovering = false; drop.accepted = true
                            var urls = drop.urls || []
                            if (urls.length > 0) { imageView._handleDroppedFiles(urls); return }
                            var txt = drop.text || ""
                            if (txt.length > 0) {
                                var lines = txt.split("\n"); var paths = []
                                for (var i = 0; i < lines.length; ++i) {
                                    var line = lines[i].trim()
                                    if (line.length > 0) paths.push(line)
                                }
                                if (paths.length > 0) imageView._handleDroppedFiles(paths)
                            }
                        }
                    }
                }
            }

            // 右：文件信息面板（固定宽度 320px）
            Rectangle {
                Layout.preferredWidth: 320; Layout.fillHeight: true; radius: 10
                color: "#16161b"; border.color: "#2a2e33"; border.width: 1

                ColumnLayout {
                    anchors.centerIn: parent; spacing: 10
                    visible: imageView.pendingFiles.length === 0 || imageView.pendingSelectedIndex < 0 || imageView.pendingSelectedIndex >= imageView.pendingFiles.length
                    Text { Layout.alignment: Qt.AlignHCenter; text: "🖼"; font.pixelSize: 40 }
                    Text { Layout.alignment: Qt.AlignHCenter; text: "点击左侧文件查看信息"; color: "#9aa0a6"; font.pixelSize: 12 }
                }

                ColumnLayout {
                    anchors.fill: parent; anchors.margins: 16; spacing: 0
                    visible: imageView.pendingFiles.length > 0 && imageView.pendingSelectedIndex >= 0 && imageView.pendingSelectedIndex < imageView.pendingFiles.length

                    // ── 标题栏 ──
                    RowLayout {
                        Layout.fillWidth: true; Layout.bottomMargin: 12; spacing: 8
                        Rectangle { Layout.preferredWidth: 3; Layout.preferredHeight: 16; radius: 1; color: "#5b8def" }
                        Text { text: "文件信息"; color: "#e8e8ec"; font.pixelSize: 14; font.bold: true }
                        Item { Layout.fillWidth: true }
                        // ICC 徽章
                        Rectangle {
                            visible: !!imageView._probeData.hasICC
                            Layout.preferredWidth: iccBadge.implicitWidth + 12; Layout.preferredHeight: 18; radius: 9
                            color: "#223a5fc0"; border.color: "#3a5fc0"; border.width: 1
                            Row {
                                id: iccBadge; anchors.centerIn: parent; spacing: 3
                                Text { text: "ICC"; color: "#6fa0ff"; font.pixelSize: 9; font.bold: true }
                            }
                        }
                    }
                    Text {
                        text: imageView._probeData.fileName || "—"
                        color: "#cccccc"; font.pixelSize: 13; font.family: "Monospace"
                        elide: Text.ElideMiddle; Layout.fillWidth: true; Layout.bottomMargin: 4
                    }
                    Text {
                        text: imageView._probeData.filePath || ""
                        color: "#5a5f66"; font.pixelSize: 10; elide: Text.ElideLeft; Layout.fillWidth: true; Layout.bottomMargin: 12
                    }
                    Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#2a2e33"; Layout.bottomMargin: 12 }

                    // ── 可滚动内容区 ──
                    Flickable {
                        Layout.fillWidth: true; Layout.fillHeight: true
                        contentHeight: infoContent.height; clip: true; boundsBehavior: Flickable.StopAtBounds
                        flickableDirection: Flickable.VerticalFlick

                        ColumnLayout {
                            id: infoContent
                            width: parent.width; spacing: 0

                            // ════ 基本信息组 ════
                            Item {
                                Layout.fillWidth: true; Layout.preferredHeight: sectionBasic.implicitHeight
                                ColumnLayout {
                                    id: sectionBasic; anchors.fill: parent; spacing: 0
                                    RowLayout {
                                        Layout.fillWidth: true; Layout.bottomMargin: 6; spacing: 6
                                        Text { text: "基本信息"; color: "#7a8290"; font.pixelSize: 10; font.bold: true; font.capitalization: Font.AllUppercase }
                                        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#22262b" }
                                    }
                                    Repeater {
                                        model: [
                                            { label: "分辨率", value: (Number(imageView._probeData.width) > 0 && Number(imageView._probeData.height) > 0) ? (imageView._probeData.width + " × " + imageView._probeData.height) : "—" },
                                            { label: "像素数", value: Number(imageView._probeData.pixelCount) > 0 ? imageView._probeData.pixelCount.toLocaleString() : "—" },
                                            { label: "宽高比", value: imageView._probeData.aspectRatio || "—" },
                                            { label: "格式", value: imageView._probeData.formatLong || imageView._probeData.format || "—" },
                                            { label: "位深", value: Number(imageView._probeData.bitDepth) > 0 ? (imageView._probeData.bitDepth + " bit") : "—" },
                                            { label: "帧数", value: Number(imageView._probeData.frameCount) > 1 ? String(imageView._probeData.frameCount) + " (动画)" : "1 (静态)" },
                                            { label: "文件大小", value: Number(imageView._probeData.fileSize) > 0 ? imageView._formatFileSize(imageView._probeData.fileSize) : "—" },
                                            { label: "修改时间", value: imageView._probeData.fileModified || "—" }
                                        ]
                                        RowLayout {
                                            Layout.fillWidth: true; Layout.preferredHeight: 22; spacing: 8; Layout.leftMargin: 2
                                            Text { text: modelData.label; color: "#7a8088"; font.pixelSize: 11; Layout.preferredWidth: 64 }
                                            Text { text: modelData.value; color: "#c8c8d0"; font.pixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight }
                                        }
                                    }
                                }
                            }

                            // ════ 色彩与 ICC 组 ════
                            Item {
                                Layout.fillWidth: true; Layout.preferredHeight: sectionColor.implicitHeight; Layout.topMargin: 14
                                ColumnLayout {
                                    id: sectionColor; anchors.fill: parent; spacing: 0
                                    RowLayout {
                                        Layout.fillWidth: true; Layout.bottomMargin: 6; spacing: 6
                                        Text { text: "色彩与 ICC"; color: "#7a8290"; font.pixelSize: 10; font.bold: true; font.capitalization: Font.AllUppercase }
                                        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#22262b" }
                                    }
                                    Repeater {
                                        model: [
                                            { label: "色彩类型", value: imageView._probeData.colorType || "—" },
                                            { label: "色彩空间", value: imageView._probeData.colorSpace || "—" },
                                            { label: "ICC Profile", value: imageView._probeData.iccProfile || "—" },
                                            { label: "原色", value: imageView._probeData.primaries || "—" },
                                            { label: "白点", value: imageView._probeData.whitePoint || "—" },
                                            { label: "传输函数", value: imageView._probeData.gamma || "—" },
                                            { label: "色彩范围", value: imageView._probeData.colorRange || "—" },
                                            { label: "Alpha", value: imageView._probeData.hasAlpha ? "有" : "无" }
                                        ]
                                        RowLayout {
                                            Layout.fillWidth: true; Layout.preferredHeight: 22; spacing: 8; Layout.leftMargin: 2
                                            Text { text: modelData.label; color: "#7a8088"; font.pixelSize: 11; Layout.preferredWidth: 64 }
                                            Text {
                                                text: modelData.value; font.pixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight
                                                color: {
                                                    if (modelData.label === "ICC Profile" && imageView._probeData.hasICC) return "#7eb0ff"
                                                    if (modelData.label === "色彩范围") {
                                                        if (imageView._probeData.colorRange === "Full Range") return "#6fcf97"
                                                        if (imageView._probeData.colorRange === "Limited Range") return "#e8a04a"
                                                        return "#c8c8d0"
                                                    }
                                                    if (modelData.label === "Alpha") return imageView._probeData.hasAlpha ? "#e8c84a" : "#8a8a8e"
                                                    if (modelData.label === "原色" && imageView._probeData.primaries && imageView._probeData.primaries !== "—" && imageView._probeData.primaries !== "Custom") return "#7ee0d0"
                                                    if (modelData.label === "色彩空间" && imageView._probeData.colorSpace && imageView._probeData.colorSpace !== "—") return "#7ee0d0"
                                                    if (modelData.label === "传输函数" && imageView._probeData.gamma && imageView._probeData.gamma !== "—") return "#7ee0d0"
                                                    return "#c8c8d0"
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // ════ 元信息组 ════
                            Item {
                                Layout.fillWidth: true; Layout.preferredHeight: sectionMeta.implicitHeight; Layout.topMargin: 14
                                ColumnLayout {
                                    id: sectionMeta; anchors.fill: parent; spacing: 0
                                    RowLayout {
                                        Layout.fillWidth: true; Layout.bottomMargin: 6; spacing: 6
                                        Text { text: "元信息"; color: "#7a8290"; font.pixelSize: 10; font.bold: true; font.capitalization: Font.AllUppercase }
                                        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#22262b" }
                                    }
                                    Repeater {
                                        model: [
                                            { label: "DPI", value: Number(imageView._probeData.dpiX) > 0 ? (imageView._probeData.dpiX + " × " + imageView._probeData.dpiY) : "—" },
                                            { label: "EXIF 方向", value: imageView._probeData.exifOrientationDesc || "—" }
                                        ]
                                        RowLayout {
                                            Layout.fillWidth: true; Layout.preferredHeight: 22; spacing: 8; Layout.leftMargin: 2
                                            Text { text: modelData.label; color: "#7a8088"; font.pixelSize: 11; Layout.preferredWidth: 64 }
                                            Text { text: modelData.value; color: "#c8c8d0"; font.pixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight }
                                        }
                                    }
                                }
                            }

                            Item { Layout.fillHeight: true; Layout.preferredHeight: 8 }
                        }
                    }

                    Text { visible: imageView._probing; text: "正在解析…"; color: "#5a5f66"; font.pixelSize: 11; Layout.topMargin: 8 }
                    Text { text: imageView.pendingStatus; color: "#e05050"; font.pixelSize: 11; visible: imageView.pendingStatus.length > 0; Layout.topMargin: 4; Layout.bottomMargin: 4 }
                }
            }
        }
    }

    // ═════════════════════════════════════════════════════════════════════
    // RENDER 阶段（slotCount > 0）—— 沉浸满屏
    // ═════════════════════════════════════════════════════════════════════
    Item {
        id: imageRenderView
        anchors.fill: parent
        visible: ImageBridge.slotCount > 0

        // ── 中部：图片显示区 ──
        Item {
            id: mainDisplay
            anchors.left: parent.left; anchors.right: parent.right
            anchors.top: parent.top; anchors.bottom: bottomBar.top
            clip: true

            Rectangle { anchors.fill: parent; color: "#0a0a0e" }

            // ── 主显示区（根据布局模式加载不同组件）──
            Loader {
                anchors.fill: parent
                active: ImageBridge.slotCount > 0 && !imageView.sliderCompareActive
                sourceComponent: {
                    var mode = imageView.layoutMode
                    // auto: 1路→单显，多路→网格
                    if (mode === "auto") {
                        if (ImageBridge.slotCount === 1) return singleImageComp
                        return gridImageComp
                    }
                    // carousel: 单通道轮播
                    if (mode === "carousel") return singleImageComp
                    // canvas: 自由画布（图层自由摆放/吸附/对齐，Compositor 能力模型）
                    if (mode === "canvas") return canvasComp
                    // horizontal: 横排滚动
                    if (mode === "horizontal") return horizontalScrollComp
                    // grid: 固定列数网格
                    if (mode === "grid") return gridImageComp
                    // fallback
                    return ImageBridge.slotCount === 1 ? singleImageComp : gridImageComp
                }
            }
            // ── 滑动对比模式 ──
            Loader {
                anchors.fill: parent
                active: ImageBridge.slotCount === 2 && imageView.sliderCompareActive
                sourceComponent: sliderCompareComp
            }

            // 单路图片显示
            Component {
                id: singleImageComp
                Item {
                    id: singleRoot
                    anchors.fill: parent
                    // 内嵌工具栏改为 hover 显隐：不再受 C 键（imageInfoVisible）控制，
                    // 鼠标移入画面才出现；拼图导出/截图时自然不显示。
                    property bool toolsHovered: false
                    property var _t: {
                        const _ = imageView._transformVer
                        return imageView._getTransform(imageView.effectiveSlot)
                    }

                    ImageDisplayItem {
                        id: singleImg
                        anchors.fill: parent
                        image: {
                            return imageView.slotActive ? imageView._slotImage(imageView.effectiveSlot) : undefined
                        }
                        panX: singleRoot._t ? singleRoot._t.panX : 0
                        panY: singleRoot._t ? singleRoot._t.panY : 0
                        imgScale: singleRoot._t ? singleRoot._t.scale : 1.0
                        imgRotation: singleRoot._t ? singleRoot._t.rotation : 0
                        flipH: singleRoot._t ? singleRoot._t.flipH : false
                        flipV: singleRoot._t ? singleRoot._t.flipV : false
                        renderMode: imageView.renderMode
                    }

                    // ── 滚轮缩放 + Ctrl+双击重置位置（参考 YuvWindow：累积 120 才缩放一次）──
                    MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.LeftButton  // 左键用于 Ctrl+双击；滚轮不受影响
                        hoverEnabled: true
                        onContainsMouseChanged: singleRoot.toolsHovered = containsMouse
                        onDoubleClicked: function(mouse) {
                            if ((mouse.modifiers & Qt.ControlModifier) && imageView.slotActive) {
                                imageView._zoomReset(imageView.effectiveSlot)
                            }
                        }
                        onWheel: function(wheel) {
                            if (!imageView.slotActive) return
                            imageView._wheelAccum += wheel.angleDelta.y
                            var zoomDir = 0
                            if (imageView._wheelAccum >= 120)      { zoomDir = 1;  imageView._wheelAccum -= 120 }
                            else if (imageView._wheelAccum <= -120) { zoomDir = -1; imageView._wheelAccum += 120 }
                            if (zoomDir !== 0)
                                imageView._zoomAtWheel(imageView.effectiveSlot, zoomDir)
                            wheel.accepted = true
                        }
                    }

                    // ── 右键拖拽平移 ──
                    MouseArea {
                        id: singlePanArea
                        anchors.fill: parent
                        acceptedButtons: Qt.RightButton
                        property real lastX: 0
                        property real lastY: 0
                        onPressed: function(mouse) {
                            lastX = mouse.x; lastY = mouse.y
                            cursorShape = Qt.ClosedHandCursor
                        }
                        onReleased: { cursorShape = Qt.ArrowCursor }
                        onPositionChanged: function(mouse) {
                            if (pressed && imageView.slotActive) {
                                imageView._panBy(imageView.effectiveSlot, mouse.x - lastX, mouse.y - lastY)
                                lastX = mouse.x; lastY = mouse.y
                            }
                        }
                    }

                    // ── 内嵌信息条（C 键切换显隐）──
                    Rectangle {
                        visible: imageView.imageInfoVisible && imageView.slotActive
                        anchors.left: parent.left; anchors.top: parent.top; anchors.margins: 8
                        radius: 3; color: "#aa000000"; z: 5
                        implicitWidth: singleInfoRow.implicitWidth + 14; implicitHeight: singleInfoRow.implicitHeight + 6
                        width: implicitWidth; height: implicitHeight

                        RowLayout {
                            id: singleInfoRow; anchors.centerIn: parent; spacing: 8
                            Rectangle { Layout.preferredWidth: 20; Layout.preferredHeight: 18; radius: 3; color: "#3a6fd8"
                                Text { anchors.centerIn: parent
                                    text: {
                                        const _ = imageView.globalVer
                                        return imageView.slotActive ? String(imageView.effectiveSlot + 1) : "1"
                                    }
                                    color: "#fff"; font.pixelSize: 11; font.bold: true } }
                            Rectangle { Layout.preferredWidth: 1; Layout.preferredHeight: 12; color: "#55ffffff" }
                            Text { color: "#c8c8d0"; font.pixelSize: 11; elide: Text.ElideMiddle
                                Layout.maximumWidth: Math.max(200, singleRoot.width / 2)
                                text: {
                                    const _ = imageView.globalVer
                                    return imageView.slotActive ? (ImageBridge.filePath(imageView.effectiveSlot) || "—") : "—"
                                } }
                            // Alpha 分离视图状态标记（该通道开启时提示当前不是原图）
                            Rectangle {
                                visible: imageView.slotActive && imageView._slotAlphaView(imageView.effectiveSlot)
                                Layout.preferredWidth: 1; Layout.preferredHeight: 12; color: "#55ffffff"
                            }
                            Text {
                                visible: imageView.slotActive && imageView._slotAlphaView(imageView.effectiveSlot)
                                color: "#e8c84a"; font.pixelSize: 11; font.bold: true
                                text: "◐ Alpha 通道"
                            }
                            // 动图帧号：内联小号、信息条同行最右侧、随 C 键统一显隐，
                            // 格式 #当前帧/总帧（curFrame 为 0-based，显示时 +1）。
                            // 仅当前 slot 是动图时出现；切帧由 ImageBridge.frameChanged
                            // 递增 globalVer 驱动重取，无需额外绑定。
                            Rectangle {
                                visible: imageView.slotActive && ImageBridge.isAnimation(imageView.effectiveSlot)
                                Layout.preferredWidth: 1; Layout.preferredHeight: 12; color: "#55ffffff"
                            }
                            Text {
                                visible: imageView.slotActive && ImageBridge.isAnimation(imageView.effectiveSlot)
                                color: "#7ec8ff"; font.pixelSize: 11; font.bold: true
                                text: {
                                    const _ = imageView.globalVer
                                    const s = imageView.effectiveSlot
                                    return "#" + (ImageBridge.currentFrame(s) + 1) + "/" + ImageBridge.frameCount(s)
                                }
                            }
                        }
                    }

                    // ── 内嵌工具栏（底部，缩放/旋转/翻转）──
                    // 风格对齐 YuvWindow 底部控制栏：28x22, radius 3, #80252528/#803a3a3d
                    Rectangle {
                        id: singleToolbar
                        visible: imageView.slotActive && singleRoot.toolsHovered
                        anchors.bottom: parent.bottom; anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottomMargin: 8
                        radius: 4; color: "#8018181c"; z: 5
                        implicitWidth: singleToolRow.implicitWidth + 16; implicitHeight: singleToolRow.implicitHeight + 8
                        width: implicitWidth; height: implicitHeight
                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            onContainsMouseChanged: if (containsMouse) singleRoot.toolsHovered = true
                            onExited: singleRoot.toolsHovered = false
                        }

                        Row {
                            id: singleToolRow; anchors.centerIn: parent; spacing: 2

                            // 放大
                            Rectangle { width: 28; height: 22; radius: 3
                                color: sZoomInMa.containsMouse ? "#803a3a3d" : "#80252528"
                                border.color: "#803a3a44"; border.width: 1
                                Text { anchors.centerIn: parent; text: "+"; color: "#ccc"; font.pixelSize: 14 }
                                MouseArea { id: sZoomInMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView._zoomIn(imageView.effectiveSlot) } }
                            // 缩小
                            Rectangle { width: 28; height: 22; radius: 3
                                color: sZoomOutMa.containsMouse ? "#803a3a3d" : "#80252528"
                                border.color: "#803a3a44"; border.width: 1
                                Text { anchors.centerIn: parent; text: "−"; color: "#ccc"; font.pixelSize: 14 }
                                MouseArea { id: sZoomOutMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView._zoomOut(imageView.effectiveSlot) } }
                            // 重置（⊙原点，风格对齐 YuvWindow）
                            Rectangle { width: 28; height: 22; radius: 3
                                color: sResetMa.containsMouse ? "#803a3a3d" : "#80252528"
                                border.color: "#803a3a44"; border.width: 1
                                Text { anchors.centerIn: parent; text: "⊙"; color: "#ccc"; font.pixelSize: 13 }
                                MouseArea { id: sResetMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView._zoomReset(imageView.effectiveSlot) } }
                            // 分隔
                            Rectangle { width: 1; height: 14; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter }
                            // 顺时针旋转
                            Rectangle { width: 28; height: 22; radius: 3
                                color: sRotCwMa.containsMouse ? "#803a3a3d" : "#80252528"
                                border.color: "#803a3a44"; border.width: 1
                                Text { anchors.centerIn: parent; text: "⟳"; color: "#ccc"; font.pixelSize: 13 }
                                MouseArea { id: sRotCwMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView._rotateCW(imageView.effectiveSlot) } }
                            // 逆时针旋转
                            Rectangle { width: 28; height: 22; radius: 3
                                color: sRotCcwMa.containsMouse ? "#803a3a3d" : "#80252528"
                                border.color: "#803a3a44"; border.width: 1
                                Text { anchors.centerIn: parent; text: "⟲"; color: "#ccc"; font.pixelSize: 13 }
                                MouseArea { id: sRotCcwMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView._rotateCCW(imageView.effectiveSlot) } }
                            // 分隔
                            Rectangle { width: 1; height: 14; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter }
                            // 水平翻转
                            Rectangle { width: 28; height: 22; radius: 3
                                color: sFlipHMa.containsMouse ? "#803a3a3d" : "#80252528"
                                border.color: "#803a3a44"; border.width: 1
                                Text { anchors.centerIn: parent; text: "⇄"; color: "#ccc"; font.pixelSize: 12 }
                                MouseArea { id: sFlipHMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView._flipH(imageView.effectiveSlot) } }
                            // 垂直翻转
                            Rectangle { width: 28; height: 22; radius: 3
                                color: sFlipVMa.containsMouse ? "#803a3a3d" : "#80252528"
                                border.color: "#803a3a44"; border.width: 1
                                Text { anchors.centerIn: parent; text: "⇅"; color: "#ccc"; font.pixelSize: 12 }
                                MouseArea { id: sFlipVMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView._flipV(imageView.effectiveSlot) } }
                            // 分隔
                            Rectangle {
                                visible: imageView._slotHasAlpha(imageView.effectiveSlot)
                                width: 1; height: 14; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter
                            }
                            // 独立通道 Alpha 开关（仅该通道含 alpha 时出现）
                            Rectangle { width: 28; height: 22; radius: 3
                                visible: imageView._slotHasAlpha(imageView.effectiveSlot)
                                color: imageView.slotActive && imageView._slotAlphaView(imageView.effectiveSlot)
                                       ? "#802a5fc0"
                                       : (sAlphaMa.containsMouse ? "#803a3a3d" : "#80252528")
                                border.color: imageView.slotActive && imageView._slotAlphaView(imageView.effectiveSlot) ? "#7eb0ff" : "#803a3a44"
                                border.width: 1
                                Text { anchors.centerIn: parent
                                    text: imageView.slotActive && imageView._slotAlphaView(imageView.effectiveSlot) ? "◐" : "◑"
                                    color: imageView.slotActive && imageView._slotAlphaView(imageView.effectiveSlot) ? "#fff" : "#e8c84a"
                                    font.pixelSize: 12 }
                                ToolTip.visible: sAlphaMa.containsMouse
                                ToolTip.delay: 400
                                ToolTip.text: imageView.slotActive && imageView._slotAlphaView(imageView.effectiveSlot)
                                              ? "当前显示该通道 Alpha，点击返回原图"
                                              : "单独查看该通道 Alpha（白=不透明，黑=透明）"
                                MouseArea { id: sAlphaMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView._toggleSlotAlpha(imageView.effectiveSlot) } }
                        }
                    }
                }
            }

            // 自由画布（Compositor 能力模型：图层自由摆放 + 吸附 + 对齐）
            Component {
                id: canvasComp
                ImageCanvasView {
                    anchors.fill: parent
                    slotImageFunc: function(slot) { return imageView._slotImage(slot) }
                    renderMode: imageView.renderMode
                    infoVisible: imageView.imageInfoVisible
                    labelMode: imageView.composeLabel
                    exportFormat: imageView.exportFormat
                    onExportPathChanged: function(path) { imageView._lastExportPath = path }
                    onExportStatusChanged: function(st) { imageView.exportStatus = st }
                    onExportFinished: function(ok, path, message, sizeText) { imageView.canvasExportFinished(ok, path, message, sizeText) }
                    onSelectedSlotChanged: function(slot) { imageView.currentSlot = slot }
                    onSelectedIndexChanged: function(idx) { imageView.canvasSelectedIndex = idx }
                }
            }

            // 多路网格显示（2x2 / 3x3 自适应，或按 gridColumns 固定列数）
            //
            // 【与导出拼图几何对齐】画面网格直接复用 ImageComposeBridge.compose
            // 的排布算法：按每列最大宽 / 每行最大高（紧贴），或统一最大宽高
            // （统一单元格）计算源像素域的行列尺寸，再乘统一 fitScale 缩到视口
            // 内。这样拖间距与切紧贴时，画面实时反映导出的对齐方式，不会出现
            // "导出没问题但画面还有大黑边"的视觉错位。间距最小 0（紧贴），
            // 不允许重叠。
            Component {
                id: gridImageComp
                Item {
                    anchors.fill: parent
                    property int cols: {
                        if (imageView.gridColumns > 0) return imageView.gridColumns
                        if (ImageBridge.slotCount <= 1) return 1
                        if (ImageBridge.slotCount <= 4) return 2
                        return 3
                    }
                    property int rows: Math.ceil(ImageBridge.slotCount / cols)
                    // 画面间距只取非负值；紧贴模式下强制 0（最小间距）。
                    // 与导出一致：不允许重叠，靠近的极限就是紧贴。
                    readonly property real effGap: imageView.composeTight ? 0
                                                  : Math.max(0, imageView.composeGap)

                    // 源像素域：某 slot 的原图宽高（取不到时退化为均等）
                    function slotW(i) {
                        if (!ImageBridge.hasFile(i)) return 0
                        const v = ImageBridge.imageInfo(i).width
                        return v ? Number(v) : 0
                    }
                    function slotH(i) {
                        if (!ImageBridge.hasFile(i)) return 0
                        const v = ImageBridge.imageInfo(i).height
                        return v ? Number(v) : 0
                    }

                    // 列宽 / 行高（源像素域），与 C++ compose 完全一致
                    property var colW: {
                        const a = []
                        for (let c = 0; c < cols; ++c) a.push(0)
                        let mx = 0
                        for (let i = 0; i < ImageBridge.slotCount; ++i) {
                            const w = slotW(i); mx = Math.max(mx, w)
                            const c = i % cols
                            if (c < cols) a[c] = Math.max(a[c], w)
                        }
                        if (!imageView.composeTight) for (let c = 0; c < cols; ++c) a[c] = mx
                        for (let c = 0; c < cols; ++c) if (a[c] <= 0) a[c] = mx || 1
                        return a
                    }
                    property var rowH: {
                        const a = []
                        for (let r = 0; r < rows; ++r) a.push(0)
                        let mx = 0
                        for (let i = 0; i < ImageBridge.slotCount; ++i) {
                            const h = slotH(i); mx = Math.max(mx, h)
                            const r = Math.floor(i / cols)
                            if (r < rows) a[r] = Math.max(a[r], h)
                        }
                        if (!imageView.composeTight) for (let r = 0; r < rows; ++r) a[r] = mx
                        for (let r = 0; r < rows; ++r) if (a[r] <= 0) a[r] = mx || 1
                        return a
                    }
                    // 源像素域总尺寸（gap >= 0，0 即为紧贴边界）
                    property real srcW: {
                        let s = 0
                        for (let c = 0; c < cols; ++c) s += colW[c]
                        return s + (cols - 1) * effGap
                    }
                    property real srcH: {
                        let s = 0
                        for (let r = 0; r < rows; ++r) s += rowH[r]
                        return s + (rows - 1) * effGap
                    }
                    // 统一缩放：把整张拼图等比 fit 进视口（不放大）
                    property real fitScale: Math.min(1.0,
                        Math.min(width / Math.max(1, srcW), height / Math.max(1, srcH)))
                    // 居中于视口
                    property real originX: (width - srcW * fitScale) / 2
                    property real originY: (height - srcH * fitScale) / 2
                    // 第 c 列 / 第 r 行左上角在画面中的坐标
                    function colX(c) {
                        let x = 0
                        for (let k = 0; k < c; ++k) x += colW[k] + effGap
                        return originX + x * fitScale
                    }
                    function rowY(r) {
                        let y = 0
                        for (let k = 0; k < r; ++k) y += rowH[k] + effGap
                        return originY + y * fitScale
                    }

                    Repeater {
                        model: ImageBridge.slotCount
                        delegate: Rectangle {
                            id: gridCell
                            required property int index
                            property bool toolsHovered: false
                            readonly property int ci: index % parent.cols
                            readonly property int ri: Math.floor(index / parent.cols)
                            // cell 尺寸 = 该行/列源尺寸 × fitScale，与导出几何一致
                            readonly property real cellW: parent.colW[ci] * parent.fitScale
                            readonly property real cellH: parent.rowH[ri] * parent.fitScale
                            x: parent.colX(ci)
                            y: parent.rowY(ri)
                            width: cellW
                            height: cellH
                            color: "#0a0a0e"
                            // 统一深色细边框：不在画面内绘制选中通道的蓝色高亮，
                            // 否则多列时会在列分界处出现蓝色竖线（拼图画面不希望出现）
                            border.color: "#1a1a20"
                            border.width: 1

                            property var _t: {
                                const _ = imageView._transformVer
                                return imageView._getTransform(index)
                            }

                            ImageDisplayItem {
                                id: gridImg
                                anchors.fill: parent
                                image: {
                                    return imageView._slotImage(index)
                                }
                                panX: gridCell._t ? gridCell._t.panX : 0
                                panY: gridCell._t ? gridCell._t.panY : 0
                                imgScale: gridCell._t ? gridCell._t.scale : 1.0
                                imgRotation: gridCell._t ? gridCell._t.rotation : 0
                                flipH: gridCell._t ? gridCell._t.flipH : false
                                flipV: gridCell._t ? gridCell._t.flipV : false
                                renderMode: imageView.renderMode
                            }

                            // 通道标签 + 绝对路径（C 键切换显隐）
                            Rectangle {
                                visible: imageView.imageInfoVisible
                                anchors.top: parent.top; anchors.left: parent.left
                                anchors.margins: 6
                                radius: 3; color: "#aa000000"; z: 5
                                implicitWidth: gridInfoRow.implicitWidth + 12; implicitHeight: gridInfoRow.implicitHeight + 4
                                width: implicitWidth; height: implicitHeight

                                RowLayout {
                                    id: gridInfoRow; anchors.centerIn: parent; spacing: 6
                                    Rectangle { Layout.preferredWidth: 20; Layout.preferredHeight: 18; radius: 3; color: "#3a6fd8"
                                        Text { anchors.centerIn: parent; text: String(index + 1); color: "#fff"; font.pixelSize: 10; font.bold: true } }
                                    Text { color: "#c8c8d0"; font.pixelSize: 10; elide: Text.ElideMiddle
                                        Layout.maximumWidth: Math.max(120, gridCell.width / 3)
                                        text: {
                                            const p = ImageBridge.filePath(index)
                                            return p ? p : "—"
                                        } }
                                }
                            }

                            // ── 内嵌工具栏（底部，风格对齐 YuvWindow 底部栏）──
                            Rectangle {
                                visible: gridCell.toolsHovered
                                anchors.bottom: parent.bottom; anchors.horizontalCenter: parent.horizontalCenter
                                anchors.bottomMargin: 4
                                radius: 3; color: "#8018181c"; z: 5
                                implicitWidth: gridToolRow.implicitWidth + 12; implicitHeight: gridToolRow.implicitHeight + 6
                                width: implicitWidth; height: implicitHeight
                                MouseArea {
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onContainsMouseChanged: if (containsMouse) gridCell.toolsHovered = true
                                    onExited: gridCell.toolsHovered = false
                                }

                                Row {
                                    id: gridToolRow; anchors.centerIn: parent; spacing: 1

                                    Rectangle { width: 22; height: 18; radius: 2
                                        color: gZoomInMa.containsMouse ? "#803a3a3d" : "#80252528"
                                        border.color: "#803a3a44"; border.width: 1
                                        Text { anchors.centerIn: parent; text: "+"; color: "#ccc"; font.pixelSize: 11 }
                                        MouseArea { id: gZoomInMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: imageView._zoomIn(index) } }
                                    Rectangle { width: 22; height: 18; radius: 2
                                        color: gZoomOutMa.containsMouse ? "#803a3a3d" : "#80252528"
                                        border.color: "#803a3a44"; border.width: 1
                                        Text { anchors.centerIn: parent; text: "−"; color: "#ccc"; font.pixelSize: 11 }
                                        MouseArea { id: gZoomOutMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: imageView._zoomOut(index) } }
                                    Rectangle { width: 22; height: 18; radius: 2
                                        color: gResetMa.containsMouse ? "#803a3a3d" : "#80252528"
                                        border.color: "#803a3a44"; border.width: 1
                                        Text { anchors.centerIn: parent; text: "⊙"; color: "#ccc"; font.pixelSize: 12 }
                                        MouseArea { id: gResetMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: imageView._zoomReset(index) } }
                                    Rectangle { width: 1; height: 12; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter }
                                    Rectangle { width: 22; height: 18; radius: 2
                                        color: gRotCwMa.containsMouse ? "#803a3a3d" : "#80252528"
                                        border.color: "#803a3a44"; border.width: 1
                                        Text { anchors.centerIn: parent; text: "⟳"; color: "#ccc"; font.pixelSize: 11 }
                                        MouseArea { id: gRotCwMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: imageView._rotateCW(index) } }
                                    Rectangle { width: 22; height: 18; radius: 2
                                        color: gRotCcwMa.containsMouse ? "#803a3a3d" : "#80252528"
                                        border.color: "#803a3a44"; border.width: 1
                                        Text { anchors.centerIn: parent; text: "⟲"; color: "#ccc"; font.pixelSize: 11 }
                                        MouseArea { id: gRotCcwMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: imageView._rotateCCW(index) } }
                                    Rectangle { width: 1; height: 12; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter }
                                    Rectangle { width: 22; height: 18; radius: 2
                                        color: gFlipHMa.containsMouse ? "#803a3a3d" : "#80252528"
                                        border.color: "#803a3a44"; border.width: 1
                                        Text { anchors.centerIn: parent; text: "⇄"; color: "#ccc"; font.pixelSize: 10 }
                                        MouseArea { id: gFlipHMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: imageView._flipH(index) } }
                                    Rectangle { width: 22; height: 18; radius: 2
                                        color: gFlipVMa.containsMouse ? "#803a3a3d" : "#80252528"
                                        border.color: "#803a3a44"; border.width: 1
                                        Text { anchors.centerIn: parent; text: "⇅"; color: "#ccc"; font.pixelSize: 10 }
                                        MouseArea { id: gFlipVMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: imageView._flipV(index) } }
                                    // 分隔
                                    Rectangle {
                                        visible: imageView._slotHasAlpha(index)
                                        width: 1; height: 12; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter
                                    }
                                    // 独立通道 Alpha 开关（仅该通道含 alpha 时出现）
                                    Rectangle { width: 22; height: 18; radius: 2
                                        visible: imageView._slotHasAlpha(index)
                                        color: imageView._slotAlphaView(index)
                                               ? "#802a5fc0"
                                               : (gAlphaMa.containsMouse ? "#803a3a3d" : "#80252528")
                                        border.color: imageView._slotAlphaView(index) ? "#7eb0ff" : "#803a3a44"
                                        border.width: 1
                                        Text { anchors.centerIn: parent
                                            text: imageView._slotAlphaView(index) ? "◐" : "◑"
                                            color: imageView._slotAlphaView(index) ? "#fff" : "#e8c84a"
                                            font.pixelSize: 10 }
                                        ToolTip.visible: gAlphaMa.containsMouse
                                        ToolTip.delay: 400
                                        ToolTip.text: imageView._slotAlphaView(index)
                                                      ? "当前显示该通道 Alpha，点击返回原图"
                                                      : "单独查看该通道 Alpha（白=不透明，黑=透明）"
                                        MouseArea { id: gAlphaMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                            onClicked: imageView._toggleSlotAlpha(index) } }
                                }
                            }

                            // ── 滚轮缩放 + 左键点击选中 + Ctrl+双击重置 ──
                            MouseArea {
                                anchors.fill: parent
                                acceptedButtons: Qt.LeftButton  // 只接受左键，右键交给平移区域
                                cursorShape: Qt.PointingHandCursor
                                hoverEnabled: true
                                onContainsMouseChanged: gridCell.toolsHovered = containsMouse
                                onClicked: imageView.currentSlot = index
                                onDoubleClicked: function(mouse) {
                                    if (mouse.modifiers & Qt.ControlModifier) {
                                        imageView._zoomReset(index)
                                    }
                                }
                                onWheel: function(wheel) {
                                    imageView._wheelAccum += wheel.angleDelta.y
                                    var zoomDir = 0
                                    if (imageView._wheelAccum >= 120)      { zoomDir = 1;  imageView._wheelAccum -= 120 }
                                    else if (imageView._wheelAccum <= -120) { zoomDir = -1; imageView._wheelAccum += 120 }
                                    if (zoomDir !== 0)
                                        imageView._zoomAtWheel(index, zoomDir)
                                    wheel.accepted = true
                                }
                            }

                            // ── 右键拖拽平移 ──
                            MouseArea {
                                id: gridPanArea
                                anchors.fill: parent
                                acceptedButtons: Qt.RightButton
                                property real lastX: 0
                                property real lastY: 0
                                onPressed: function(mouse) {
                                    lastX = mouse.x; lastY = mouse.y
                                    cursorShape = Qt.ClosedHandCursor
                                }
                                onReleased: { cursorShape = Qt.ArrowCursor }
                                onPositionChanged: function(mouse) {
                                    if (pressed) {
                                        imageView._panBy(index, mouse.x - lastX, mouse.y - lastY)
                                        lastX = mouse.x; lastY = mouse.y
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 横排滚动显示（所有图片水平排列，可横向滚动）
            Component {
                id: horizontalScrollComp
                Flickable {
                    id: hFlickable
                    anchors.fill: parent
                    contentWidth: contentRow.width
                    contentHeight: height
                    flickableDirection: Flickable.HorizontalFlick
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Row {
                        id: contentRow
                        height: hFlickable.height
                        // 间距与导出拼图的 gap 一致，拖间距时画面实时联动。
                        // 间距最小 0（紧贴），不允许重叠；紧贴模式下画面不留间距。
                        spacing: imageView.composeTight ? 0
                               : Math.max(0, imageView.composeGap)

                        Repeater {
                            model: ImageBridge.slotCount
                            delegate: Rectangle {
                                id: hCell
                                required property int index
                                readonly property real effGap: imageView.composeTight ? 0 : Math.max(0, imageView.composeGap)
                                width: ImageBridge.slotCount > 0 ? (hFlickable.width - (ImageBridge.slotCount - 1) * effGap) / ImageBridge.slotCount : hFlickable.width
                                height: contentRow.height
                                color: "#0a0a0e"
                                border.color: "#1a1a20"
                                border.width: 1

                                property var _t: {
                                    const _ = imageView._transformVer
                                    return imageView._getTransform(hCell.index)
                                }

                                ImageDisplayItem {
                                    anchors.fill: parent
                                    image: {
                                        return imageView._slotImage(hCell.index)
                                    }
                                    panX: hCell._t ? hCell._t.panX : 0
                                    panY: hCell._t ? hCell._t.panY : 0
                                    imgScale: hCell._t ? hCell._t.scale : 1.0
                                    imgRotation: hCell._t ? hCell._t.rotation : 0
                                    flipH: hCell._t ? hCell._t.flipH : false
                                    flipV: hCell._t ? hCell._t.flipV : false
                                    renderMode: imageView.renderMode
                                }

                                // 通道标签
                                Rectangle {
                                    visible: imageView.imageInfoVisible
                                    anchors.top: parent.top; anchors.left: parent.left
                                    anchors.margins: 6
                                    radius: 3; color: "#aa000000"; z: 5
                                    implicitWidth: hInfoRow.implicitWidth + 12; implicitHeight: hInfoRow.implicitHeight + 4
                                    width: implicitWidth; height: implicitHeight

                                    RowLayout {
                                        id: hInfoRow; anchors.centerIn: parent; spacing: 6
                                        Rectangle { Layout.preferredWidth: 20; Layout.preferredHeight: 18; radius: 3; color: "#3a6fd8"
                                            Text { anchors.centerIn: parent; text: String(hCell.index + 1); color: "#fff"; font.pixelSize: 10; font.bold: true } }
                                        Text { color: "#c8c8d0"; font.pixelSize: 10; elide: Text.ElideMiddle
                                            Layout.maximumWidth: Math.max(120, hCell.width / 3)
                                            text: {
                                                const p = ImageBridge.filePath(hCell.index)
                                                return p ? p : "—"
                                            } }
                                    }
                                }

                                // 滚轮缩放 + 点击选中
                                MouseArea {
                                    anchors.fill: parent
                                    acceptedButtons: Qt.LeftButton
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: imageView.currentSlot = hCell.index
                                    onDoubleClicked: function(mouse) {
                                        if (mouse.modifiers & Qt.ControlModifier) {
                                            imageView._zoomReset(hCell.index)
                                        }
                                    }
                                    onWheel: function(wheel) {
                                        imageView._wheelAccum += wheel.angleDelta.y
                                        var zoomDir = 0
                                        if (imageView._wheelAccum >= 120)      { zoomDir = 1;  imageView._wheelAccum -= 120 }
                                        else if (imageView._wheelAccum <= -120) { zoomDir = -1; imageView._wheelAccum += 120 }
                                        if (zoomDir !== 0)
                                            imageView._zoomAtWheel(hCell.index, zoomDir)
                                        wheel.accepted = true
                                    }
                                }

                                // 右键拖拽平移
                                MouseArea {
                                    anchors.fill: parent
                                    acceptedButtons: Qt.RightButton
                                    property real lastX: 0
                                    property real lastY: 0
                                    onPressed: function(mouse) {
                                        lastX = mouse.x; lastY = mouse.y
                                        cursorShape = Qt.ClosedHandCursor
                                    }
                                    onReleased: { cursorShape = Qt.ArrowCursor }
                                    onPositionChanged: function(mouse) {
                                        if (pressed) {
                                            imageView._panBy(hCell.index, mouse.x - lastX, mouse.y - lastY)
                                            lastX = mouse.x; lastY = mouse.y
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 滑动对比组件
            Component {
                id: sliderCompareComp
                Item {
                    anchors.fill: parent

                    // ── 双路滑动对比渲染（物理像素级，分割线两侧严格对齐）──
                    ImageSliderCompareItem {
                        id: sliderImg
                        anchors.fill: parent
                        leftImage: {
                            return imageView._slotImage(0)
                        }
                        rightImage: {
                            return imageView._slotImage(1)
                        }
                        splitRatio: imageView.splitRatio
                        renderMode: imageView.renderMode
                        // 平移和缩放绑定到 slot 0 的变换（两路共享同一变换）
                        panX: {
                            const _ = imageView._transformVer
                            var t = imageView._getTransform(0)
                            return t ? t.panX : 0
                        }
                        panY: {
                            const _ = imageView._transformVer
                            var t = imageView._getTransform(0)
                            return t ? t.panY : 0
                        }
                        imgScale: {
                            const _ = imageView._transformVer
                            var t = imageView._getTransform(0)
                            return t ? t.scale : 1.0
                        }
                    }

                    // ── 滚轮缩放 + Ctrl+双击重置位置 ──
                    MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.LeftButton
                        onDoubleClicked: function(mouse) {
                            if (mouse.modifiers & Qt.ControlModifier) {
                                imageView._zoomReset(0)
                            }
                        }
                        onWheel: function(wheel) {
                            imageView._wheelAccum += wheel.angleDelta.y
                            var zoomDir = 0
                            if (imageView._wheelAccum >= 120)      { zoomDir = 1;  imageView._wheelAccum -= 120 }
                            else if (imageView._wheelAccum <= -120) { zoomDir = -1; imageView._wheelAccum += 120 }
                            if (zoomDir !== 0)
                                imageView._zoomAtWheel(0, zoomDir)
                            wheel.accepted = true
                        }
                    }

                    // ── 右键拖拽平移 ──
                    MouseArea {
                        id: sliderPanArea
                        anchors.fill: parent
                        acceptedButtons: Qt.RightButton
                        property real lastX: 0
                        property real lastY: 0
                        onPressed: function(mouse) {
                            lastX = mouse.x; lastY = mouse.y
                            cursorShape = Qt.ClosedHandCursor
                        }
                        onReleased: { cursorShape = Qt.ArrowCursor }
                        onPositionChanged: function(mouse) {
                            if (pressed) {
                                imageView._panBy(0, mouse.x - lastX, mouse.y - lastY)
                                lastX = mouse.x; lastY = mouse.y
                            }
                        }
                    }

                    // ── hover 跟随 + 左键拖拽调整分割比例 ──
                    MouseArea {
                        id: sliderTracker
                        anchors.fill: parent
                        acceptedButtons: Qt.LeftButton
                        hoverEnabled: true
                        cursorShape: Qt.SplitHCursor
                        onPositionChanged: function(mouse) {
                            if (parent.width <= 0) return
                            imageView.splitRatio = Math.max(0.02, Math.min(0.98, mouse.x / parent.width))
                        }
                        onPressed: function(mouse) {
                            if (parent.width <= 0) return
                            imageView.splitRatio = Math.max(0.02, Math.min(0.98, mouse.x / parent.width))
                        }
                    }

                    // ── 左侧通道信息条 ──
                    Rectangle {
                        visible: imageView.imageInfoVisible
                        anchors.left: parent.left; anchors.top: parent.top; anchors.margins: 8
                        radius: 3; color: "#aa000000"; z: 5
                        implicitWidth: leftRow.implicitWidth + 12; implicitHeight: leftRow.implicitHeight + 4
                        width: implicitWidth; height: implicitHeight

                        RowLayout {
                            id: leftRow; anchors.centerIn: parent; spacing: 8
                            Text { color: "#a8d8ff"; font.pixelSize: 11; font.bold: true; text: "L" }
                            Rectangle { Layout.preferredWidth: 1; Layout.preferredHeight: 12; color: "#55ffffff" }
                            Text {
                                color: "#dcdcde"; font.pixelSize: 11; elide: Text.ElideMiddle
                                Layout.maximumWidth: Math.max(200, imageView.width / 2)
                                text: {
                                    const p = ImageBridge.filePath(0)
                                    return p ? p : "—"
                                }
                            }
                        }
                    }

                    // ── 右侧通道信息条 ──
                    Rectangle {
                        visible: imageView.imageInfoVisible
                        anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 8
                        radius: 3; color: "#aa000000"; z: 5
                        implicitWidth: rightRow.implicitWidth + 12; implicitHeight: rightRow.implicitHeight + 4
                        width: implicitWidth; height: implicitHeight

                        RowLayout {
                            id: rightRow; anchors.centerIn: parent; spacing: 8
                            Text { color: "#ffd0a8"; font.pixelSize: 11; font.bold: true; text: "R" }
                            Rectangle { Layout.preferredWidth: 1; Layout.preferredHeight: 12; color: "#55ffffff" }
                            Text {
                                color: "#dcdcde"; font.pixelSize: 11; elide: Text.ElideMiddle
                                Layout.maximumWidth: Math.max(200, imageView.width / 2)
                                text: {
                                    const p = ImageBridge.filePath(1)
                                    return p ? p : "—"
                                }
                            }
                        }
                    }
                }
            }
        }

        // ── 底部全局总控栏 ──
        Rectangle {
            id: bottomBar
            anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
            height: 36; color: "#8018181c"

            RowLayout {
                anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8; spacing: 4

                Item { Layout.fillWidth: true }

                // ── 全局操作按钮组（同时控制所有通道）──
                Row {
                    spacing: 2; Layout.alignment: Qt.AlignVCenter

                    // 放大（所有通道）
                    Rectangle { width: 28; height: 22; radius: 3; color: aZoomInMa.containsMouse ? "#803a3a3d" : "#80252528"
                        border.color: "#803a3a44"; border.width: 1
                        Text { anchors.centerIn: parent; text: "+"; color: "#ccc"; font.pixelSize: 14 }
                        MouseArea { id: aZoomInMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView._zoomInAll() } }
                    // 缩小（所有通道）
                    Rectangle { width: 28; height: 22; radius: 3; color: aZoomOutMa.containsMouse ? "#803a3a3d" : "#80252528"
                        border.color: "#803a3a44"; border.width: 1
                        Text { anchors.centerIn: parent; text: "−"; color: "#ccc"; font.pixelSize: 14 }
                        MouseArea { id: aZoomOutMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView._zoomOutAll() } }
                    // 重置（⊙原点，所有通道，风格对齐 YuvWindow）
                    Rectangle { width: 28; height: 22; radius: 3; color: aResetMa.containsMouse ? "#803a3a3d" : "#80252528"
                        border.color: "#803a3a44"; border.width: 1
                        Text { anchors.centerIn: parent; text: "⊙"; color: "#ccc"; font.pixelSize: 13 }
                        MouseArea { id: aResetMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView._zoomResetAll() } }
                    // 分隔
                    Rectangle { width: 1; height: 14; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter }
                    // 顺时针旋转（所有通道）
                    Rectangle { width: 28; height: 22; radius: 3; color: aRotCwMa.containsMouse ? "#803a3a3d" : "#80252528"
                        border.color: "#803a3a44"; border.width: 1
                        Text { anchors.centerIn: parent; text: "⟳"; color: "#ccc"; font.pixelSize: 13 }
                        MouseArea { id: aRotCwMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView._rotateCWAll() } }
                    // 逆时针旋转（所有通道）
                    Rectangle { width: 28; height: 22; radius: 3; color: aRotCcwMa.containsMouse ? "#803a3a3d" : "#80252528"
                        border.color: "#803a3a44"; border.width: 1
                        Text { anchors.centerIn: parent; text: "⟲"; color: "#ccc"; font.pixelSize: 13 }
                        MouseArea { id: aRotCcwMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView._rotateCCWAll() } }
                    // 分隔
                    Rectangle { width: 1; height: 14; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter }
                    // 水平翻转（所有通道）
                    Rectangle { width: 28; height: 22; radius: 3; color: aFlipHMa.containsMouse ? "#803a3a3d" : "#80252528"
                        border.color: "#803a3a44"; border.width: 1
                        Text { anchors.centerIn: parent; text: "⇄"; color: "#ccc"; font.pixelSize: 12 }
                        MouseArea { id: aFlipHMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView._flipHAll() } }
                    // 垂直翻转（所有通道）
                    Rectangle { width: 28; height: 22; radius: 3
                        color: aFlipVMa.containsMouse ? "#803a3a3d" : "#80252528"
                        border.color: "#803a3a44"; border.width: 1
                        Text { anchors.centerIn: parent; text: "⇅"; color: "#ccc"; font.pixelSize: 12 }
                        MouseArea { id: aFlipVMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView._flipVAll() } }
                    // 分隔
                    Rectangle {
                        visible: imageView._anySlotHasAlpha()
                        width: 1; height: 14; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter
                    }
                    // 底部总控：一键切换所有含 alpha 的通道（与同排 xxxAll 语义一致）。
                    // 状态取「是否全部已开启」；各通道内嵌工具栏的 ◐/◑ 仍各自独立控制。
                    Rectangle {
                        visible: imageView._anySlotHasAlpha()
                        width: 62; height: 22; radius: 3
                        color: imageView._allAlphaOn()
                               ? "#802a5fc0"
                               : (alphaViewMa.containsMouse ? "#803a3a3d" : "#80252528")
                        border.color: imageView._allAlphaOn() ? "#7eb0ff" : "#803a3a44"; border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: imageView._allAlphaOn() ? "◐ Alpha" : "◑ Alpha"
                            color: imageView._allAlphaOn() ? "#fff" : "#e8c84a"
                            font.pixelSize: 11
                        }
                        ToolTip.visible: alphaViewMa.containsMouse
                        ToolTip.delay: 400
                        ToolTip.text: imageView._allAlphaOn()
                                      ? "当前所有含 Alpha 的通道都在看 Alpha，点击返回原图"
                                      : "查看所有含 Alpha 通道的 Alpha（白=不透明，黑=透明）"
                        MouseArea {
                            id: alphaViewMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView._toggleAllAlpha()
                        }
                    }

                    // ── 轮播切换（仅轮播模式显示，放在底部栏避免与顶部路径信息条冲突）──
                    Rectangle {
                        visible: imageView.layoutMode === "carousel" && ImageBridge.slotCount > 1
                        width: 1; height: 14; color: "#33ffffff"; anchors.verticalCenter: parent.verticalCenter
                    }
                    Row {
                        visible: imageView.layoutMode === "carousel" && ImageBridge.slotCount > 1
                        spacing: 2; anchors.verticalCenter: parent.verticalCenter

                        Rectangle { width: 22; height: 22; radius: 3
                            color: carPrevMa.containsMouse ? "#803a3a3d" : "#80252528"
                            border.color: "#803a3a44"; border.width: 1
                            Text { anchors.centerIn: parent; text: "‹"; color: "#ccc"; font.pixelSize: 14 }
                            MouseArea { id: carPrevMa; anchors.fill: parent; hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: imageView.carouselIndex =
                                    (imageView.carouselIndex - 1 + ImageBridge.slotCount) % ImageBridge.slotCount } }
                        Text {
                            width: 34; height: 22; verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignHCenter
                            text: {
                                const _ = imageView.globalVer
                                return (imageView.carouselIndex + 1) + "/" + ImageBridge.slotCount
                            }
                            color: "#a8d8ff"; font.pixelSize: 11
                        }
                        Rectangle { width: 22; height: 22; radius: 3
                            color: carNextMa.containsMouse ? "#803a3a3d" : "#80252528"
                            border.color: "#803a3a44"; border.width: 1
                            Text { anchors.centerIn: parent; text: "›"; color: "#ccc"; font.pixelSize: 14 }
                            MouseArea { id: carNextMa; anchors.fill: parent; hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: imageView.carouselIndex =
                                    (imageView.carouselIndex + 1) % ImageBridge.slotCount } }
                    }
                }

                // 清空按钮
                Row {
                    spacing: 6; Layout.alignment: Qt.AlignVCenter; Layout.leftMargin: 12

                    // 滑动对比切换按钮（仅 2 路时显示，等价于快捷键 B）
                    Rectangle {
                        visible: ImageBridge.slotCount === 2
                        width: 72; height: 22; radius: 3
                        color: imageView.sliderCompareActive
                               ? "#802a5fc0"
                               : (sliderCmpMa.containsMouse ? "#803a3a3d" : "#80252528")
                        border.color: "#803a3a44"; border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: imageView.sliderCompareActive ? "退出 ⇆" : "⇆ 滑动"
                            color: "#fff"; font.pixelSize: 11
                        }
                        MouseArea {
                            id: sliderCmpMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: imageView.sliderCompareActive = !imageView.sliderCompareActive
                        }
                    }

                    Rectangle {
                        width: 64; height: 22; radius: 3
                        color: clearMa.containsMouse ? "#803a5fc0" : "#802a5fc0"
                        border.color: "#803a3a44"; border.width: 1
                        Text { anchors.centerIn: parent; text: "返回"; color: "#fff"; font.pixelSize: 11 }
                        MouseArea {
                            id: clearMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                ImageBridge.closeAll()
                                imageView.currentSlot = 0
                                imageView.sliderCompareActive = false
                            }
                        }
                    }
                }
            }
        }

        // ── 缩放倍数悬浮提示 ──────────────────────────────────────────
        // 位置：画面区内嵌、左上角信息条下方（不占顶部、不遮挡底部工具栏）。
        // 仅在缩放操作发生时短暂出现，1.2s 后自动淡出，风格对齐 YUV zoomChip：
        // 半透明深色圆角 + 等宽字体亮色百分比。
        Rectangle {
            id: zoomHintChip
            anchors.left: mainDisplay.left
            anchors.top: mainDisplay.top
            anchors.leftMargin: 8
            anchors.topMargin: 34
            z: 40
            width: zoomHintText.implicitWidth + 16
            height: 24
            radius: 5
            color: "#cc1a1a22"
            border.color: "#3a3a4a"
            border.width: 1
            opacity: imageView.zoomHintVisible ? 1 : 0
            visible: opacity > 0
            Behavior on opacity { NumberAnimation { duration: 160 } }
            Text {
                id: zoomHintText
                anchors.centerIn: parent
                text: {
                    const pct = imageView.zoomHintScale * 100
                    return (Math.abs(pct - Math.round(pct)) < 0.5
                            ? Math.round(pct) : pct.toFixed(0)) + "%"
                }
                color: "#e8e8ec"
                font.pixelSize: 11
                font.bold: true
                font.family: "Menlo, Monaco, Courier New, monospace"
            }
        }

        // ── 播放/浏览过程中拖拽新图 ──────────────────────────────────
        // setup 阶段的 fileDropArea 随 imageSetupView 一起隐藏，render 阶段
        // 单独放一个覆盖整个画面区的 DropArea，复用 _handleDroppedFiles：
        // 已有 slot 时走 ImageBridge.addFiles 追加为新通道（不打断播放）。
        // 悬停提示走内嵌半透明 overlay，不占顶部、不加按钮。
        DropArea {
            id: renderDropArea
            anchors.fill: parent
            onEntered: (drag) => { imageView._renderDragHovering = true; drag.accepted = true }
            onExited: imageView._renderDragHovering = false
            onDropped: (drop) => {
                imageView._renderDragHovering = false; drop.accepted = true
                var urls = drop.urls || []
                if (urls.length > 0) { imageView._handleDroppedFiles(urls); return }
                var txt = drop.text || ""
                if (txt.length > 0) {
                    var lines = txt.split("\n"); var paths = []
                    for (var i = 0; i < lines.length; ++i) {
                        var line = lines[i].trim()
                        if (line.length > 0) paths.push(line)
                    }
                    if (paths.length > 0) imageView._handleDroppedFiles(paths)
                }
            }
            Rectangle {
                anchors.fill: parent
                visible: imageView._renderDragHovering
                color: "#cc101018"
                border.color: "#5b8def"; border.width: 2
                Text {
                    anchors.centerIn: parent
                    text: "松开以追加新图片通道"
                    color: "#e8e8ec"; font.pixelSize: 14; font.bold: true
                }
            }
        }

    }

    // ── 文件 / 文件夹对话框 ──
    FileDialog {
        id: addFileDialog
        title: "添加图片文件"
        fileMode: FileDialog.OpenFiles
        nameFilters: [
            "图片文件 (*.png *.jpg *.jpeg *.bmp *.webp *.tiff *.tif *.gif *.svg *.heic *.heif *.avif)",
            "所有文件 (*)"
        ]
        onAccepted: {
            const newPaths = []
            for (let i = 0; i < selectedFiles.length; ++i) {
                newPaths.push(imageView._normalizeFilePath(selectedFiles[i]))
            }
            if (newPaths.length === 0) return

            // 已有图片打开时 → 直接追加为新通道
            if (ImageBridge.slotCount > 0) {
                ImageBridge.addFiles(newPaths)
                if (newPaths.length > 0)
                    ImageBridge.setLastOpenedFolder(imageView._fileDir(newPaths[0]))
                return
            }

            // SETUP 阶段 → 新添加的文件置顶（默认按加入时间倒序）
            const fresh = newPaths.filter(function(p) { return imageView.pendingFiles.indexOf(p) < 0 })
            if (fresh.length === 0) return
            const merged = fresh.concat(imageView.pendingFiles)
            imageView.pendingFiles = merged
            imageView.pendingSelectedIndex = 0
            imageView.pendingStatus = ""
            imageView._batchProbe()
            imageView._onFileSelected(0)
            imageView._selectedFiles = ({})
            imageView._selectedFiles[merged[0]] = true
            imageView._anchorIndex = 0
            imageView._selectAllChecked = false
            // 记忆打开位置
            if (newPaths.length > 0)
                ImageBridge.setLastOpenedFolder(imageView._fileDir(newPaths[0]))
        }
    }
    FolderDialog {
        id: addFolderDialog
        title: "添加图片文件夹"
        onAccepted: {
            const folder = imageView._normalizeFilePath(selectedFolder)
            let found = []
            try { found = Fs.scanImageFolderPath(folder, true) || [] } catch (e) { found = [] }
            if (found.length === 0) {
                imageView.pendingStatus = "未在该文件夹中找到图片文件"
                return
            }

            // 已有图片打开时 → 直接追加为新通道
            if (ImageBridge.slotCount > 0) {
                ImageBridge.addFiles(found)
                ImageBridge.setLastOpenedFolder(folder)
                return
            }

            // 新添加的文件置顶（默认按加入时间倒序）
            const fresh = found.filter(function(p) { return imageView.pendingFiles.indexOf(p) < 0 })
            if (fresh.length === 0) return
            const merged = fresh.concat(imageView.pendingFiles)
            imageView.pendingFiles = merged
            imageView.pendingSelectedIndex = 0
            imageView.pendingStatus = ""
            imageView._batchProbe()
            imageView._onFileSelected(0)
            imageView._selectedFiles = ({})
            imageView._selectedFiles[merged[0]] = true
            imageView._anchorIndex = 0
            imageView._selectAllChecked = false
            ImageBridge.setLastOpenedFolder(folder)
        }
    }

    // ── 工具函数 ──
    function _startAnalysis() {
        var paths = imageView._selectedPaths()
        if (paths.length === 0 && imageView.pendingFiles.length > 0) {
            paths = [imageView.pendingFiles[0]]
        }
        if (paths.length === 0) {
            imageView.pendingStatus = "请先选择图片文件"
            return
        }
        if (paths.length > ImageBridge.maxSlots) {
            paths = paths.slice(0, ImageBridge.maxSlots)
        }
        var files = []
        for (var i = 0; i < paths.length; ++i) files.push(paths[i])
        ImageBridge.openFiles(files)
        ImageBridge.playAnimations()
        imageView.currentSlot = 0
        imageView.sliderCompareActive = false
    }

    function _openFile() { addFileDialog.open() }
    function _openFolder() { addFolderDialog.open() }

    // 供顶部菜单栏「图片分析 ▸ 打开文件/文件夹」调用
    function openFileDialog() { _openFile() }
    function openFolderDialog() { _openFolder() }

    // ── 逐通道变换控制 ──
    function _ensureTransform(slot) {
        var t = imageView._transforms
        if (!t[slot]) {
            var nt = {}; nt[slot] = { scale: 1.0, rotation: 0, flipH: false, flipV: false, panX: 0, panY: 0 }
            imageView._transforms = Object.assign({}, t, nt)
        }
    }
    function _getTransform(slot) {
        imageView._ensureTransform(slot)
        return imageView._transforms[slot]
    }
    function _setTransform(slot, key, val) {
        imageView._ensureTransform(slot)
        var t = imageView._transforms
        var entry = Object.assign({}, t[slot])
        entry[key] = val
        var nt = {}; nt[slot] = entry
        imageView._transforms = Object.assign({}, t, nt)
        imageView._transformVer++
        // 所有缩放入口（单路按钮 / 滚轮 / 重置 / 全局 All）统一在此触发悬浮倍数，
        // 无需逐个调用点补代码。
        if (key === "scale") imageView._showZoomHint(slot)
    }
    function _zoomIn(slot)  { imageView._ensureTransform(slot); var t = imageView._transforms[slot]; imageView._setTransform(slot, "scale", Math.min(8.0, t.scale * 1.25)) }
    function _zoomOut(slot) { imageView._ensureTransform(slot); var t = imageView._transforms[slot]; imageView._setTransform(slot, "scale", Math.max(0.1, t.scale / 1.25)) }
    function _zoomReset(slot) {
        imageView._ensureTransform(slot)
        imageView._setTransform(slot, "scale", 1.0)
        imageView._setTransform(slot, "rotation", 0)
        imageView._setTransform(slot, "flipH", false)
        imageView._setTransform(slot, "flipV", false)
        imageView._setTransform(slot, "panX", 0)
        imageView._setTransform(slot, "panY", 0)
    }
    // 平移（右键拖拽调用）
    function _panBy(slot, dx, dy) {
        imageView._ensureTransform(slot)
        var t = imageView._transforms[slot]
        imageView._setTransform(slot, "panX", t.panX + dx)
        imageView._setTransform(slot, "panY", t.panY + dy)
    }
    // 滚轮缩放（自动居中，不偏移）
    function _zoomAtWheel(slot, wheelDelta) {
        imageView._ensureTransform(slot)
        var t = imageView._transforms[slot]
        var oldScale = t.scale
        var factor = wheelDelta > 0 ? 1.1 : (1 / 1.1)
        var newScale = Math.max(0.1, Math.min(8.0, oldScale * factor))
        if (Math.abs(oldScale - newScale) < 1e-6) return
        imageView._setTransform(slot, "scale", newScale)
    }
    function _rotateCW(slot)  { imageView._ensureTransform(slot); var t = imageView._transforms[slot]; imageView._setTransform(slot, "rotation", (t.rotation + 90) % 360) }
    function _rotateCCW(slot) { imageView._ensureTransform(slot); var t = imageView._transforms[slot]; imageView._setTransform(slot, "rotation", (t.rotation + 270) % 360) }
    function _flipH(slot) { imageView._ensureTransform(slot); var t = imageView._transforms[slot]; imageView._setTransform(slot, "flipH", !t.flipH) }
    function _flipV(slot) { imageView._ensureTransform(slot); var t = imageView._transforms[slot]; imageView._setTransform(slot, "flipV", !t.flipV) }

    // ── 全局操作（同时控制所有通道）──
    // 画布模式下 _transforms 不被消费，改由 ImageCanvas 的图层几何承接，
    // 保证底部栏按钮在所有布局下都起效。
    function _canvasMode() { return imageView.layoutMode === "canvas" }
    // 画布模式：优先作用于选中图层；无选中时作用于全部（与"总控"语义一致）
    function _canvasTarget() { return imageView.canvasSelectedIndex }
    function _zoomInAll()  {
        if (imageView._canvasMode()) { ImageCanvas.scaleLayer(imageView._canvasTarget(), 1.25); return }
        for (var i = 0; i < ImageBridge.slotCount; ++i) imageView._zoomIn(i)
    }
    function _zoomOutAll() {
        if (imageView._canvasMode()) { ImageCanvas.scaleLayer(imageView._canvasTarget(), 1 / 1.25); return }
        for (var i = 0; i < ImageBridge.slotCount; ++i) imageView._zoomOut(i)
    }
    function _zoomResetAll() {
        if (imageView._canvasMode()) { ImageCanvas.resetLayer(imageView._canvasTarget()); return }
        for (var i = 0; i < ImageBridge.slotCount; ++i) imageView._zoomReset(i)
    }
    function _rotateCWAll()  {
        if (imageView._canvasMode()) { ImageCanvas.rotateLayer(imageView._canvasTarget(), 90); return }
        for (var i = 0; i < ImageBridge.slotCount; ++i) imageView._rotateCW(i)
    }
    function _rotateCCWAll() {
        if (imageView._canvasMode()) { ImageCanvas.rotateLayer(imageView._canvasTarget(), -90); return }
        for (var i = 0; i < ImageBridge.slotCount; ++i) imageView._rotateCCW(i)
    }
    function _flipHAll() {
        if (imageView._canvasMode()) { ImageCanvas.flipLayer(imageView._canvasTarget(), true); return }
        for (var i = 0; i < ImageBridge.slotCount; ++i) imageView._flipH(i)
    }
    function _flipVAll() {
        if (imageView._canvasMode()) { ImageCanvas.flipLayer(imageView._canvasTarget(), false); return }
        for (var i = 0; i < ImageBridge.slotCount; ++i) imageView._flipV(i)
    }

    // ── 变换版本号（驱动 QML 绑定刷新）──
    property int _transformVer: 0

    // ── 缩放倍数悬浮提示 ──────────────────────────────────────────
    // 仅在缩放操作发生时短暂出现，约 1.2s 后自动淡出；不常驻、不占顶部。
    // 数值口径与 _transforms[slot].scale 一致（1.0 = 原始尺寸），所以 1.0
    // 显示为 "100%"，向上缩放显示 ">100%"，向下显示 "<100%"。
    property real zoomHintScale: 1.0
    property bool zoomHintVisible: false
    function _showZoomHint(slot) {
        const t = imageView._getTransform(slot)
        imageView.zoomHintScale = t.scale
        imageView.zoomHintVisible = true
        zoomHintTimer.restart()
    }
    Timer {
        id: zoomHintTimer
        interval: 1200
        repeat: false
        onTriggered: imageView.zoomHintVisible = false
    }

    // 点击文件列表以外的空白区域时取消选中（右侧信息面板回到空态）。
    function _clearSelection() {
        imageView._selectedFiles = ({})
        imageView._selectAllChecked = false
        imageView._anchorIndex = -1
        imageView._onFileSelected(-1)
    }

    function _onFileClicked(idx, modifiers) {
        if (idx < 0 || idx >= imageView.pendingFiles.length) return
        const path = imageView.pendingFiles[idx]
        const ctrl = (modifiers & Qt.ControlModifier) !== 0
        const shift = (modifiers & Qt.ShiftModifier) !== 0
        if (shift && imageView._anchorIndex >= 0) {
            var s = Object.assign({}, imageView._selectedFiles)
            var lo = Math.min(imageView._anchorIndex, idx), hi = Math.max(imageView._anchorIndex, idx)
            for (var i = lo; i <= hi; ++i) s[imageView.pendingFiles[i]] = true
            imageView._selectedFiles = s
        } else if (ctrl) {
            var s2 = Object.assign({}, imageView._selectedFiles)
            if (s2[path]) delete s2[path]; else s2[path] = true
            imageView._selectedFiles = s2
            imageView._anchorIndex = idx
        } else {
            var s3 = {}; s3[path] = true
            imageView._selectedFiles = s3
            imageView._anchorIndex = idx
        }
        imageView._selectAllChecked = imageView._isAllSelected()
        imageView._onFileSelected(idx)
    }

    function _onFileSelected(idx) {
        imageView.pendingSelectedIndex = idx
        if (idx < 0 || idx >= imageView.pendingFiles.length) { imageView._probeData = ({}); return }
        const path = imageView.pendingFiles[idx]
        if (imageView._probeCache[path]) { imageView._probeData = imageView._probeCache[path]; return }
        imageView._probeData = ({})
        imageView._probing = true
        const data = ImageBridge.probeFile(path)
        imageView._probing = false
        if (data && Object.keys(data).length > 0) {
            imageView._probeCache[path] = data
            imageView._probeCache = Object.assign({}, imageView._probeCache)
            imageView._probeData = data
        }
    }

    function _batchProbe() {
        for (let i = 0; i < imageView.pendingFiles.length; ++i) {
            const p = imageView.pendingFiles[i]
            if (!imageView._probeCache[p]) {
                const data = ImageBridge.probeFile(p)
                if (data && Object.keys(data).length > 0)
                    imageView._probeCache[p] = data
            }
        }
        imageView._probeCache = Object.assign({}, imageView._probeCache)
    }

    function _handleDroppedFiles(urls) {
        const imageExts = ["png","jpg","jpeg","bmp","webp","tiff","tif","gif","svg","heic","heif","avif"]
        const newPaths = []
        // render 阶段由 addFiles 按已打开 slot 去重；pendingFiles 只是 setup 的
        // 候选列表，此时不应参与过滤，否则拖回曾导入过的图会被误丢弃。
        const checkPending = ImageBridge.slotCount === 0
        for (let i = 0; i < urls.length; ++i) {
            var localPath = imageView._normalizeFilePath(urls[i])
            if (!localPath || localPath.length === 0) continue
            if (Fs.isDirectoryPath(localPath)) {
                var found = Fs.scanImageFolderPath(localPath, true) || []
                for (let j = 0; j < found.length; ++j) {
                    if (newPaths.indexOf(found[j]) < 0 && (!checkPending || imageView.pendingFiles.indexOf(found[j]) < 0))
                        newPaths.push(found[j])
                }
                continue
            }
            const dotIdx = localPath.lastIndexOf(".")
            if (dotIdx < 0) continue
            const ext = localPath.substring(dotIdx + 1).toLowerCase()
            if (imageExts.indexOf(ext) < 0) continue
            if (newPaths.indexOf(localPath) < 0 && (!checkPending || imageView.pendingFiles.indexOf(localPath) < 0))
                newPaths.push(localPath)
        }
        if (newPaths.length === 0) { imageView.pendingStatus = "拖入的文件中未找到支持的图片格式"; return }

        // render 阶段（已有 slot）：直接追加为新通道，不打断当前播放/浏览。
        // 与 FileDialog / FolderDialog「已有图片打开时」的处理一致；
        // addFiles 自身会跳过已打开的重复路径并 resetAnimTimer。
        if (ImageBridge.slotCount > 0) {
            ImageBridge.addFiles(newPaths)
            if (newPaths.length > 0)
                ImageBridge.setLastOpenedFolder(imageView._fileDir(newPaths[0]))
            return
        }

        // 新拖入的文件置顶（默认按加入时间倒序：最新在最上面）。
        // 保持 newPaths 内部顺序，整批插到列表头部。
        const merged = newPaths.slice().concat(imageView.pendingFiles.filter(function(p) {
            return newPaths.indexOf(p) < 0
        }))
        imageView.pendingFiles = merged
        imageView.pendingSelectedIndex = 0
        imageView.pendingStatus = ""
        imageView._batchProbe()
        imageView._onFileSelected(0)
        imageView._selectedFiles = ({})
        imageView._selectedFiles[merged[0]] = true
        imageView._anchorIndex = 0
        imageView._selectAllChecked = false
    }

    function _sortFiles(mode) {
        const files = imageView.pendingFiles.slice()
        if (files.length <= 1) { imageView._sortMode = mode; return }
        const items = []
        for (let i = 0; i < files.length; ++i) {
            const p = files[i]; let info = imageView._probeCache[p]
            if (!info) { info = ImageBridge.probeFile(p); if (info && Object.keys(info).length > 0) imageView._probeCache[p] = info }
            items.push({ path: p, info: info || {} })
        }
        switch (mode) {
            case "name_asc": items.sort((a,b) => imageView._fileBasename(a.path).toLowerCase().localeCompare(imageView._fileBasename(b.path).toLowerCase())); break
            case "name_desc": items.sort((a,b) => imageView._fileBasename(b.path).toLowerCase().localeCompare(imageView._fileBasename(a.path).toLowerCase())); break
            case "modified_desc": items.sort((a,b) => String(b.info.fileModified || "").localeCompare(String(a.info.fileModified || ""))); break
            case "modified_asc": items.sort((a,b) => String(a.info.fileModified || "").localeCompare(String(b.info.fileModified || ""))); break
            case "size_asc": items.sort((a,b) => (a.info.fileSize||0)-(b.info.fileSize||0)); break
            case "size_desc": items.sort((a,b) => (b.info.fileSize||0)-(a.info.fileSize||0)); break
            case "resolution_desc": items.sort((a,b) => ((b.info.width||0)*(b.info.height||0))-((a.info.width||0)*(a.info.height||0))); break
            case "resolution_asc": items.sort((a,b) => ((a.info.width||0)*(a.info.height||0))-((b.info.width||0)*(b.info.height||0))); break
        }
        const sorted = items.map(x => x.path)
        imageView._probeCache = ({})
        imageView.pendingFiles = sorted
        imageView._sortMode = mode
        imageView._batchProbe()
        imageView._onFileSelected(0)
    }

    function _sortLabel() {
        switch (imageView._sortMode) {
            case "name_asc": return "名称 ↑"; case "name_desc": return "名称 ↓"
            case "modified_asc": return "修改时间 ↑"; case "modified_desc": return "修改时间 ↓"
            case "size_asc": return "大小 ↑"; case "size_desc": return "大小 ↓"
            case "resolution_asc": return "分辨率 ↑"; case "resolution_desc": return "分辨率 ↓"
            default: return "时间 ↓"
        }
    }

    function _isAllSelected() {
        if (imageView.pendingFiles.length === 0) return false
        for (var i = 0; i < imageView.pendingFiles.length; ++i) { if (!imageView._selectedFiles[imageView.pendingFiles[i]]) return false }
        return true
    }
    function _selectedCount() { return Object.keys(imageView._selectedFiles).length }
    function _selectedPaths() {
        var paths = []
        for (var i = 0; i < imageView.pendingFiles.length; ++i) { var p = imageView.pendingFiles[i]; if (imageView._selectedFiles[p]) paths.push(p) }
        return paths
    }

    function _normalizeFilePath(urlOrStr) {
        const s = String(urlOrStr)
        if (s.indexOf("file://") === 0) return Fs.urlToLocalFile(urlOrStr)
        return s.replace(/\\/g, "/")
    }

    // ── 拼图导出 ──────────────────────────────────────────────────
    // 由「排列」面板的导出按钮调用：按当前排列方式收集所有已打开 slot 的原图，
    // 交给 ImageCompose 做纯几何拼接后弹出保存对话框。
    function _composeRowsCols() {
        const n = ImageBridge.slotCount
        if (n <= 0) return { rows: 1, cols: 1 }
        const mode = imageView.layoutMode
        if (mode === "horizontal") return { rows: 1, cols: n }      // 拼长图（横）
        if (mode === "carousel")   return { rows: n, cols: 1 }      // 拼长图（竖）
        // auto / grid：网格；列数取 gridColumns，0 为自动（≤4两列，>4三列）
        let cols = imageView.gridColumns > 0 ? imageView.gridColumns : (n <= 4 ? 2 : 3)
        if (cols > n) cols = n
        return { rows: Math.ceil(n / cols), cols: cols }
    }
    function _exportCompose() {
        const n = ImageBridge.slotCount
        if (n <= 0) { imageView.exportStatus = "没有可导出的图片"; return }
        const imgs = []
        for (let i = 0; i < n; ++i) {
            if (ImageBridge.hasFile(i)) imgs.push(ImageBridge.image(i))
        }
        if (imgs.length === 0) { imageView.exportStatus = "没有可导出的图片"; return }
        const rc = imageView._composeRowsCols()
        const result = ImageCompose.compose(imgs, rc.rows, rc.cols,
                                           imageView.composeTight ? 0 : imageView.composeGap,
                                           "#0a0a0e",
                                           imageView.composeLabel,
                                           imageView.composeTight)
        if (!result || result.width === 0) { imageView.exportStatus = "拼图生成失败"; return }
        // 直接导出到 Downloads，文件名用时间戳；成功后左侧出现「打开」按钮
        const path = ImageCompose.exportToDownloads(result, imageView.exportFormat)
        if (path.length > 0) {
            imageView._lastExportPath = path
            imageView.exportStatus = ""
        } else {
            imageView.exportStatus = "导出失败"
        }
    }
    property string _lastExportPath: ""
    function _fileBasename(path) { const p = String(path).replace(/\\/g, "/"); return p.substring(p.lastIndexOf("/") + 1) }
    function _fileDir(path) { const p = String(path).replace(/\\/g, "/"); return p.substring(0, p.lastIndexOf("/")) }
    function _formatFileSize(bytes) {
        if (bytes <= 0) return "—"
        if (bytes >= 1048576) return (bytes / 1048576).toFixed(2) + " MB"
        if (bytes >= 1024) return (bytes / 1024).toFixed(1) + " KB"
        return bytes + " B"
    }
}
