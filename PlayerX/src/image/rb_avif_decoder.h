#pragma once
/**
 * rb_avif_decoder.h — AVIF 图片解码（图片分析模块专用）
 *
 * 背景：项目 Qt 6.9.3 的 imageformats 插件不含 qavif，
 *       libqmacheif 只接管 heic/heif/heix，QImageReader 读 .avif 会得到空图。
 * 方案：用 libAVIF 仓库的 libavif.a + ext/av1d 的 libtxav1d.a（AV1 解码）
 *       + libyuv.a 解码，转成 QImage 后接入 ImageBridge 既有色彩管理/渲染链路。
 *
 * 动图：AVIF 序列（ftyp brand = avis）含多帧，逐帧解码并保留帧延时，
 *       由 ImageBridge 的播放时钟驱动上屏。
 *
 * 命名遵循播放内核规范：类型 RB 前缀，函数 rb 前缀。
 */

#include <QImage>
#include <QString>
#include <QVector>

namespace rb {

// 一帧动图画面的数据（RGB QImage + 该帧显示时长，毫秒）。
struct RBAvifFrame {
    QImage image;
    int    durationMs = 100;
};

// 判断是否为 AVIF 文件（扩展名判定，解码由 libavif 裁定容器合法性）。
bool rbIsAvifFile(const QString& path);

// 解码 AVIF 文件为单张 QImage（取首帧；静图/动图都可用）。
// 失败返回空 QImage。
QImage rbDecodeAvif(const QString& path);

// 解码 AVIF **全部帧**（动图序列）。
// 静图返回单帧；动图返回按播放序排列的所有帧及其时长。
// 失败返回空 vector。frames 元素 image 为空表示该帧解码失败（跳过）。
QVector<RBAvifFrame> rbDecodeAvifAnim(const QString& path);

// 轻量探测：只读容器拿帧数与首帧尺寸，不做逐帧像素解码（probe 用）。
// yuvRange: AVIF_RANGE_LIMITED=0 / AVIF_RANGE_FULL=1 / -1=未知。
struct RBAvifProbe { int frameCount = 0; int width = 0; int height = 0; int yuvRange = -1; };
RBAvifProbe rbProbeAvif(const QString& path);

} // namespace rb
