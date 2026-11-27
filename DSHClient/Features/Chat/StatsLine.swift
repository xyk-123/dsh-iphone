import SwiftUI

/// 会话统计栏：轮/步、耗时、token 速度、缓存命中、上下文压力。
///
/// 数据全部来自服务端投影（`sessionStats` / `tokenUsage` / `contextPressure`），
/// 不在客户端自己数事件 —— 因为上下文压缩后事件窗口会变短，但投影是全日志持久值。
struct StatsLine: View {
    let metrics: SessionMetrics

    var body: some View {
        if let stats = metrics.stats, stats.turns > 0 || stats.steps > 0 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    chip(
                        text: "\(stats.turns) 轮 · \(stats.steps) 步",
                        icon: "arrow.triangle.2.circlepath"
                    )

                    if stats.llmMs > 0 {
                        chip(text: "LLM \(Self.duration(stats.llmMs))", icon: "cpu")
                    }
                    if stats.toolMs > 0 {
                        chip(text: "工具 \(Self.duration(stats.toolMs))", icon: "wrench.and.screwdriver")
                    }
                    if let ttft = stats.averageTTFT {
                        chip(text: "首字 \(Self.duration(ttft))", icon: "bolt")
                    }
                    if let speed = stats.tokensPerSecond {
                        chip(text: String(format: "%.1f tok/s", speed), icon: "speedometer")
                    }
                    if let usage = metrics.usage, let rate = usage.cacheHitRate {
                        chip(text: "缓存 \(rate)%", icon: "memorychip")
                    }
                    if let usage = metrics.usage {
                        chip(
                            text: "\(Self.tokens(usage.totalInput)) / \(Self.tokens(usage.output))",
                            icon: "number"
                        )
                    }
                    if let pressure = metrics.pressure, let ratio = pressure.ratio {
                        chip(
                            text: "上下文 \(Int(ratio * 100))%",
                            icon: "gauge.with.dots.needle.bottom.50percent"
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
    }

    private func chip(text: String, icon: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.system(size: 9))
            Text(text).font(.system(size: 11, design: .rounded))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.secondary.opacity(0.08), in: Capsule())
    }

    /// 毫秒 → 「1.2s」/「2m3s」
    static func duration(_ ms: Double) -> String {
        let seconds = ms / 1000
        if seconds < 60 {
            return String(format: "%.1fs", seconds)
        }
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        return "\(m)m\(s)s"
    }

    /// 大数字缩写：517 / 12.2K / 1.2M
    static func tokens(_ value: Int) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000)
        }
        if value >= 1000 {
            return String(format: "%.1fK", Double(value) / 1000)
        }
        return "\(value)"
    }
}