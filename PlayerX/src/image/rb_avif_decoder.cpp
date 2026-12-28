#include "rb_avif_decoder.h"

#include <QFile>
#include <QFileInfo>
#include <QDebug>
#include <cstring>

extern "C" {
#include <avif/avif.h>
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/pixdesc.h>
#include <libswscale/swscale.h>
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

// ── 首选：libavif 解码（带透明通道、动图时序、色彩范围）──────────────────
// error 带回没有解出画面时的原因，供调用方写日志；maxThreads 为内部 AV1 解码的线程数。
static QVector<RBAvifFrame> decodeAvifWithLibavif(const QString& path, avifResult* error, int maxThreads) {
    QVector<RBAvifFrame> frames;
    *error = AVIF_RESULT_UNKNOWN_ERROR;

    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        *error = AVIF_RESULT_IO_ERROR;
        return frames;
    }
    const QByteArray data = f.readAll();
    f.close();
    if (data.isEmpty()) {
        *error = AVIF_RESULT_IO_ERROR;
        return frames;
    }

    avifDecoder* decoder = avifDecoderCreate();
    if (!decoder) {
        *error = AVIF_RESULT_MEMORY_ALLOC_FAILED;
        return frames;
    }
    decoder->maxThreads = maxThreads;

    // 用 SetIOMemory + Parse + NextImage 逐帧推进（ReadMemory 只给首帧）。
    avifResult res = avifDecoderSetIOMemory(
        decoder,
        reinterpret_cast<const uint8_t*>(data.constData()),
        static_cast<size_t>(data.size()));
    if (res != AVIF_RESULT_OK) {
        *error = res;
        avifDecoderDestroy(decoder);
        return frames;
    }
    res = avifDecoderParse(decoder);
    if (res != AVIF_RESULT_OK) {
        *error = res;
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
        if (next != AVIF_RESULT_OK) {
            *error = next;
            break;
        }

        RBAvifFrame frame;
        frame.image = frameToQImage(decoder->image);
        frame.durationMs = durationMs;
        if (frame.image.isNull()) {
            *error = AVIF_RESULT_UNKNOWN_ERROR;
            break;
        }
        frames.push_back(frame);
    }

    avifDecoderDestroy(decoder);
    return frames;
}

// ── 备用：用应用里已经链接的 FFmpeg 解码 ──────────────────────────────────
// libavif 取不到画面时走这条路。典型场景是 Windows：libavif 和它调用的 AV1 解码后端
// 不是同一次构建，版本对不上，结果是能解析出宽高、却解不出像素，画面全黑。
// FFmpeg 的 mov 解复用器能直接识别 AVIF 容器，AV1 码流由 libdav1d 解码；这两个库
// 和播放内核用的是同一份，不经过 libavif。
// 这条路不处理透明通道（alpha 辅助轨不参与合成），只作为兜底。
// 最多解多少帧，防止异常的超长序列占满内存
static const int kFfmpegMaxFrames = 4096;

// 码流里的色彩矩阵标记 → swscale 的色彩矩阵编号
static int swsColorspaceOf(int colorspace) {
    switch (colorspace) {
        case AVCOL_SPC_BT709:       return SWS_CS_ITU709;
        case AVCOL_SPC_BT2020_NCL:
        case AVCOL_SPC_BT2020_CL:   return SWS_CS_BT2020;
        case AVCOL_SPC_SMPTE240M:   return SWS_CS_SMPTE240M;
        default:                    return SWS_CS_DEFAULT;
    }
}

// 灰度（单色）画面单独换算：swscale 的灰度 → RGB 快速转换通道不按全范围处理，
// 会把 AVIF 里全范围的灰度当成有限范围，画面整体偏暗约 8%。这里直接按位深换算成 8 位。
static void fillGrayImage(const AVFrame* frame, const AVPixFmtDescriptor* desc, QImage& img)
{
    const int depth = desc->comp[0].depth;
    const bool fullRange = (frame->color_range == AVCOL_RANGE_JPEG);
    const bool bigEndian = (desc->flags & AV_PIX_FMT_FLAG_BE) != 0;
    // 8 位为 0，10 位为 2，12 位为 4
    const int shift = std::max(0, depth - 8);
    // 有限范围下的黑、白电平
    const int lo = 16 << shift;
    const int hi = 235 << shift;
    const int maxV = (1 << depth) - 1;
    const int stride = frame->linesize[0];

    for (int y = 0; y < frame->height; ++y) {
        const uint8_t* src = frame->data[0] + static_cast<ptrdiff_t>(y) * stride;
        QRgb* dst = reinterpret_cast<QRgb*>(img.scanLine(y));
        for (int x = 0; x < frame->width; ++x) {
            int s;
            if (depth > 8) {
                const uint8_t* p = src + static_cast<size_t>(x) * 2;
                s = bigEndian ? ((p[0] << 8) | p[1]) : ((p[1] << 8) | p[0]);
            } else {
                s = src[x];
            }
            int v = fullRange ? (depth > 8 ? (s * 255 + maxV / 2) / maxV : s)
                              : (s - lo) * 255 / (hi - lo);
            v = std::min(255, std::max(0, v));
            dst[x] = qRgb(v, v, v);
        }
    }
}

// 解码得到的一帧（YUV 或灰度）→ QImage（Format_ARGB32，内存里是 BGRA 字节序）
static QImage avFrameToImage(const AVFrame* frame) {
    const int w = frame->width;
    const int h = frame->height;
    if (w <= 0 || h <= 0) return QImage();
    QImage img(w, h, QImage::Format_ARGB32);
    if (img.isNull()) return QImage();

    const AVPixFmtDescriptor* desc = av_pix_fmt_desc_get(static_cast<AVPixelFormat>(frame->format));
    if (desc && desc->nb_components == 1) {      // 灰度：只有一个分量
        fillGrayImage(frame, desc, img);
        return img;
    }

    SwsContext* sws = sws_getCachedContext(nullptr, w, h, static_cast<AVPixelFormat>(frame->format),
                                           w, h, AV_PIX_FMT_BGRA, SWS_BILINEAR,
                                           nullptr, nullptr, nullptr);
    if (!sws) return QImage();
    // 色彩矩阵按码流里的标记取；标记为全范围（full range）的 AVIF 不做 limited → full 拉伸
    const int* coeffs = sws_getCoefficients(swsColorspaceOf(frame->colorspace));
    const int srcRange = (frame->color_range == AVCOL_RANGE_JPEG) ? 1 : 0;
    sws_setColorspaceDetails(sws, coeffs, srcRange, coeffs, 0, 0, 1 << 16, 1 << 16);
    uint8_t* dst[4] = { img.bits(), nullptr, nullptr, nullptr };
    int dstStride[4] = { static_cast<int>(img.bytesPerLine()), 0, 0, 0 };
    sws_scale(sws, frame->data, frame->linesize, 0, h, dst, dstStride);
    sws_freeContext(sws);

    // 这条路不带透明通道：A 字节统一补成不透明
    QRgb* bits = reinterpret_cast<QRgb*>(img.bits());
    const int n = w * h;
    for (int i = 0; i < n; ++i) bits[i] |= 0xff000000u;
    return img;
}

static QVector<RBAvifFrame> decodeAvifWithFfmpeg(const QString& path) {
    QVector<RBAvifFrame> frames;
    QVector<qint64> ptsMs;      // 每一帧的显示时刻（毫秒），用来算动图各帧的时长
    AVFormatContext* fmt = nullptr;
    // FFmpeg 在 Windows 上按 UTF-8 解读文件路径，所以固定传 UTF-8
    const QByteArray utf8 = path.toUtf8();
    if (avformat_open_input(&fmt, utf8.constData(), nullptr, nullptr) < 0) return frames;

    AVCodecContext* ctx = nullptr;
    AVFrame* frame = nullptr;
    AVPacket* pkt = nullptr;

    if (avformat_find_stream_info(fmt, nullptr) >= 0) {
        const int vi = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, nullptr, 0);
        if (vi >= 0 && vi < static_cast<int>(fmt->nb_streams)) {
            AVStream* st = fmt->streams[vi];
            const AVCodec* codec = avcodec_find_decoder(st->codecpar->codec_id);
            if (!codec) codec = avcodec_find_decoder(AV_CODEC_ID_AV1);
            if (codec) {
                ctx = avcodec_alloc_context3(codec);
                if (ctx) {
                    // 静态图片用单线程解码即可
                    ctx->thread_count = 1;
                    if (avcodec_parameters_to_context(ctx, st->codecpar) < 0
                        || avcodec_open2(ctx, codec, nullptr) < 0) {
                        avcodec_free_context(&ctx);
                    }
                }
            }
            if (ctx) {
                frame = av_frame_alloc();
                pkt = av_packet_alloc();
                if (frame && pkt) {
                    // 把解码器里已经解出的帧全部取出来，转成 QImage
                    auto drain = [&]() {
                        while (frames.size() < kFfmpegMaxFrames
                               && avcodec_receive_frame(ctx, frame) >= 0) {
                            RBAvifFrame out;
                            out.image = avFrameToImage(frame);
                            const qint64 pts = (frame->pts != AV_NOPTS_VALUE)
                                ? av_rescale_q(frame->pts, st->time_base, AVRational{1, 1000}) : -1;
                            av_frame_unref(frame);
                            if (!out.image.isNull()) {
                                frames.append(out);
                                ptsMs.append(pts);
                            }
                        }
                    };
                    while (frames.size() < kFfmpegMaxFrames) {
                        if (av_read_frame(fmt, pkt) < 0) break;    // 数据读完
                        if (pkt->stream_index == vi) {
                            avcodec_send_packet(ctx, pkt);
                            drain();
                        }
                        av_packet_unref(pkt);
                    }
                    avcodec_send_packet(ctx, nullptr);    // 通知解码器：数据已全部送入
                    drain();
                    // 动图：某一帧的显示时长 = 下一帧的显示时刻 - 本帧的显示时刻
                    for (int i = 0; i + 1 < frames.size(); ++i) {
                        if (ptsMs[i] >= 0 && ptsMs[i + 1] > ptsMs[i])
                            frames[i].durationMs = qMax(10, static_cast<int>(ptsMs[i + 1] - ptsMs[i]));
                    }
                }
            }
        }
    }

    av_packet_free(&pkt);
    av_frame_free(&frame);
    avcodec_free_context(&ctx);
    avformat_close_input(&fmt);
    return frames;
}

QVector<RBAvifFrame> rbDecodeAvifAnim(const QString& path) {
    // 调试用：环境变量 PLAYERX_AVIF_DECODER 可指定解码方式
    //   ffmpeg   = 只用 FFmpeg
    //   libavif  = 只用 libavif 的多线程方式（失败后不重试，也不换别的方式）
    //   libavif1 = 只用 libavif 的单线程方式
    const QByteArray forced = qgetenv("PLAYERX_AVIF_DECODER");
    if (forced == QByteArrayLiteral("ffmpeg"))
        return decodeAvifWithFfmpeg(path);

    avifResult error = AVIF_RESULT_OK;
    QVector<RBAvifFrame> frames = decodeAvifWithLibavif(path, &error, 4);
    if (!frames.isEmpty() || forced == QByteArrayLiteral("libavif")) return frames;

    // 多线程没有解出画面时，改用单线程再试一次
    frames = decodeAvifWithLibavif(path, &error, 1);
    if (!frames.isEmpty()) {
        qInfo() << "[AVIF] libavif 多线程没有解出画面，已改用单线程解码：" << path;
        return frames;
    }
    if (forced == QByteArrayLiteral("libavif1")) return frames;

    qWarning() << "[AVIF] libavif 没有解出画面（" << avifResultToString(error) << "）：" << path;
#ifdef Q_OS_WIN
    // Windows 上默认不再改用 FFmpeg：这条路径在 Windows 上会导致程序崩溃（原因待查）。
    // 需要排查时，设置环境变量 PLAYERX_AVIF_DECODER=ffmpeg 可以单独启用。
    return frames;
#else
    frames = decodeAvifWithFfmpeg(path);
    if (frames.isEmpty())
        qWarning() << "[AVIF] FFmpeg 也没有解出画面：" << path;
    else
        qInfo() << "[AVIF] 已用 FFmpeg 解码，帧数：" << frames.size() << path;
    return frames;
#endif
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
