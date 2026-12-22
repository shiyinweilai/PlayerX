// ImageArrangePanel.qml — 图片分析「排列 / 拼图」弹出面板
//
// 由底部「更多」按钮弹出，替代原先顶部菜单栏的「布局方式」下拉。
// 上半部分：排列方式（既切换查看布局，也决定导出拼图的行列）；
// 下半部分：拼图参数 + 导出按钮。
//
// 风格沿用项目约定：半透明深色圆角、内嵌于画面、不占顶部、不新增固定侧栏。
// 只在图片分析模块内使用，零耦合其他模块。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Rectangle {
    id: arrangePanel

    property bool panelVisible: false
    signal closeRequested()
    signal exportRequested()
    signal layoutSelected(string mode)
    signal columnsSelected(int cols)
    signal gapSelected(int gap)
    signal labelSelected(int mode)
    signal formatSelected(string fmt)

    // 由外部（ImageView）注入的当前选中态（只读展示，不反向绑定）
    property string layoutMode: "auto"
    property int gridColumns: 0
    property int composeGap: 0
    property int composeLabel: 0
    property string exportFormat: "png"
    property string exportStatus: ""
    property string exportPath: ""

    visible: panelVisible
    width: 250
    height: panelCol.implicitHeight + 20
    radius: 6
    color: "#e618181c"
    border.color: "#553a3a44"
    border.width: 1
    z: 30

    ColumnLayout {
        id: panelCol
        anchors.fill: parent
        anchors.margins: 10
        spacing: 6

        // ── 标题 ──
        RowLayout {
            Layout.fillWidth: true
            Text { text: "更多"; color: "#e8e8ec"; font.pixelSize: 12; font.bold: true; Layout.fillWidth: true }
            Rectangle {
                width: 20; height: 18; radius: 3
                color: closeMa.containsMouse ? "#803a3a3d" : "#80252528"
                border.color: "#803a3a44"; border.width: 1
                Text { anchors.centerIn: parent; text: "×"; color: "#ccc"; font.pixelSize: 12 }
                MouseArea { id: closeMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor; onClicked: arrangePanel.closeRequested() }
            }
        }
        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#33ffffff" }

        // ── 查看布局（互斥）──
        Text { text: "查看布局"; color: "#8a8f96"; font.pixelSize: 10 }
        GridLayout {
            Layout.fillWidth: true
            columns: 2; rowSpacing: 4; columnSpacing: 4
            Repeater {
                model: [
                    { key: "auto",       label: "自动" },
                    { key: "grid",       label: "网格" },
                    { key: "horizontal", label: "横排" },
                    { key: "carousel",   label: "轮播" }
                ]
                delegate: Rectangle {
                    required property var modelData
                    Layout.fillWidth: true; Layout.preferredHeight: 22; radius: 3
                    color: arrangePanel.layoutMode === modelData.key ? "#802a5fc0"
                         : (itemMa.containsMouse ? "#803a3a3d" : "#80252528")
                    border.color: arrangePanel.layoutMode === modelData.key ? "#5b8def" : "#803a3a44"
                    border.width: 1
                    Text { anchors.centerIn: parent; text: modelData.label; color: "#e8e8ec"; font.pixelSize: 11 }
                    MouseArea { id: itemMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: arrangePanel.layoutSelected(modelData.key) }
                }
            }
        }

        // ── 网格列数（仅网格模式有意义，同时用于拼图列数）──
        RowLayout {
            Layout.fillWidth: true; spacing: 4
            Text { text: "列数"; color: "#8a8f96"; font.pixelSize: 10; Layout.preferredWidth: 28 }
            Repeater {
                model: [0, 2, 3, 4]
                delegate: Rectangle {
                    required property var modelData
                    Layout.fillWidth: true; Layout.preferredHeight: 20; radius: 3
                    color: arrangePanel.gridColumns === modelData ? "#802a5fc0"
                         : (colMa.containsMouse ? "#803a3a3d" : "#80252528")
                    border.color: arrangePanel.gridColumns === modelData ? "#5b8def" : "#803a3a44"
                    border.width: 1
                    Text { anchors.centerIn: parent
                        text: modelData === 0 ? "自动" : String(modelData)
                        color: "#e8e8ec"; font.pixelSize: 10 }
                    MouseArea { id: colMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: arrangePanel.columnsSelected(modelData) }
                }
            }
        }

        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#33ffffff" }

        // ── 拼图导出参数 ──
        Text { text: "拼图导出"; color: "#8a8f96"; font.pixelSize: 10 }
        RowLayout {
            Layout.fillWidth: true; spacing: 6
            Text { text: "间距"; color: "#c8c8d0"; font.pixelSize: 11; Layout.preferredWidth: 28 }
            Slider {
                id: gapSlider
                from: 0; to: 16; stepSize: 1
                // 不接受键盘焦点：否则 Slider 的 Keys 处理会吞掉左右键，
                // 导致轮播模式下全局 ApplicationShortcut 切换失效。
                focusPolicy: Qt.NoFocus
                Layout.fillWidth: true; Layout.preferredHeight: 20
                value: arrangePanel.composeGap
                // 拖动过程中实时联动画面（onMoved 只在释放后触发，达不到"跟着一起动"）
                onValueChanged: arrangePanel.gapSelected(value)
                background: Rectangle { implicitHeight: 3; radius: 1; color: "#443f3f46"
                    Rectangle { width: gapSlider.visualPosition * parent.width; height: parent.height
                        radius: 1; color: "#5b8def" } }
                handle: Rectangle {
                    x: gapSlider.leftPadding + gapSlider.visualPosition * (gapSlider.availableWidth - width)
                    y: gapSlider.topPadding + gapSlider.availableHeight / 2 - height / 2
                    width: 10; height: 10; radius: 5; color: "#e8e8ec"; border.color: "#5b8def"; border.width: 1
                }
            }
            Text { text: String(arrangePanel.composeGap) + "px"; color: "#8a8f96"; font.pixelSize: 10
                Layout.preferredWidth: 30; horizontalAlignment: Text.AlignRight }
        }
        RowLayout {
            Layout.fillWidth: true; spacing: 6
            Text { text: "编号"; color: "#c8c8d0"; font.pixelSize: 11; Layout.preferredWidth: 28 }
            Rectangle {
                Layout.fillWidth: true; Layout.preferredHeight: 20; radius: 3
                color: labelMa.containsMouse ? "#803a3a3d" : "#80252528"
                border.color: arrangePanel.composeLabel === 1 ? "#5b8def" : "#803a3a44"; border.width: 1
                Text { anchors.centerIn: parent
                    text: arrangePanel.composeLabel === 1 ? "显示通道号" : "不显示"
                    color: "#e8e8ec"; font.pixelSize: 10 }
                MouseArea { id: labelMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: arrangePanel.labelSelected(arrangePanel.composeLabel === 1 ? 0 : 1) }
            }
        }

        // 失败提示（仅失败时出现，常态不占行）
        Text {
            visible: arrangePanel.exportStatus.length > 0
            Layout.fillWidth: true
            text: arrangePanel.exportStatus
            color: "#e8c84a"; font.pixelSize: 10
        }

        // ── 导出行：左侧格式下拉 + 成功后的「打开」，右侧靠右的小「导出」按钮 ──
        RowLayout {
            Layout.fillWidth: true; spacing: 6

            // 格式上拉菜单（点击后向上弹出，靠近底部不遮挡）
            Rectangle {
                id: formatBtn
                Layout.preferredWidth: 58; Layout.preferredHeight: 26; radius: 3
                color: formatMa.containsMouse ? "#803a3a3d" : "#80252528"
                border.color: "#803a3a44"; border.width: 1
                Text { anchors.centerIn: parent
                    text: arrangePanel.exportFormat.toUpperCase() + " ▴"
                    color: "#e8e8ec"; font.pixelSize: 10 }
                MouseArea { id: formatMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: formatMenu.open() }
                Menu {
                    id: formatMenu
                    // 向上弹出：固定偏移约等于 5 项高度，避免超出画面底部
                    y: -132
                    width: formatBtn.width
                    background: Rectangle { color: "#cc1a1a1f"; border.color: "#33ffffff"; border.width: 1; radius: 4 }
                    MenuItem {
                        text: "PNG"; height: 24
                        onTriggered: arrangePanel.formatSelected("png")
                        contentItem: Text { text: parent.text
                            color: arrangePanel.exportFormat === "png" ? "#7ec8ff" : "#e8e8ec"
                            font.pixelSize: 10; leftPadding: 8; verticalAlignment: Text.AlignVCenter }
                        background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 3 }
                    }
                    MenuItem {
                        text: "JPG"; height: 24
                        onTriggered: arrangePanel.formatSelected("jpg")
                        contentItem: Text { text: parent.text
                            color: arrangePanel.exportFormat === "jpg" ? "#7ec8ff" : "#e8e8ec"
                            font.pixelSize: 10; leftPadding: 8; verticalAlignment: Text.AlignVCenter }
                        background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 3 }
                    }
                    MenuItem {
                        text: "BMP"; height: 24
                        onTriggered: arrangePanel.formatSelected("bmp")
                        contentItem: Text { text: parent.text
                            color: arrangePanel.exportFormat === "bmp" ? "#7ec8ff" : "#e8e8ec"
                            font.pixelSize: 10; leftPadding: 8; verticalAlignment: Text.AlignVCenter }
                        background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 3 }
                    }
                    MenuItem {
                        text: "WEBP"; height: 24
                        onTriggered: arrangePanel.formatSelected("webp")
                        contentItem: Text { text: parent.text
                            color: arrangePanel.exportFormat === "webp" ? "#7ec8ff" : "#e8e8ec"
                            font.pixelSize: 10; leftPadding: 8; verticalAlignment: Text.AlignVCenter }
                        background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 3 }
                    }
                    MenuItem {
                        text: "TIFF"; height: 24
                        onTriggered: arrangePanel.formatSelected("tiff")
                        contentItem: Text { text: parent.text
                            color: arrangePanel.exportFormat === "tiff" ? "#7ec8ff" : "#e8e8ec"
                            font.pixelSize: 10; leftPadding: 8; verticalAlignment: Text.AlignVCenter }
                        background: Rectangle { color: parent.hovered ? "#803a3a3d" : "transparent"; radius: 3 }
                    }
                }
            }

            // 导出成功后出现「打开」按钮，占左侧腾出的空间，点击跳转文件位置
            Rectangle {
                visible: arrangePanel.exportPath.length > 0
                Layout.fillWidth: true; Layout.preferredHeight: 26; radius: 3
                color: openMa.containsMouse ? "#803a3a3d" : "#80252528"
                border.color: "#5b8def"; border.width: 1
                Text { anchors.centerIn: parent; text: "打开"; color: "#7ec8ff"; font.pixelSize: 11; font.bold: true }
                MouseArea { id: openMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Fs.revealInFileManager(arrangePanel.exportPath) }
            }

            // 未导出时左侧留白（腾出空间）
            Item { visible: arrangePanel.exportPath.length === 0; Layout.fillWidth: true }

            // 靠右的「导出」小按钮
            Rectangle {
                Layout.preferredWidth: 52; Layout.preferredHeight: 26; radius: 3
                color: exportMa.containsMouse ? "#803a7ae0" : "#802a5fc0"
                border.color: "#5b8def"; border.width: 1
                Text { anchors.centerIn: parent; text: "导出"; color: "#fff"; font.pixelSize: 11; font.bold: true }
                MouseArea { id: exportMa; anchors.fill: parent; hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor; onClicked: arrangePanel.exportRequested() }
            }
        }
    }
}
