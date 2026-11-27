import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 把「小蓝鲸女仆」图标降采样成**二值剪影**。
///
/// 一开始试过保留原色，但 40×40 的彩色网格里角色内部细节全变成噪点，
/// 完全认不出是谁。改成只取剪影、统一着色之后，呆毛、头饰、尾巴的轮廓都清晰了，
/// 也更适合当背景水印。
struct PixelWhaleSprite {

    struct Cell {
        let column: Int
        let row: Int
    }

    let columns: Int
    let rows: Int
    /// 剪影内（非白底）的格子
    let cells: [Cell]

    /// 从资产目录里的图生成剪影
    static func load(named name: String = "WhaleMaid", columns: Int = 56) -> PixelWhaleSprite? {
        #if canImport(UIKit)
        guard let image = UIImage(named: name), let cg = image.cgImage else { return nil }
        return build(from: cg, columns: columns)
        #else
        return nil
        #endif
    }

    /// 直接从 CGImage 构建（离屏渲染验证用）
    static func build(from cg: CGImage, columns: Int) -> PixelWhaleSprite? {
        let side = columns
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        var buffer = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &buffer,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        var cells: [Cell] = []
        cells.reserveCapacity(side * side / 2)

        for row in 0..<side {
            for col in 0..<side {
                let offset = (row * side + col) * 4
                let r = Double(buffer[offset]) / 255
                let g = Double(buffer[offset + 1]) / 255
                let b = Double(buffer[offset + 2]) / 255
                let a = Double(buffer[offset + 3]) / 255

                // 白底与过淡的边缘当作剪影外
                let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
                if a < 0.35 || luminance > 0.86 { continue }

                cells.append(Cell(column: col, row: row))
            }
        }

        guard !cells.isEmpty else { return nil }
        return PixelWhaleSprite(columns: side, rows: side, cells: cells)
    }
}

// MARK: - 绘制形态

/// 连续点击时交替的两种形态，对应 DSH 首页彩蛋的「像素点 / 代码字符」
enum WhaleRenderStyle: CaseIterable {
    case dots
    case code

    var next: WhaleRenderStyle {
        self == .dots ? .code : .dots
    }

    var label: String {
        self == .dots ? "像素" : "代码"
    }
}

/// 代码字符池：看着像代码的符号
enum WhaleGlyphs {
    static let pool: [Character] = Array("{}()<>/;=*#!~^&|_-+:")
    static func glyph(seed: Int) -> Character {
        pool[abs(seed) % pool.count]
    }
}