// ImageEdButton.qml — 剪辑工作区的按钮（黑白风格）
//
// 三种形态：
//   · 普通：透明底，悬停变亮；checked 时底色更亮、文字纯白
//   · 边框：flat 为 false 时带一圈边框（次要按钮）
//   · 主按钮：accent 为 true，白底黑字（导出、开始导出这类最重要的动作）
// 可带图标（ImageEdIcon 的名称）与文字。
import QtQuick
import "ImageEd.js" as Ed

Rectangle {
    id: btn
    property string text: ""
    property string icon: ""
    property bool accent: false
    property bool checked: false
    property bool flat: true
        property int size: 28
        property int textSize: 12
        // 鼠标是否停在按钮上（外层用它判断鼠标是否还在包含这个按钮的整块区域上）
        readonly property bool hovered: ma.containsMouse
    // 提示文字（悬停时显示）
    property string tip: ""
    signal clicked()

    implicitWidth: row.implicitWidth + (icon.length > 0 && text.length === 0 ? 8 : (text.length > 0 ? 16 : 8))
    implicitHeight: size
    radius: 4
    opacity: enabled ? 1 : 0.32
    color: accent ? (ma.pressed ? "#cfcfd4" : ma.containsMouse ? "#ffffff" : Ed.cCard)
                  : checked ? Ed.cActive
                  : ma.containsMouse ? (ma.pressed ? Ed.cActive : Ed.cHover)
                  : flat ? "transparent" : Ed.cPanel2
    border.width: (!accent && !checked && !flat) ? 1 : 0
    border.color: Ed.cLine2
    Behavior on color { ColorAnimation { duration: 80 } }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: 5
        ImageEdIcon {
            name: btn.icon
            visible: btn.icon.length > 0
            size: 16
            anchors.verticalCenter: parent.verticalCenter
            color: btn.accent ? "#111114" : (btn.checked ? "#ffffff" : Ed.cText)
        }
        Text {
            visible: btn.text.length > 0
            anchors.verticalCenter: parent.verticalCenter
            text: btn.text
            color: btn.accent ? "#111114" : (btn.checked ? "#ffffff" : Ed.cText)
            font.pixelSize: btn.textSize
        }
    }

    MouseArea {
        id: ma
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: btn.clicked()
    }

    // 悬停提示
    Rectangle {
        visible: btn.tip.length > 0 && ma.containsMouse
        z: 100
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.top
        anchors.bottomMargin: 6
        width: tipText.implicitWidth + 14
        height: 22
        radius: 4
        color: "#f0101012"
        border.color: Ed.cLine2
        Text { id: tipText; anchors.centerIn: parent; text: btn.tip; color: Ed.cText; font.pixelSize: 11 }
    }
}
