import SwiftUI

struct QuotaPlanRequest: Encodable, Sendable {
    let provider: String
    let account: String
    let window: String?
    let balance: Bool
    let plan: LocalQuotaPlan.Definition?

    fileprivate init(_ target: QuotaPlanTarget, plan: LocalQuotaPlan.Definition? = nil) {
        provider = target.provider
        account = target.account
        window = target.window
        balance = target.window == nil && !target.account.isEmpty
        self.plan = plan
    }
}

struct QuotaPlanResponse: Decodable, Sendable {
    struct Model: Decodable, Identifiable, Sendable {
        let id: String
        let label: String
    }

    let models: [Model]
    let budgetMicros: Int64?
    let estimate: QuotaModelPlan?
}

struct LocalQuotaPlan: Codable, Hashable, Identifiable, Sendable {
    static let storageKey = "mobile-quota-plans"

    struct Definition: Codable, Sendable {
        let id: UUID
        let name: String
        let entries: [Entry]
    }

    struct Entry: Codable, Hashable, Sendable {
        enum Mode: String, Codable, CaseIterable, Sendable {
            case share, tokens
            var label: String { self == .share ? "预算比例" : "Token 数量" }
            var unit: String { self == .share ? "%" : "M Token" }
            var scale: Double { self == .share ? 100 : 1_000_000 }
        }

        let modelId: String
        let mode: Mode
        let quantity: Int64?
    }

    struct Configuration: Codable, Hashable, Sendable {
        let target: QuotaPlanTarget
        let entries: [Entry]
    }

    let source: String
    let id: UUID
    let name: String
    let configurations: [Configuration]
    var isDefault: Bool

    var provider: String? { configurations.first?.target.provider }

    init(source: String, id: UUID, name: String, configurations: [Configuration], isDefault: Bool = false) {
        self.source = source
        self.id = id
        self.name = name
        self.configurations = configurations
        self.isDefault = isDefault
    }

    private enum CodingKeys: String, CodingKey { case source, id, name, configurations, isDefault, target, definition }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        source = try values.decode(String.self, forKey: .source)
        isDefault = try values.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
        if let configurations = try values.decodeIfPresent([Configuration].self, forKey: .configurations) {
            id = try values.decode(UUID.self, forKey: .id)
            name = try values.decode(String.self, forKey: .name)
            self.configurations = configurations
        } else {
            let definition = try values.decode(Definition.self, forKey: .definition)
            id = definition.id
            name = definition.name
            configurations = [Configuration(target: try values.decode(QuotaPlanTarget.self, forKey: .target), entries: definition.entries)]
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(source, forKey: .source)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(configurations, forKey: .configurations)
        if isDefault { try values.encode(isDefault, forKey: .isDefault) }
    }

    static func read(_ data: Data) -> [Self] {
        (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }

    func configuration(for quota: UsageReport.Quota, window: UsageReport.Quota.Window) -> Configuration? {
        let target = QuotaPlanTarget(provider: quota.provider, account: quota.account, window: window.id,
                                     title: quota.displayName(for: window))
        let config = configurations.first { config in
            let saved = config.target
            return saved.provider == target.provider && saved.window != nil && saved.pool == target.pool &&
                (saved.account == target.account || quota.legacyAccounts?.contains(saved.account) == true)
        }
        return config.map { Configuration(target: target, entries: $0.entries) }
    }
}

struct QuotaPlanTarget: Codable, Hashable, Identifiable, Sendable {
    let provider: String
    let account: String
    let window: String?
    let title: String
    var id: [String] { [provider, account, window ?? ""] }
    var isProviderOnly: Bool { account.isEmpty }
    fileprivate var pool: AntigravityQuotaPool? { provider == "antigravity" ? .init(window: window) : nil }
    fileprivate var windowTitle: String { pool == nil ? title : window?.hasSuffix("-weekly") == true ? "7d" : "5h" }
}

private struct QuotaPlanAccount: Identifiable {
    let id: String
    let title: String
    let aliases: [String]
    let targets: [QuotaPlanTarget]

    func reference(for pool: AntigravityQuotaPool?, saved: QuotaPlanTarget? = nil) -> QuotaPlanTarget? {
        targets.first { target in
            target.pool == pool && (saved == nil || (target.window == nil) == (saved?.window == nil))
        }
    }
}

private struct QuotaPlanChoice: Identifiable {
    let id: String
    let accounts: [QuotaPlanAccount]

    var title: String { ProviderNames.label(id) }
    var isAntigravity: Bool { id == "antigravity" }

    func account(for plan: LocalQuotaPlan) -> QuotaPlanAccount? {
        guard let saved = plan.configurations.first?.target else { return accounts.first }
        if let exact = accounts.first(where: { $0.id == saved.account }) { return exact }
        let aliases = accounts.filter { $0.aliases.contains(saved.account) }
        if !aliases.isEmpty { return aliases.count == 1 ? aliases.first : nil }
        return accounts.count == 1 && accounts[0].id != "" ? accounts[0] : nil
    }

    static func available(in snapshot: UsageSnapshot?) -> [Self] {
        guard let report = snapshot?.report else { return [] }
        let accounts = report.quotaAccounts
        let now = Date()
        var byProvider: [String: [QuotaPlanAccount]] = [:]
        for quota in accounts {
            let windows = (quota.windows ?? []).sorted { windowRank($0, in: quota, at: now) < windowRank($1, in: quota, at: now) }
            var targets = windows.map { window in
                QuotaPlanTarget(provider: quota.provider, account: quota.account, window: window.id,
                                title: quota.displayName(for: window))
            }
            if quota.provider == "antigravity" {
                targets.removeAll { $0.pool == nil }
            } else if quota.isCreditBalance, quota.balance != nil {
                targets.append(QuotaPlanTarget(provider: quota.provider, account: quota.account, window: nil, title: "积分余额"))
            }
            guard !targets.isEmpty else { continue }
            let title = UsageReport.quotaOrdinal(quota, among: accounts) ?? "当前账号"
            byProvider[quota.provider, default: []].append(.init(id: quota.account, title: title,
                                                          aliases: quota.legacyAccounts ?? [], targets: targets))
        }
        for provider in report.planningProviders ?? [] where byProvider[provider] == nil {
            let target = QuotaPlanTarget(provider: provider, account: "", window: nil, title: "按模型计算")
            byProvider[provider] = [.init(id: "", title: target.title, aliases: [], targets: [target])]
        }
        return byProvider.keys.sorted { ProviderNames.label($0).localizedStandardCompare(ProviderNames.label($1)) == .orderedAscending }
            .map { Self(id: $0, accounts: byProvider[$0] ?? []) }
    }

    static func forPlan(_ plan: LocalQuotaPlan, choices: [Self], online: Bool) -> Self {
        let provider = plan.provider ?? ""
        guard let saved = plan.configurations.first?.target else { return Self(id: provider, accounts: []) }
        if online && !saved.isProviderOnly {
            return choices.first(where: { $0.id == provider }) ?? Self(id: provider, accounts: [])
        }
        let account = QuotaPlanAccount(id: saved.account, title: saved.title, aliases: [], targets: plan.configurations.map(\.target))
        return Self(id: provider, accounts: [account])
    }

    private static func windowRank(_ window: UsageReport.Quota.Window, in quota: UsageReport.Quota, at date: Date) -> Int {
        let stale = window.hasReset(at: date) ? 4 : 0
        let modelSpecific = window.id.hasPrefix("claude-weekly-") || window.id.hasPrefix("claude-seven_day_") ? 2 : 0
        return stale + modelSpecific + (quota.shortWindow(window) == "7d" ? 0 : 1)
    }
}

enum QuotaPlanPreviewResult {
    case estimate(QuotaModelPlan)
    case unavailable(String)
}

extension MobileModel {
    func estimateQuotaPlan(source: String, id: UUID, name: String, configuration: LocalQuotaPlan.Configuration) async throws -> QuotaModelPlan? {
        let definition = LocalQuotaPlan.Definition(id: id, name: name, entries: configuration.entries)
        let response = try await previewQuotaPlan(source: source, request: QuotaPlanRequest(configuration.target, plan: definition))
        return response.estimate
    }
}

struct QuotaPlanningPage: View {
    private struct Editor: Identifiable {
        let id = UUID()
        let plan: LocalQuotaPlan
        let choices: [QuotaPlanChoice]
        let isNew: Bool
    }

    private struct Preview: Equatable {
        let plan: LocalQuotaPlan
        let configurations: [LocalQuotaPlan.Configuration]
        let observed: Date?
        let online: Bool
        let retry: Int
    }

    let model: MobileModel
    let layout: MobileLayout
    @AppStorage(LocalQuotaPlan.storageKey) private var data = Data()
    @Environment(\.dynamicTypeSize) private var type
    @State private var selectedProvider: String?
    @State private var selection: UUID?
    @State private var editor: Editor?
    @State private var removing: LocalQuotaPlan?
    @State private var results: [[String]: QuotaPlanPreviewResult] = [:]
    @State private var loaded: Preview?
    @State private var retry = 0

    var body: some View {
        let plans = LocalQuotaPlan.read(data)
        let providers = Array(Set(plans.compactMap(\.provider))).sorted()
        let provider = selectedProvider.flatMap { providers.contains($0) ? $0 : nil } ?? plans.first?.provider
        let providerPlans = plans.filter { $0.provider == provider }
        let plan = providerPlans.first { $0.id == selection } ??
            providerPlans.first { $0.isDefault && $0.source == model.snapshot?.sourceID } ?? providerPlans.first
        let choices = QuotaPlanChoice.available(in: model.snapshot)
        let online = plan?.source == model.snapshot?.sourceID && model.snapshot?.offlineSince == nil
        let choice = plan.map { QuotaPlanChoice.forPlan($0, choices: choices, online: online) }
        let request = plan.flatMap { plan in choice.map { preview(plan, choice: $0, online: online) } }
        MeterScroll(layout: layout) {
            SourceNotice(model: model)
            if model.awaitsFirstReading {
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .rows(3))
            } else {
                MeterSection(title: "我的方案") {
                    Button("新建方案", systemImage: "plus") {
                        guard let source = model.snapshot?.sourceID, !choices.isEmpty else { return }
                        editor = Editor(plan: LocalQuotaPlan(source: source, id: UUID(), name: "", configurations: []),
                                        choices: choices, isNew: true)
                    }
                    .modifier(MeterAction(.link))
                    .disabled(choices.isEmpty)
                    .accessibilityIdentifier("quota-plan-new")
                }
                if let plan, let provider, let choice, let request {
                    planControls(plan, provider: provider, providers: providers, providerPlans: providerPlans, choice: choice, plans: plans)
                    let account = choice.account(for: plan)
                    let singleReference = choice.isAntigravity ? nil : request.configurations.first?.target.windowTitle
                    HStack(spacing: 6) {
                        AgentBrandMark(providerId: provider, size: 15)
                        MeterMeta([choice.title, choice.accounts.count > 1 ? account?.title : nil, singleReference].compactMap { $0 }.joined(separator: " · "))
                    }
                    if !online {
                        MeterNotice("暂未取得估算", "连接此方案原来的来源后可查看估算。")
                    } else if account == nil {
                        if choice.accounts.isEmpty {
                            MeterNotice("暂无参考额度", "来源还没有此供应商的额度读数。")
                        } else {
                            MeterNotice(title: "请选择参考账号", message: "此供应商有多个账号。选一个账号继续估算。") {
                                Button("选择账号") { editor = Editor(plan: plan, choices: [choice], isNew: false) }
                                    .modifier(MeterAction(.link))
                            }
                        }
                    } else if choice.isAntigravity {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(AntigravityQuotaPool.allCases, id: \.self) { pool in
                                if pool != .gemini { MeterDivider() }
                                let target = request.configurations.first { $0.target.pool == pool }?.target
                                HStack {
                                    MeterSection(pool.title)
                                    Spacer()
                                    if let target { MeterMeta(target.windowTitle) }
                                }
                                if plan.configurations.contains(where: { $0.target.pool == pool }) {
                                    result(for: target, request: request)
                                } else {
                                    MeterMeta("尚未配置模型")
                                }
                            }
                        }
                        .modifier(MeterCard(hero: true))
                    } else {
                        result(for: request.configurations.first?.target, request: request).modifier(MeterCard(hero: true))
                    }
                } else {
                    MeterNotice("暂无方案", choices.isEmpty ? "连接额度来源后可创建方案。"
                                : "选择供应商和模型后，可按目标 Token 数量或参考额度预估 API 费用。")
                }
            }
        }
        .navigationTitle("额度预估")
        .task(id: request) {
            await read(request)
        }
        .sheet(item: $editor) { editor in
            NavigationStack {
                if editor.isNew {
                    MeterScroll(layout: layout) {
                        VStack(spacing: 4) {
                            ForEach(editor.choices) { choice in
                                if choice.id != editor.choices.first?.id { MeterDivider() }
                                NavigationLink(value: choice.id) {
                                    HStack(spacing: 10) {
                                        AgentBrandMark(providerId: choice.id, size: 20)
                                        Text(choice.title).font(.subheadline.weight(.semibold))
                                        Spacer(minLength: 8)
                                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                                            .foregroundStyle(MeterColors.muted).accessibilityHidden(true)
                                    }
                                    .frame(minHeight: 44).contentShape(.rect)
                                }
                                .buttonStyle(MeterCardPressStyle())
                                .accessibilityIdentifier("quota-plan-provider-" + choice.id)
                            }
                        }
                        .modifier(MeterCard())
                    }
                    .navigationTitle("选择供应商")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { self.editor = nil } } }
                    .navigationDestination(for: String.self) { provider in
                        if let choice = editor.choices.first(where: { $0.id == provider }) {
                            form(editor, choice: choice, plans: plans)
                        }
                    }
                } else if let choice = editor.choices.first {
                    form(editor, choice: choice, plans: plans)
                }
            }
        }
        .confirmationDialog("删除这个方案？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("删除方案", role: .destructive) { if let removing { save(plans.filter { $0.id != removing.id }) } }
        }
        .refreshable { await model.refresh() }
    }

    private func planControls(_ plan: LocalQuotaPlan, provider: String, providers: [String],
                              providerPlans: [LocalQuotaPlan], choice: QuotaPlanChoice, plans: [LocalQuotaPlan]) -> some View {
        let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        return row {
            MeterMenuChoice(title: "供应商", choices: providers,
                            selection: Binding(get: { provider }, set: {
                selectedProvider = $0
                selection = nil
            }),
                            label: ProviderNames.label, expands: true)
                .accessibilityIdentifier("quota-plan-provider-filter")
            MeterMenuChoice(title: "方案", choices: providerPlans.map(\.id),
                            selection: Binding(get: { plan.id }, set: { selection = $0 }), label: { id in
                guard let saved = providerPlans.first(where: { $0.id == id }) else { return "" }
                return saved.isDefault ? saved.name + " · 默认" : saved.name
            }, expands: true)
            .accessibilityIdentifier("quota-plan-saved-filter")
            Menu {
                Button(plan.isDefault ? "取消默认" : "设为默认", systemImage: plan.isDefault ? "star.slash" : "star") {
                    save(plans.map { saved in
                        guard saved.source == plan.source, saved.provider == plan.provider else { return saved }
                        var updated = saved
                        updated.isDefault = saved.id == plan.id && !plan.isDefault
                        return updated
                    })
                }
                .accessibilityIdentifier("quota-plan-set-default")
                Button("编辑", systemImage: "pencil") {
                    editor = Editor(plan: plan, choices: [choice], isNew: false)
                }
                Button("删除方案", systemImage: "trash", role: .destructive) { removing = plan }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
            }
            .accessibilityLabel("方案操作")
            .modifier(MeterAction(.link))
        }
    }

    private func form(_ editor: Editor, choice: QuotaPlanChoice, plans: [LocalQuotaPlan]) -> some View {
        QuotaPlanEditor(model: model, layout: layout, seed: editor.plan, choice: choice, isNew: editor.isNew) { plan in
            if let index = plans.firstIndex(where: { $0.id == plan.id }) {
                var updated = plans
                updated[index] = plan
                save(updated)
            } else {
                save(plans + [plan])
            }
            selectedProvider = plan.provider
            selection = plan.id
            self.editor = nil
        }
    }

    private func save(_ plans: [LocalQuotaPlan]) {
        if let updated = try? JSONEncoder().encode(plans) { data = updated }
    }

    private func preview(_ plan: LocalQuotaPlan, choice: QuotaPlanChoice, online: Bool) -> Preview {
        let account = choice.account(for: plan)
        let configurations = plan.configurations.compactMap { config -> LocalQuotaPlan.Configuration? in
            guard let reference = account?.reference(for: config.target.pool, saved: config.target) else { return nil }
            return .init(target: reference, entries: config.entries)
        }
        return Preview(plan: plan, configurations: configurations, observed: model.snapshot?.receivedAt, online: online, retry: retry)
    }

    @ViewBuilder
    private func result(for target: QuotaPlanTarget?, request: Preview) -> some View {
        if let target {
            switch loaded?.plan == request.plan ? results[target.id] : nil {
            case .estimate(let estimate):
                QuotaModelPlanReport(plan: estimate, hasReference: !target.isProviderOnly)
            case .unavailable(let message):
                MeterNotice(title: "暂未取得估算", message: message) {
                    Button("重试") {
                        Task { await model.refresh(); retry += 1 }
                    }
                    .modifier(MeterAction(.link))
                }
            case nil:
                MeterSkeleton(shape: .summary, label: "正在读取估算")
            }
        } else {
            MeterMeta("来源暂无这组参考额度")
        }
    }

    private func read(_ request: Preview?) async {
        if loaded?.plan != request?.plan { results = [:] }
        loaded = request
        guard let request, request.online else { return }
        let plan = request.plan
        for config in request.configurations {
            do {
                let estimate = try await model.estimateQuotaPlan(source: plan.source, id: plan.id, name: plan.name, configuration: config)
                try Task.checkCancellation()
                results[config.target.id] = estimate.map(QuotaPlanPreviewResult.estimate) ?? .unavailable("来源暂未返回方案结果。")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                results[config.target.id] = .unavailable(error.localizedDescription)
            }
        }
    }
}

private struct QuotaPlanDraft: Identifiable {
    struct Line: Identifiable {
        let id = UUID()
        var modelId: String
        var mode: LocalQuotaPlan.Entry.Mode
        var text: String

        init(modelId: String, mode: LocalQuotaPlan.Entry.Mode, text: String = "") {
            self.modelId = modelId
            self.mode = mode
            self.text = text
        }

        init(_ entry: LocalQuotaPlan.Entry) {
            modelId = entry.modelId
            mode = entry.mode
            text = entry.quantity.map { (Double($0) / entry.mode.scale).formatted(
                .number.grouping(.never).precision(.fractionLength(0...6)).locale(Locale(identifier: "en_US_POSIX"))) } ?? ""
        }

        var quantity: Int64? {
            guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite,
                  value >= 0, value * mode.scale < 9_007_199_254_740_992 else { return nil }
            return Int64((value * mode.scale).rounded())
        }
    }

    let pool: AntigravityQuotaPool?
    let target: QuotaPlanTarget?
    var lines: [Line]
    var id: String { pool?.rawValue ?? "" }

    static func groups(for account: QuotaPlanAccount, isAntigravity: Bool, saved: [LocalQuotaPlan.Configuration]) -> [Self] {
        let pools: [AntigravityQuotaPool?] = isAntigravity ? AntigravityQuotaPool.allCases.map(Optional.some) : [nil]
        return pools.map { pool in
            let config = saved.first { $0.target.pool == pool }
            let target = account.reference(for: pool, saved: config?.target)
            return Self(pool: pool, target: target, lines: config?.entries.map(Line.init) ?? [])
        }
    }

    var autoShare: UUID? {
        guard lines.contains(where: { $0.mode == .tokens }) else { return nil }
        return lines.last { $0.mode == .share }?.id
    }

    func newLine(_ model: String, budget: Int64?) -> Line {
        guard target?.isProviderOnly == false, budget != nil else { return Line(modelId: model, mode: .tokens) }
        let committed = lines.filter { $0.mode == .share }.compactMap(\.quantity).reduce(0, +)
        return Line(modelId: model, mode: .share, text: String(Double(max(0, 10_000 - committed)) / 100))
    }

    var configuration: LocalQuotaPlan.Configuration? {
        guard let target, !lines.isEmpty, Set(lines.map(\.modelId)).count == lines.count else { return nil }
        let autoShare = autoShare
        var sum: Int64 = 0
        var entries: [LocalQuotaPlan.Entry] = []
        for line in lines {
            let quantity = line.quantity
            if line.id != autoShare {
                guard let quantity, line.mode == .share ? quantity <= 10_000 : quantity > 0 else { return nil }
                if line.mode == .share { sum += quantity }
            }
            entries.append(.init(modelId: line.modelId, mode: line.mode, quantity: line.id == autoShare ? nil : quantity))
        }
        guard autoShare == nil ? sum == 10_000 || lines.allSatisfy({ $0.mode == .tokens }) : sum <= 10_000 else { return nil }
        return LocalQuotaPlan.Configuration(target: target, entries: entries)
    }
}

private struct QuotaPlanEditor: View {
    private struct Request: Equatable {
        let targets: [QuotaPlanTarget]
        let retry: Int
    }

    let model: MobileModel
    let layout: MobileLayout
    let seed: LocalQuotaPlan
    let choice: QuotaPlanChoice
    let isNew: Bool
    let save: (LocalQuotaPlan) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var account: QuotaPlanAccount?
    @State private var drafts: [QuotaPlanDraft]
    @State private var catalogues: [[String]: QuotaPlanResponse] = [:]
    @State private var issues: [[String]: String] = [:]
    @State private var retry = 0

    init(model: MobileModel, layout: MobileLayout, seed: LocalQuotaPlan, choice: QuotaPlanChoice, isNew: Bool,
         save: @escaping (LocalQuotaPlan) -> Void) {
        self.model = model
        self.layout = layout
        self.seed = seed
        self.choice = choice
        self.isNew = isNew
        self.save = save
        let account = choice.account(for: seed)
        _name = State(initialValue: seed.name)
        _account = State(initialValue: account)
        _drafts = State(initialValue: account.map { QuotaPlanDraft.groups(for: $0, isAntigravity: choice.isAntigravity, saved: seed.configurations) } ?? [])
    }

    var body: some View {
        let request = Request(targets: drafts.compactMap(\.target), retry: retry)
        MeterScroll(layout: layout) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    AgentBrandMark(providerId: choice.id, size: 20)
                    Text(choice.title).font(.headline).foregroundStyle(MeterColors.title)
                    Spacer(minLength: 8)
                    if choice.accounts.count > 1 {
                        Menu {
                            ForEach(choice.accounts) { candidate in
                                Button(candidate.title, systemImage: account?.id == candidate.id ? "checkmark" : "person.crop.circle") {
                                    selectAccount(candidate)
                                }
                            }
                        } label: {
                            Label(account?.title ?? "选择账号", systemImage: "chevron.down")
                                .font(.subheadline.weight(.medium)).foregroundStyle(MeterColors.token)
                                .frame(minHeight: 44)
                        }
                        .accessibilityLabel("参考账号")
                        .accessibilityValue(account?.title ?? "未选择")
                        .accessibilityIdentifier("quota-plan-account")
                    }
                }
                TextField("方案名称", text: $name).modifier(QuotaPlanField())
                    .accessibilityIdentifier("quota-plan-name")
            }
            .modifier(MeterCard())

            if drafts.isEmpty {
                MeterMeta(choice.accounts.isEmpty ? "来源暂无此供应商的额度读数。" : "选择参考账号后可继续编辑模型。")
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach($drafts) { $draft in
                        if draft.pool == .thirdParty { MeterDivider() }
                        let targetID = draft.target?.id ?? []
                        QuotaPlanPoolEditor(model: model, source: seed.source, planID: seed.id, draft: $draft,
                                            catalogue: catalogues[targetID], issue: issues[targetID]) {
                            issues.removeValue(forKey: targetID)
                            retry += 1
                        }
                    }
                }
                .modifier(MeterCard())
            }
        }
        .navigationTitle(isNew ? "新建模型方案" : "编辑模型方案")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isNew {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard let configurations else { return }
                    save(LocalQuotaPlan(source: seed.source, id: seed.id, name: cleanName,
                                        configurations: configurations, isDefault: seed.isDefault))
                }
                .disabled(cleanName.isEmpty || cleanName.utf8.count > 240 || configurations == nil)
                .accessibilityIdentifier("quota-plan-save")
            }
        }
        .task(id: request) { await load(request) }
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var configurations: [LocalQuotaPlan.Configuration]? {
        let filled = drafts.filter { !$0.lines.isEmpty }
        let configurations = filled.compactMap(\.configuration)
        guard !filled.isEmpty, configurations.count == filled.count else { return nil }
        let supported = configurations.allSatisfy { config in
            guard let options = catalogues[config.target.id]?.models else { return true }
            return config.entries.allSatisfy { entry in options.contains { $0.id == entry.modelId } }
        }
        return supported ? configurations : nil
    }

    private func selectAccount(_ selected: QuotaPlanAccount) {
        guard selected.id != account?.id else { return }
        account = selected
        var groups = QuotaPlanDraft.groups(for: selected, isAntigravity: choice.isAntigravity, saved: seed.configurations)
        for index in groups.indices {
            let pool = groups[index].pool
            if let previous = drafts.first(where: { $0.pool == pool }) { groups[index].lines = previous.lines }
        }
        drafts = groups
    }

    private func load(_ request: Request) async {
        for target in request.targets where catalogues[target.id] == nil && issues[target.id] == nil {
            do {
                let result = try await model.previewQuotaPlan(source: seed.source, request: QuotaPlanRequest(target))
                try Task.checkCancellation()
                if result.models.isEmpty {
                    issues[target.id] = "来源未记录这里可用的模型。"
                } else {
                    catalogues[target.id] = result
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                issues[target.id] = error.localizedDescription
            }
        }
    }
}

private struct QuotaPlanPoolEditor: View {
    private struct PreviewRequest: Equatable {
        let configuration: LocalQuotaPlan.Configuration
        let observed: Date
        let retry: Int
    }

    let model: MobileModel
    let source: String
    let planID: UUID
    @Binding var draft: QuotaPlanDraft
    let catalogue: QuotaPlanResponse?
    let issue: String?
    let retry: () -> Void

    @State private var preview: (request: PreviewRequest, result: QuotaPlanPreviewResult)?
    @State private var previewRetry = 0

    var body: some View {
        let request = previewRequest
        VStack(alignment: .leading, spacing: 10) {
            if let pool = draft.pool {
                HStack {
                    MeterSection(pool.title)
                    Spacer()
                    if let target = draft.target { MeterMeta("参考 " + target.windowTitle) }
                }
            } else if let target = draft.target, !target.isProviderOnly {
                MeterMeta("参考额度 · " + target.windowTitle)
            }
            if let target = draft.target {
                if let issue {
                    MeterNotice(title: "可选模型暂不可用", message: issue) {
                        Button("重试", action: retry).modifier(MeterAction(.link))
                    }
                } else if catalogue == nil && draft.lines.isEmpty {
                    MeterSkeleton(shape: .rows(1), label: "正在读取模型")
                }
                ForEach($draft.lines) { $line in
                    lineEditor($line, target: target)
                }
                if draft.lines.count < 24, let catalogue {
                    let available = catalogue.models.filter { model in !draft.lines.contains { $0.modelId == model.id } }
                    if !available.isEmpty {
                        Menu {
                            ForEach(available) { model in
                                Button(model.label) { draft.lines.append(draft.newLine(model.id, budget: catalogue.budgetMicros)) }
                            }
                        } label: {
                            Label(draft.lines.isEmpty ? "选择模型" : "添加模型",
                                  systemImage: draft.lines.isEmpty ? "chevron.up.chevron.down" : "plus")
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                        .tint(MeterColors.token)
                        .accessibilityIdentifier(identifier("quota-plan-add-model"))
                    }
                }
                if draft.lines.count > 1 && draft.lines.contains(where: { $0.mode == .share }) {
                    MeterMeta(draft.autoShare == nil ? "预算比例合计需为 100%。" : "最后一项比例使用扣除固定 Token 费用后的剩余预算。")
                }
                if let request {
                    MeterDivider()
                    previewContent(request)
                }
            } else {
                MeterMeta("暂无此额度读数")
            }
        }
        .task(id: request) {
            if let request { await readPreview(request) }
        }
    }

    private var previewRequest: PreviewRequest? {
        guard let configuration = draft.configuration, let catalogue,
              configuration.entries.allSatisfy({ entry in catalogue.models.contains { $0.id == entry.modelId } }),
              let snapshot = model.snapshot, snapshot.sourceID == source, snapshot.offlineSince == nil else { return nil }
        return PreviewRequest(configuration: configuration, observed: snapshot.receivedAt, retry: previewRetry)
    }

    @ViewBuilder
    private func previewContent(_ request: PreviewRequest) -> some View {
        switch preview?.request == request ? preview?.result : nil {
        case .estimate(let estimate):
            QuotaModelPlanReport(plan: estimate, hasReference: !request.configuration.target.isProviderOnly)
                .accessibilityIdentifier(identifier("quota-plan-preview"))
        case .unavailable(let message):
            MeterNotice(title: "暂未取得估算", message: message) {
                Button("重试") { previewRetry += 1 }.modifier(MeterAction(.link))
            }
        case nil:
            MeterSkeleton(shape: .summary, label: "正在读取估算")
        }
    }

    private func readPreview(_ request: PreviewRequest) async {
        do {
            try await Task.sleep(for: .milliseconds(350))
            let estimate = try await model.estimateQuotaPlan(source: source, id: planID, name: "方案预估", configuration: request.configuration)
            try Task.checkCancellation()
            preview = (request, estimate.map(QuotaPlanPreviewResult.estimate) ?? .unavailable("来源暂未返回方案结果。"))
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            preview = (request, .unavailable(error.localizedDescription))
        }
    }

    private func identifier(_ base: String) -> String {
        draft.pool.map { base + "-" + $0.rawValue } ?? base
    }

    private func lineEditor(_ line: Binding<QuotaPlanDraft.Line>, target: QuotaPlanTarget) -> some View {
        let entry = line.wrappedValue
        let options = (catalogue?.models ?? []).filter { model in
            model.id == entry.modelId || !draft.lines.contains { $0.modelId == model.id }
        }
        let labels = Dictionary(uniqueKeysWithValues: options.map { ($0.id, $0.label) })
        let missing = !options.contains { $0.id == entry.modelId }
        let ids = missing ? [entry.modelId] + options.map(\.id) : options.map(\.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                MeterMenuChoice(title: "模型", choices: ids, selection: line.modelId, label: { labels[$0] ?? $0 }, expands: true)
                    .accessibilityIdentifier(identifier("quota-plan-model"))
                Button("移除模型", systemImage: "minus.circle") { draft.lines.removeAll { $0.id == entry.id } }
                    .labelStyle(.iconOnly).modifier(MeterAction(.link))
            }
            if catalogue != nil && missing { MeterMeta("此额度暂不可选用该模型") }
            if !target.isProviderOnly {
                MeterChoice(title: "分配方式", choices: LocalQuotaPlan.Entry.Mode.allCases, selection: line.mode, label: \.label, compact: true)
                    .onChange(of: entry.mode) { _, _ in line.text.wrappedValue = "" }
            }
            if entry.id == draft.autoShare {
                MeterMeta("使用剩余预算")
            } else {
                HStack {
                    TextField(entry.mode == .share ? "0–100" : "数量", text: line.text)
                        .modifier(QuotaPlanField()).keyboardType(.decimalPad)
                        .accessibilityLabel(entry.mode.label)
                        .accessibilityIdentifier(identifier("quota-plan-amount"))
                    MeterMeta(entry.mode.unit).fixedSize()
                }
            }
        }
    }
}

private struct QuotaPlanField: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(minHeight: 44)
            .background(MeterColors.raised, in: .rect(cornerRadius: 10))
    }
}

struct QuotaModelPlan: Codable, Sendable {
    struct Allocation: Codable, Identifiable, Sendable {
        struct APIPrice: Codable, Sendable {
            let inputPerMTok: Double?
            let outputPerMTok: Double?
            let cacheReadPerMTok: Double?
            let cacheWritePerMTok: Double?
        }

        struct PromptCache: Codable, Sendable {
            let medianHitRate: Double
            let days: Int
        }

        let modelId: String
        let label: String
        let mode: String
        let tokens: Int64?
        let costMicros: Int64?
        let apiPrice: APIPrice?
        let usdPerMillion: Double?
        let cacheReadTokens: Int64?
        let promptCache: PromptCache?
        let issue: String?

        var id: String { modelId }
    }

    let name: String
    let budgetMicros: Int64?
    let differenceMicros: Int64?
    let totalTokens: Int64?
    let totalCostMicros: Int64?
    let allocations: [Allocation]
    let error: String?

    var windowTokens: Int64? {
        guard let budgetMicros, budgetMicros > 0, let totalCostMicros, totalCostMicros <= budgetMicros else { return nil }
        return totalTokens
    }
}

private struct QuotaModelPlanReport: View {
    let plan: QuotaModelPlan
    let hasReference: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            summary
            ForEach(plan.allocations) { allocation in modelReport(allocation) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            MeterSection("方案预估")
            if let tokens = plan.totalTokens {
                MeterValue(label: "预计 Token", value: UsageText.tokens(tokens), color: MeterColors.token,
                           font: .system(.title2, design: .monospaced, weight: .semibold))
            }
            if let cost = plan.totalCostMicros {
                detailRow("预计费用（API 等值）", UsageText.dollars(cost, unknown: 0), color: MeterColors.cost)
            }
            if let budget = plan.budgetMicros {
                detailRow("参考额度折算金额", UsageText.dollars(budget, unknown: 0))
            }
            if let difference = plan.differenceMicros, difference != 0 {
                detailRow(difference < 0 ? "超出参考额度" : "参考额度余额",
                          UsageText.dollars(abs(difference), unknown: 0),
                          color: difference < 0 ? MeterColors.warning : MeterColors.title)
            }
            if let message = budgetMessage {
                MeterMeta(message, icon: "info.circle")
            }
            if let error = plan.error { MeterMeta(error, icon: "info.circle") }
        }
    }

    private var budgetMessage: String? {
        guard hasReference, plan.allocations.contains(where: { $0.mode == "share" }) else { return nil }
        if plan.budgetMicros == nil {
            return "参考额度还没有金额预估，暂时无法按比例分配。填写 Token 数量可以直接估算费用。"
        }
        if plan.differenceMicros == nil {
            return "固定 Token 项的费用还没有估出，暂时无法分配剩余额度。"
        }
        return nil
    }

    private func modelReport(_ allocation: QuotaModelPlan.Allocation) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(allocation.label).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                .lineLimit(1).minimumScaleFactor(0.82).truncationMode(.middle)
            if let tokens = allocation.tokens {
                detailRow(allocation.mode == "tokens" ? "目标用量" : "预计用量",
                          UsageText.tokens(tokens) + " Token", color: MeterColors.token)
            }
            if let cost = allocation.costMicros {
                detailRow("预计费用", UsageText.dollars(cost, unknown: 0), color: MeterColors.cost)
            }
            if let price = allocation.apiPrice {
                apiPrices(price)
            }
            if let price = allocation.usdPerMillion {
                detailRow("按历史用量估算", priceLabel(price) + " / 100 万 Token")
            }
            MeterDivider()
            if let cache = allocation.promptCache {
                let hit = cache.medianHitRate.formatted(.percent.precision(.fractionLength(0...2)))
                detailRow("历史缓存命中率", "\(hit) · \(cache.days) 天中位数")
            } else {
                MeterMeta("暂无该模型的缓存记录")
            }
            if let cachedTokens = allocation.cacheReadTokens {
                detailRow("预计缓存读取", UsageText.tokens(cachedTokens) + " Token")
            }
            if let issue = allocation.issue, issue != "暂无可分配的 API 预算" || budgetMessage == nil {
                MeterMeta(issue, icon: "info.circle")
            }
        }
        .modifier(MeterCard(padding: 12))
    }

    @ViewBuilder
    private func apiPrices(_ price: QuotaModelPlan.Allocation.APIPrice) -> some View {
        let rates: [(String, Double?)] = [("输入", price.inputPerMTok), ("输出", price.outputPerMTok),
                                           ("缓存读取", price.cacheReadPerMTok), ("缓存写入", price.cacheWritePerMTok)]
        if rates.contains(where: { $0.1 != nil }) {
            VStack(alignment: .leading, spacing: 5) {
                MeterDivider()
                detailRow("API 单价", "每 100 万 Token")
                ForEach(rates, id: \.0) { name, rate in
                    if let rate { detailRow(name, priceLabel(rate)) }
                }
                MeterDivider()
            }
        }
    }

    private func detailRow(_ label: String, _ value: String, color: Color = MeterColors.title) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                MeterMeta(label).fixedSize()
                Spacer(minLength: 0)
                Text(value).fixedSize().foregroundStyle(color)
            }
            VStack(alignment: .leading, spacing: 3) {
                MeterMeta(label)
                Text(value).foregroundStyle(color)
            }
        }
        .font(.footnote.monospacedDigit())
        .accessibilityElement(children: .combine)
    }

    private func priceLabel(_ value: Double) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...4))
            .locale(Locale(identifier: "en_US_POSIX"))
        return "US$" + value.formatted(style)
    }
}
