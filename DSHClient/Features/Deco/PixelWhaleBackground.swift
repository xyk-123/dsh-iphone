import SwiftUI

/// 背景装饰：点一下，像素版的小蓝鲸女仆会从「水面」跃出再落下。
///
/// 灵感来自 DSH 首页那个点击触发像素鲸鱼的彩蛋，行为对齐它的描述：
///   - 点击空白处触发一次跃出
///   - **连续点击在「像素点」和「代码字符」两种形态之间交替**
///   - 播放中的重复点击不会打断当前播放
///
/// 用 `TimelineView` + `Canvas` 手工推进动画，而不是 SwiftUI 隐式动画，
/// 这样每一帧的位移/旋转/透明度都能精确控制，也不会有图层叠加开销。
struct PixelWhaleBackground: View {

    /// 递增这个值触发一次播放（父视图点一下 +1）
    var playToken: Int = 0
    /// 整体强度，背景用的话别太抢眼
    var intensity: Double = 0.34

    @Environment(\.colorScheme) private var colorScheme
    @State private var sprite: PixelWhaleSprite?
    @State private var startedAt: Date?
    @State private var style: WhaleRenderStyle = .dots
    @State private var playTask: Task<Void, Never>?

    /// 一次跃出总时长
    private let duration: Double = 2.2

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: startedAt == nil)) { timeline in
                Canvas { context, size in
                    guard let startedAt else { return }
                    let t = timeline.date.timeIntervalSince(startedAt) / duration
                    guard t >= 0, t <= 1 else { return }
                    WhalePainter.draw(
                        in: &context,
                        size: size,
                        progress: t,
                        sprite: sprite,
                        style: style,
                        dark: colorScheme == .dark,
                        intensity: intensity
                    )
                }
            }
            .onAppear { loadSprite(for: geo.size) }
            .onChange(of: geo.size) { newSize in loadSprite(for: newSize) }
        }
        .allowsHitTesting(false)   // 背景不拦截点击，交给上层
        .onChange(of: playToken) { _ in
            play()
        }
    }

    private func loadSprite(for size: CGSize) {
        guard sprite == nil else { return }
        // 屏幕宽度越小，格子数略降，保证单格不会太碎
        let columns = size.width < 380 ? 48 : 56
        sprite = PixelWhaleSprite.load(named: "WhaleMaid", columns: columns)
    }

    private func play() {
        // 正在播放就不打断
        if let startedAt, Date().timeIntervalSince(startedAt) < duration { return }

        style = style.next
        startedAt = Date()
        playTask?.cancel()
        playTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64((duration + 0.1) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            startedAt = nil
        }
    }

}