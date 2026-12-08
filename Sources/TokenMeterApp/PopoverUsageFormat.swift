import Foundation
import TokenMeterCore

enum PopoverUsageList: String {
    case agents = "menubarAgentsExpanded"
    case models = "menubarModelsExpanded"

    static let previewCount = 5

    static func visibleCount(_ total: Int, expanded: Bool) -> Int {
        expanded ? total : min(total, previewCount)
    }

    func savedRowCount(_ total: Int) -> Int {
        Self.visibleCount(total, expanded: UserDefaults.standard.bool(forKey: rawValue))
    }
}

struct PopoverTokenAmount {
    let tokens: Int64
    var unreportedEvents: Int64 = 0

    private var isUnreported: Bool { unreportedEvents > 0 && tokens == 0 }

    var aggregateText: String { isUnreported ? "—" : UsageFormatter.compactTokensAggregated(tokens) }
    var dailyText: String { isUnreported ? "—" : UsageFormatter.compactTokens(tokens) }

    var detail: String { detail(strings: .chinese) }

    func detail(strings: MenuBarStrings) -> String {
        isUnreported ? "—" : "\(tokens.formatted(.number.locale(strings.locale))) Token"
    }
}

extension PromptCacheUsage {
    var percentText: String { percentText(strings: .chinese) }
    var detail: String { detail(strings: .chinese) }

    func percentText(strings: MenuBarStrings) -> String {
        guard let hitRate else { return strings(.noData) }
        return hitRate.formatted(.percent.locale(strings.locale).precision(.fractionLength(1)))
    }

    func detail(strings: MenuBarStrings) -> String {
        guard inputTokens > 0 else {
            return strings("未上报输入 Token，无法计算缓存命中率", "Cache hit rate unavailable without input tokens")
        }
        let format = IntegerFormatStyle<Int64>.number.locale(strings.locale)
        let counts = "\(readTokens.formatted(format)) / \(inputTokens.formatted(format))"
        return "\(strings(.cacheHit)) \(percentText(strings: strings))\n"
            + strings("缓存读取 / 输入 \(counts) Token", "Cached / input tokens \(counts)")
    }
}

extension DailyUsage {
    func estimatedCost(currency: DisplayCurrency, usdToCny: Double, strings: MenuBarStrings) -> String {
        let cost = formattedCost(currency: currency, usdToCny: usdToCny, strings: strings)
        return unknownCost > 0 && costMicros == 0 ? cost : "≈\(cost)"
    }
}
