// EditorTextLayer.qml — 一条文字在画面上的显示（预览与导出共用同一套排版）
//
// 文字画布的尺寸是 w × h：导出时等于导出画面尺寸；预览时是导出画面等比缩小后的尺寸。
// 字号按「画布高度 ÷ 导出画面高度」缩放，位置 = 画面中心 + 偏移比例 × 画面宽高，
// 所以预览里看到的文字大小和位置，与导出的成片完全一致。
//
// render() 供导出使用：按导出尺寸摆好一条文字，抓取成透明背景的图片。
import QtQuick

Item {
    id: layer

    // 文字数据：{ text, size, color, bold, outline, x, y }
    //   outline 为描边颜色（"" 表示不描边）
    property var t: null
    // 画布尺寸
    property real canvasW: 0
    property real canvasH: 0
    // 字号所参照的画面高度（导出画面的高度）
    property real exportH: 1080
    readonly property real k: exportH > 0 ? canvasH / exportH : 1
    readonly property alias label: label

    width: canvasW
    height: canvasH

    function render(textData, w, h, done) {
        t = textData
        canvasW = w
        canvasH = h
        exportH = h
        // 等排版完成后再抓取。回调同时给出图片路径和内存中的图像：导出时视频工具
        // 读不了 PNG 的话，会直接用内存里的图像数据
        Qt.callLater(function() {
            grabToImage(function(r) {
                const path = Fs.appCacheDir() + "/playerx_text_" + textData.id + ".png"
                done(r.saveToFile(Fs.toFileUrls([path])[0]) ? path : "", r.image)
            }, Qt.size(w, h))
        })
    }

    Text {
        id: label
        text: layer.t ? layer.t.text : ""
        color: layer.t && layer.t.color ? layer.t.color : "#ffffff"
        font.pixelSize: Math.max(1, (layer.t ? layer.t.size : 48) * layer.k)
        font.bold: layer.t ? layer.t.bold === true : false
        // 描边：颜色与描边不同时才画，避免同色描边把文字变粗
        style: layer.t && layer.t.outline && layer.t.outline !== layer.t.color ? Text.Outline : Text.Normal
        styleColor: layer.t && layer.t.outline ? layer.t.outline : "#000000"
        // 中心 = 画面中心 + 偏移
        x: layer.width / 2 + (layer.t ? layer.t.x : 0) * layer.width - width / 2
        y: layer.height / 2 + (layer.t ? layer.t.y : 0) * layer.height - height / 2
    }
}
