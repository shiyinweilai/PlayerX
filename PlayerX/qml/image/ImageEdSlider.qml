// ImageEdSlider.qml — 剪辑工作区的滑杆（黑白风格，自绘）
//
// 拖动圆点改变 value（在 from ~ to 之间连续取值）。showFill 为 true 时
// 左侧已填充的部分用白色表示当前取值（缩放、音量这类「有多少」的设置）。
import QtQuick
import "ImageEd.js" as Ed

Item {
    id: slider
    property real from: 0
    property real to: 1
    property real value: 0
    property bool showFill: true
    property bool fillFromCenter: false   // 取值范围跨 0 时，从中间向两侧填充
    property int handleSize: 12
    // 拖动过程中连续发出 changed，松手时发出 committed
    signal changed()
    signal committed()

    implicitHeight: 20
    height: 20

    readonly property real ratio: Math.max(0, Math.min(1, (value - from) / (to - from)))
    readonly property real zeroRatio: (fillFromCenter && to > from)
                                       ? Math.max(0, Math.min(1, (0 - from) / (to - from))) : 0

    function _apply(x) {
        const r = Math.max(0, Math.min(1, x / width))
        value = from + (to - from) * r
        changed()
    }

    Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width
        height: 3
        radius: 1.5
        color: Ed.cLine2
        // 已填充部分
        Rectangle {
            height: parent.height
            radius: parent.height / 2
            color: Ed.cText
            x: slider.fillFromCenter ? Math.min(slider.zeroRatio, slider.ratio) * parent.width
                                     : 0
            width: Math.max(0, (slider.fillFromCenter
                                ? Math.abs(slider.ratio - slider.zeroRatio) : slider.ratio) * parent.width)
            visible: slider.showFill
        }
    }
    Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        x: slider.ratio * (slider.width - width)
        width: slider.handleSize
        height: slider.handleSize
        radius: width / 2
        color: ma.pressed || ma.containsMouse ? "#ffffff" : "#e2e2e6"
        Behavior on color { ColorAnimation { duration: 80 } }
    }
    MouseArea {
        id: ma
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onPressed: (m) => slider._apply(m.x)
        onPositionChanged: (m) => { if (pressed) slider._apply(m.x) }
        onReleased: slider.committed()
    }
}
