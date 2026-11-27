import SwiftUI

// MARK: - 气泡形状

/// 聊天气泡：四角独立圆角，尾巴那一角收小，形成 QQ 那种指向感
struct BubbleShape: Shape {
    /// 尾巴在右下方（自己发的消息）
    let tailOnRight: Bool
    var radius: CGFloat = 16
    var tailRadius: CGFloat = 5

    func path(in rect: CGRect) -> Path {
        let tl = radius
        let tr = radius
        let br = tailOnRight ? tailRadius : radius
        let bl = tailOnRight ? radius : tailRadius

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))

        // 上边 → 右上角
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addArc(
            center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr),
            radius: tr,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )

        // 右边 → 右下角
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        path.addArc(
            center: CGPoint(x: rect.maxX - br, y: rect.maxY - br),
            radius: br,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )

        // 下边 → 左下角
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        path.addArc(
            center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl),
            radius: bl,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )

        // 左边 → 左上角
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        path.addArc(
            center: CGPoint(x: rect.minX + tl, y: rect.minY + tl),
            radius: tl,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )

        path.closeSubpath()
        return path
    }
}

