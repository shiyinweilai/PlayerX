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
import "../common"

ExportPanelFrame {
    id: panel
    panelTitle: "导出对比视频"

    signal exportRequested()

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
            GridLayout {
                visible: !panel.autoSlide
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
                visible: panel.autoSlide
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

        // ── 导出质量（仅高保真 / 完整还原；窗口内容与滑动由内部自动判断）──
        Text { text: "导出质量"; color: "#9a9fa8"; font.pixelSize: 11; Layout.fillWidth: true
               Layout.leftMargin: 16; Layout.rightMargin: 16 },
        GridLayout {
            Layout.fillWidth: true; Layout.leftMargin: 16; Layout.rightMargin: 16
            columns: 2; rowSpacing: 6; columnSpacing: 6
            Repeater {
                model: (!panel.autoSlide && !panel.autoWithRefs)
                       ? [{ key: "hq", label: "高保真 mp4" },
                          { key: "lossless", label: "完整还原（无损）" }]
                       : [{ key: "hq", label: "高保真 mp4" }]
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool ok: !panel.autoSlide && !panel.autoWithRefs
                        || (modelData.key === "hq")
                    readonly property bool active: panel.exportMode === modelData.key
                    Layout.fillWidth: true; Layout.preferredHeight: 26; radius: 4
                    color: active ? "#f3f3f5" : (modeMa.containsMouse && ok ? "#26262c" : "#1e1e22")
                    border.color: active ? "#f3f3f5" : "#3a3a42"; border.width: 1
                    opacity: ok ? 1.0 : 0.45
                    Text { anchors.centerIn: parent; text: modelData.label
                        color: active ? "#111114" : "#f3f3f5"; font.pixelSize: 11; font.bold: active }
                    MouseArea { id: modeMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { if (ok) panel.exportMode = modelData.key } }
                }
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
