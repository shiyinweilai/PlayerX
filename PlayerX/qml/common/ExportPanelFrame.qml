// ExportPanelFrame.qml — 导出设置对话框的通用外观骨架
//
// 设计背景：导出类功能是「多参数组合 + 配好再一次性执行」，逐级展开的
// NSMenu 子菜单表达不了（点一项菜单就关、看不到当前参数组合、连续参数
// 被迫离散化）。菜单里只留一个带省略号的入口，点击弹出设置对话框。
//
// 【为什么要居中模态而不是右下角浮层】首版做成 260px 半透明小浮层贴在
// 右下角，实测极不友好：位置偏离视觉中心、半透明背景透出后面的信息文字、
// 与右下角「返回」等按钮挤在一起、字太小看不清，用户直接"没看到"。
// 改为与 ExportResultDialog 同风格的居中模态：不透明底 + 遮罩明确聚焦、
// 420px 宽、字号放大、标题与关键操作突出；参数仍一屏可见且对话框保留，
// 可反复改参数再导。
//
// 本组件只负责外观与标题栏，内容由 contentData 传入，供
// 「图片分析 ▸ 拼图导出…」与「播放对比 ▸ 导出对比视频…」共用同一套骨架，
// 将来新增设置（编号 / 水印 / 码率…）只需要在各自面板里加一个分区。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Dialog {
    id: frame

    property alias contentData: contentCol.data
    property string panelTitle: ""
    property bool panelVisible: false
    signal closeRequested()

    modal: true
    anchors.centerIn: parent
    standardButtons: Dialog.NoButton
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    implicitWidth: 420
    padding: 0
    // 遮罩压暗背景，让对话框成为唯一的视觉焦点
    Overlay.modal: Rectangle { color: "#99000000" }

    onPanelVisibleChanged: {
        if (panelVisible) open()
        else close()
    }
    // 点遮罩 / Esc 关闭时同步回外部状态，避免"关了又弹出来"
    onClosed: {
        if (panelVisible) frame.closeRequested()
    }

    background: Rectangle {
        color: "#1e1e22"
        border.color: "#3a3a44"
        border.width: 1
        radius: 8
        Rectangle {
            z: -1; anchors.fill: parent; anchors.margins: -6
            radius: parent.radius + 4
            color: "transparent"; border.color: "#80000000"; border.width: 1
            opacity: 0.5
        }
    }

    header: Rectangle {
        color: "transparent"; implicitHeight: 56
        Text {
            anchors.left: parent.left; anchors.leftMargin: 20
            anchors.verticalCenter: parent.verticalCenter
            text: frame.panelTitle
            color: "#e8e8ec"; font.pixelSize: 17; font.bold: true
        }
        Rectangle {
            width: 26; height: 24; radius: 4
            anchors.right: parent.right; anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            color: closeMa.containsMouse ? "#3a3a3d" : "#252528"
            border.color: "#3a3a44"; border.width: 1
            Text { anchors.centerIn: parent; text: "×"; color: "#cccccc"; font.pixelSize: 15 }
            MouseArea { id: closeMa; anchors.fill: parent; hoverEnabled: true
                cursorShape: Qt.PointingHandCursor; onClicked: frame.closeRequested() }
        }
        Rectangle {
            anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
            height: 1; color: "#33ffffff"
        }
    }

    contentItem: ColumnLayout {
        id: contentCol
        spacing: 12
    }
}
