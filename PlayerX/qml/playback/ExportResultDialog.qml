// ExportResultDialog.qml — 播放对比「导出对比视频」成功结果弹窗
//
// 设计：专业简约，但成功提醒突出：
//   · 独立模态弹窗（带遮罩），居中于主窗口，不占用工具栏任何位置；
//   · 顶部醒目的绿色成功标记 + 大号标题，与项目 QuickUploadResultDialog 同款配色；
//   · 中部展示一行简短说明与完整导出路径（长路径自动换行），信息克制；
//   · 底部按钮组靠右放置：「打开所在文件夹」为主按钮（高亮蓝），
//     「关闭」为次级按钮；
//   · 只在导出成功时弹出，失败仍沿用原有轻量提示，不新增界面负担。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX 1.0

Dialog {
    id: exportResultDialog
    modal: true
    anchors.centerIn: parent
    standardButtons: Dialog.NoButton
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    implicitWidth: 400

    property string _filePath: ""

    Overlay.modal: Rectangle { color: "#aa000000" }

    function showSuccess(filePath) {
        _filePath = filePath || ""
        open()
    }

    background: Rectangle {
        color: "#1e1e22"
        border.color: "#3a7a4d"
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
        // 绿色圆形勾选徽标：成功提醒的视觉焦点
        Rectangle {
            width: 26; height: 26; radius: 13
            anchors.left: parent.left; anchors.leftMargin: 18
            anchors.verticalCenter: parent.verticalCenter
            color: "#2a6b45"; border.color: "#4fbf83"; border.width: 1
            Text {
                anchors.centerIn: parent
                text: "✓"; color: "#d8ffe8"; font.pixelSize: 15; font.bold: true
            }
        }
        Text {
            anchors.left: parent.left; anchors.leftMargin: 54
            anchors.verticalCenter: parent.verticalCenter
            text: qsTr("导出完成")
            color: "#7ce495"; font.pixelSize: 17; font.bold: true
        }
        Rectangle {
            anchors.left: parent.left; anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1; color: "#2a2a32"
        }
    }

    contentItem: ColumnLayout {
        spacing: 8
        Text {
            Layout.fillWidth: true
            text: qsTr("对比视频已按完整一次播放生成，可直接展示给客户。")
            color: "#c8cbd0"; font.pixelSize: 13
            wrapMode: Text.WordWrap; lineHeight: 1.3
        }
        // 展示完整导出路径（长路径自动换行，不省略、不裁剪）
        Text {
            Layout.fillWidth: true
            text: exportResultDialog._filePath
            color: "#8ad4ff"; font.pixelSize: 12
            font.family: "Menlo, Monaco, Courier New, monospace"
            wrapMode: Text.WrapAnywhere; lineHeight: 1.3
        }
    }

    footer: Rectangle {
        color: "transparent"; implicitHeight: 60
        Rectangle {
            anchors.left: parent.left; anchors.right: parent.right
            anchors.top: parent.top
            height: 1; color: "#2a2a32"
        }
        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 14; anchors.rightMargin: 14
            anchors.topMargin: 12; anchors.bottomMargin: 12
            spacing: 8
            Item { Layout.fillWidth: true }
            FlatButton {
                implicitWidth: 84; implicitHeight: 30
                text: qsTr("关闭")
                onClicked: exportResultDialog.close()
            }
            FlatButton {
                implicitWidth: 144; implicitHeight: 30
                text: qsTr("打开所在文件夹")
                textColor: "#4fc3f7"
                onClicked: {
                    if (exportResultDialog._filePath.length > 0)
                        Fs.revealInFileManager(exportResultDialog._filePath)
                    exportResultDialog.close()
                }
            }
        }
    }
}
