import SwiftUI
import UIKit

/// 地球在日间和夜间模式下的配色与光照。
struct GlobePalette: Equatable {
    let ocean: UIColor
    let land: UIColor
    // 为 nil 时不显示光晕。
    let glow: UIColor?
    // 航线和机场圆点外圈的颜色，为 nil 时使用用户选择的主题颜色。
    let route: Color?
    // 需要减淡的航线与这个颜色混合；为 nil 时改用半透明。
    let fadedRouteBase: UIColor?
    // 沿选中航线移动的圆点。
    let movingDot: UIColor
    let label: UIColor
    let labelShadow: UIColor
    // 来自相机左上方的光，数值越大明暗对比越强。
    let lightIntensity: Float
    // 四周环境光的强弱，每加 1 亮度翻倍。
    let ambientExponent: Float
    // 球面自身的亮度，背光处也至少有这么亮；1 表示与设定的颜色一样亮。
    let surfaceBrightness: Float

    static let night = GlobePalette(
        ocean: UIColor(red: 0.035, green: 0.04, blue: 0.055, alpha: 1),
        land: UIColor(red: 0.25, green: 0.26, blue: 0.29, alpha: 1),
        glow: UIColor(red: 0.72, green: 0.74, blue: 0.95, alpha: 1),
        route: nil,
        fadedRouteBase: nil,
        movingDot: .white,
        label: .white,
        labelShadow: UIColor.black.withAlphaComponent(0.8),
        lightIntensity: 2_200,
        ambientExponent: -1.5,
        surfaceBrightness: 0
    )

    /// 明亮的天蓝海洋、浅薄荷绿陆地和近黑色航线，参考 Dots of Life 日间模式的地球配色。
    static let day = GlobePalette(
        ocean: dayOcean,
        land: UIColor(red: 0.87, green: 0.94, blue: 0.83, alpha: 1),
        // 地球画面的背景透明，半透明的内容会与浅色页面叠加后发白，所以日间不用光晕和半透明航线。
        glow: nil,
        route: Color(red: 0.07, green: 0.08, blue: 0.13),
        fadedRouteBase: dayOcean,
        // 在黑色航线、天蓝海洋和浅绿陆地上都清楚。
        movingDot: UIColor(red: 1.00, green: 0.42, blue: 0.10, alpha: 1),
        label: UIColor(red: 0.07, green: 0.08, blue: 0.13, alpha: 1),
        labelShadow: UIColor.white.withAlphaComponent(0.8),
        // 光照比夜间弱、表面自身更亮，明暗过渡柔和，接近平涂的浅色效果。
        lightIntensity: 1_400,
        ambientExponent: -0.7,
        surfaceBrightness: 0.5
    )

    private static let dayOcean = UIColor(red: 0.50, green: 0.82, blue: 0.97, alpha: 1)

    static func palette(for scheme: ColorScheme) -> GlobePalette { scheme == .dark ? .night : .day }
}
