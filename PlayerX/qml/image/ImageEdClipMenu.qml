// ImageEdClipMenu.qml — 剪辑工作区的片段右键菜单（预览窗与时间线共用）
//
// 提供的操作：
//   · 图层：上移一层 / 下移一层 / 置顶 / 置底（通过交换片段的加入顺序 seq 实现，
//     预览叠放、预览命中、导出三处的叠放顺序都由 seq 决定，天然一致。
//     图层栈按全部片段计算（含主轨道，不要求此刻时间重叠），随时可调，
//     两层时间重叠时才能在画面上看到先后效果；只有 1 个片段时置灰）
//   · 复制一份：与工具栏复制按钮同行为（画中画副本排在原片段右侧，主轨道副本插在右侧）
//   · 复制并叠放：画中画专属，副本与原片段同起点同时长、盖在最上面
//   · 删除：删除所选片段
//
// 用法：实例化一个菜单实例，右键处调用 clipMenu.popupFor(index, item, x, y)。
// 菜单操作都针对「当前选中的片段」执行（弹出时先把该片段设为选中，行为与单击选中一致）。
//
// 注意：菜单项必须用 MenuItem / MenuSeparator（不能用 ItemDelegate / Rectangle）。
// Menu 对非 MenuItem 子项的 visible:false 处理不可靠：右键主轨道时图层四项虽然
// 不可见却仍占位，菜单顶部多出一大块空白（见 2026-12-30 修复）。
import QtQuick
import QtQuick.Controls
import "ImageEd.js" as Ed

Menu {
    id: menu
    objectName: "clipMenu"

    // 剪辑工作区根（ImageEditorView）；required 会与外层的 `editor: editor` 形成绑定循环，故用普通属性
    property var editor: null
    // 本次菜单针对的片段序号
    property int targetIndex: -1
    // 供时间线挂载：菜单动作执行前先清除时间线的拖动/落点状态
    property var timeline: null

    width: 168
    padding: 6
    modal: false; dim: false
    closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
    enter: Transition { NumberAnimation { property: "opacity"; from: 0; to: 1; duration: 110 } }
    exit: Transition { NumberAnimation { property: "opacity"; from: 1; to: 0; duration: 90 } }
    background: Rectangle { color: "#e8202027"; border.color: "#3a3a44"; border.width: 1; radius: 6 }

    // ── 图层顺序能力：交换片段的加入顺序 ──
    // 全部片段（含主轨道）的图层栈（按加入先后排列，后加入的盖在上面）。
    // 不按「播放位置这一刻同时显示的层」计算：图层是片段的属性，任何时候都能调，
    // 两层时间上重叠时才能在画面上看到先后效果（与剪映一致）；
    // 只有 1 个片段时置灰
    readonly property var stack: {
        if (!editor || targetIndex < 0) return []
        const list = []
        for (let i = 0; i < editor.clips.length; ++i) list.push(i)
        list.sort(function(a, b) {
            const d = editor.seqOf(editor.clips[a]) - editor.seqOf(editor.clips[b])
            return d !== 0 ? d : a - b
        })
        return list
    }
    // 上移一层：与它上面一层的片段交换加入顺序（seq），预览里它就盖到那层上面
    // 下移一层：与下面一层交换 seq。置顶 / 置底：与最上层 / 最下层交换 seq。
    // stack 按 seq 升序：index 0 是最下层，最后一项是最上层
    function reorder(mode) {
        if (!editor || !editor.editing) return
        const i = targetIndex
        if (i < 0 || i >= editor.clips.length) return
        const list = stack
        const at = list.indexOf(i)
        if (at < 0) return
        let other = -1
        if (mode === "up") other = at < list.length - 1 ? list[at + 1] : -1
        else if (mode === "down") other = at > 0 ? list[at - 1] : -1
        else if (mode === "top") other = list[list.length - 1]
        else if (mode === "bottom") other = list[0]
        if (other < 0 || other === i) return
        const before = editor._snap()
        const a = editor.clips.slice()
        const sa = typeof a[i].seq === "number" ? a[i].seq : 0
        const sb = typeof a[other].seq === "number" ? a[other].seq : 0
        a[i] = Object.assign({}, a[i], { seq: sb })
        a[other] = Object.assign({}, a[other], { seq: sa })
        editor.clips = a
        editor._commit(before)
        // 两层此刻在画面上有重叠才看得到先后变化
        const ov1 = editor.overlaysAt(editor.playhead)
        const base1 = editor.clipIndexAt(editor.playhead)
        if (ov1.indexOf(i) < 0 && base1 !== i)
            editor.showNotice("已调整图层顺序；两层时间重叠时才能看到先后效果")
    }
    // 各项的可用性：有两个以上片段就能调顺序（不需要时间重叠）
    readonly property bool canLayer: stack.length >= 2
    readonly property int stackAt: stack.indexOf(targetIndex)
    // 目标片段是画中画：复制并叠放只对画中画有意义（副本与原片段同起点叠放）
    readonly property bool isOverlayTarget: {
        if (!editor || targetIndex < 0 || targetIndex >= editor.clips.length) return false
        return editor.isOverlay(editor.clips[targetIndex])
    }

    function popupFor(index, item, x, y) {
        targetIndex = index
        if (timeline) { timeline.moving = null; timeline.dropLane = timeline.dropNone }
        if (editor.selected !== index || editor.selection.length !== 1) {
            editor.clickClip(index, 0)
            editor.focusClip(index)
        }
        popup(item, x, y)
    }

    // ── 菜单项 ──
    // 图层组（所有片段都显示；两个以上片段才可用，否则置灰）
    MenuItem {
        id: miUp
        height: 28
        enabled: menu.canLayer && menu.stackAt >= 0 && menu.stackAt < menu.stack.length - 1
        contentItem: Text { text: "上移一层"; font.pixelSize: 12; color: miUp.enabled ? "#ffffff" : "#6a6a72"; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 4; color: miUp.hovered ? "#2a2a32" : "transparent" }
        onClicked: { menu.reorder("up"); menu.close() }
    }
    MenuItem {
        id: miDown
        height: 28
        enabled: menu.canLayer && menu.stackAt > 0
        contentItem: Text { text: "下移一层"; font.pixelSize: 12; color: miDown.enabled ? "#ffffff" : "#6a6a72"; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 4; color: miDown.hovered ? "#2a2a32" : "transparent" }
        onClicked: { menu.reorder("down"); menu.close() }
    }
    MenuItem {
        id: miTop
        height: 28
        enabled: menu.canLayer && menu.stackAt < menu.stack.length - 1
        contentItem: Text { text: "置顶"; font.pixelSize: 12; color: miTop.enabled ? "#ffffff" : "#6a6a72"; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 4; color: miTop.hovered ? "#2a2a32" : "transparent" }
        onClicked: { menu.reorder("top"); menu.close() }
    }
    MenuItem {
        id: miBottom
        height: 28
        enabled: menu.canLayer && menu.stackAt > 0
        contentItem: Text { text: "置底"; font.pixelSize: 12; color: miBottom.enabled ? "#ffffff" : "#6a6a72"; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 4; color: miBottom.hovered ? "#2a2a32" : "transparent" }
        onClicked: { menu.reorder("bottom"); menu.close() }
    }
    // 分隔线
    MenuSeparator {
        topPadding: 4; bottomPadding: 4
        contentItem: Item { implicitHeight: 1 }
        background: Rectangle { color: "#3a3a44" }
    }
    // 编辑（剪映式：弹窗裁剪 / 旋转 / 翻转，确认后生成独立新片段）
    MenuItem {
        id: miEdit
        height: 28
        enabled: menu.editor !== null && menu.editor.editing
        contentItem: Text { text: "编辑"; font.pixelSize: 12; color: miEdit.enabled ? "#ffffff" : "#6a6a72"; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 4; color: miEdit.hovered ? "#2a2a32" : "transparent" }
        onClicked: { menu.editor.openClipEditor(menu.targetIndex); menu.close() }
    }
    // 复制一份（复制并粘贴到片段右侧）
    MenuItem {
        id: miCopy
        height: 28
        enabled: menu.editor !== null && menu.editor.editing
        contentItem: Text { text: "复制一份"; font.pixelSize: 12; color: miCopy.enabled ? "#ffffff" : "#6a6a72"; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 4; color: miCopy.hovered ? "#2a2a32" : "transparent" }
        onClicked: { menu.editor.duplicateSelected(false); menu.close() }
    }
    // 复制并叠放（画中画：副本与原片段同起点同时长，盖在最上面）
    MenuItem {
        id: miCopyStack
        height: menu.isOverlayTarget ? 28 : 0
        visible: menu.isOverlayTarget
        enabled: menu.editor !== null && menu.editor.editing
        contentItem: Text { text: "复制并叠放"; font.pixelSize: 12; color: miCopyStack.enabled ? "#ffffff" : "#6a6a72"; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 4; color: miCopyStack.hovered ? "#2a2a32" : "transparent" }
        onClicked: { menu.editor.duplicateSelected(true); menu.close() }
    }
    // 删除
    MenuItem {
        id: miDel
        height: 28
        enabled: menu.editor !== null && menu.editor.editing
        contentItem: Text { text: "删除"; font.pixelSize: 12; color: miDel.enabled ? "#ffffff" : "#6a6a72"; verticalAlignment: Text.AlignVCenter }
        background: Rectangle { radius: 4; color: miDel.hovered ? "#2a2a32" : "transparent" }
        onClicked: { menu.editor.removeSelected(); menu.close() }
    }
}
