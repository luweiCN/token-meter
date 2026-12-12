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
            case .fullWindow: return ("整窗", "Full window")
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

    func quotaHistory(dates: [Date], shortWindow: Bool, expanded: Bool) -> String {
        let title = self("历史估算", "Historical estimate")
        guard let from = dates.first, let through = dates.last else { return title }
        let calendar = Calendar(identifier: .gregorian)
        let sameDay = calendar.isDate(from, inSameDayAs: through)
        let year = expanded || !calendar.isDate(from, equalTo: .now, toGranularity: .year)
            || !calendar.isDate(from, equalTo: through, toGranularity: .year)
        let full = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .current)
            .year().month(.abbreviated).day().hour().minute()
        func stamp(_ date: Date) -> String {
            if expanded { return date.formatted(full) }
            let day: String
            if isChinese {
                let prefix = year ? "\(calendar.component(.year, from: date))/" : ""
                day = prefix + "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
            } else {
                let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .current).month(.abbreviated).day()
                day = date.formatted(year ? style.year() : style)
            }
            return shortWindow ? day + " " + self.date(date, .dateTime.hour().minute()) : day
        }
        let start = stamp(from)
        let end = sameDay && !expanded && shortWindow ? date(through, .dateTime.hour().minute()) : stamp(through)
        let range = from == through || start == end ? start : start + "–" + end
        return title + " · " + range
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

    func resetCrossesYear(_ value: Date, now: Date) -> Bool {
        !Calendar(identifier: .gregorian).isDate(value, equalTo: now, toGranularity: .year)
    }

    func resetDate(_ value: Date, now: Date, time: Bool = true, long: Bool = false) -> String {
        let otherYear = resetCrossesYear(value, now: now)
        if isChinese {
            let calendar = Calendar(identifier: .gregorian)
            let year = otherYear ? "\(calendar.component(.year, from: value)) 年 " : ""
            let month = calendar.component(.month, from: value)
            let day = calendar.component(.day, from: value)
            let date = long || otherYear ? "\(month) 月 \(day) 日" : "\(month)/\(day)"
            let clock = time ? String(format: " %02d:%02d", calendar.component(.hour, from: value),
                                     calendar.component(.minute, from: value)) : ""
            return year + date + clock
        }
        let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return date(value, otherYear ? day.year() : day) + (time ? " at " + date(value, .dateTime.hour().minute()) : "")
    }

    func resetCount(_ count: Int) -> String {
        self("\(count) 张", count == 1 ? "1 card" : "\(count) cards")
    }

    func resetNotice(_ status: CodexResetStatus) -> String {
        switch status {
        case .succeeded:
            return self("已使用一张重置卡。", "One reset card used.")
        case .nothingToReset:
            return self("当前额度无需重置，未使用重置卡。", "No reset needed. No card was used.")
        case .expired, .quotaChanged, .empty, .noCredit, .missingDetails, .stale:
            return self("这张卡已不可用，请刷新额度。", "This card is no longer available. Refresh your quota.")
        case .accountChanged, .sourceChanged:
            return self("本机 Codex 账号已变化，请重新核对。", "The Codex account on this device changed. Check it again.")
        case .offline:
            return self("无法核对重置卡，请检查网络后重试。", "Could not check reset cards. Check your connection and try again.")
        case .needsLogin, .unauthorized:
            return self("请在本机重新登录 Codex 后再试。", "Sign in to Codex again on this device, then try again.")
        case .unsupportedCLI, .unsupportedSource:
            return resetUpdate(status)
        default:
            return self("未能读取重置卡。请检查网络连接和本机 Codex 登录状态后再试。",
                        "Could not load reset cards. Check your connection and sign in to Codex on this device, then try again.")
        }
    }

    func resetUpdate(_ status: CodexResetStatus) -> String {
        let product = status == .unsupportedSource ? "TokenMeter" : "Codex CLI"
        return self("当前版本不支持用卡。\n请更新本机 \(product)。", "Card use is not supported.\nUpdate \(product) on this device.")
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
