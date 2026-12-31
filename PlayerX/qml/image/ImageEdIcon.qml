// ImageEdIcon.qml — 剪辑工作区的单色图标（自绘，黑白风格）
//
// 系统的符号字体里不少图标在 macOS 上会显示成彩色表情，与黑白风格不符，
// 所以这里用画布把常用的图标一个个画出来：线宽、端点统一，随尺寸等比缩放。
// name 取值见 onPaint 中的分支。
import QtQuick

Canvas {
    id: icon
    property string name: ""
    property color color: "#f3f3f5"
    property int size: 16

    width: size
    height: size
    implicitWidth: size
    implicitHeight: size
    // 图标不参与布局尺寸的计算，鼠标事件穿透
    onColorChanged: requestPaint()
    onNameChanged: requestPaint()

    // 在 (x, y) 处画一个朝向 angle（弧度）的箭头
    function head(ctx, x, y, angle, s) {
        ctx.beginPath()
        ctx.moveTo(x, y)
        ctx.lineTo(x - s * Math.cos(angle - 0.5), y - s * Math.sin(angle - 0.5))
        ctx.lineTo(x - s * Math.cos(angle + 0.5), y - s * Math.sin(angle + 0.5))
        ctx.closePath()
        ctx.fill()
    }

    onPaint: {
        var ctx = getContext("2d")
        ctx.reset()
        if (name === "") return
        var u = width / 16
        ctx.save()
        ctx.scale(u, u)
        ctx.strokeStyle = String(color)
        ctx.fillStyle = String(color)
        ctx.lineWidth = 1.4
        ctx.lineCap = "round"
        ctx.lineJoin = "round"
        var P = Math.PI
        ctx.beginPath()
        switch (name) {
        case "play":
            ctx.moveTo(5, 3.2); ctx.lineTo(12.6, 8); ctx.lineTo(5, 12.8); ctx.closePath(); ctx.fill(); break
        case "pause":
            ctx.rect(4.4, 3.4, 2.6, 9.2); ctx.rect(9, 3.4, 2.6, 9.2); ctx.fill(); break
        case "skipBack":
            ctx.rect(3.4, 3.4, 1.7, 9.2); ctx.fill()
            ctx.beginPath(); ctx.moveTo(12.8, 3.6); ctx.lineTo(6.4, 8); ctx.lineTo(12.8, 12.4); ctx.closePath(); ctx.fill(); break
        case "skipFwd":
            ctx.rect(10.9, 3.4, 1.7, 9.2); ctx.fill()
            ctx.beginPath(); ctx.moveTo(3.2, 3.6); ctx.lineTo(9.6, 8); ctx.lineTo(3.2, 12.4); ctx.closePath(); ctx.fill(); break
        case "stepBack":
            ctx.rect(12.1, 4, 1.5, 8); ctx.fill()
            ctx.beginPath(); ctx.moveTo(10.4, 4.2); ctx.lineTo(5, 8); ctx.lineTo(10.4, 11.8); ctx.closePath(); ctx.fill(); break
        case "stepFwd":
            ctx.rect(2.4, 4, 1.5, 8); ctx.fill()
            ctx.beginPath(); ctx.moveTo(5.6, 4.2); ctx.lineTo(11, 8); ctx.lineTo(5.6, 11.8); ctx.closePath(); ctx.fill(); break
        case "undo":
        case "redo":
            if (name === "redo") { ctx.translate(16, 0); ctx.scale(-1, 1) }
            ctx.arc(8, 8.4, 4.4, P * 1.1, P * 0.46, false); ctx.stroke()
            head(ctx, 4.3, 5.1, P * 0.72, 4.2)
            break
        case "split":
            ctx.rect(2.6, 4.6, 3.6, 6.8); ctx.stroke()
            ctx.beginPath(); ctx.rect(9.8, 4.6, 3.6, 6.8); ctx.stroke()
            ctx.setLineDash([1.8, 1.6])
            ctx.beginPath(); ctx.moveTo(8, 2.4); ctx.lineTo(8, 13.6); ctx.stroke()
            ctx.setLineDash([])
            break
        case "trash":
            ctx.moveTo(2.8, 4.4); ctx.lineTo(13.2, 4.4)
            ctx.moveTo(6.2, 4.4); ctx.lineTo(6.6, 2.7); ctx.lineTo(9.4, 2.7); ctx.lineTo(9.8, 4.4)
            ctx.moveTo(4.6, 4.4); ctx.lineTo(5.3, 13.2); ctx.lineTo(10.7, 13.2); ctx.lineTo(11.4, 4.4)
            ctx.moveTo(6.9, 7); ctx.lineTo(6.9, 10.8)
            ctx.moveTo(9.1, 7); ctx.lineTo(9.1, 10.8)
            ctx.stroke(); break
        case "copy":
            ctx.rect(5.4, 5.4, 8, 8); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(3, 10.6); ctx.lineTo(3, 2.6); ctx.lineTo(10.9, 2.6); ctx.stroke()
            break
        case "paste":
            ctx.rect(3.6, 3.2, 8.8, 10.6); ctx.stroke()
            ctx.beginPath(); ctx.rect(6.1, 1.9, 3.8, 2.4); ctx.fill()
            ctx.beginPath(); ctx.moveTo(5.8, 7.4); ctx.lineTo(10.2, 7.4)
            ctx.moveTo(5.8, 9.8); ctx.lineTo(10.2, 9.8); ctx.stroke()
            break
        case "snap":
            ctx.lineWidth = 2.2
            ctx.moveTo(4.8, 3.2); ctx.lineTo(4.8, 8.4)
            ctx.arc(8, 8.4, 3.2, P, 0, false)
            ctx.moveTo(11.2, 8.4); ctx.lineTo(11.2, 3.2)
            ctx.stroke()
            ctx.lineWidth = 3.4
            ctx.beginPath(); ctx.moveTo(4.8, 5.2); ctx.lineTo(4.8, 6.2)
            ctx.moveTo(11.2, 5.2); ctx.lineTo(11.2, 6.2); ctx.stroke()
            break
        case "fit":
            ctx.moveTo(2.6, 8); ctx.lineTo(5.8, 8); ctx.moveTo(13.4, 8); ctx.lineTo(10.2, 8)
            ctx.stroke()
            head(ctx, 6.6, 8, 0, 3.2)
            head(ctx, 9.4, 8, P, 3.2)
            ctx.beginPath(); ctx.rect(7.4, 4.6, 1.2, 6.8); ctx.fill()
            break
        case "zoomIn":
        case "zoomOut":
            ctx.arc(6.8, 6.8, 4.1, 0, P * 2, false); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(9.9, 9.9); ctx.lineTo(13.5, 13.5); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(4.9, 6.8); ctx.lineTo(8.7, 6.8)
            if (name === "zoomIn") ctx.moveTo(6.8, 4.9); ctx.lineTo(6.8, 8.7)
            ctx.stroke()
            break
        case "expand":
            ctx.moveTo(5.6, 2.4); ctx.lineTo(2.4, 2.4); ctx.lineTo(2.4, 5.6)
            ctx.moveTo(10.4, 2.4); ctx.lineTo(13.6, 2.4); ctx.lineTo(13.6, 5.6)
            ctx.moveTo(13.6, 10.4); ctx.lineTo(13.6, 13.6); ctx.lineTo(10.4, 13.6)
            ctx.moveTo(5.6, 13.6); ctx.lineTo(2.4, 13.6); ctx.lineTo(2.4, 10.4)
            ctx.stroke(); break
        case "collapse":
            ctx.moveTo(6.2, 6.2); ctx.lineTo(2.4, 6.2); ctx.lineTo(2.4, 2.4); ctx.lineTo(6.2, 2.4); ctx.lineTo(6.2, 6.2)
            ctx.moveTo(9.8, 6.2); ctx.lineTo(13.6, 6.2); ctx.lineTo(13.6, 2.4); ctx.lineTo(9.8, 2.4); ctx.lineTo(9.8, 6.2)
            ctx.moveTo(9.8, 9.8); ctx.lineTo(13.6, 9.8); ctx.lineTo(13.6, 13.6); ctx.lineTo(9.8, 13.6); ctx.lineTo(9.8, 9.8)
            ctx.moveTo(6.2, 9.8); ctx.lineTo(2.4, 9.8); ctx.lineTo(2.4, 13.6); ctx.lineTo(6.2, 13.6); ctx.lineTo(6.2, 9.8)
            ctx.stroke(); break
        case "plus":
            ctx.moveTo(8, 3.2); ctx.lineTo(8, 12.8); ctx.moveTo(3.2, 8); ctx.lineTo(12.8, 8)
            ctx.stroke(); break
        case "minus":
            ctx.moveTo(3.2, 8); ctx.lineTo(12.8, 8); ctx.stroke(); break
        case "close":
            ctx.moveTo(4, 4); ctx.lineTo(12, 12); ctx.moveTo(12, 4); ctx.lineTo(4, 12)
            ctx.stroke(); break
        case "search":
            ctx.arc(6.8, 6.8, 4, 0, P * 2, false); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(9.9, 9.9); ctx.lineTo(13.4, 13.4); ctx.stroke()
            break
        case "folder":
            ctx.moveTo(2.4, 12.6); ctx.lineTo(2.4, 3.8); ctx.lineTo(6.2, 3.8); ctx.lineTo(7.4, 5)
            ctx.lineTo(13.6, 5); ctx.lineTo(13.6, 12.6); ctx.closePath(); ctx.stroke()
            break
        case "import":
            ctx.moveTo(8, 2.4); ctx.lineTo(8, 9.6)
            ctx.moveTo(5, 6.8); ctx.lineTo(8, 9.9); ctx.lineTo(11, 6.8)
            ctx.moveTo(2.4, 9.6); ctx.lineTo(2.4, 13.2); ctx.lineTo(13.6, 13.2); ctx.lineTo(13.6, 9.6)
            ctx.stroke(); break
        case "export":
            ctx.moveTo(8, 9.8); ctx.lineTo(8, 2.6)
            ctx.moveTo(5, 5.6); ctx.lineTo(8, 2.5); ctx.lineTo(11, 5.6)
            ctx.moveTo(2.4, 9.6); ctx.lineTo(2.4, 13.2); ctx.lineTo(13.6, 13.2); ctx.lineTo(13.6, 9.6)
            ctx.stroke(); break
        case "loop":
            ctx.arc(8, 8, 4.4, P, P * 2, false); ctx.stroke()
            head(ctx, 12.4, 9.2, P * 0.5, 3.4)
            ctx.beginPath(); ctx.arc(8, 8, 4.4, 0, P, false); ctx.stroke()
            head(ctx, 3.6, 6.8, -P * 0.5, 3.4)
            break
        case "more":
            ctx.arc(3.6, 8, 1.25, 0, P * 2, false); ctx.arc(8, 8, 1.25, 0, P * 2, false)
            ctx.arc(12.4, 8, 1.25, 0, P * 2, false); ctx.fill(); break
        case "back":
            ctx.moveTo(10.4, 4.4); ctx.lineTo(6.8, 8); ctx.lineTo(10.4, 11.6); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(6.8, 8); ctx.lineTo(13.4, 8); ctx.stroke(); break
        case "home":
            // 房子：尖顶屋顶 + 方形主体 + 中间的门
            ctx.beginPath()
            ctx.moveTo(2.6, 8.2); ctx.lineTo(8, 3.2); ctx.lineTo(13.4, 8.2)
            ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(4.2, 7.4); ctx.lineTo(4.2, 13.2); ctx.lineTo(11.8, 13.2); ctx.lineTo(11.8, 7.4)
            ctx.stroke()
            ctx.strokeRect(6.7, 9.4, 2.6, 3.8)
            break
        case "chevronLeft":
            ctx.moveTo(9.6, 4.4); ctx.lineTo(6, 8); ctx.lineTo(9.6, 11.6); ctx.stroke(); break
        case "chevronRight":
            ctx.moveTo(6.4, 4.4); ctx.lineTo(10, 8); ctx.lineTo(6.4, 11.6); ctx.stroke(); break
        case "chevronDown":
            ctx.moveTo(4.4, 6.2); ctx.lineTo(8, 9.8); ctx.lineTo(11.6, 6.2); ctx.stroke(); break
        case "chevronUp":
            ctx.moveTo(4.4, 9.8); ctx.lineTo(8, 6.2); ctx.lineTo(11.6, 9.8); ctx.stroke(); break
        case "check":
            ctx.moveTo(3.2, 8.4); ctx.lineTo(6.4, 11.4); ctx.lineTo(12.8, 4.6); ctx.stroke(); break
        case "rotate":
            ctx.arc(8, 8, 4.3, P * 0.55, P * 2.28, false); ctx.stroke()
            head(ctx, 11.9, 9.5, P * 0.78, 3.8)
            break
        case "rotateCc":
            ctx.translate(16, 0); ctx.scale(-1, 1)
            ctx.arc(8, 8, 4.3, P * 0.55, P * 2.28, false); ctx.stroke()
            head(ctx, 11.9, 9.5, P * 0.78, 3.8)
            break
        case "flipH":
        case "flipV":
            if (name === "flipV") { ctx.translate(16, 0); ctx.scale(-1, 1); ctx.translate(0, 16); ctx.rotate(-P / 2) }
            ctx.beginPath(); ctx.moveTo(6.8, 3.6); ctx.lineTo(2.8, 8); ctx.lineTo(6.8, 12.4); ctx.closePath(); ctx.fill()
            ctx.beginPath(); ctx.moveTo(9.2, 3.6); ctx.lineTo(13.2, 8); ctx.lineTo(9.2, 12.4); ctx.closePath(); ctx.stroke()
            ctx.setLineDash([1.6, 1.6])
            ctx.beginPath(); ctx.moveTo(8, 2.4); ctx.lineTo(8, 13.6); ctx.stroke()
            ctx.setLineDash([])
            break
        case "image":
            ctx.rect(2.6, 3.4, 10.8, 9.2); ctx.stroke()
            ctx.beginPath(); ctx.arc(5.7, 6.3, 1.1, 0, P * 2, false); ctx.fill()
            ctx.beginPath(); ctx.moveTo(3.2, 11.2); ctx.lineTo(6.6, 7.8); ctx.lineTo(9.2, 10.2)
            ctx.lineTo(10.8, 8.8); ctx.lineTo(12.9, 10.8); ctx.stroke()
            break
        case "film":
            ctx.rect(2.6, 3, 10.8, 10); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(5.2, 3); ctx.lineTo(5.2, 13); ctx.moveTo(10.8, 3); ctx.lineTo(10.8, 13)
            ctx.moveTo(2.6, 6.4); ctx.lineTo(5.2, 6.4); ctx.moveTo(2.6, 9.6); ctx.lineTo(5.2, 9.6)
            ctx.moveTo(10.8, 6.4); ctx.lineTo(13.4, 6.4); ctx.moveTo(10.8, 9.6); ctx.lineTo(13.4, 9.6)
            ctx.stroke(); break
        case "text":
            ctx.moveTo(3.4, 4.8); ctx.lineTo(3.4, 3.2); ctx.lineTo(12.6, 3.2); ctx.lineTo(12.6, 4.8)
            ctx.moveTo(8, 3.2); ctx.lineTo(8, 12.8)
            ctx.moveTo(5.8, 12.8); ctx.lineTo(10.2, 12.8)
            ctx.stroke(); break
        case "grid":
            ctx.rect(2.8, 2.8, 4.4, 4.4); ctx.rect(8.8, 2.8, 4.4, 4.4)
            ctx.rect(2.8, 8.8, 4.4, 4.4); ctx.rect(8.8, 8.8, 4.4, 4.4); ctx.stroke(); break
        case "list":
            ctx.rect(2.6, 3.2, 2.4, 2.4); ctx.rect(2.6, 6.8, 2.4, 2.4); ctx.rect(2.6, 10.4, 2.4, 2.4); ctx.fill()
            ctx.beginPath(); ctx.moveTo(7.4, 4.4); ctx.lineTo(13.4, 4.4); ctx.moveTo(7.4, 8); ctx.lineTo(13.4, 8)
            ctx.moveTo(7.4, 11.6); ctx.lineTo(13.4, 11.6); ctx.stroke()
            break
        case "volume":
            ctx.beginPath(); ctx.moveTo(2.8, 6.2); ctx.lineTo(5.2, 6.2); ctx.lineTo(8.3, 3.6)
            ctx.lineTo(8.3, 12.4); ctx.lineTo(5.2, 9.8); ctx.lineTo(2.8, 9.8); ctx.closePath(); ctx.fill()
            ctx.beginPath(); ctx.arc(8.6, 8, 2.4, -P * 0.32, P * 0.32, false); ctx.stroke()
            ctx.beginPath(); ctx.arc(8.6, 8, 3.9, -P * 0.32, P * 0.32, false); ctx.stroke()
            break
        case "mute":
            ctx.beginPath(); ctx.moveTo(2.8, 6.2); ctx.lineTo(5.2, 6.2); ctx.lineTo(8.3, 3.6)
            ctx.lineTo(8.3, 12.4); ctx.lineTo(5.2, 9.8); ctx.lineTo(2.8, 9.8); ctx.closePath(); ctx.fill()
            ctx.beginPath(); ctx.moveTo(10, 6); ctx.lineTo(14, 10); ctx.moveTo(14, 6); ctx.lineTo(10, 10); ctx.stroke()
            break
        case "reset":
            ctx.moveTo(3, 13); ctx.lineTo(13, 13); ctx.stroke()
            ctx.arc(8, 7.4, 3.6, P * 1.05, P * 2.45, false); ctx.stroke()
            head(ctx, 4.5, 4.6, P * 0.7, 3.6)
            break
        case "reveal":
            ctx.moveTo(7.2, 3.4); ctx.lineTo(2.6, 3.4); ctx.lineTo(2.6, 13.2); ctx.lineTo(12.4, 13.2)
            ctx.lineTo(12.4, 8.6); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(9.4, 2.4); ctx.lineTo(13.6, 2.4); ctx.lineTo(13.6, 6.6)
            ctx.moveTo(13.4, 2.6); ctx.lineTo(7.6, 8.4); ctx.stroke()
            break
        // 裁剪：常见的裁剪图形，两条折线相交成一个框
        case "crop":
            ctx.beginPath(); ctx.moveTo(5.2, 2.4); ctx.lineTo(5.2, 10.8); ctx.lineTo(13.6, 10.8)
            ctx.moveTo(2.4, 5.2); ctx.lineTo(10.8, 5.2); ctx.lineTo(10.8, 13.6)
            ctx.stroke(); break
        // 编辑：斜放铅笔（片段裁剪 / 旋转 / 翻转）
        case "edit":
            ctx.save()
            ctx.translate(8, 8)
            ctx.rotate(Math.PI / 4)
            ctx.beginPath()
            ctx.moveTo(-4.4, 2.0)
            ctx.lineTo(1.8, -4.2)
            ctx.lineTo(4.2, -1.8)
            ctx.lineTo(-2.0, 4.4)
            ctx.closePath()
            ctx.moveTo(-4.4, 2.0)
            ctx.lineTo(-5.6, 5.6)
            ctx.lineTo(-2.0, 4.4)
            ctx.stroke()
            ctx.beginPath()
            ctx.moveTo(0.4, -3.2)
            ctx.lineTo(2.8, -0.8)
            ctx.stroke()
            ctx.restore()
            break
        case "info":
            ctx.arc(8, 8, 5.6, 0, P * 2, false); ctx.stroke()
            ctx.beginPath(); ctx.arc(8, 5.2, 0.85, 0, P * 2, false); ctx.fill()
            ctx.beginPath(); ctx.moveTo(8, 8); ctx.lineTo(8, 11.4); ctx.stroke()
            break
        case "moveLeft":
        case "moveRight":
            if (name === "moveRight") { ctx.translate(16, 0); ctx.scale(-1, 1) }
            ctx.beginPath(); ctx.moveTo(9.6, 4.4); ctx.lineTo(4.6, 8); ctx.lineTo(9.6, 11.6); ctx.closePath(); ctx.fill()
            ctx.beginPath(); ctx.rect(11.4, 4.4, 1.6, 7.2); ctx.fill()
            break
        case "drag":
            ctx.arc(5.6, 4.6, 1.05, 0, P * 2, false); ctx.arc(5.6, 8, 1.05, 0, P * 2, false); ctx.arc(5.6, 11.4, 1.05, 0, P * 2, false)
            ctx.arc(10.4, 4.6, 1.05, 0, P * 2, false); ctx.arc(10.4, 8, 1.05, 0, P * 2, false); ctx.arc(10.4, 11.4, 1.05, 0, P * 2, false)
            ctx.fill(); break
        case "analysis":
            ctx.rect(2.6, 2.6, 4.6, 4.6); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(9, 3.2); ctx.lineTo(13.4, 3.2); ctx.moveTo(9, 6.6); ctx.lineTo(13.4, 6.6)
            ctx.moveTo(3, 9.4); ctx.lineTo(13.4, 9.4); ctx.moveTo(3, 12.6); ctx.lineTo(13.4, 12.6); ctx.stroke()
            break
        case "timeline":
            ctx.rect(2.6, 3.2, 11, 3.2); ctx.rect(2.6, 8.2, 6.6, 3.2); ctx.rect(10.4, 8.2, 3.2, 3.2); ctx.fill()
            break
        case "arrowLeft":
            ctx.moveTo(3.2, 8); ctx.lineTo(12.8, 8); ctx.moveTo(6.6, 4.4); ctx.lineTo(3, 8); ctx.lineTo(6.6, 11.6); ctx.stroke()
            break
        // 图片框 + 加号：画布「添加图片」
        case "addImage":
            ctx.rect(2.6, 3.4, 10.8, 9.2); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(8, 5.6); ctx.lineTo(8, 10.4); ctx.moveTo(5.6, 8); ctx.lineTo(10.4, 8); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(11.6, 10.4); ctx.lineTo(13.8, 12.6); ctx.stroke()
            break
        // 油漆桶：桶身 + 提手 + 右下一滴（组合图空白填充色）
        case "fill":
            ctx.save(); ctx.translate(8, 8.6); ctx.rotate(Math.PI / 5)
            ctx.moveTo(-3.2, -3); ctx.lineTo(3.2, -3); ctx.lineTo(2.7, 4.6); ctx.lineTo(-2.7, 4.6); ctx.closePath(); ctx.stroke()
            ctx.beginPath(); ctx.moveTo(-2.7, -3); ctx.lineTo(-1.2, -5.9); ctx.lineTo(1.2, -5.9); ctx.stroke()
            ctx.restore()
            ctx.beginPath(); ctx.arc(13.2, 12.6, 1.3, 0, P * 2, false); ctx.fill()
            break
        // 对齐：左基准线 + 实心方块（画布「排布」）
        case "alignLeft":
            ctx.moveTo(3.2, 2.8); ctx.lineTo(3.2, 13.2)
            ctx.moveTo(1.6, 2.8); ctx.lineTo(4.8, 2.8)
            ctx.moveTo(1.6, 13.2); ctx.lineTo(4.8, 13.2)
            ctx.stroke()
            ctx.beginPath(); ctx.rect(5.6, 4.6, 7.6, 6.8); ctx.fill()
            break
        // 马蹄形磁铁（画布吸附，斜放 45°）
        case "magnet":
            ctx.save(); ctx.translate(8, 8); ctx.rotate(-Math.PI / 4)
            ctx.lineWidth = 2.2
            ctx.beginPath(); ctx.moveTo(-2.2, -5.8); ctx.arc(0, 1.2, 4.4, Math.PI, 0, true); ctx.lineTo(2.2, -5.8); ctx.stroke()
            ctx.beginPath(); ctx.rect(-3.3, -7.6, 2.2, 1.8); ctx.fill()
            ctx.beginPath(); ctx.rect(1.1, -7.6, 2.2, 1.8); ctx.fill()
            ctx.restore()
            break
        case "clear":
            ctx.moveTo(3.2, 4.6); ctx.lineTo(8.4, 4.6)
            ctx.moveTo(6, 2.6); ctx.lineTo(9.4, 2.6); ctx.lineTo(12.6, 10.4)
            ctx.moveTo(5.2, 8.4); ctx.lineTo(10.4, 8.4)
            ctx.moveTo(4.2, 11.4); ctx.lineTo(11.6, 11.4); ctx.lineTo(12.2, 13.2); ctx.lineTo(3.6, 13.2); ctx.closePath()
            ctx.stroke(); break
        default:
            break
        }
        ctx.restore()
    }
}
