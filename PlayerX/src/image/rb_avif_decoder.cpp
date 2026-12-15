#include "rb_avif_decoder.h"

#include <QFile>
#include <QFileInfo>
#include <cstring>

extern "C" {
#include <avif/avif.h>
}

namespace rb {

bool rbIsAvifFile(const QString& path) {
    return QFileInfo(path).suffix().compare(QStringLiteral("avif"), Qt::CaseInsensitive) == 0;
}

// 把解码器当前帧（YUV）转成独立 QImage（BGRA 直拷贝，免逐像素交换）。
static QImage frameToQImage(const avifImage* image) {
    avifRGBImage rgb;
    avifRGBImageSetDefaults(&rgb, image);
    // QImage 的 Format_RGB32/ARGB32 在内存里是 BGRA 字节序（小端）。
    rgb.format = AVIF_RGB_FORMAT_BGRA;
    rgb.depth = 8;
    rgb.chromaUpsampling = AVIF_CHROMA_UPSAMPLING_AUTOMATIC;
    avifRGBImageAllocatePixels(&rgb);

    const avifResult conv = avifImageYUVToRGB(image, &rgb);
    if (conv != AVIF_RESULT_OK) {
        avifRGBImageFreePixels(&rgb);
        return QImage();
    }

    const int w = static_cast<int>(rgb.width);
    const int h = static_cast<int>(rgb.height);
    if (w <= 0 || h <= 0) {
        avifRGBImageFreePixels(&rgb);
        return QImage();
    }

    const bool hasAlpha = (image->alphaPlane != nullptr);
    QImage out(w, h, hasAlpha ? QImage::Format_ARGB32 : QImage::Format_RGB32);
    if (out.isNull()) {
        avifRGBImageFreePixels(&rgb);
        return QImage();
    }
    for (int y = 0; y < h; ++y) {
        std::memcpy(reinterpret_cast<uint8_t*>(out.scanLine(y)),
                    rgb.pixels + static_cast<size_t>(y) * rgb.rowBytes,
                    static_cast<size_t>(w) * 4);
    }
    // avifRGBImageSetDefaults 默认 rgb.alphaPlane = nullptr，
    // avifImageYUVToRGB 不会往 BGRA 的 A 字节写 alpha（分配内存也不清零），
    // 结果 QImage 虽有 Format_ARGB32 却整张全透明。这里直接从源 alphaPlane
    // 逐像素回填 A 字节，供「单独查看 Alpha 通道」与正常合成使用。
    if (hasAlpha && image->alphaPlane) {
        const uint32_t depth = image->depth;
        const uint32_t maxV = (depth >= 8 && depth <= 16) ? ((1u << depth) - 1u) : 255u;
        for (int y = 0; y < h; ++y) {
            QRgb* drow = reinterpret_cast<QRgb*>(out.scanLine(y));
            const uint8_t* arow = image->alphaPlane + static_cast<size_t>(y) * image->alphaRowBytes;
            for (int x = 0; x < w; ++x) {
                uint32_t a;
                if (depth > 8) {
                    const uint16_t* a16 = reinterpret_cast<const uint16_t*>(arow);
                    a = (uint32_t(a16[x]) * 255u + maxV / 2) / maxV;
                } else {
                    a = arow[x];
                }
                drow[x] = (drow[x] & 0x00ffffffu) | (std::min(255u, a) << 24);
            }
        }
    }
    avifRGBImageFreePixels(&rgb);
    return out;
}

QVector<RBAvifFrame> rbDecodeAvifAnim(const QString& path) {
    QVector<RBAvifFrame> frames;

    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) return frames;
    const QByteArray data = f.readAll();
    f.close();
    if (data.isEmpty()) return frames;

    avifDecoder* decoder = avifDecoderCreate();
    if (!decoder) return frames;
    decoder->maxThreads = 4;

    // 用 SetIOMemory + Parse + NextImage 逐帧推进（ReadMemory 只给首帧）。
    avifResult res = avifDecoderSetIOMemory(
        decoder,
        reinterpret_cast<const uint8_t*>(data.constData()),
        static_cast<size_t>(data.size()));
    if (res != AVIF_RESULT_OK) {
        avifDecoderDestroy(decoder);
        return frames;
    }
    res = avifDecoderParse(decoder);
    if (res != AVIF_RESULT_OK) {
        avifDecoderDestroy(decoder);
        return frames;
    }

    const int count = std::max(1, decoder->imageCount);
    frames.reserve(count);

    for (int i = 0; i < count; ++i) {
        // 取本帧时长（timescale/durationInTimescales → 毫秒）
        int durationMs = 100;
        avifImageTiming timing;
        if (avifDecoderNthImageTiming(decoder, i, &timing) == AVIF_RESULT_OK
            && timing.timescale > 0 && timing.durationInTimescales > 0) {
            durationMs = static_cast<int>(timing.durationInTimescales * 1000.0
                                          / timing.timescale);
            if (durationMs < 10) durationMs = 10;   // 防 0 延时把 UI 刷爆
        }

        const avifResult next = avifDecoderNextImage(decoder);
        if (next != AVIF_RESULT_OK) break;

        RBAvifFrame frame;
        frame.image = frameToQImage(decoder->image);
        frame.durationMs = durationMs;
        if (frame.image.isNull()) break;
        frames.push_back(frame);
    }

    avifDecoderDestroy(decoder);
    return frames;
}

RBAvifProbe rbProbeAvif(const QString& path) {
    RBAvifProbe probe;
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) return probe;
    const QByteArray data = f.readAll();
    f.close();
    if (data.isEmpty()) return probe;

    avifDecoder* decoder = avifDecoderCreate();
    if (!decoder) return probe;
    const avifResult res = avifDecoderSetIOMemory(
        decoder,
        reinterpret_cast<const uint8_t*>(data.constData()),
        static_cast<size_t>(data.size()));
    if (res != AVIF_RESULT_OK || avifDecoderParse(decoder) != AVIF_RESULT_OK) {
        avifDecoderDestroy(decoder);
        return probe;
    }
    probe.frameCount = std::max(1, decoder->imageCount);
    probe.width  = static_cast<int>(decoder->image->width);
    probe.height = static_cast<int>(decoder->image->height);
    // AV1 序列的 YUV 色彩范围（limited/full）。avifDecoderParse 后
    // decoder->image 已带该字段；libavif 的 avifImageYUVToRGB 内部会按它做
    // limited<->full 转换，输出 RGB 始终是 full range，但这里把容器真实值
    // 暴露给「图片信息」面板，避免把"Full Range"当成假设写死。
    probe.yuvRange = static_cast<int>(decoder->image->yuvRange);
    avifDecoderDestroy(decoder);
    return probe;
}

QImage rbDecodeAvif(const QString& path) {
    const QVector<RBAvifFrame> frames = rbDecodeAvifAnim(path);
    return frames.isEmpty() ? QImage() : frames.first().image;
}

} // namespace rb
