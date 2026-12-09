import SwiftUI
import TokenMeterCore

struct MenuBarStrings: Equatable {
    enum Key: String, CaseIterable {
        case cost, sessions, cacheHit, noData, models, devices, openApp, retry, unknown
        case remaining, used, total, quotaEstimate, fullWindow, quotaCredits, quotaExhausted

        var text: (chinese: String, english: String) {
            switch self {
            case .cost: return ("花费", "Cost")
            case .sessions: return ("会话", "Sessions")
            case .cacheHit: return ("缓存命中", "Cache hit")
            case .noData: return ("暂无数据", "No data")
            case .models: return ("模型", "Models")
            case .devices: return ("设备", "Devices")
            case .openApp: return ("打开应用", "Open App")
            case .retry: return ("重试", "Retry")
            case .unknown: return ("未知", "Unknown")
            case .remaining: return ("剩余", "Remaining")
            case .used: return ("已用", "Used")
            case .total: return ("总额", "Total")
            case .quotaEstimate: return ("预计", "Est.")
            case .fullWindow: return ("整窗", "Full")
            case .quotaCredits: return ("积分", "Credits")
            case .quotaExhausted: return ("已用尽", "Used up")
            }
        }
    }

    static let chinese = Self(language: .zhCN)
    let isChinese: Bool

    init(language: AppLanguage, preferredLanguages: [String] = Locale.preferredLanguages) {
        switch language {
        case .zhCN: isChinese = true
        case .en: isChinese = false
        case .system: isChinese = preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        }
    }

    var locale: Locale { Locale(identifier: isChinese ? "zh_CN" : "en_US") }

    func callAsFunction(_ key: Key) -> String {
        let text = key.text
        return self(text.chinese, text.english)
    }

    func callAsFunction(_ chinese: String, _ english: String) -> String {
        isChinese ? chinese : english
    }

    func date(_ date: Date, _ style: Date.FormatStyle) -> String {
        date.formatted(style.locale(locale))
    }

    func sessions(_ count: Int) -> String {
        self("\(count) 个会话", "\(count) \(count == 1 ? "session" : "sessions")")
    }

    func quotaComparison(_ comparison: PopoverQuotaComparison) -> String {
        let delta = (comparison.deltaPercent / 100).formatted(
            .percent.locale(locale).precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false))
        )
        if !comparison.isStable {
            let rounds = comparison.referenceRounds
            return self("较近 \(rounds) 轮 \(delta)", "\(delta) vs \(rounds)-round avg.")
        }
        return self("稳定 \(delta)", "Stable \(delta)")
    }

    // 快照的稳定额度标签之外，保留提供商和用户输入的原文。
    func quotaLabel(_ label: String) -> String {
        guard !isChinese else { return label }
        switch label {
        case "用量": return "Usage"
        case "累计": return "Total"
        case "余额": return "Balance"
        case "套餐": return "Plan"
        case "加购": return "Add-on"
        case "组织包": return "Organization"
        case "账户资金": return "Account funds"
        case "套餐预算": return "Plan budget"
        case "按量花费": return "On-demand spend"
        case "预付余额": return "Prepaid balance"
        default: return label
        }
    }

    func resetCreditLifetime(_ item: ResetCreditDisplayItem, now: Date) -> String {
        if isChinese { return item.remainingText }
        let remaining = item.credit.expiresAt.map { $0.timeIntervalSince(now) }
        switch ResetCreditDisplay.remainingLifetime(remainingSeconds: remaining) {
        case .unknown: return "—"
        case .expired: return "Expired"
        case .underOneMinute: return "<1m left"
        case let .minutes(minutes): return "\(minutes)m left"
        case let .hours(hours, minutes):
            return minutes > 0 ? "\(hours)h \(minutes)m left" : "\(hours)h left"
        case let .days(days, hours):
            return hours > 0 ? "\(days)d \(hours)h left" : "\(days)d left"
        }
    }
}

private struct MenuBarStringsKey: EnvironmentKey {
    static let defaultValue = MenuBarStrings(language: .system)
}

extension EnvironmentValues {
    var menuBarStrings: MenuBarStrings {
        get { self[MenuBarStringsKey.self] }
        set { self[MenuBarStringsKey.self] = newValue }
    }
}
