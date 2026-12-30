// MediaInfoCard.qml — 媒体信息卡片（视频常用流信息，无直方图/像素统计）
//
// 与 ImageInfoCard 同一视觉风格；只展示 ffprobe 可探测到的常用信息：
// 文件基本信息、视频流、音频流。不做像素统计、直方图等图片专用分析。
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "ImageEd.js" as Ed

Rectangle {
    id: panel
    color: "transparent"
    anchors.fill: parent

    property string mediaPath: ""
    property int ver: 0

    readonly property var info: {
        if (!panel.mediaPath || ver < 0) return ({})
        return media.probe(panel.mediaPath)
    }

    function _fmtSize(v) {
        const n = Number(v) || 0
        if (n <= 0) return "—"
        if (n < 1024) return n + " B"
        if (n < 1024 * 1024) return (n / 1024).toFixed(1) + " KB"
        if (n < 1024 * 1024 * 1024) return (n / 1024 / 1024).toFixed(1) + " MB"
        return (n / 1024 / 1024 / 1024).toFixed(2) + " GB"
    }
    function _fmtBitrate(v) {
        const n = Number(v) || 0
        if (n <= 0) return "—"
        if (n >= 1000000) return (n / 1000000).toFixed(2) + " Mbps"
        return (n / 1000).toFixed(0) + " kbps"
    }
    function _fmtDur(v) {
        const n = Number(v) || 0
        if (n <= 0) return "—"
        const m = Math.floor(n / 60)
        const sec = n - m * 60
        return m > 0 ? (m + ":" + sec.toFixed(2).padStart(5, "0")) : (sec.toFixed(2) + " 秒")
    }
    function _fmtCount(v) {
        const n = Number(v) || 0
        return n > 0 ? String(n) : "—"
    }
    function _str(v) {
        const s = v === undefined || v === null ? "" : String(v).trim()
        return s.length > 0 ? s : "—"
    }
    function _upper(v) {
        const s = _str(v)
        return s === "—" ? s : s.toUpperCase()
    }

    component SectionHeader : RowLayout {
        property string text: ""
        spacing: 6
        Text { text: parent.text; color: "#7a8290"; font.pixelSize: 10; font.bold: true }
        Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#22262b" }
    }

    component InfoRow : RowLayout {
        property string label: ""
        property string value: ""
        property color valueColor: "#c8c8d0"
        property int labelWidth: 68
        Layout.preferredHeight: 22; spacing: 8
        Text { text: label; color: "#7a8088"; font.pixelSize: 11; Layout.preferredWidth: labelWidth }
        Text { text: value; font.pixelSize: 12; Layout.fillWidth: true; elide: Text.ElideRight; color: valueColor }
    }

    Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: contentCol.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        ColumnLayout {
            id: contentCol
            width: parent.width
            spacing: 0

            Text {
                Layout.fillWidth: true; Layout.leftMargin: 12; Layout.rightMargin: 12
                Layout.topMargin: 12; Layout.bottomMargin: 2
                text: info.ok ? Ed.baseName(panel.mediaPath) : "—"
                color: "#cccccc"; font.pixelSize: 13; font.family: "Monospace"; elide: Text.ElideMiddle
            }
            Text {
                Layout.fillWidth: true; Layout.leftMargin: 12; Layout.rightMargin: 12; Layout.bottomMargin: 8
                text: info.ok ? panel.mediaPath : (info.error || "—")
                color: "#5a5f66"; font.pixelSize: 10; elide: Text.ElideLeft
            }
            Rectangle { Layout.fillWidth: true; Layout.preferredHeight: 1; color: "#2a2e33"; Layout.bottomMargin: 8 }

            SectionHeader { Layout.leftMargin: 12; Layout.rightMargin: 12; Layout.bottomMargin: 6; text: "文件信息" }
            Repeater {
                model: info.ok ? [
                    { label: "类型", value: info.isVideo ? "视频" : "图片" },
                    { label: "容器格式", value: _str(info.formatLong || info.formatName) },
                    { label: "时长", value: info.isVideo ? _fmtDur(info.duration) : "—" },
                    { label: "总码率", value: _fmtBitrate(info.bitRate) },
                    { label: "文件大小", value: _fmtSize(info.size) },
                    { label: "流数量", value: ((info.videoStreams ? info.videoStreams.length : 0)
                                              + (info.audioStreams ? info.audioStreams.length : 0)) + " 路" }
                ] : []
                InfoRow {
                    Layout.fillWidth: true; Layout.leftMargin: 12; Layout.rightMargin: 12
                    label: modelData.label; value: modelData.value
                }
            }

            Repeater {
                model: info.ok && info.videoStreams ? info.videoStreams : []
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 0
                    SectionHeader {
                        Layout.leftMargin: 12; Layout.rightMargin: 12
                        Layout.topMargin: 14; Layout.bottomMargin: 6
                        text: "视频流 " + (index + 1)
                    }
                    Repeater {
                        model: [
                            { label: "编码", value: _str(modelData.codecLong || modelData.codec) },
                            { label: "配置", value: _upper(modelData.profile) },
                            { label: "分辨率", value: Number(modelData.width) > 0 ? (modelData.width + " × " + modelData.height) : "—" },
                            { label: "帧率", value: Number(modelData.fps) > 0 ? (Number(modelData.fps).toFixed(3).replace(/0+$/, "").replace(/\.$/, "") + " fps") : "—" },
                            { label: "像素格式", value: _upper(modelData.pixFmt) },
                            { label: "色彩空间", value: _upper(modelData.colorSpace) },
                            { label: "色彩范围", value: _upper(modelData.colorRange) },
                            { label: "色彩原色", value: _upper(modelData.colorPrimaries) },
                            { label: "传输函数", value: _upper(modelData.colorTransfer) },
                            { label: "像素宽高比", value: _str(modelData.sampleAspectRatio) },
                            { label: "显示宽高比", value: _str(modelData.displayAspectRatio) },
                            { label: "码率", value: _fmtBitrate(modelData.bitRate) },
                            { label: "帧数", value: _fmtCount(modelData.nbFrames) },
                            { label: "时长", value: _fmtDur(modelData.duration) }
                        ]
                        InfoRow {
                            Layout.fillWidth: true; Layout.leftMargin: 12; Layout.rightMargin: 12
                            label: modelData.label; value: modelData.value
                        }
                    }
                }
            }

            Repeater {
                model: info.ok && info.audioStreams ? info.audioStreams : []
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 0
                    SectionHeader {
                        Layout.leftMargin: 12; Layout.rightMargin: 12
                        Layout.topMargin: 14; Layout.bottomMargin: 6
                        text: "音频流 " + (index + 1)
                    }
                    Repeater {
                        model: [
                            { label: "编码", value: _str(modelData.codecLong || modelData.codec) },
                            { label: "配置", value: _upper(modelData.profile) },
                            { label: "采样率", value: Number(modelData.sampleRate) > 0 ? (modelData.sampleRate + " Hz") : "—" },
                            { label: "声道", value: Number(modelData.channels) > 0
                                    ? (_str(modelData.channelLayout) + " (" + modelData.channels + " ch)") : "—" },
                            { label: "采样格式", value: _upper(modelData.sampleFmt) },
                            { label: "码率", value: _fmtBitrate(modelData.bitRate) },
                            { label: "帧数", value: _fmtCount(modelData.nbFrames) },
                            { label: "时长", value: _fmtDur(modelData.duration) },
                            { label: "语言", value: _str(modelData.language) }
                        ]
                        InfoRow {
                            Layout.fillWidth: true; Layout.leftMargin: 12; Layout.rightMargin: 12
                            label: modelData.label; value: modelData.value
                        }
                    }
                }
            }
            Item { Layout.fillWidth: true; Layout.preferredHeight: 12 }
        }
    }
}
