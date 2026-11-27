import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 应用内的动态色。
///
/// 默认服务端要用「黄色」标记，但纯 `Color.yellow` 在白底上几乎看不清，
/// 所以按明暗模式分别给一个可读的黄色。
enum DSHColor {

    /// 默认服务端标记色：浅色下深金（可读），深色下亮黄
    static var defaultServer: Color {
        #if canImport(UIKit)
        return Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0.98, green: 0.82, blue: 0.28, alpha: 1.0)
            } else {
                return UIColor(red: 0.69, green: 0.50, blue: 0.02, alpha: 1.0)
            }
        })
        #else
        return Color(red: 0.69, green: 0.50, blue: 0.02)
        #endif
    }
}

// MARK: - 外观模式

/// 深浅色：自动跟随系统 / 强制浅色 / 强制深色
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "自动"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

    /// 传给 `preferredColorScheme`；nil 表示跟随系统
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
