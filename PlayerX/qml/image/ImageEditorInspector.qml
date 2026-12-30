// ImageEditorInspector.qml — 属性面板（工作区右侧）
//
// 三种内容，按当前选中的东西切换：
//   · 没有选中    → 草稿参数：名称、画面尺寸、帧率、背景颜色、图片默认时长
//   · 选中素材    → 素材信息：加入时间线、打开所在文件夹、移除，以及基本信息
//                   （类型、分辨率、格式、时长、文件大小、修改时间）。
//                   这里不显示文件路径：打开文件所在位置、复制文件路径在素材库的右键菜单里
//   · 选中片段    → 片段设置：时长、缩放与位置、旋转翻转、裁剪、速度、音量、淡入淡出
// 所有修改都可以撤销。
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "ImageEd.js" as Ed

Item {
    id: insp

    readonly property string mode: ed.inspectorMode
    readonly property var c: ed.selected >= 0 && ed.selected < ed.clips.length ? ed.clips[ed.selected] : null
    readonly property string mediaPath: ed.host && ed.host._selectedCount() === 1 ? ed.host._selectedPaths()[0] : ""
    // 所选素材的基本信息，每行是「名称 / 内容」；不包含文件路径
    readonly property var mediaRows: {
        if (mediaPath.length === 0 || !ed.host) return []
        const info = ed.probeCached(mediaPath)
        const name = Ed.baseName(mediaPath)
        const dot = name.lastIndexOf(".")
        const rows = [
            { label: "类型", value: info.isVideo ? "视频" : "图片" },
            { label: "分辨率", value: info.width > 0 && info.height > 0 ? info.width + " × " + info.height : "—" },
            { label: "格式", value: dot >= 0 ? name.substring(dot + 1).toUpperCase() : "—" }
        ]
        if (info.isVideo) rows.push({ label: "时长", value: Ed.durText(info.duration || 0) })
        rows.push({ label: "文件大小", value: ed.host._formatFileSize(Fs.fileSize(mediaPath)) })
        rows.push({ label: "修改时间", value: Fs.fileModified(mediaPath) || "—" })
        return rows
    }
    // 所选片段画面在导出画面上的缩放与位置（位置以导出画面的像素计）
    readonly property var dims: ed._exportDims
    // 当前选中的文字
    readonly property var selectedTextData: ed.selectedText >= 0 && ed.selectedText < ed.texts.length
                                           ? ed.texts[ed.selectedText] : null
    // 文字内容修改结束：把输入过程中产生的变化记成一步撤销
    // 把内容输入框刷新为当前所选文字的内容（输入框没有焦点时才刷新）
    function refreshTextInput() {
        if (!textInput || textInput.activeFocus) return
        textInput.text = selectedTextData !== null ? selectedTextData.text : ""
    }
    Connections {
        target: ed
        // 切换所选的文字，或时间线上的文字发生变化（撤销等）时刷新
        function onSelectedTextChanged() { insp.refreshTextInput() }
        function onTextsChanged() { insp.refreshTextInput() }
    }
    function _finishText() {
        if (!_textBefore) return
        const b = _textBefore
        _textBefore = null
        if (JSON.stringify(b.texts) !== JSON.stringify(ed.texts)) ed._commit(b)
    }
    // 拖动滑杆过程中的修改先不记入撤销历史，松手后合并成一步
    property var _liveBefore: null
    // 修改文字内容前的快照：输入过程中不逐字记入撤销历史，改完后再记一步
    property var _textBefore: null
    onSelectedKeyChanged: _liveBefore = null
    property string selectedKey: ed.selected + "|" + ed.clips.length

    function live(patch) {
        if (ed.selected < 0) return
        if (!_liveBefore) _liveBefore = ed._snap()
        ed._setClip(ed.selected, patch)
        ed._afterChange()
    }
    function liveEnd() {
        if (!_liveBefore) return
        ed._commit(_liveBefore)
        _liveBefore = null
    }
    function resetTransform() {
        ed.patchClip(ed.selected, { scale: 1, scaleX: 1, scaleY: 1, posX: 0, posY: 0, rotation: 0, flipH: false, flipV: false })
    }
    // 取消裁剪：画面恢复完整
    function resetCrop() {
        ed.patchClip(ed.selected, { cropL: 0, cropT: 0, cropR: 0, cropB: 0 })
    }

    // ── 小组件 ──
    component SectionTitle: Text {
        Layout.fillWidth: true
        Layout.topMargin: 16
        Layout.bottomMargin: 6
        color: Ed.cDim
        font.pixelSize: 11
        font.bold: true
    }
    component FieldLabel: Text {
        Layout.preferredWidth: 52
        color: Ed.cDim
        font.pixelSize: 11
        verticalAlignment: Text.AlignVCenter
    }
    // 数值加减
    component Stepper: RowLayout {
        id: st
        property real value: 0
        property real stepSize: 1
        property real minV: -1e9
        property real maxV: 1e9
        property int decimals: 0
        property string suffix: ""
        signal edited(real v)
        spacing: 2
        Rectangle {
            Layout.preferredWidth: 66; Layout.preferredHeight: 24; radius: 4
            color: Ed.cPanel2; border.color: Ed.cLine2
            Text { anchors.centerIn: parent
                text: st.value.toFixed(st.decimals) + st.suffix
                color: Ed.cText; font.pixelSize: 11
                font.family: "Menlo, Monaco, Courier New, monospace" }
        }
        ImageEdButton { icon: "minus"; size: 24
            enabled: st.value - st.stepSize >= st.minV
            onClicked: st.edited(Math.max(st.minV, st.value - st.stepSize)) }
        ImageEdButton { icon: "plus"; size: 24
            enabled: st.value + st.stepSize <= st.maxV
            onClicked: st.edited(Math.min(st.maxV, st.value + st.stepSize)) }
    }
    // 一组可选项中选一个
    component Choices: Flow {
        id: ch
        property var items: []
        property var current: null
        property bool enabledAll: true
        signal picked(var v)
        spacing: 4
        Repeater {
            model: ch.items
            ImageEdButton {
                required property var modelData
                enabled: ch.enabledAll
                text: typeof modelData === "object" ? modelData.t : String(modelData)
                size: 24
                flat: false
                checked: (typeof modelData === "object" ? modelData.v : modelData) === ch.current
                onClicked: ch.picked(typeof modelData === "object" ? modelData.v : modelData)
            }
        }
    }

    Rectangle { anchors.fill: parent; color: Ed.cPanel }
    Rectangle { anchors.left: parent.left; anchors.top: parent.top; width: 1; height: parent.height; color: Ed.cLine }

    // ── 面板标题栏：「属性」「图片信息」两页切换 ──
    Rectangle {
        id: inspHeader
        objectName: "inspHeader"
        anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
        height: 38
        color: Ed.cPanel
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Ed.cLine }
        Row {
            anchors.left: parent.left; anchors.leftMargin: 8
            anchors.verticalCenter: parent.verticalCenter; spacing: 2
            ImageEdButton {
                objectName: "inspTabProps"
                text: "属性"; flat: false; size: 26
                checked: ed.inspectorTab === "props"
                onClicked: ed.inspectorTab = "props"
            }
            ImageEdButton {
                objectName: "inspTabInfo"
                text: "图片信息"; flat: false; size: 26
                checked: ed.inspectorTab === "info"
                onClicked: ed.inspectorTab = "info"
            }
        }
        // 图片信息页：当前是第几张，可切换到上一张 / 下一张
        Row {
            objectName: "inspChannelRow"
            visible: ed.inspectorTab === "info" && ImageBridge.slotCount > 0
            anchors.right: collapseBtn.left; anchors.rightMargin: 2
            anchors.verticalCenter: parent.verticalCenter; spacing: 2
            ImageEdButton {
                objectName: "inspChanPrev"
                icon: "chevronLeft"; tip: "上一张图片"
                onClicked: ed.stepInfoChannel(-1)
            }
            Rectangle {
                width: chanText.implicitWidth + 12; height: 18; radius: 9
                color: Ed.cActive; anchors.verticalCenter: parent.verticalCenter
                Text {
                    id: chanText; anchors.centerIn: parent
                    text: "CH " + (ed.infoSlot + 1) + " / " + ImageBridge.slotCount
                    color: Ed.cText; font.pixelSize: 11
                    font.family: "Menlo, Monaco, Courier New, monospace"
                }
            }
            ImageEdButton {
                objectName: "inspChanNext"
                icon: "chevronRight"; tip: "下一张图片"
                onClicked: ed.stepInfoChannel(1)
            }
        }
        // 收起面板：之后可以用预览区标题栏上的按钮重新展开
        ImageEdButton {
            id: collapseBtn
            objectName: "inspCollapse"
            icon: "collapse"; flat: false
            anchors.right: parent.right; anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            tip: "收起右侧面板"
            onClicked: ed.inspectorHidden = true
        }
    }

    // ── 图片信息页：原来的右侧「图片信息」卡片整体放在这里 ──
    // 显示空间视图里的当前通道，或时间线预览里播放位置处的图片
    Item {
        id: infoHost
        objectName: "inspInfoHost"
        anchors.top: inspHeader.bottom; anchors.bottom: parent.bottom
        anchors.left: parent.left; anchors.right: parent.right
        visible: ed.inspectorTab === "info"
        ImageInfoCard {
            objectName: "inspInfoCard"
            embedded: true
            slot: ed.infoSlot
            visible: ImageBridge.slotCount > 0
        }
        Text {
            visible: ImageBridge.slotCount === 0
            anchors.centerIn: parent
            width: Math.min(parent.width - 40, 300)
            text: "时间线上还没有图片\n把图片加入时间线后，这里显示它的文件信息、色彩信息和像素统计"
            color: Ed.cDim; font.pixelSize: 12
            horizontalAlignment: Text.AlignHCenter; wrapMode: Text.Wrap
        }
    }

    // 素材信息
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 12
        anchors.topMargin: 50
        spacing: 8
        visible: ed.inspectorTab === "props" && insp.mode === "media"
        Text { text: "素材"; color: Ed.cText; font.pixelSize: 13; font.bold: true }
        Text { Layout.fillWidth: true; text: Ed.baseName(insp.mediaPath)
            color: Ed.cDim; font.pixelSize: 11; elide: Text.ElideMiddle }
        Flow {
            Layout.fillWidth: true; spacing: 6
            ImageEdButton { icon: "plus"; text: "加入时间线"; accent: true
                onClicked: ed.addFromLibrary([insp.mediaPath]) }
            ImageEdButton { icon: "reveal"; text: "所在文件夹"; flat: false
                onClicked: Fs.revealInFileManager(insp.mediaPath) }
            ImageEdButton { icon: "trash"; text: "移除"; flat: false
                onClicked: if (ed.host) ed.host._removeFromLibrary(insp.mediaPath) }
        }
        // 基本信息。文件路径不在这里显示：打开文件所在位置、复制文件路径
        // 在素材库的右键菜单里
        SectionTitle { text: "基本信息" }
        Repeater {
            objectName: "inspMediaRows"
            model: insp.mediaRows
            RowLayout {
                Layout.fillWidth: true; spacing: 8
                Text { Layout.preferredWidth: 52; text: modelData.label
                    color: Ed.cDim; font.pixelSize: 11; verticalAlignment: Text.AlignVCenter }
                Text { objectName: "inspMediaValue"; Layout.fillWidth: true; text: modelData.value
                    color: Ed.cText; font.pixelSize: 12; elide: Text.ElideRight }
            }
        }
        // 占住下面的剩余空间：没有它，上面的标题、按钮和信息行会被均匀拉开
        Item { Layout.fillWidth: true; Layout.fillHeight: true }
    }

    // 草稿参数 / 片段设置
    Flickable {
        anchors.fill: parent
        anchors.margins: 12
        anchors.rightMargin: 4
        anchors.topMargin: 50
        contentHeight: col.implicitHeight + 16
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        visible: ed.inspectorTab === "props" && insp.mode !== "media"
        ColumnLayout {
            id: col
            width: Math.max(0, parent.width - 4)
            spacing: 4

            // ══ 草稿参数 ══
            ColumnLayout {
                Layout.fillWidth: true
                visible: insp.mode === "draft"
                spacing: 4
                Text { text: "草稿参数"; color: Ed.cText; font.pixelSize: 13; font.bold: true }
                RowLayout {
                    Layout.fillWidth: true; Layout.topMargin: 8; spacing: 8
                    FieldLabel { text: "名称" }
                    Rectangle {
                        Layout.fillWidth: true; Layout.preferredHeight: 26; radius: 4
                        color: Ed.cPanel2; border.color: nameInput.activeFocus ? Ed.cDim2 : Ed.cLine2
                        TextInput {
                            id: nameInput
                            anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                            text: ed.draftName
                            color: Ed.cText; font.pixelSize: 12
                            clip: true; selectByMouse: true
                            selectionColor: "#66ffffff"
                            onEditingFinished: ed.draftName = text.trim().length > 0 ? text.trim() : ed.draftName
                            onAccepted: ed.draftName = text.trim().length > 0 ? text.trim() : ed.draftName
                        }
                    }
                }
                Text { Layout.fillWidth: true; Layout.topMargin: 6
                    text: ed.host ? "素材 " + ed.host.pendingFiles.length + " 项 · 片段 " + ed.clips.length + " 个 · 成片 " + Ed.durText(ed.totalDuration()) : ""
                    color: Ed.cDim2; font.pixelSize: 11 }

                SectionTitle { text: "画面尺寸" }
                Choices {
                    Layout.fillWidth: true
                    items: ["跟随素材", "1920×1080", "1440×1080", "1920×818", "1920×960", "1920×1038",
                            "1080×1920", "1080×1440", "1080×2340", "1080×1080", "1080×2160", "1280×720", "720×720"]
                    current: ed.exportSize === "auto" ? "跟随素材" : ed.exportSize.replace("x", "×")
                    onPicked: (v) => ed.exportSize = v === "跟随素材" ? "auto" : v.replace("×", "x")
                }
                Text { Layout.fillWidth: true
                    text: "导出为 " + insp.dims.w + " × " + insp.dims.h
                          + (ed.exportSize === "auto" ? "（跟随第一个视频片段；没有视频时为 1280 × 720）" : "")
                    color: Ed.cDim2; font.pixelSize: 10; wrapMode: Text.Wrap }

                SectionTitle { text: "帧率" }
                Choices {
                    Layout.fillWidth: true
                    items: [24, 30, 60]
                    current: ed.fps
                    onPicked: (v) => ed.fps = v
                }

                SectionTitle { text: "背景颜色" }
                Choices {
                    Layout.fillWidth: true
                    items: [{ t: "黑色", v: "black" }, { t: "白色", v: "white" }]
                    current: ed.exportBg
                    onPicked: (v) => ed.exportBg = v
                }
                Text { Layout.fillWidth: true; text: "画面比例与导出尺寸不一致时，空出的部分填成这个颜色"
                    color: Ed.cDim2; font.pixelSize: 10; wrapMode: Text.Wrap }

                SectionTitle { text: "图片默认时长" }
                RowLayout {
                    Layout.fillWidth: true; spacing: 6
                    Choices {
                        Layout.fillWidth: true
                        items: [2, 3, 5, 8]
                        current: [2, 3, 5, 8].indexOf(ed.imageDuration) >= 0 ? ed.imageDuration : null
                        onPicked: (v) => ed.imageDuration = v
                    }
                    Stepper {
                        value: ed.imageDuration; stepSize: 0.5; minV: 0.2; maxV: 60; decimals: 1; suffix: " 秒"
                        onEdited: (v) => ed.imageDuration = v
                    }
                }
                Text { Layout.fillWidth: true; text: "新加入时间线的图片显示这么长时间，加入后可以单独调整"
                    color: Ed.cDim2; font.pixelSize: 10; wrapMode: Text.Wrap }

                SectionTitle { text: "时间线" }
                Flow {
                    Layout.fillWidth: true; spacing: 6
                    ImageEdButton { icon: "trash"; text: "清空时间线"; flat: false
                        enabled: ed.editing && ed.clips.length > 0
                        onClicked: ed.clearTimeline() }
                    ImageEdButton { icon: "fit"; text: "适应宽度"; flat: false
                        enabled: ed.clips.length > 0
                        onClicked: ed.timelinePanel.fitWidth() }
                }
                Text { Layout.fillWidth: true; Layout.topMargin: 8
                    text: "空格 播放 / 暂停    ← → 逐帧    Shift + ← → 前后 1 秒\n↑ ↓ 上一个 / 下一个片段    Ctrl + B 分割\nDelete 删除    Ctrl + C / V 复制粘贴    Ctrl + Z 撤销\n把素材拖到时间线：拖到主轨道一行按位置插入，拖到主轨道上方或下方可放到画中画轨道（位置上已有片段时自动放到新的一层）\n按住时间线上的片段上下拖动可换轨道。画中画片段都显示在主轨道画面上面，按加入时间线的先后叠放，后加入的在上面\n右键点预览画面或时间线片段：图层上移 / 下移 / 置顶 / 置底，复制一份 / 复制并叠放、删除\n点击时间线下方空白处移动播放位置，按住拖动可框选片段\n在预览画面上拖动图片或文字可调整位置，滚轮缩放\n左侧「文本」里可以给成片加文字"
                    color: Ed.cDim2; font.pixelSize: 10; wrapMode: Text.Wrap
                    lineHeight: 1.5
                }
            }

            // ══ 片段设置 ══
            ColumnLayout {
                Layout.fillWidth: true
                visible: insp.mode === "clip"
                spacing: 4
                Text { text: ed.selection.length > 1 ? "已选 " + ed.selection.length + " 个片段" : "片段"
                    color: Ed.cText; font.pixelSize: 13; font.bold: true }
                Text { Layout.fillWidth: true; visible: insp.c !== null
                    text: insp.c ? insp.c.name : ""
                    color: Ed.cDim; font.pixelSize: 11; elide: Text.ElideMiddle }
                Text { Layout.fillWidth: true; visible: insp.c !== null
                    text: insp.c ? (insp.c.isVideo ? "视频" : "图片") + " · " + insp.c.width + " × " + insp.c.height
                                 + (insp.c.isVideo && insp.c.hasAudio ? " · 有声音" : "") : ""
                    color: Ed.cDim2; font.pixelSize: 10 }
                // 图片片段：可以直接查看它的详细信息（文件信息、色彩、像素统计）
                ImageEdButton {
                    visible: insp.c !== null && !insp.c.isVideo
                    Layout.topMargin: 6
                    icon: "info"; text: "查看图片信息"; flat: false; size: 26
                    onClicked: ed.showImageInfo()
                }

                // 多选时只有整体操作（分割）；复制、删除统一走片段右键菜单
                Flow {
                    Layout.fillWidth: true; Layout.topMargin: 10; spacing: 6
                    visible: ed.selection.length > 1
                    ImageEdButton { icon: "split"; text: "分割"; flat: false; onClicked: ed.splitAtPlayhead() }
                }

                // ── 时长 ──
                SectionTitle { text: "时长"; visible: insp.c !== null }
                ColumnLayout {
                    Layout.fillWidth: true
                    visible: insp.c !== null && !insp.c.isVideo
                    spacing: 2
                    ImageEdSlider {
                        Layout.fillWidth: true
                        from: 0.2; to: 30
                        // 1 秒以内按线性，之后按对数，短时长更好调
                        readonly property real lo: Math.log(0.2)
                        readonly property real hi: Math.log(30)
                        value: insp.c ? (Math.log(Ed.clamp(insp.c.tout, 0.2, 30)) - lo) / (hi - lo) : 0
                        onChanged: insp.live({ tout: Ed.clamp(Math.exp(lo + value * (hi - lo)), 0.2, 600) })
                        onCommitted: insp.liveEnd()
                    }
                    RowLayout {
                        Layout.fillWidth: true; spacing: 6
                        Text { text: "显示"; color: Ed.cDim; font.pixelSize: 11 }
                        Stepper {
                            value: insp.c ? insp.c.tout : 0; stepSize: 0.5; minV: 0.2; maxV: 600; decimals: 1; suffix: " 秒"
                            onEdited: (v) => ed.patchClip(ed.selected, { tout: v })
                        }
                    }
                }
                Text { Layout.fillWidth: true
                    visible: insp.c !== null && insp.c.isVideo
                    text: insp.c ? "成片 " + Ed.durText(ed.displayDur(insp.c)) + "\n使用源视频 " + insp.c.tin.toFixed(1) + " ~ " + insp.c.tout.toFixed(1) + " 秒（拖时间线上片段两端可调整）" : ""
                    color: Ed.cDim; font.pixelSize: 11; wrapMode: Text.Wrap; lineHeight: 1.4 }

                // ── 画面 ──
                SectionTitle { text: "画面"; visible: insp.c !== null }
                RowLayout {
                    Layout.fillWidth: true; visible: insp.c !== null; spacing: 8
                    FieldLabel { text: "缩放" }
                    ImageEdSlider {
                        Layout.fillWidth: true
                        from: 0; to: 1
                        readonly property real lo: Math.log(0.1)
                        readonly property real hi: Math.log(8)
                        value: insp.c ? (Math.log(insp.c.scale) - lo) / (hi - lo) : 0
                        onChanged: {
                    const ns = Ed.clamp(Math.exp(lo + value * (hi - lo)), 0.1, 8)
                    const c = insp.c
                    const rx = c ? ed.scaleXOf(c) / (c.scale || 1) : 1
                    const ry = c ? ed.scaleYOf(c) / (c.scale || 1) : 1
                    insp.live({ scale: ns, scaleX: Ed.clamp(ns * rx, 0.1, 8), scaleY: Ed.clamp(ns * ry, 0.1, 8) })
                }
                        onCommitted: insp.liveEnd()
                    }
                    Stepper {
                        value: insp.c ? insp.c.scale * 100 : 100; stepSize: 5; minV: 10; maxV: 800; suffix: "%"
                        onEdited: (v) => {
                    const ns = v / 100, c = insp.c
                    const rx = c ? ed.scaleXOf(c) / (c.scale || 1) : 1
                    const ry = c ? ed.scaleYOf(c) / (c.scale || 1) : 1
                    ed.patchClip(ed.selected, { scale: ns, scaleX: Ed.clamp(ns * rx, 0.1, 8), scaleY: Ed.clamp(ns * ry, 0.1, 8) })
                }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true; visible: insp.c !== null; spacing: 8
                    FieldLabel { text: "位置" }
                    Text { text: "X"; color: Ed.cDim2; font.pixelSize: 10 }
                    Stepper {
                        value: insp.c ? Math.round(insp.c.posX * insp.dims.w) : 0; stepSize: 10; suffix: ""
                        onEdited: (v) => ed.patchClip(ed.selected, { posX: Ed.clamp(v / insp.dims.w, -2, 2) })
                    }
                    Text { text: "Y"; color: Ed.cDim2; font.pixelSize: 10 }
                    Stepper {
                        value: insp.c ? Math.round(insp.c.posY * insp.dims.h) : 0; stepSize: 10
                        onEdited: (v) => ed.patchClip(ed.selected, { posY: Ed.clamp(v / insp.dims.h, -2, 2) })
                    }
                }
                // 按钮宽度按外层列的固定宽度计算。不能依赖网格自身的宽度：
                // 网格的宽度又由按钮宽度决定，互相依赖会形成布局循环，界面会卡住
                Grid {
                    Layout.fillWidth: true; visible: insp.c !== null
                    columns: 2; columnSpacing: 4; rowSpacing: 4
                    ImageEdButton { icon: "rotateCc"; text: "向左转"; flat: false; size: 26; width: (col.width - 4) / 2
                        onClicked: ed.patchSelected({ rotation: ((insp.c.rotation + 270) % 360) }) }
                    ImageEdButton { icon: "rotate"; text: "向右转"; flat: false; size: 26; width: (col.width - 4) / 2
                        onClicked: ed.patchSelected({ rotation: ((insp.c.rotation + 90) % 360) }) }
                    ImageEdButton { icon: "flipH"; text: "水平翻转"; flat: false; size: 26; width: (col.width - 4) / 2
                        checked: insp.c && insp.c.flipH === true
                        onClicked: ed.patchSelected({ flipH: !(insp.c.flipH === true) }) }
                    ImageEdButton { icon: "flipV"; text: "垂直翻转"; flat: false; size: 26; width: (col.width - 4) / 2
                        checked: insp.c && insp.c.flipV === true
                        onClicked: ed.patchSelected({ flipV: !(insp.c.flipV === true) }) }
                }
                // 裁剪：拖预览画面边上的手柄裁掉边缘；这里显示状态，并提供取消入口
                ImageEdButton {
                    objectName: "inspResetCrop"
                    Layout.fillWidth: true; Layout.topMargin: 2
                    visible: insp.c !== null && Ed.isCropped(insp.c)
                    icon: "crop"; text: "已裁剪 · 取消裁剪"; flat: false
                    onClicked: insp.resetCrop()
                }
                Text {
                    Layout.fillWidth: true; visible: insp.c !== null
                    text: "拖动预览画面边上的手柄，可以裁掉画面的边缘"
                    color: Ed.cDim; font.pixelSize: 11; wrapMode: Text.Wrap
                }
                ImageEdButton {
                    Layout.fillWidth: true; Layout.topMargin: 2; visible: insp.c !== null
                    icon: "reset"; text: "缩放、位置、旋转恢复默认"; flat: false
                    onClicked: insp.resetTransform()
                }

                // ── 速度（视频）──
                SectionTitle { text: "速度"; visible: insp.c !== null && insp.c.isVideo }
                Choices {
                    Layout.fillWidth: true
                    visible: insp.c !== null && insp.c.isVideo
                    items: [{ t: "0.5 倍", v: 0.5 }, { t: "1 倍", v: 1 }, { t: "1.5 倍", v: 1.5 }, { t: "2 倍", v: 2 }, { t: "4 倍", v: 4 }]
                    current: insp.c ? insp.c.speed : 1
                    onPicked: (v) => ed.patchSelected({ speed: v })
                }

                // ── 音量（有声音的视频）──
                SectionTitle { text: "声音"; visible: insp.c !== null && insp.c.isVideo && insp.c.hasAudio }
                RowLayout {
                    Layout.fillWidth: true; spacing: 8
                    visible: insp.c !== null && insp.c.isVideo && insp.c.hasAudio
                    ImageEdButton { icon: insp.c && insp.c.volume === 0 ? "mute" : "volume"; flat: false
                        tip: insp.c && insp.c.volume === 0 ? "取消静音" : "静音"
                        onClicked: ed.patchSelected({ volume: (insp.c && insp.c.volume === 0) ? 1 : 0 }) }
                    ImageEdSlider {
                        Layout.fillWidth: true
                        from: 0; to: 1.5
                        value: insp.c ? insp.c.volume : 1
                        onChanged: insp.live({ volume: Ed.clamp(value, 0, 1.5) })
                        onCommitted: insp.liveEnd()
                    }
                    Text { text: insp.c ? Math.round(insp.c.volume * 100) + "%" : ""
                        color: Ed.cDim; font.pixelSize: 11; Layout.preferredWidth: 38; horizontalAlignment: Text.AlignRight }
                }

                // ── 淡入淡出 ──
                SectionTitle { text: "淡入淡出"; visible: insp.c !== null }
                RowLayout {
                    Layout.fillWidth: true; visible: insp.c !== null; spacing: 8
                    FieldLabel { text: "淡入" }
                    Choices {
                        Layout.fillWidth: true
                        items: [{ t: "无", v: 0 }, { t: "0.3 秒", v: 0.3 }, { t: "0.5 秒", v: 0.5 }, { t: "1 秒", v: 1 }]
                        current: insp.c ? insp.c.fadeIn : 0
                        onPicked: (v) => ed.patchSelected({ fadeIn: v })
                    }
                }
                RowLayout {
                    Layout.fillWidth: true; visible: insp.c !== null; spacing: 8
                    FieldLabel { text: "淡出" }
                    Choices {
                        Layout.fillWidth: true
                        items: [{ t: "无", v: 0 }, { t: "0.3 秒", v: 0.3 }, { t: "0.5 秒", v: 0.5 }, { t: "1 秒", v: 1 }]
                        current: insp.c ? insp.c.fadeOut : 0
                        onPicked: (v) => ed.patchSelected({ fadeOut: v })
                    }
                }
                Text { Layout.fillWidth: true; text: "画面与声音同时淡入淡出"
                    color: Ed.cDim2; font.pixelSize: 10 }

                Item { Layout.fillWidth: true; Layout.preferredHeight: 16 }
            }

                // ══ 文字设置 ══
                ColumnLayout {
                    Layout.fillWidth: true
                    visible: insp.mode === "text"
                    spacing: 4
                    readonly property var t: ed.selectedText >= 0 && ed.selectedText < ed.texts.length
                                            ? ed.texts[ed.selectedText] : null
                    Text { text: "文字"; color: Ed.cText; font.pixelSize: 13; font.bold: true }
                    Text { Layout.fillWidth: true
                        text: "拖动预览里的文字外框可以移动位置；拖时间线上文字片段的两端可以调整时间"
                        color: Ed.cDim2; font.pixelSize: 10; wrapMode: Text.Wrap }
                    // 内容
                    RowLayout {
                        Layout.fillWidth: true; Layout.topMargin: 8; spacing: 8
                        FieldLabel { text: "内容" }
                        Rectangle {
                            Layout.fillWidth: true; Layout.preferredHeight: 26; radius: 4
                            color: Ed.cPanel2; border.color: textInput.activeFocus ? Ed.cDim2 : Ed.cLine2
                            TextInput {
                                id: textInput
                                anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                // 不用绑定取内容：输入过程中内容会反过来更新数据，绑定会形成循环。
                                // 创建时、切换到别的文字、以及未聚焦时数据变化（撤销等）才整体刷新
                                Component.onCompleted: insp.refreshTextInput()
                                color: Ed.cText; font.pixelSize: 12
                                clip: true; selectByMouse: true
                                selectionColor: "#66ffffff"
                                onActiveFocusChanged: {
                                    if (activeFocus) insp._textBefore = ed._snap()
                                    else insp._finishText()
                                }
                                onTextChanged: {
                                    // 输入过程中实时更新预览
                                    if (activeFocus && ed.selectedText >= 0) ed._setText(ed.selectedText, { text: text })
                                }
                                onAccepted: { insp._finishText(); textInput.focus = false }
                            }
                        }
                    }
                    SectionTitle { text: "样式" }
                    RowLayout {
                        Layout.fillWidth: true; spacing: 8
                        FieldLabel { text: "字号" }
                        Stepper {
                            value: insp.selectedTextData ? insp.selectedTextData.size : 0; stepSize: 4; minV: 12; maxV: 400; suffix: " 像素"
                            onEdited: (v) => ed.patchText(ed.selectedText, { size: v })
                        }
                        ImageEdButton { icon: "text"; text: "粗体"; flat: false; size: 26
                            checked: insp.selectedTextData ? insp.selectedTextData.bold === true : false
                            onClicked: ed.patchText(ed.selectedText, { bold: !(insp.selectedTextData.bold === true) }) }
                    }
                    Text { text: "颜色"; color: Ed.cDim; font.pixelSize: 11 }
                    Choices {
                        Layout.fillWidth: true
                        items: [{ t: "白色", v: "#ffffff" }, { t: "黑色", v: "#111114" }, { t: "黄色", v: "#f2d24b" }]
                        current: insp.selectedTextData ? insp.selectedTextData.color : "#ffffff"
                        onPicked: (v) => ed.patchText(ed.selectedText, { color: v })
                    }
                    Text { text: "描边"; color: Ed.cDim; font.pixelSize: 11 }
                    Choices {
                        Layout.fillWidth: true
                        items: [{ t: "无", v: "" }, { t: "黑色", v: "#111114" }, { t: "白色", v: "#ffffff" }]
                        current: insp.selectedTextData ? insp.selectedTextData.outline : ""
                        onPicked: (v) => ed.patchText(ed.selectedText, { outline: v })
                    }
                    RowLayout {
                        Layout.fillWidth: true; spacing: 8
                        FieldLabel { text: "位置" }
                        Text { text: "X"; color: Ed.cDim2; font.pixelSize: 10 }
                        Stepper {
                            value: insp.selectedTextData ? Math.round(insp.selectedTextData.x * insp.dims.w) : 0; stepSize: 10
                            onEdited: (v) => ed.patchText(ed.selectedText, { x: Ed.clamp(v / insp.dims.w, -2, 2) })
                        }
                        Text { text: "Y"; color: Ed.cDim2; font.pixelSize: 10 }
                        Stepper {
                            value: insp.selectedTextData ? Math.round(insp.selectedTextData.y * insp.dims.h) : 0; stepSize: 10
                            onEdited: (v) => ed.patchText(ed.selectedText, { y: Ed.clamp(v / insp.dims.h, -2, 2) })
                        }
                    }
                    ImageEdButton {
                        Layout.fillWidth: true; icon: "reset"; text: "回到画面中间"; flat: false
                        onClicked: ed.patchText(ed.selectedText, { x: 0, y: 0 })
                    }
                    SectionTitle { text: "时间" }
                    RowLayout {
                        Layout.fillWidth: true; spacing: 8
                        FieldLabel { text: "开始" }
                        Stepper {
                            value: insp.selectedTextData ? insp.selectedTextData.start : 0; stepSize: 0.5; minV: 0
                            maxV: Math.max(0, ed.totalDuration() - 0.2); decimals: 1; suffix: " 秒"
                            onEdited: (v) => ed.patchText(ed.selectedText, { start: v })
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true; spacing: 8
                        FieldLabel { text: "时长" }
                        Stepper {
                            value: insp.selectedTextData ? insp.selectedTextData.dur : 0; stepSize: 0.5; minV: 0.2
                            maxV: Math.max(0.2, ed.totalDuration() - (insp.selectedTextData ? insp.selectedTextData.start : 0))
                            decimals: 1; suffix: " 秒"
                            onEdited: (v) => ed.patchText(ed.selectedText, { dur: v })
                        }
                    }
                    Flow {
                        Layout.fillWidth: true; Layout.topMargin: 10; spacing: 6
                        ImageEdButton { icon: "copy"; text: "复制一份"; flat: false; onClicked: ed.duplicateText(ed.selectedText) }
                        ImageEdButton { icon: "trash"; text: "删除"; flat: false; onClicked: ed.removeText(ed.selectedText) }
                    }
                }

        }
    }
}
