// ImageComposeExportPanel.qml — 图片分析「拼图导出…」设置对话框
//
// 由顶部「图片分析 ▸ 拼图导出…」菜单项弹出（菜单只留这一个入口），外观骨架
// 复用 common/ExportPanelFrame.qml（居中模态，与 ExportResultDialog 同风格）。
//
// 参数一屏可见：连续间距 Slider、编号开关、格式选择；配好点「导出」执行，
// 对话框保留方便改参数再导，成功后给出明确反馈与「打开」。
// 查看布局 / 网格列数 仍在顶部菜单里（即时生效的单选开关），此处不重复。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../common"

ExportPanelFrame {
    id: panel
    panelTitle: "拼图导出"

    signal exportRequested()
    signal gapSelected(int gap)
    signal labelSelected(int mode)
    signal formatSelected(string fmt)
    signal tightSelected(bool tight)

    property int composeGap: 0
    property bool composeTight: false
    property int composeLabel: 0
    property string exportFormat: "png"
    property string exportStatus: ""
    property string exportPath: ""

    contentData: [
        // ── 间距（只增大不缩小；最小 0 = 紧贴边界，不允许重叠）──
        Text { text: "间距"; color: "#9a9fa6"; font.pixelSize: 13; Layout.fillWidth: true
               Layout.leftMargin: 20; Layout.rightMargin: 20 },
        RowLayout {
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20; spacing: 12
            Slider {
                id: gapSlider
                from: 0; to: 16; stepSize: 1
                // 不接受键盘焦点：否则 Slider 的 Keys 处理会吞掉左右键，
                // 导致轮播模式下全局 ApplicationShortcut 切换失效。
                focusPolicy: Qt.NoFocus
                enabled: !panel.composeTight
                opacity: panel.composeTight ? 0.45 : 1.0
                Layout.fillWidth: true; Layout.preferredHeight: 26
                value: panel.composeTight ? 0 : panel.composeGap
                onValueChanged: panel.gapSelected(value)
                background: Rectangle { implicitHeight: 4; radius: 2; color: "#3a3a42"
                    Rectangle { width: gapSlider.visualPosition * parent.width; height: parent.height
                        radius: 2; color: "#5b8def" } }
                handle: Rectangle {
                    x: gapSlider.leftPadding + gapSlider.visualPosition * (gapSlider.availableWidth - width)
                    y: gapSlider.topPadding + gapSlider.availableHeight / 2 - height / 2
                    width: 14; height: 14; radius: 7; color: "#ffffff"; border.color: "#5b8def"; border.width: 2
                }
            }
            Text { text: (panel.composeTight ? 0 : panel.composeGap) + " px"
                color: "#e8e8ec"; font.pixelSize: 13
                Layout.preferredWidth: 44; horizontalAlignment: Text.AlignRight }
        },
        Text {
            text: panel.composeTight ? "紧贴模式已关闭间距，图片按实际尺寸紧密排布"
                                    : "0 px 为最小间距（紧贴）；正值拉开间距，不允许重叠"
            color: "#7a7f86"; font.pixelSize: 11
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20
        },

        // ── 紧贴（像常见拼图一样：按每行/列实际尺寸排布，不留居中留白）──
        Text { text: "排布方式"; color: "#9a9fa6"; font.pixelSize: 13; Layout.fillWidth: true
               Layout.leftMargin: 20; Layout.rightMargin: 20 },
        RowLayout {
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20; spacing: 8
            Repeater {
                model: [ { v: false, t: "统一单元格" }, { v: true, t: "紧贴" } ]
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool active: panel.composeTight === modelData.v
                    Layout.fillWidth: true; Layout.preferredHeight: 34; radius: 4
                    color: active ? "#2a5fc0" : (tightMa.containsMouse ? "#33333a" : "#252528")
                    border.color: active ? "#5b8def" : "#3a3a44"; border.width: 1
                    Text { anchors.centerIn: parent; text: modelData.t
                        color: "#e8e8ec"; font.pixelSize: 13; font.bold: active }
                    MouseArea { id: tightMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.tightSelected(modelData.v) }
                }
            }
        },

        // ── 编号（两档并排，选中态明确）──
        Text { text: "编号"; color: "#9a9fa6"; font.pixelSize: 13; Layout.fillWidth: true
               Layout.leftMargin: 20; Layout.rightMargin: 20 },
        RowLayout {
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20; spacing: 8
            Repeater {
                model: [ { v: 0, t: "不显示" }, { v: 1, t: "显示通道号" } ]
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool active: panel.composeLabel === modelData.v
                    Layout.fillWidth: true; Layout.preferredHeight: 34; radius: 4
                    color: active ? "#2a5fc0" : (labMa.containsMouse ? "#33333a" : "#252528")
                    border.color: active ? "#5b8def" : "#3a3a44"; border.width: 1
                    Text { anchors.centerIn: parent; text: modelData.t
                        color: "#e8e8ec"; font.pixelSize: 13; font.bold: active }
                    MouseArea { id: labMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.labelSelected(modelData.v) }
                }
            }
        },

        // ── 导出格式（并排按钮组，一眼看到全部选项与当前选中）──
        Text { text: "导出格式"; color: "#9a9fa6"; font.pixelSize: 13; Layout.fillWidth: true
               Layout.leftMargin: 20; Layout.rightMargin: 20 },
        GridLayout {
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20
            columns: 5; rowSpacing: 6; columnSpacing: 6
            Repeater {
                model: ["png", "jpg", "bmp", "webp", "tiff"]
                delegate: Rectangle {
                    required property var modelData
                    readonly property bool active: panel.exportFormat === modelData
                    Layout.fillWidth: true; Layout.preferredHeight: 32; radius: 4
                    color: active ? "#2a5fc0" : (fmtMa.containsMouse ? "#33333a" : "#252528")
                    border.color: active ? "#5b8def" : "#3a3a44"; border.width: 1
                    Text { anchors.centerIn: parent; text: String(modelData).toUpperCase()
                        color: "#e8e8ec"; font.pixelSize: 12; font.bold: active }
                    MouseArea { id: fmtMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.formatSelected(modelData) }
                }
            }
        },

        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#33ffffff"
                    Layout.leftMargin: 20; Layout.rightMargin: 20 },

        // 导出结果：成功给出明确提示（文件静默落到 Downloads 容易被误认为
        // "点了没反应"），失败显示原因。不用红色避免误读为错误。
        Text {
            visible: panel.exportStatus.length > 0
                     || (panel.exportPath.length > 0 && !panel.exportStatus.length)
            Layout.fillWidth: true; Layout.leftMargin: 20; Layout.rightMargin: 20
            text: panel.exportStatus.length > 0
                  ? panel.exportStatus
                  : "已导出到 Downloads/" + _basename(panel.exportPath)
            color: panel.exportStatus.length > 0 ? "#e8c84a" : "#7ec8a0"
            font.pixelSize: 12
            wrapMode: Text.WrapAnywhere
            function _basename(p) {
                var s = String(p).replace(/\\/g, "/")
                return s.substring(s.lastIndexOf("/") + 1)
            }
        },

        // ── 底部操作区：成功后左侧「打开」，右侧主按钮「导出」──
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
                color: exportMa.containsMouse ? "#3a7ae0" : "#2a5fc0"
                border.color: "#5b8def"; border.width: 1
                Text { anchors.centerIn: parent; text: "⬇  导出"
                    color: "#ffffff"; font.pixelSize: 14; font.bold: true }
                MouseArea { id: exportMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor; onClicked: panel.exportRequested() }
            }
        }
    ]
}
