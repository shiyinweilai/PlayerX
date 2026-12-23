// ExportResultDialog.qml — 播放对比「导出对比视频」共用的进度/结果弹窗
//
// 设计：普通导出、完整还原、滑动模式导出共用这一个面板，避免各处在菜单里
// 显示"导出中"文字态。三态：
//   · running：BusyIndicator + 真实进度条（CompareExport.progress）+ 百分比，
//     带「取消导出」按钮；进度来自 ffmpeg -progress 的 out_time_ms；
//   · success：绿色成功标记 + 完整路径 + 「打开所在文件夹」；
//   · error  ：红色失败提示 + 错误原因，便于排查。
// 独立模态弹窗（带遮罩），居中于主窗口，不占用工具栏任何位置。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX 1.0

Dialog {
    id: dlg
    modal: true
    anchors.centerIn: parent
    standardButtons: Dialog.NoButton
    // 导出中不允许点遮罩误关，避免"进度还在跑、弹窗却没了"；
    // 成功/失败态允许点外部或 Esc 关闭。
    closePolicy: dlg._phase === "running"
                 ? Popup.CloseOnEscape
                 : (Popup.CloseOnEscape | Popup.CloseOnPressOutside)
    implicitWidth: 400

    property string _phase: "idle"      // idle | running | success | error
    property string _filePath: ""
    property string _errorText: ""
    property int    _elapsedSec: 0      // 本次导出已用时（秒）
    property double _startMs: 0

    // 每秒刷新一次已用时；精度够用，且不会像高频 Timer 那样拖界面。
    Timer {
        id: elapsedTimer
        interval: 1000; repeat: true
        running: dlg._phase === "running"
        onTriggered: dlg._elapsedSec = Math.floor((Date.now() - dlg._startMs) / 1000)
    }
    function _fmtDuration(sec) {
        var m = Math.floor(sec / 60), s = sec % 60
        return (m < 10 ? "0" : "") + m + ":" + (s < 10 ? "0" : "") + s
    }

    Overlay.modal: Rectangle { color: "#aa000000" }

    function showRunning() {
        _filePath = ""
        _errorText = ""
        _startMs = Date.now()
        _elapsedSec = 0
        _phase = "running"
        open()
    }
    function showSuccess(filePath) {
        _filePath = filePath || ""
        _errorText = ""
        _elapsedSec = Math.floor((Date.now() - _startMs) / 1000)
        _phase = "success"
        open()
    }
    function showError(msg) {
        _errorText = msg || qsTr("未知错误")
        _filePath = ""
        _elapsedSec = Math.floor((Date.now() - _startMs) / 1000)
        _phase = "error"
        open()
    }

    background: Rectangle {
        color: "#1e1e22"
        border.color: dlg._phase === "error" ? "#8a4a4a"
                    : dlg._phase === "success" ? "#3a7a4d" : "#3a3a44"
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
        // 状态徽标：运行中蓝色转圈，成功绿色勾，失败红色叉
        Rectangle {
            width: 26; height: 26; radius: 13
            anchors.left: parent.left; anchors.leftMargin: 18
            anchors.verticalCenter: parent.verticalCenter
            color: dlg._phase === "success" ? "#2a6b45"
                 : dlg._phase === "error"   ? "#7a3030" : "#2a4a78"
            border.color: dlg._phase === "success" ? "#4fbf83"
                        : dlg._phase === "error"   ? "#cf7070" : "#5a9de0"
            border.width: 1
            Text {
                anchors.centerIn: parent
                text: dlg._phase === "success" ? "✓"
                    : dlg._phase === "error"   ? "✕" : "↻"
                color: dlg._phase === "success" ? "#d8ffe8"
                     : dlg._phase === "error"   ? "#ffdcdc" : "#d8e8ff"
                font.pixelSize: 15; font.bold: true
            }
            BusyIndicator {
                anchors.centerIn: parent
                running: dlg._phase === "running"
                visible: running
                implicitWidth: 30; implicitHeight: 30
            }
        }
        Text {
            anchors.left: parent.left; anchors.leftMargin: 54
            anchors.verticalCenter: parent.verticalCenter
            text: dlg._phase === "success" ? qsTr("导出完成")
                : dlg._phase === "error"   ? qsTr("导出失败")
                : qsTr("正在导出对比视频")
            color: dlg._phase === "success" ? "#7ce495"
                 : dlg._phase === "error"   ? "#f08a8a" : "#8fc4f7"
            font.pixelSize: 17; font.bold: true
        }
        Rectangle {
            anchors.left: parent.left; anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1; color: "#2a2a32"
        }
    }

    contentItem: ColumnLayout {
        spacing: 10

        // ── 导出中：真实进度条 + 百分比 ───────────────────────────────
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 8
            visible: dlg._phase === "running"
            Text {
                Layout.fillWidth: true
                text: qsTr("正在离线合成并编码，只输出完整一次播放，请稍候…")
                color: "#c8cbd0"; font.pixelSize: 13
                wrapMode: Text.WordWrap; lineHeight: 1.3
            }
            ProgressBar {
                id: exportProgress
                Layout.fillWidth: true
                from: 0.0; to: 1.0
                value: CompareExport.progress
                indeterminate: false
                background: Rectangle {
                    implicitHeight: 8; radius: 4
                    color: "#2a2a32"; border.color: "#3a3a44"; border.width: 1
                }
                contentItem: Item {
                    Rectangle {
                        width: exportProgress.visualPosition * parent.width
                        height: parent.height
                        radius: 4
                        color: "#4fc3f7"
                        Behavior on width { NumberAnimation { duration: 180 } }
                    }
                }
            }
            // 左侧已用时、右侧百分比，计时与进度各占一端互不挤占
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text {
                    text: qsTr("已用时 %1").arg(dlg._fmtDuration(dlg._elapsedSec))
                    color: "#9aa0a6"; font.pixelSize: 12
                }
                Item { Layout.fillWidth: true }
                Text {
                    text: qsTr("进度 %1%").arg(Math.round(CompareExport.progress * 100))
                    color: "#8ad4ff"; font.pixelSize: 12
                }
            }
        }

        // ── 成功：说明 + 完整导出路径 ─────────────────────────────────
        Text {
            Layout.fillWidth: true
            visible: dlg._phase === "success"
            text: qsTr("对比视频已按完整一次播放生成，可直接展示给客户。")
            color: "#c8cbd0"; font.pixelSize: 13
            wrapMode: Text.WordWrap; lineHeight: 1.3
        }
        Text {
            Layout.fillWidth: true
            visible: dlg._phase === "success"
            text: dlg._filePath
            color: "#8ad4ff"; font.pixelSize: 12
            font.family: "Menlo, Monaco, Courier New, monospace"
            wrapMode: Text.WrapAnywhere; lineHeight: 1.3
        }
        Text {
            Layout.fillWidth: true
            visible: dlg._phase === "success" || dlg._phase === "error"
            text: qsTr("耗时 %1").arg(dlg._fmtDuration(dlg._elapsedSec))
            color: "#9aa0a6"; font.pixelSize: 12
        }

        // ── 失败：错误原因 ────────────────────────────────────────────
        Text {
            Layout.fillWidth: true
            visible: dlg._phase === "error"
            text: dlg._errorText
            color: "#f0a0a0"; font.pixelSize: 12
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
            // 导出中给「取消导出」，其余态给「关闭」
            FlatButton {
                implicitWidth: 96; implicitHeight: 30
                visible: dlg._phase === "running"
                text: qsTr("取消导出")
                onClicked: { CompareExport.cancelExport(); dlg.close() }
            }
            FlatButton {
                implicitWidth: 84; implicitHeight: 30
                visible: dlg._phase !== "running"
                text: qsTr("关闭")
                onClicked: dlg.close()
            }
            FlatButton {
                implicitWidth: 144; implicitHeight: 30
                visible: dlg._phase === "success"
                text: qsTr("打开所在文件夹")
                textColor: "#4fc3f7"
                onClicked: {
                    if (dlg._filePath.length > 0)
                        Fs.revealInFileManager(dlg._filePath)
                    dlg.close()
                }
            }
        }
    }
}
