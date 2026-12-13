#pragma once
/**
 * rb_audio_pacer.h — 音频包 PTS 节流器（播放内核能力）
 *
 * 职责：按视频主时钟裁定每个音频包的去向（放行 / 等待 / 丢弃），并给出
 *       建议等待时长；内部维护「连续落后」状态与节流统计。
 *
 * 设计要点：
 *   · 落后包直接丢弃且不做任何等待，允许解码循环同批连续追赶；
 *   · 领先包按超出量给出受限等待时长，由调用方用条件变量等待（可被
 *     暂停 / seek / 静音切换立即唤醒），避免固定步长死等与超时强放；
 *   · 统计按时间间隔节流输出，不在高频回调里刷日志。
 *
 * 命名遵循播放内核规范：类型 RB 前缀，方法 rb 前缀。
 */

#include <algorithm>
#include <cstdint>
#include <cstdio>

namespace rb {

class RBAudioPacer {
public:
    // 音频相对主时钟的容忍窗口
    static constexpr double kLeadSec   = 0.12;  // 最多领先 120ms
    static constexpr double kLagSec    = 0.25;  // 落后 250ms 视为过期
    static constexpr int    kMaxWaitMs = 40;    // 单次最长等待，保证状态切换及时响应
    // 异常大幅领先（快进/seek 造成 PTS 与主时钟相差数秒~数十秒）才丢弃；
    // 正常播放时主时钟阶跃下发、音频 PTS 连续，会有小幅领先抖动，
    // 不能一律丢弃，否则连丢几个包就是一段钝感。
    static constexpr double kSeekLeadSec = 0.5;

    enum class RBVerdict {
        kProceed,   // PTS 在窗口内，正常解码
        kWait,      // 领先过多，等主时钟追上
        kDrop       // 落后过多，丢弃（追赶）
    };

    // 复位（初始化 / seek 后调用）：清空追赶状态与统计
    void rbReset() {
        m_lateStreak = 0;
        m_proceedCnt = m_waitCnt = m_dropCnt = 0;
    }

    // 裁定一个包。waitMs 仅在 kWait 时写出建议等待时长（毫秒）。
    // speed：主时钟推进倍率。倍速时主时钟跑得快，音频包 PTS 相对时钟
    // 的「领先/落后」应按 wall-clock 缩放，否则快倍速下大量包被误判为
    // 落后而丢弃（声音断续）、慢倍速下大量包误判为领先而超时强放。
    RBVerdict rbJudge(double pts, double clock, int* waitMs, double speed = 1.0) {
        const double s = (speed > 0.0) ? speed : 1.0;
        const double lead = (pts - clock) / s;   // 折算到 wall-clock 秒
        if (lead < -kLagSec) {
            ++m_dropCnt;
            ++m_lateStreak;      // 连续落后：不等待，允许同批连续追赶
            return RBVerdict::kDrop;
        }
        if (lead > kLeadSec) {
            ++m_waitCnt;
            m_lateStreak = 0;
            if (waitMs) {
                // 按超出量缩放，上限 kMaxWaitMs：不做固定步长死等
                *waitMs = static_cast<int>(std::clamp(
                    (lead - kLeadSec) * 1000.0, 2.0, double(kMaxWaitMs)));
            }
            return RBVerdict::kWait;
        }
        ++m_proceedCnt;
        m_lateStreak = 0;
        return RBVerdict::kProceed;
    }

    // 等待谓词用：当前是否仍领先（供调用方条件变量判定）
    // 同样按倍速折算到 wall-clock，保证 wait_for 超时后重裁定的一致性
    static bool rbIsLeading(double pts, double clock, double speed = 1.0) {
        const double s = (speed > 0.0) ? speed : 1.0;
        return (pts - clock) / s > kLeadSec;
    }

    // 是否「异常大幅领先」（快进/seek 后的错位包）：只有这种情况才丢弃
    static bool rbIsSeekLeading(double pts, double clock, double speed = 1.0) {
        const double s = (speed > 0.0) ? speed : 1.0;
        return (pts - clock) / s > kSeekLeadSec;
    }

    // 节流统计日志（10s 一次），nowMs 为单调毫秒时标
    void rbLogIfNeeded(uint32_t nowMs) {
        if (nowMs - m_lastLogMs < 10000) return;
        m_lastLogMs = nowMs;
        if (m_proceedCnt + m_waitCnt + m_dropCnt == 0) return;
        fprintf(stderr,
                "[RBAudio] pacer: proceed=%u wait=%u drop=%u lateStreak=%u\n",
                m_proceedCnt, m_waitCnt, m_dropCnt, m_lateStreak);
    }

private:
    uint32_t m_lateStreak{0};
    uint32_t m_proceedCnt{0};
    uint32_t m_waitCnt{0};
    uint32_t m_dropCnt{0};
    uint32_t m_lastLogMs{0};
};

} // namespace rb
