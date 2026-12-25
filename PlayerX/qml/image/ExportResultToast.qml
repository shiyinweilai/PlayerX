// ExportResultToast.qml — 导出结果的居中大提示（黑白风格）
//
// 为什么不放右下角：导出是「点一下就完成」的动作，结果提示落在右下角时
// 远离视线中心、又与「返回」按钮和直方图挤在一起，用户反馈"根本注意不到"，
// 误以为按钮没反应。这里改为屏幕正中央的大号卡片：图标 + 标题 + 文件名
// 都放大，并带一层很轻的遮罩把注意力收过来。
//
// 与 ExportPanelFrame（需要停下来配置参数的居中模态）不同，本提示是
// 非模态的：停留片刻后自动消失，也可以点击任意处立即关闭，
// 不会打断连续导出。
//
// 配色：整体只用黑、白、灰——黑底卡片、白色描边、白色图标、亮白标题。
// 成功与失败只靠图标（对勾 / 感叹号）和标题文字区分，不用绿 / 黄等彩色。
//
// 导出成功时附带「打开所在文件夹」按钮，并显示导出尺寸（导出的是图片本身，
// 裁剪后尺寸会变，显示出来便于确认）。鼠标停在卡片上时暂停自动消失，
// 避免正要点按钮提示先没了。

import QtQuick
import QtQuick.Controls

Popup {
    id: toast

    // 是否成功：决定图标与标题
    property bool ok: true
    // 主体说明文字（成功时为文件名，失败时为原因）
    property string detail: ""
    // 导出尺寸文字（如 "640 × 1706"），为空则不显示
    property string sizeText: ""
    // 导出文件的完整路径：成功时供「打开所在文件夹」使用
    property string filePath: ""
    // 自动消失的停留时长（毫秒）
    property int holdMs: 2200
    // 带「打开所在文件夹」按钮时的停留时长：要留出看清提示、把鼠标移到按钮上的时间
    property int actionHoldMs: 5000
    // 是否显示「打开所在文件夹」
    readonly property bool _canReveal: ok && filePath.length > 0

    // 黑白配色：亮白用于描边、图标、标题与按钮；两级灰色用于说明文字
    readonly property color _ink: "#ffffff"
    readonly property color _inkSoft: "#d0d0d6"
    readonly property color _inkDim: "#8a8f98"
    readonly property color _paper: "#0d0d0f"

    // 居中于窗口；坐标系即 ApplicationWindow 的 contentItem
    anchors.centerIn: parent
    width: 440
    padding: 0
    modal: false
    focus: false
    // 点提示外部即关闭；Esc 也可关闭
    closePolicy: Popup.CloseOnPressOutside | Popup.CloseOnEscape

    Overlay.modeless: Rectangle {
        // 很轻的遮罩：只把视线引向中央，不把背后的画布压得太暗。
        // 鼠标事件放行，保证「点任意处关闭」能收到点击。
        color: "#4d000000"
    }

    enter: Transition {
        ParallelAnimation {
            NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 150 }
            NumberAnimation { property: "scale"; from: 0.86; to: 1
                              duration: 200; easing.type: Easing.OutBack }
        }
    }
    exit: Transition {
        NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 130 }
    }

    background: Rectangle {
        color: toast._paper
        border.color: toast._ink
        border.width: 1
        radius: 10
        // 外圈再加一层半透明白描边，让卡片在深色画布上更醒目
        Rectangle {
            z: -1
            anchors.fill: parent; anchors.margins: -5
            radius: parent.radius + 4
            color: "transparent"
            border.color: toast._ink; border.width: 1
            opacity: 0.35
        }
    }

    contentItem: Item {
        implicitWidth: col.implicitWidth
        implicitHeight: col.implicitHeight + 44

        // 悬停监听：鼠标停在卡片上时暂停自动消失。声明在 Column 之前
        // （位于其下层），不会抢走按钮上的点击。
        MouseArea {
            id: cardHover
            anchors.fill: parent
            hoverEnabled: true
        }

        Column {
            id: col
            anchors.centerIn: parent
            spacing: 10

            // 大号结果图标：成功为圆圈对勾，失败为圆圈感叹号
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                width: 72; height: 72; radius: 36
                color: Qt.rgba(toast._ink.r, toast._ink.g, toast._ink.b, 0.10)
                border.color: toast._ink; border.width: 2
                Canvas {
                    id: iconCanvas
                    anchors.centerIn: parent
                    width: 40; height: 40
                    // 图标与边框同步做一次放大回落，吸引注意
                    property real pop: 1
                    SequentialAnimation on pop {
                        NumberAnimation { from: 0.6; to: 1.18; duration: 180
                                          easing.type: Easing.OutCubic }
                        NumberAnimation { from: 1.18; to: 1; duration: 160
                                          easing.type: Easing.OutCubic }
                    }
                    scale: pop
                    onPaint: {
                        const ctx = getContext("2d")
                        ctx.reset()
                        ctx.scale(width / 40, height / 40)
                        ctx.strokeStyle = "" + toast._ink
                        ctx.lineWidth = 3.2
                        ctx.lineCap = "round"; ctx.lineJoin = "round"
                        ctx.beginPath()
                        if (toast.ok) {
                            ctx.moveTo(9, 20.5); ctx.lineTo(17, 28.5); ctx.lineTo(31, 12.5)
                        } else {
                            ctx.moveTo(20, 9); ctx.lineTo(20, 23)
                            ctx.moveTo(20, 30); ctx.lineTo(20, 31.2)
                        }
                        ctx.stroke()
                    }
                    // 结果类型变化时重绘；每次打开也重绘一次，
                    // 避免复用上一次成功/失败的图案。
                    Connections {
                        target: toast
                        function onOkChanged() { iconCanvas.requestPaint() }
                        function onOpenedChanged() { iconCanvas.requestPaint() }
                    }
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: toast.ok ? "导出成功" : "导出失败"
                color: toast._ink
                font.pixelSize: 24
                font.bold: true
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: toast.detail
                // 失败原因用亮白突出；成功时这里是文件名，用浅灰
                color: toast.ok ? toast._inkSoft : toast._ink
                font.pixelSize: 16
                // 文件名可能较长：允许换行，并限制在卡片宽度内
                width: toast.width - 64
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WrapAnywhere
                elide: Text.ElideMiddle
                maximumLineCount: 2
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                topPadding: 4
                // 尺寸 + 保存位置 + 关闭方式；文字过长时居中换行
                text: (toast.sizeText.length > 0 ? toast.sizeText + " 像素 · " : "")
                      + "已保存到「下载」文件夹 · 点击任意位置关闭"
                color: toast._inkDim
                font.pixelSize: 12
                width: toast.width - 64
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                visible: toast.ok
            }

            // 「打开所在文件夹」：黑底、白描边、亮白字，鼠标悬停时黑白反转
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: toast._canReveal
                width: 210; height: 42; radius: 6
                color: openFolderMa.containsMouse ? toast._ink : "#0a0a0c"
                border.color: toast._ink; border.width: 1
                Text {
                    anchors.centerIn: parent
                    text: "打开所在文件夹"
                    color: openFolderMa.containsMouse ? "#0a0a0c" : toast._ink
                    font.pixelSize: 15
                    font.bold: true
                }
                MouseArea {
                    id: openFolderMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        Fs.revealInFileManager(toast.filePath)
                        toast.close()
                    }
                }
            }
        }
    }

    // 提示期间轻点一次空格/回车也可关闭，不必去找鼠标
    Shortcut {
        enabled: toast.opened
        sequence: "Return"
        context: Qt.WindowShortcut
        onActivated: toast.close()
    }
    Shortcut {
        enabled: toast.opened
        sequence: "Space"
        context: Qt.WindowShortcut
        onActivated: toast.close()
    }

    Timer {
        id: autoClose
        // 鼠标停在卡片上时暂停计时，移开后重新计时
        running: toast.opened && !cardHover.containsMouse
        interval: toast._canReveal ? toast.actionHoldMs : toast.holdMs
        onTriggered: toast.close()
    }

    // 连续导出时提示可能已经开着：此时 open() 不会重新触发，自动消失计时
    // 仍沿用上一次的剩余时间，第二次的提示会很快消失。统一经这里显示，
    // 每次都让计时从头开始。
    function show() {
        open()
        autoClose.restart()
    }
}
