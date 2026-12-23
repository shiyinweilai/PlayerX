// PlayCompareSettingsPanel.qml — 右侧栏底部的两个独立设置模块
//
// 设计：把原来「更多」按钮 + 两级菜单 / 独立弹窗面板的配置整合进右侧栏，
// 常驻可见、随右栏一起滚动，不再有弹窗层级与遮挡问题。
// 拆为两个互不混淆的模块（各一个独立卡片 + 标题）：
//   · 画面靠拢   —— 播放时的布局微调（三档 pill）
//   · 导出对比视频 —— 导出方式、滑动单程耗时、导出按钮
// 风格对齐右栏：分组标题、1px 分隔线、pill 选中态。
// 【统一水平网格】右栏所有区块左右统一 12px 内边距（tips 卡片 / 通道 pill /
// 视频信息 / 空态速查 / 本面板两张卡片内容）；本面板每张卡片的蓝色色条贴卡片
// 左边缘上下贯通（anchors.margins:1），与顶部 tips 卡片的黄色色条同一手法、
// 落在同一条竖线上。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import PlayerX 1.0
import "../common"

Item {
    id: root
    implicitHeight: col.implicitHeight + 16

    // 由 Main.qml 注入
    property var mainRoot: null

    readonly property bool slideAvailable: mainRoot && mainRoot.compareSliderActive
                                           && Engine.fileCount === 2

    // 配置状态由面板自身持有（原先在 TopBar / 弹出菜单上）
    property real slideExportSpeed: 5.0
    property string exportMode: "hq"   // hq | lossless | slide

    // 模块卡片内的小标题
    component SubLabel: Text {
        color: "#8a8f96"; font.pixelSize: 11
    }
    // 模块卡片标题行（粗体 + 下方 1px 分隔线）
    component CardTitle: Column {
        property string titleText: ""
        width: parent.width
        spacing: 8
        Text {
            text: parent.titleText
            color: "#ffffff"; font.pixelSize: 14; font.bold: true
        }
        Rectangle { width: parent.width; height: 1; color: "#44ffffff" }
    }

    Column {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: 12
        anchors.rightMargin: 12
        anchors.topMargin: 10
        spacing: 16

        // 与上方「视频信息」区明确断开
        Rectangle { width: parent.width; height: 1; color: "#3a3a44" }

        // ══ 模块一：画面靠拢 ══════════════════════════════════════════
        Rectangle {
            width: parent.width
            height: gatherCol.implicitHeight + 16
            radius: 8
            color: "#222228"
            border.color: "#3d3d48"; border.width: 1
            // 左侧色条：与顶部 tips 卡片的黄色色条完全同一手法——贴卡片左边缘、
            // 上下贯通（margins:1），两条色条在右栏里落在同一条竖线上。
            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.margins: 1
                width: 3
                radius: 2
                color: "#5b8fd6"
            }
            Column {
                id: gatherCol
                anchors.left: parent.left; anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: 12; anchors.rightMargin: 12
                anchors.topMargin: 10
                spacing: 8
                CardTitle { titleText: "画面靠拢" }
                SubLabel { text: "各路画面向网格中心靠拢的强度" }
                RowLayout {
                    width: parent.width
                    spacing: 6
                    Repeater {
                        model: [
                            { label: "关闭", val: 0.0 },
                            { label: "适度 0.5", val: 0.5 },
                            { label: "贴紧 1.0", val: 1.0 }
                        ]
                        delegate: FlatButton {
                            required property var modelData
                            readonly property bool isCurrent:
                                Math.abs(root.mainRoot.gatherStrength - modelData.val) < 1e-3
                                || (modelData.val === 0.0 && root.mainRoot.gatherStrength <= 0)
                            Layout.fillWidth: true
                            implicitHeight: 28
                            text: (isCurrent ? "✓ " : "") + modelData.label
                            textColor: isCurrent ? "#8fc4f7" : "transparent"
                            onClicked: root.mainRoot.gatherStrength = modelData.val
                        }
                    }
                }
            }
        }

        // ══ 模块二：导出对比视频 ══════════════════════════════════════
        Rectangle {
            width: parent.width
            height: exportCol.implicitHeight + 16
            radius: 8
            color: "#222228"
            border.color: "#3d3d48"; border.width: 1
            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.margins: 1
                width: 3
                radius: 2
                color: "#5b8fd6"
            }
            Column {
                id: exportCol
                anchors.left: parent.left; anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: 12; anchors.rightMargin: 12
                anchors.topMargin: 10
                spacing: 8
                CardTitle { titleText: "导出对比视频" }
                SubLabel { text: "导出方式" }
                Column {
                    width: parent.width
                    spacing: 2
                    Repeater {
                        model: [
                            { label: "高保真 mp4",       mode: "hq",       badge: "（推荐）", tip: "不改原始像素、显式色彩标记，兼容性好" },
                            { label: "完整还原（无损）", mode: "lossless", tip: "逐像素与原始视频一致，标准 H.264 码流（文件较大）" },
                            { label: "滑动导出",         mode: "slide",    tip: "分割线从左到右再回来，来回往复（仅 2 路滑动对比）" }
                        ]
                        delegate: Rectangle {
                            required property var modelData
                            readonly property bool usable: modelData.mode !== "slide" || root.slideAvailable
                            readonly property bool isCurrent: root.exportMode === modelData.mode
                            width: parent.width; height: 30; radius: 4
                            visible: usable
                            color: modeHover.hovered ? "#0a64f0" : "transparent"
                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: 8; anchors.rightMargin: 8; spacing: 8
                                Text { width: 16; anchors.verticalCenter: parent.verticalCenter
                                    text: isCurrent ? "✓" : ""; color: "#8fc4f7"; font.pixelSize: 13
                                    verticalAlignment: Text.AlignVCenter }
                                Text { anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.label; color: "#e8e8ec"; font.pixelSize: 13
                                    verticalAlignment: Text.AlignVCenter }
                                Text { anchors.verticalCenter: parent.verticalCenter
                                    visible: !!modelData.badge
                                    text: modelData.badge || ""; color: "#8a8f96"; font.pixelSize: 11
                                    verticalAlignment: Text.AlignVCenter }
                            }
                            HoverHandler { id: modeHover; cursorShape: Qt.PointingHandCursor }
                            TapHandler { onTapped: root.exportMode = modelData.mode }
                            ToolTip.visible: modeHover.hovered
                            ToolTip.delay: 400
                            ToolTip.text: modelData.tip
                        }
                    }
                }

                // 滑动单程耗时（仅滑动方式 + 2 路滑动对比时显示）
                Column {
                    width: parent.width
                    spacing: 6
                    visible: root.slideAvailable && root.exportMode === "slide"
                    Rectangle { width: parent.width; height: 1; color: "#2a2a32" }
                    SubLabel { text: "滑动单程耗时（默认 5 秒）" }
                    RowLayout {
                        width: parent.width
                        spacing: 4
                        Repeater {
                            model: [
                                { label: "5 秒", val: 5.0 },
                                { label: "8 秒", val: 8.0 },
                                { label: "4 秒", val: 4.0 },
                                { label: "2 秒", val: 2.0 },
                                { label: "1 秒", val: 1.0 }
                            ]
                            delegate: FlatButton {
                                required property var modelData
                                readonly property bool isCurrent:
                                    Math.abs(root.slideExportSpeed - modelData.val) < 1e-3
                                Layout.fillWidth: true
                                implicitHeight: 28
                                text: (isCurrent ? "✓ " : "") + modelData.label
                                textColor: isCurrent ? "#8fc4f7" : "transparent"
                                onClicked: root.slideExportSpeed = modelData.val
                            }
                        }
                    }
                }

                // 导出按钮
                RowLayout {
                    width: parent.width
                    spacing: 8
                    Text {
                        Layout.fillWidth: true
                        text: CompareExport.ffmpegAvailable()
                              ? qsTr("生成一次完整播放的对比视频")
                              : qsTr("未找到内置 ffmpeg")
                        color: "#7a7f86"; font.pixelSize: 10
                        wrapMode: Text.WordWrap
                    }
                    // 蓝色实心按钮：明确「可点击的按钮」，避免只留蓝色文字被读成汉字
                    FlatButton {
                        implicitWidth: 84; implicitHeight: 30
                        enabled: CompareExport.ffmpegAvailable() && !CompareExport.exporting
                                 && Engine.fileCount > 0
                        text: qsTr("导出")
                        font.pixelSize: 13
                        textColor: "#ffffff"
                        bgNormal: "#2a5fc0"
                        bgHover:  "#3d7adf"
                        bgDown:   "#5090f0"
                        borderNormal: "#3d7adf"
                        borderHover:  "#5090f0"
                        borderDown:   "#6aa4ff"
                        onClicked: root.doExport()
                    }
                }
            }
        }
    }

    function currentGrid() {
        var paths = []
        for (var i = 0; i < Engine.fileCount; ++i) {
            var p = Engine.filePathAt(i)
            if (p && p.length > 0) paths.push(p)
        }
        var cols = 1, rows = 1
        var n = paths.length
        switch (Engine.layoutMode) {
        case 1: cols = n; break                 // SideBySide 1×N
        case 2: cols = 2; break                 // 2x2
        case 3: cols = 3; break                 // 2x3
        case 4: cols = 3; break                 // 3x3
        default: cols = 1; break                // Single
        }
        rows = Math.max(1, Math.ceil(n / cols))
        return { paths: paths, rows: rows, cols: cols }
    }

    function doExport() {
        if (CompareExport.exporting) return
        if (!CompareExport.ffmpegAvailable()) return
        var g = root.currentGrid()
        var m = root.exportMode
        if (m === "slide" && !root.slideAvailable) m = "hq"
        CompareExport.startExport(g.paths, g.rows, g.cols, Engine.duration,
                                  m === "lossless", m === "slide", root.slideExportSpeed)
    }
}
