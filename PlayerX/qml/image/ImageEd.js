// ImageEd.js — 图片剪辑工作区共用的常量与小工具
//
// 配色：整体黑白风格（黑底、亮白文字），选中与主按钮用白色，不用彩色。
// 几何：预览里「画面等比适配到画布」的算法，导出时视频工具用的是同一规则，
// 保证预览与导出一致。

var cBg     = "#101012"   // 最底层背景
var cPanel  = "#17171a"   // 面板
var cPanel2 = "#1e1e22"   // 面板内的区块、输入框
var cHover  = "#26262c"   // 悬停
var cActive = "#33333a"   // 按下 / 开启
var cLine   = "#27272d"   // 分隔线
var cLine2  = "#3a3a42"   // 边框
var cText   = "#f3f3f5"   // 亮白文字
var cDim    = "#9a9fa8"   // 次要文字
var cDim2   = "#5e626a"   // 更暗的文字、禁用
var cSel    = "#ffffff"   // 选中描边
var cClipImg = "#232328"  // 图片片段底色
var cClipVid = "#2b2b31"  // 视频片段底色
var cMask   = "#b4101012" // 遮罩
var cCard   = "#f3f3f5"   // 主按钮底色（白）

// 把数值限制在 lo..hi 之间；无效的数值（NaN 等）按 0 处理后再限制
function clamp(v, lo, hi) {
    if (typeof v !== "number" || !isFinite(v)) v = 0
    if (!isFinite(lo)) lo = v
    if (!isFinite(hi)) hi = v
    return Math.max(lo, Math.min(hi, v))
}

// 时间码：时:分:秒:帧（与剪辑软件一致）
function timecode(sec, fps) {
    var f = Math.max(0, fps || 30)
    var total = Math.round(Math.max(0, sec) * f)
    var fr = total % f
    var s = Math.floor(total / f)
    var m = Math.floor(s / 60)
    var h = Math.floor(m / 60)
    s = s % 60; m = m % 60
    return two(h) + ":" + two(m) + ":" + two(s) + ":" + two(fr)
}
function two(n) { return (n < 10 ? "0" : "") + n }

// 时长的简短写法："3.0 秒"、"1:05.0"
function durText(sec) {
    var s = Math.max(0, sec)
    if (s < 60) return s.toFixed(1) + " 秒"
    var m = Math.floor(s / 60)
    return m + ":" + (s - m * 60).toFixed(1).padStart(4, "0")
}
function secText(sec) {
    var s = Math.max(0, sec)
    if (s < 60) return s.toFixed(1) + "s"
    var m = Math.floor(s / 60)
    return m + ":" + (s - m * 60).toFixed(1).padStart(4, "0")
}

// ── 裁剪框 ──
// 片段上的裁剪框用相对于画面自身的比例记录：cropL / cropT / cropR / cropB 分别是
// 从左、上、右、下裁掉的比例（0..1），四项之和不超过 1 - cropMinKeep（每边至少留 5%）。
// 未裁剪时四项都是 0。用比例而不是像素，画面缩放、移动后裁剪区域仍然跟着画面。
var cropMinKeep = 0.05
function normCrop(c) {
    var l = num(c.cropL), t = num(c.cropT), r = num(c.cropR), b = num(c.cropB)
    return { cropL: l, cropT: t, cropR: r, cropB: b }
}
function num(v) { return (typeof v === "number" && isFinite(v)) ? Math.max(0, v) : 0 }
// 把四个值收进合法范围：每项不小于 0，四项之和不超过 1 - cropMinKeep
function clampCrop(l, t, r, b) {
    l = num(l); t = num(t); r = num(r); b = num(b)
    var room = 1 - cropMinKeep
    var s = l + t + r + b
    if (s > room && s > 0) {
        var k = room / s
        l *= k; t *= k; r *= k; b *= k
    }
    return { cropL: l, cropT: t, cropR: r, cropB: b }
}
// 是否有裁剪
function isCropped(c) {
    var k = normCrop(c)
    return k.cropL > 0.0005 || k.cropT > 0.0005 || k.cropR > 0.0005 || k.cropB > 0.0005
}
// 裁剪后在画面里保留的区域（相对于画面宽高的比例）：x、y 是左上角，w、h 是宽高
function cropKeep(c) {
    var k = normCrop(c)
    return { x: k.cropL, y: k.cropT, w: Math.max(cropMinKeep, 1 - k.cropL - k.cropR), h: Math.max(cropMinKeep, 1 - k.cropT - k.cropB) }
}
// 把裁剪框从「画面自身的方向」换算成「屏幕上的方向」。
// 片段旋转后，画面自身的上下左右与屏幕上的不同；翻转作用在屏幕方向上。
// 返回的 cropL/T/R/B 表示屏幕上从左、上、右、下裁掉的比例（相对于显示出的画面宽高）。
function cropOnScreen(c) {
    var k = normCrop(c)
    var rot = ((Math.round(Number(c.rotation) || 0) % 360) + 360) % 360
    var l = k.cropL, t = k.cropT, r = k.cropR, b = k.cropB
    // 顺时针旋转：画面自身的上边依次转到屏幕的右边、下边、左边
    if (rot === 90)       { var o = [b, l, t, r]; l = o[0]; t = o[1]; r = o[2]; b = o[3] }
    else if (rot === 180) { var o2 = [r, b, l, t]; l = o2[0]; t = o2[1]; r = o2[2]; b = o2[3] }
    else if (rot === 270) { var o3 = [t, r, b, l]; l = o3[0]; t = o3[1]; r = o3[2]; b = o3[3] }
    if (c.flipH === true) { var x = l; l = r; r = x }
    if (c.flipV === true) { var y = t; t = b; b = y }
    return { cropL: l, cropT: t, cropR: r, cropB: b }
}
// cropOnScreen 的逆运算：把屏幕方向上的裁剪框换算回画面自身的方向（拖动手柄时用）
function cropFromScreen(k, rotation, flipH, flipV) {
    var l = k.cropL, t = k.cropT, r = k.cropR, b = k.cropB
    if (flipV === true) { var y = t; t = b; b = y }
    if (flipH === true) { var x = l; l = r; r = x }
    var rot = ((Math.round(Number(rotation) || 0) % 360) + 360) % 360
    if (rot === 90)       { var o = [t, r, b, l]; l = o[0]; t = o[1]; r = o[2]; b = o[3] }
    else if (rot === 180) { var o2 = [r, b, l, t]; l = o2[0]; t = o2[1]; r = o2[2]; b = o2[3] }
    else if (rot === 270) { var o3 = [b, l, t, r]; l = o3[0]; t = o3[1]; r = o3[2]; b = o3[3] }
    return { cropL: l, cropT: t, cropR: r, cropB: b }
}

function baseName(p) {
    var s = String(p || "")
    return s.substring(s.lastIndexOf("/") + 1)
}
function dirName(p) {
    var s = String(p || "")
    var i = s.lastIndexOf("/")
    return i > 0 ? s.substring(0, i) : ""
}

// 等比适配：把 sw × sh 的画面放进 bw × bh 的框里，返回放大倍数与画面尺寸
function fitSize(sw, sh, bw, bh) {
    if (!(sw > 0) || !(sh > 0) || !(bw > 0) || !(bh > 0)) return { w: 0, h: 0 }
    var k = Math.min(bw / sw, bh / sh)
    return { w: sw * k, h: sh * k }
}

// 逐帧预览用的精确尺寸：先等比适配，再把宽高都取成偶数
//（每帧的字节数按它计算，必须是确定的值）
function fitEven(sw, sh, bw, bh) {
    var f = fitSize(sw, sh, bw, bh)
    var w = Math.max(2, Math.round(f.w) & ~1)
    var h = Math.max(2, Math.round(f.h) & ~1)
    return { w: w, h: h }
}

// 百分比文字
function pct(v) { return Math.round(v * 100) + "%" }
