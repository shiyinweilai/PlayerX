// CompareVideoExportPanel.qml — 播放对比「导出对比视频…」设置对话框
//
// 由顶部「播放对比 ▸ 导出对比视频…」菜单项弹出，外观骨架复用
// common/ExportPanelFrame.qml（居中模态，与 ExportResultDialog 同风格）。
// 把原先摊在两级子菜单里的 4 档方式、滑动单程耗时收敛到一屏；对话框保留，
// 改完参数可反复导出，不必每次重新点开菜单。
//
// 【扩展点】将来「导出带编号的视频」等新增设置，在下方按同样分区追加即可，
// 菜单层级不会随设置变多而变深。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX 1.0
import PlayerX.ImageTools 1.0
import "../common"

ExportPanelFrame {
    id: panel
    panelTitle: "导出对比视频"

    signal exportRequested()
    signal settingsRequested()

    property string exportMode: "with_refs"   // hq | lossless | slide | with_refs
    property real slideSpeed: 5.0
    property bool slideAvailable: false
    property bool refsAvailable: false
    property bool canExport: false
    property string exportStatus: ""
    property string exportPath: ""
    property real exportProgress: 0.0
    property bool exporting: false
    // 当前窗口自动判断结果（由 Main.qml 传入）：窗口是什么样就导出什么样
    property string windowDesc: ""
    property bool autoSlide: false
    property bool autoWithRefs: false
    // 全图片时直接显示实际拼图结果（与导出一致：紧贴、无间隔、无黑边）
    property bool allImages: false
    property var collagePaths: []
    property bool settingsVisible: false
    property bool advancedSettingsOpen: false

    function _refreshCollagePreview() {
        if (!panel.allImages || panel.collagePaths.length === 0) {
            panel.collagePreviewImage = undefined
            return
        }
        var imgs = []
        for (var i = 0; i < panel.collagePaths.length; ++i) {
            var q = ImageBridge.thumbnail(panel.collagePaths[i], 1800)
            if (q) imgs.push(q)
        }
        if (imgs.length === 0) { panel.collagePreviewImage = undefined; return }
        var cols = 1
        switch (Engine.layoutMode) {
        case 1: cols = Math.min(imgs.length, 9); break
        case 2: cols = 2; break
        case 3: cols = 3; break
        case 4: cols = 3; break
        default: cols = 1; break
        }
        var rows = Math.max(1, Math.ceil(imgs.length / cols))
        // 与导出完全一致：gap=0, tight=true, 无编号
        panel.collagePreviewImage = ImageCompose.compose(imgs, rows, cols, 0, "#0a0a0e", 0, true)
    }
    property var collagePreviewImage: undefined
    onAllImagesChanged: panel._refreshCollagePreview()
    onCollagePathsChanged: panel._refreshCollagePreview()

    // 预览区按当前播放对比布局实时显示各路当前帧（复用主画面的 VideoFrameProvider，不另起解码）
    readonly property int _previewCols: {
        switch (Engine.layoutMode) {
        case 1: return Math.min(Math.max(1, Engine.fileCount), 9)
        case 2: return 2
        case 3: return 3
        case 4: return 3
        default: return 1
        }
    }
    readonly property int _previewRows: Math.max(1, Math.ceil(Math.min(Engine.fileCount, 9) / Math.max(1, _previewCols)))

    contentData: [
        // ── 当前画面预览（实时多路布局）──
        Text { text: "导出预览"; color: "#9a9fa8"; font.pixelSize: 11; Layout.fillWidth: true
               Layout.leftMargin: 16; Layout.rightMargin: 16; Layout.topMargin: 2 },
        Rectangle {
            Layout.fillWidth: true; Layout.leftMargin: 16; Layout.rightMargin: 16
            Layout.preferredHeight: 132; radius: 4
            color: "#101012"; border.color: "#27272d"; border.width: 1
            clip: true
            ImageDisplayItem {
                visible: panel.allImages
                anchors.fill: parent; anchors.margins: 3
                image: panel.allImages && panel.collagePreviewImage ? panel.collagePreviewImage : ImageBridge.image(0)
                fillBox: true
                smooth: false
                antialiasing: false
            }
            GridLayout {
                visible: !panel.allImages && !panel.autoSlide
                anchors.fill: parent; anchors.margins: 3
                columns: panel._previewCols; rows: panel._previewRows
                rowSpacing: 2; columnSpacing: 2
                Repeater {
                    model: Math.min(Engine.fileCount, 9)
                    delegate: Rectangle {
                        Layout.fillWidth: true; Layout.fillHeight: true
                        color: "#000000"
                        VideoFrameProvider {
                            anchors.fill: parent
                            engine: Engine
                            playerIndex: index
                            smooth: false
                            antialiasing: false
                        }
                    }
                }
            }
            // 滑动对比窗口：左半第 1 路、右半第 2 路、中间白线，直观表示导出滑动视频
            Item {
                visible: !panel.allImages && panel.autoSlide
                anchors.fill: parent; anchors.margins: 3
                Item {
                    anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom
                    width: parent.width / 2
                    clip: true
                    VideoFrameProvider {
                        width: parent.parent.width; height: parent.height
                        engine: Engine; playerIndex: 0
                        smooth: false; antialiasing: false
                    }
                }
                Item {
                    anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                    width: parent.width / 2
                    clip: true
                    VideoFrameProvider {
                        x: -parent.width; width: parent.parent.width; height: parent.height
                        engine: Engine; playerIndex: 1
                        smooth: false; antialiasing: false
                    }
                }
                Rectangle {
                    anchors.centerIn: parent
                    width: 2; height: parent.height
                    color: "#ffffff"
                }
            }
            Text {
                anchors.centerIn: parent
                visible: Engine.fileCount === 0
                text: "暂无预览"; color: "#5e626a"; font.pixelSize: 12
            }
        },

        Text {
            Layout.fillWidth: true; Layout.leftMargin: 16; Layout.rightMargin: 16
            text: panel.windowDesc; color: "#c8cbd0"; font.pixelSize: 11; wrapMode: Text.Wrap
        },

        // ── 高级设置（由底部设置按钮展开；默认隐藏高保真/完整还原）──
        ColumnLayout {
            visible: panel.advancedSettingsOpen
            Layout.fillWidth: true; Layout.leftMargin: 16; Layout.rightMargin: 16
            spacing: 6
            Text {
                visible: !panel.allImages && !panel.autoSlide && !panel.autoWithRefs
                text: "导出质量"; color: "#9a9fa8"; font.pixelSize: 11; Layout.fillWidth: true
            }
            GridLayout {
                visible: !panel.allImages && !panel.autoSlide && !panel.autoWithRefs
                Layout.fillWidth: true; columns: 2; rowSpacing: 6; columnSpacing: 6
                Repeater {
                    model: [{ key: "hq", label: "高保真 mp4" },
                            { key: "lossless", label: "完整还原（无损）" }]
                    delegate: Rectangle {
                        required property var modelData
                        readonly property bool active: panel.exportMode === modelData.key
                        Layout.fillWidth: true; Layout.preferredHeight: 26; radius: 4
                        color: active ? "#f3f3f5" : (qualityMa.containsMouse ? "#26262c" : "#1e1e22")
                        border.color: active ? "#f3f3f5" : "#3a3a42"; border.width: 1
                        Text { anchors.centerIn: parent; text: modelData.label
                            color: active ? "#111114" : "#f3f3f5"; font.pixelSize: 11; font.bold: active }
                        MouseArea { id: qualityMa; anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: panel.exportMode = modelData.key }
                    }
                }
            }
            Text {
                visible: panel.allImages || panel.autoSlide || panel.autoWithRefs
                Layout.fillWidth: true
                text: panel.allImages ? "图片拼图按紧贴、无间隔导出，无额外参数"
                      : (panel.autoSlide ? "滑动对比按当前窗口自动导出，仅可调上方滑动耗时"
                                         : "含参考图按当前窗口自动导出，走高保真")
                color: "#9a9fa8"; font.pixelSize: 11; wrapMode: Text.Wrap
            }
        },

        // ── 滑动单程耗时（仅在滑动对比窗口启用）──
        Text { visible: panel.slideAvailable; text: "滑动单程耗时"; color: "#9a9fa8"; font.pixelSize: 11; Layout.fillWidth: true
               Layout.leftMargin: 16; Layout.rightMargin: 16 },
        RowLayout {
            visible: panel.slideAvailable
            Layout.fillWidth: true; Layout.leftMargin: 16; Layout.rightMargin: 16; spacing: 6
            Repeater {
                model: [5.0, 8.0, 4.0, 2.0, 1.0]
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool active: Math.abs(panel.slideSpeed - modelData) < 1e-3
                    Layout.fillWidth: true; Layout.preferredHeight: 26; radius: 4
                    opacity: panel.slideAvailable ? 1.0 : 0.45
                    color: active ? "#f3f3f5"
                         : (spdMa.containsMouse && panel.slideAvailable ? "#26262c" : "#1e1e22")
                    border.color: active ? "#f3f3f5" : "#3a3a42"; border.width: 1
                    Text { anchors.centerIn: parent; text: String(modelData) + "s"
                        color: active ? "#111114" : "#f3f3f5"; font.pixelSize: 11; font.bold: active }
                    MouseArea { id: spdMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { if (panel.slideAvailable) panel.slideSpeed = modelData } }
                }
            }
        },

        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#33ffffff"
                    Layout.leftMargin: 16; Layout.rightMargin: 16 },

        // 进度与结果由独立模态 ExportResultDialog 负责，此处只显示失败提示。
        Text {
            visible: panel.exportStatus.length > 0
            Layout.fillWidth: true; Layout.leftMargin: 16; Layout.rightMargin: 16
            text: panel.exportStatus; color: "#f3f3f5"; font.pixelSize: 11
            wrapMode: Text.WrapAnywhere
        },

        // ── 底部操作区 ──
        RowLayout {
            Layout.fillWidth: true; Layout.leftMargin: 16; Layout.rightMargin: 16
            Layout.bottomMargin: 16; spacing: 8
            Rectangle {
                visible: panel.exportPath.length > 0
                Layout.fillWidth: true; Layout.preferredHeight: 28; radius: 4
                color: openMa.containsMouse ? "#33333a" : "#1e1e22"
                border.color: "#3a3a42"; border.width: 1
                Text { anchors.centerIn: parent; text: "打开所在文件夹"
                    color: "#f3f3f5"; font.pixelSize: 11; font.bold: true }
                MouseArea { id: openMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Fs.revealInFileManager(panel.exportPath) }
            }
            Item { visible: panel.exportPath.length === 0; Layout.fillWidth: true }
            Rectangle {
                visible: panel.settingsVisible
                Layout.preferredWidth: 28; Layout.preferredHeight: 28; radius: 4
                color: setMa.containsMouse ? "#33333a" : "#1e1e22"
                border.color: panel.advancedSettingsOpen ? "#f3f3f5" : "#3a3a42"; border.width: 1
                Item {
                    anchors.centerIn: parent
                    width: 14; height: 14
                    Rectangle { anchors.left: parent.left; anchors.right: parent.right; y: 2; height: 1.4; color: "#e8e8ec" }
                    Rectangle { anchors.left: parent.left; anchors.right: parent.right; y: 6.3; height: 1.4; color: "#e8e8ec" }
                    Rectangle { anchors.left: parent.left; anchors.right: parent.right; y: 10.6; height: 1.4; color: "#e8e8ec" }
                    Rectangle { x: 8; y: 0.4; width: 3.6; height: 3.6; radius: 1.8; color: "#e8e8ec" }
                    Rectangle { x: 3.4; y: 4.7; width: 3.6; height: 3.6; radius: 1.8; color: "#e8e8ec" }
                    Rectangle { x: 9; y: 9; width: 3.6; height: 3.6; radius: 1.8; color: "#e8e8ec" }
                }
                MouseArea { id: setMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        panel.advancedSettingsOpen = !panel.advancedSettingsOpen
                        panel.settingsRequested()
                    } }
            }
            Rectangle {
                Layout.preferredWidth: 84; Layout.preferredHeight: 28; radius: 4
                opacity: panel.canExport ? 1.0 : 0.45
                color: exportMa.containsMouse && panel.canExport ? "#ffffff" : "#f3f3f5"
                border.width: 0
                Text { anchors.centerIn: parent
                    text: panel.exporting ? "导出中…" : "导出"
                    color: "#111114"; font.pixelSize: 12; font.bold: true }
                MouseArea { id: exportMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { if (panel.canExport) panel.exportRequested() } }
            }
        }
    ]
}
