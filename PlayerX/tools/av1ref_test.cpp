// AV1 参考结构解析器独立验证：直接调 RBRefStructureParser::parse
// 用法: ./av1ref_test <file> [前N帧明细]
#include <cstdio>
#include <string>
#include "stream/RBRefStructureParser.h"

int main(int argc, char** argv) {
    if (argc < 2) { std::printf("usage: %s <file> [detailN]\n", argv[0]); return 1; }
    const std::string path = argv[1];
    const int detailN = (argc >= 3) ? std::atoi(argv[2]) : 10;

    const rb::RBRefStructureParser::Result r =
        rb::RBRefStructureParser::parse(path, nullptr);

    std::printf("ok=%d frames=%d gops=%zu hasIdr=%d miniGop=%d\n",
                int(r.ok), r.frameCount, r.gopSizes.size(),
                int(r.hasIdr), r.miniGopSize);
    if (!r.ok) return 2;

    // 帧类型统计
    int cntI = 0, cntP = 0, cntB = 0;
    for (const auto& f : r.frames) {
        if (f.type == 2) ++cntI;
        else if (f.type == 1) ++cntP;
        else ++cntB;
    }
    std::printf("types: I=%d P=%d B=%d\n", cntI, cntP, cntB);

    // 层级分布
    int maxLayer = 0;
    for (const auto& f : r.frames) if (f.layer > maxLayer) maxLayer = f.layer;
    std::printf("maxLayer=%d\n", maxLayer);

    const int n = detailN < int(r.frames.size()) ? detailN : int(r.frames.size());
    for (int i = 0; i < n; ++i) {
        const auto& f = r.frames[size_t(i)];
        std::printf("[%3d] poc=%-4d type=%d layer=%d isIdr=%d refs=[",
                    i, f.poc, f.type, f.layer, int(f.isIdr));
        for (size_t k = 0; k < f.refs.size(); ++k)
            std::printf("%s%d", k ? "," : "", f.refs[k]);
        std::printf("] bytes=%d\n", f.bytes);
    }
    return 0;
}
