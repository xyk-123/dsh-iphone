import SwiftUI

/// 小蓝鲸女仆跃出水面的绘制逻辑。
///
/// 抽成独立类型：视图只负责「什么时候播」，这里负责「画成什么样」，
/// 也方便用离屏渲染逐帧检查。
enum WhalePainter {

    // MARK: - 主入口

    static func draw(
        in context: inout GraphicsContext,
        size: CGSize,
        progress rawProgress: Double,
        sprite: PixelWhaleSprite?,
        style: WhaleRenderStyle,
        dark: Bool,
        intensity: Double
    ) {
        let t = min(max(rawProgress, 0), 1)
        let waterY = size.height - 48

        // 跃出弧线：起点在水面下方，中途到最高点，再落回水面
        let arc = sin(Double.pi * t)
        let spriteWidth = min(size.width * 0.50, 230)
        let cell = spriteWidth / Double(sprite?.columns ?? 56)
        let spriteHeight = cell * Double(sprite?.rows ?? 56)

        // 水线以下藏掉约三分之一，形成「从水里出来」的观感
        let restCenterY = waterY + spriteHeight * 0.30
        let peakLift = min(size.height * 0.32, 200)
        let centerX = size.width * (0.42 + 0.16 * t)
        let centerY = restCenterY - peakLift * arc

        let fade = min(1, t * 8) * min(1, (1 - t) * 6)
        let alpha = intensity * fade

        // 水面先画，精灵在水面之上
        drawWater(context: &context, size: size, waterY: waterY, progress: t, dark: dark)

        if let sprite, alpha > 0.001 {
            var spriteContext = context
            spriteContext.translateBy(x: centerX, y: centerY)
            spriteContext.rotate(by: .degrees(-5 + 9 * t))
            let scale = 0.94 + 0.08 * arc
            spriteContext.scaleBy(x: scale, y: scale)
            spriteContext.translateBy(x: -spriteWidth / 2, y: -spriteHeight / 2)

            let ink = inkColor(dark: dark, alpha: alpha)
            switch style {
            case .dots:
                drawDots(context: &spriteContext, sprite: sprite, cell: cell, ink: ink)
            case .code:
                drawCode(context: &spriteContext, sprite: sprite, cell: cell, ink: ink)
            }
        }

        drawSplash(context: &context, centerX: centerX, waterY: waterY, progress: t, dark: dark)
    }

    // MARK: - 像素点形态

    private static func drawDots(
        context: inout GraphicsContext,
        sprite: PixelWhaleSprite,
        cell: Double,
        ink: Color
    ) {
        let inset = cell * 0.14
        let size = cell - inset * 2
        for c in sprite.cells {
            let rect = CGRect(
                x: Double(c.column) * cell + inset,
                y: Double(c.row) * cell + inset,
                width: size,
                height: size
            )
            context.fill(Path(roundedRect: rect, cornerRadius: size * 0.28), with: .color(ink))
        }
    }

    // MARK: - 代码字符形态

    private static func drawCode(
        context: inout GraphicsContext,
        sprite: PixelWhaleSprite,
        cell: Double,
        ink: Color
    ) {
        // 字符笔画细，字号要压过格子才看得清；墨色也加浓一档
        let fontSize = cell * 1.75
        let shading = GraphicsContext.Shading.color(ink.opacity(1.6))

        // 每帧上千个格子，逐个 resolve 太重；按字符缓存，一次只 resolve 十几次
        var cache: [Character: GraphicsContext.ResolvedText] = [:]
        cache.reserveCapacity(WhaleGlyphs.pool.count)
        for ch in WhaleGlyphs.pool {
            var resolved = context.resolve(
                Text(String(ch))
                    .font(.system(size: fontSize, weight: .bold, design: .monospaced))
            )
            resolved.shading = shading
            cache[ch] = resolved
        }

        for c in sprite.cells {
            let glyph = WhaleGlyphs.glyph(seed: c.column * 31 + c.row * 17)
            guard let text = cache[glyph] else { continue }
            context.draw(
                text,
                at: CGPoint(
                    x: (Double(c.column) + 0.5) * cell,
                    y: (Double(c.row) + 0.5) * cell
                )
            )
        }
    }

    // MARK: - 水面

    private static func drawWater(
        context: inout GraphicsContext,
        size: CGSize,
        waterY: Double,
        progress t: Double,
        dark: Bool
    ) {
        let base = dark ? Color.white : Color.black
        let lineAlpha = 0.09 * min(1, t * 4) * min(1, (1 - t) * 4)
        guard lineAlpha > 0.001 else { return }

        var line = Path()
        line.move(to: CGPoint(x: 0, y: waterY))
        line.addLine(to: CGPoint(x: size.width, y: waterY))
        context.stroke(line, with: .color(base.opacity(lineAlpha)), lineWidth: 1)

        let rippleT = min(1, t * 2.2)
        for (index, _) in [0, 1].enumerated() {
            let phase = max(0, rippleT - Double(index) * 0.2)
            guard phase > 0 else { continue }
            let radius = size.width * 0.10 + size.width * 0.42 * phase
            let alpha = lineAlpha * 2.4 * (1 - phase)
            guard alpha > 0.001 else { continue }
            let rect = CGRect(
                x: size.width * 0.5 - radius,
                y: waterY - radius * 0.15,
                width: radius * 2,
                height: radius * 0.30
            )
            context.stroke(
                Path(ellipseIn: rect),
                with: .color(base.opacity(alpha)),
                lineWidth: 1
            )
        }
    }

    // MARK: - 水花

    private static func drawSplash(
        context: inout GraphicsContext,
        centerX: Double,
        waterY: Double,
        progress t: Double,
        dark: Bool
    ) {
        // 落水瞬间才溅
        let phase = max(0, (t - 0.66) / 0.34)
        guard phase > 0, phase < 1 else { return }
        let alpha = 0.24 * (1 - phase)
        guard alpha > 0.001 else { return }

        let base = dark ? Color.white : Color.black
        var seed: UInt64 = 20_241_127
        for _ in 0..<12 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let r1 = Double((seed >> 33) & 0xFFFF) / 65535
            let r2 = Double((seed >> 11) & 0xFFFF) / 65535
            let dx = (r1 - 0.5) * 140 * phase
            let dy = -(r2 * 30) * (1 - phase) - 3
            context.fill(
                Path(ellipseIn: CGRect(x: centerX + dx, y: waterY + dy, width: 2.2, height: 2.2)),
                with: .color(base.opacity(alpha))
            )
        }
    }

    // MARK: - 墨色

    /// 背景水印用的墨色：浅色模式下压暗成蓝灰，深色模式下提亮成浅蓝
    static func inkColor(dark: Bool, alpha: Double) -> Color {
        if dark {
            return Color(red: 0.62, green: 0.76, blue: 1.0).opacity(alpha)
        } else {
            return Color(red: 0.20, green: 0.28, blue: 0.45).opacity(alpha)
        }
    }
}