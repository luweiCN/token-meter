import SwiftUI
import UIKit

enum MeterColors {
    static let canvas = desktop(\.background)
    static let surface = desktop(\.surface)
    static let text = desktop(\.text)
    static let title = adaptive(0xeff7ff, CoolnightPalette.light.title)
    static let muted = adaptive(0x86a7c0, CoolnightPalette.light.axis)
    static let line = adaptive(0x18364c, CoolnightPalette.light.border)
    static let edge = adaptive(0x2b5871, 0xb9d2e3)
    static let raised = adaptive(0x09253b, CoolnightPalette.light.inset)
    static let hero = adaptive(0x072338, CoolnightPalette.light.surface)
    static let heroEdge = adaptive(0x24546e, 0xb9d2e3)
    static let token = adaptive(CoolnightPalette.dark.chart, CoolnightPalette.light.accent)
    static let cost = adaptive(0xb4aeff, CoolnightPalette.light.cost)
    static let tokenBar = adaptive(0x255f7c, 0x85b7cf)
    static let costBar = adaptive(0x5a518b, 0xb7aee7)
    static let selection = adaptive(0x0e3146, 0xdceef8)
    static let primary = desktop(\.chart)
    static let onPrimary = adaptive(0x011423, CoolnightPalette.light.title)
    static let warning = adaptive(0xffcc7a, 0x795100)
    static let warningFill = adaptive(0x36291f, 0xfff2d7)
    static let success = adaptive(0x77dfc1, 0x00654e)
    static let successFill = adaptive(0x0c302e, 0xe1f5ef)
    static let danger = adaptive(0xff9c98, 0xa52d32)
    static let dangerFill = adaptive(0x38252e, 0xfdecef)

    static func activity(_ tokens: Int64, dark: Bool) -> (fill: Color, ink: Color) {
        let band = CoolnightPalette.activityBands.last { tokens >= $0.minimumTokens }
        let rgb = dark ? band?.dark : band?.light
        guard let rgb else { return (raised, title) }
        func linear(_ shift: Int) -> Double {
            let value = Double((rgb >> shift) & 0xff) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        return (Color(uiColor: color(rgb)), luminance > 0.179 ? .black : .white)
    }

    private static func desktop(_ key: KeyPath<CoolnightPalette, UInt32>) -> Color {
        adaptive(CoolnightPalette.dark[keyPath: key], CoolnightPalette.light[keyPath: key])
    }

    private static func adaptive(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(uiColor: UIColor { trait in color(trait.userInterfaceStyle == .dark ? dark : light) })
    }

    private static func color(_ rgb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1
        )
    }
}
