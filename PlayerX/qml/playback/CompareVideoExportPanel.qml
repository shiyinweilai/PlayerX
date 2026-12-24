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

    contentData: [
        // ── 导出方式（互斥单选，2×2 一屏可见）──
        Text { text: "导出方式"; color: "#9a9fa6"; font.pixelSize: 13; Layout.fillWidth: true
               Layout.leftMargin: 20; Layout.rightMargin: 20 },
        GridLayout {
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20
            columns: 2; rowSpacing: 8; columnSpacing: 8
            Repeater {
                model: [
                    { key: "with_refs", label: "整个播放窗口", need: "refs" },
                    { key: "hq",        label: "高保真 mp4",   need: "" },
                    { key: "lossless",  label: "完整还原（无损）", need: "" },
                    { key: "slide",     label: "滑动导出",     need: "slide" }
                ]
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool ok: modelData.need === ""
                        || (modelData.need === "refs" && panel.refsAvailable)
                        || (modelData.need === "slide" && panel.slideAvailable)
                    readonly property bool active: panel.exportMode === modelData.key
                    Layout.fillWidth: true; Layout.preferredHeight: 38; radius: 4
                    color: active ? "#2a5fc0" : (modeMa.containsMouse && ok ? "#33333a" : "#252528")
                    border.color: active ? "#5b8def" : "#3a3a44"; border.width: 1
                    opacity: ok ? 1.0 : 0.45
                    Text { anchors.centerIn: parent; text: modelData.label
                        color: "#e8e8ec"; font.pixelSize: 13; font.bold: active }
                    MouseArea { id: modeMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { if (ok) panel.exportMode = modelData.key } }
                }
            }
        },

        // ── 滑动单程耗时（跟随方式自动禁用，不再藏在三级子菜单）──
        Text { text: "滑动单程耗时"; color: "#9a9fa6"; font.pixelSize: 13; Layout.fillWidth: true
               Layout.leftMargin: 20; Layout.rightMargin: 20 },
        RowLayout {
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20; spacing: 6
            Repeater {
                model: [5.0, 8.0, 4.0, 2.0, 1.0]
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool active: Math.abs(panel.slideSpeed - modelData) < 1e-3
                    Layout.fillWidth: true; Layout.preferredHeight: 32; radius: 4
                    opacity: panel.slideAvailable ? 1.0 : 0.45
                    color: active ? "#2a5fc0"
                         : (spdMa.containsMouse && panel.slideAvailable ? "#33333a" : "#252528")
                    border.color: active ? "#5b8def" : "#3a3a44"; border.width: 1
                    Text { anchors.centerIn: parent; text: String(modelData) + "s"
                        color: "#e8e8ec"; font.pixelSize: 12; font.bold: active }
                    MouseArea { id: spdMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { if (panel.slideAvailable) panel.slideSpeed = modelData } }
                }
            }
        },

        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#33ffffff"
                    Layout.leftMargin: 20; Layout.rightMargin: 20 },

        // 进度与结果由独立模态 ExportResultDialog 负责，此处只显示失败提示。
        Text {
            visible: panel.exportStatus.length > 0
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20
            text: panel.exportStatus; color: "#e8c84a"; font.pixelSize: 12
            wrapMode: Text.WrapAnywhere
        },

        // ── 底部操作区 ──
        RowLayout {
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20
            Layout.bottomMargin: 20; spacing: 10
            Rectangle {
                visible: panel.exportPath.length > 0
                Layout.fillWidth: true; Layout.preferredHeight: 38; radius: 5
                color: openMa.containsMouse ? "#33333a" : "#252528"
                border.color: "#5b8def"; border.width: 1
                Text { anchors.centerIn: parent; text: "打开所在文件夹"
                    color: "#7ec8ff"; font.pixelSize: 13; font.bold: true }
                MouseArea { id: openMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Fs.revealInFileManager(panel.exportPath) }
            }
            Item { visible: panel.exportPath.length === 0; Layout.fillWidth: true }
            Rectangle {
                Layout.preferredWidth: 120; Layout.preferredHeight: 38; radius: 5
                opacity: panel.canExport ? 1.0 : 0.45
                color: exportMa.containsMouse && panel.canExport ? "#3a7ae0" : "#2a5fc0"
                border.color: "#5b8def"; border.width: 1
                Text { anchors.centerIn: parent
                    text: panel.exporting ? "导出中…" : "⬇  导出"
                    color: "#ffffff"; font.pixelSize: 14; font.bold: true }
                MouseArea { id: exportMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { if (panel.canExport) panel.exportRequested() } }
            }
        }
    ]
}
