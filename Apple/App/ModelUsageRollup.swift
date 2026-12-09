import Foundation
import SwiftUI

enum ModelVendor: String {
    case openAI = "OpenAI"
    case anthropic = "Anthropic"
    case google = "Google"
    case xAI = "XAI"
    case alibabaCloud = "AlibabaCloud"
    case deepSeek = "DeepSeek"
    case zhipu = "Zhipu"
    case moonshot = "Moonshot"
    case miniMax = "MiniMax"
    case meta = "Meta"
    case mistral = "Mistral"

    var indicator: Color {
        switch self {
        case .anthropic: MeterColors.anthropic
        case .openAI: MeterColors.openAI
        case .google: MeterColors.google
        default: MeterColors.muted
        }
    }

    var name: String {
        switch self {
        case .xAI: "xAI"
        case .alibabaCloud: tr("阿里云")
        case .zhipu: tr("智谱")
        case .moonshot: tr("月之暗面")
        default: rawValue
        }
    }

    func mark(size: CGFloat) -> some View {
        Image("ModelVendor" + rawValue)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(MeterColors.title)
            .accessibilityHidden(true)
    }
}

enum ModelSelection: Hashable {
    case agent(String)
    case model(String)

    var title: String {
        let key: String
        switch self {
        case .agent(let id): key = id.split(separator: "\u{0}", maxSplits: 1).last.map(String.init) ?? id
        case .model(let id): key = id
        }
        return key == ModelNameNormalizer.unknown ? tr("未识别模型") : key
    }

    func matches(_ row: UsageReport.Model) -> Bool {
        switch self {
        case .agent(let id): return row.id == id
        case .model(let id): return ModelUsageRollup.key(row.model) == id
        }
    }

    func entry(in models: [UsageReport.Model]) -> RankEntry? {
        switch self {
        case .agent(let id):
            return models.first { $0.id == id }.map(RankEntry.init)
        case .model(let id):
            let rows = models.filter { ModelUsageRollup.key($0.model) == id }
            return rows.isEmpty ? nil : ModelUsageRollup.entry(id, rows: rows)
        }
    }
}

enum ModelUsageRollup {
    static func entries(_ models: [UsageReport.Model]) -> [RankEntry] {
        Dictionary(grouping: models) { key($0.model) }
            .map { entry($0.key, rows: $0.value) }
            .sorted { lhs, rhs in
                lhs.totals.tokens == rhs.totals.tokens ? lhs.id < rhs.id : lhs.totals.tokens > rhs.totals.tokens
            }
    }

    static func key(_ raw: String) -> String {
        let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonical = ModelNameNormalizer.canonical(raw)
        return vendor(canonical) != nil || !raw.contains("/") ? canonical : raw
    }

    static func entry(_ id: String, rows: [UsageReport.Model]) -> RankEntry {
        let totals = rows.reduce(into: UsageTotals.zero) { totals, row in
            totals = totals.adding(RankEntry(row).totals)
        }
        let source = vendor(id)
        let agents = Set(rows.map { ProviderNames.label($0.agent) }).sorted().joined(separator: " / ")
        return RankEntry(id: id, name: ModelSelection.model(id).title,
                         subtitle: agents.isEmpty ? nil : agents, mark: source.map(RankEntry.Mark.vendor),
                         totals: totals, cacheHit: UsageText.cacheHit(rows))
    }

    private static let families: [(vendor: ModelVendor, prefixes: [String])] = [
        (.openAI, ["gpt-", "chatgpt-", "codex-", "o1-", "o3-", "o4-"]),
        (.anthropic, ["claude-"]),
        (.google, ["gemini-", "gemma-"]),
        (.xAI, ["grok-"]),
        (.alibabaCloud, ["qwen-", "qwen2", "qwen3", "qwen4", "qwq-"]),
        (.deepSeek, ["deepseek-"]),
        (.zhipu, ["glm-", "chatglm"]),
        (.moonshot, ["kimi-", "moonshot-"]),
        (.miniMax, ["minimax-"]),
        (.meta, ["llama-", "llama2-", "llama3-"]),
        (.mistral, ["mistral-", "ministral-", "codestral-", "devstral-", "magistral-", "pixtral-", "voxtral-"])
    ]

    static func vendor(_ model: String) -> ModelVendor? {
        if model == "o1" || model == "o3" || model == "o4" { return .openAI }
        return families.first { $0.prefixes.contains(where: model.hasPrefix) }?.vendor
    }
}
