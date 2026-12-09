import SwiftUI
import UIKit

enum MeterColors {
    static let canvas = adaptive(MeterPalette.canvas)
    static let sidebar = adaptive(MeterPalette.sidebar)
    static let surface = adaptive(MeterPalette.surface)
    static let raised = adaptive(MeterPalette.raised)
    static let selection = adaptive(MeterPalette.selection)
    static let line = adaptive(MeterPalette.line)
    static let edge = adaptive(MeterPalette.edge)
    static let text = adaptive(MeterPalette.text)
    static let secondary = adaptive(MeterPalette.secondary)
    static let muted = adaptive(MeterPalette.muted)
    static let token = adaptive(MeterPalette.token)
    static let primary = adaptive(MeterPalette.primary)
    static let onPrimary = adaptive(MeterPalette.onPrimary)
    static let cost = adaptive(MeterPalette.cost)
    static let costFill = adaptive(MeterPalette.costFill)
    static let tokenBar = adaptive(MeterPalette.tokenBar)
    static let costBar = adaptive(MeterPalette.costBar)
    static let success = adaptive(MeterPalette.success)
    static let successFill = adaptive(MeterPalette.successFill)
    static let warning = adaptive(MeterPalette.warning)
    static let warningFill = adaptive(MeterPalette.warningFill)
    static let danger = adaptive(MeterPalette.danger)
    static let dangerFill = adaptive(MeterPalette.dangerFill)
    static let anthropic = adaptive(MeterPalette.anthropic)
    static let openAI = adaptive(MeterPalette.openAI)
    static let google = adaptive(MeterPalette.google)
    static let title = text
    static let hero = surface
    static let heroEdge = edge

    static func provider(_ provider: String) -> Color {
        switch provider {
        case "anthropic", "claude", "claude-code": anthropic
        case "openai", "codex": openAI
        case "google", "antigravity", "antigravity-cli": google
        default: muted
        }
    }

    static func activity(_ tokens: Int64, dark: Bool) -> (fill: Color, ink: Color) {
        guard tokens > 0 else {
            let zero = MeterPalette.activityBands[0]
            return (Color(uiColor: color(dark ? zero.dark : zero.light)), muted)
        }
        let band = MeterPalette.activityBands.last { tokens >= $0.minimumTokens }
        let rgb = dark ? band?.dark : band?.light
        guard let rgb else { return (raised, title) }
        func linear(_ shift: Int) -> Double {
            let value = Double((rgb >> shift) & 0xff) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        return (Color(uiColor: color(rgb)), luminance > 0.179 ? .black : .white)
    }

    private static func adaptive(_ pair: (dark: MeterPalette.Color, light: MeterPalette.Color)) -> Color {
        Color(uiColor: UIColor { trait in
            let value = trait.userInterfaceStyle == .dark ? pair.dark : pair.light
            return color(value.rgb, opacity: value.opacity)
        })
    }

    private static func color(_ rgb: UInt32, opacity: Double = 1) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: opacity
        )
    }
}

enum MeterTone {
    case neutral, accent, warning, success, danger

    var ink: Color {
        switch self {
        case .neutral: MeterColors.muted
        case .accent: MeterColors.token
        case .warning: MeterColors.warning
        case .success: MeterColors.success
        case .danger: MeterColors.danger
        }
    }

    var fill: Color {
        switch self {
        case .neutral: MeterColors.raised
        case .accent: MeterColors.selection
        case .warning: MeterColors.warningFill
        case .success: MeterColors.successFill
        case .danger: MeterColors.dangerFill
        }
    }
}

func quotaTone(_ window: UsageReport.Quota.Window, at date: Date) -> MeterTone {
    switch QuotaHealth(window, at: date) {
    case .neutral: .neutral
    case .danger: .danger
    case .warning: .warning
    case .success: .success
    }
}

struct QuotaMeter: View {
    let fraction: Double
    let ink: Color
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            let width = fraction.isFinite ? min(1, max(0, fraction)) * geometry.size.width : 0
            Capsule()
                .fill(MeterColors.raised)
                .overlay(alignment: .leading) {
                    Capsule().fill(ink).frame(width: width)
                }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
