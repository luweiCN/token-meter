import SwiftUI

struct QuotaPlanRequest: Encodable, Sendable {
    let provider: String
    let account: String
    let window: String?
    let balance: Bool
    let plan: LocalQuotaPlan.Definition?

    init(_ target: QuotaPlanTarget, plan: LocalQuotaPlan.Definition? = nil) {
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
            var label: String { self == .share ? tr("预算比例") : tr("Token 数量") }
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

    func sharesDefaultAccount(with other: Self) -> Bool {
        source == other.source && provider == other.provider &&
            configurations.first?.target.account == other.configurations.first?.target.account
    }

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

    func configuration(
        for quota: UsageReport.Quota,
        window: UsageReport.Quota.Window,
        among accounts: [UsageReport.Quota]? = nil
    ) -> Configuration? {
        let target = QuotaPlanTarget(provider: quota.provider, account: quota.account, window: window.id,
                                     title: quota.displayName(for: window))
        let config = configurations.first { config in
            let saved = config.target
            guard saved.provider == target.provider, saved.window != nil, saved.pool == target.pool else { return false }
            if saved.account == target.account { return true }
            guard quota.legacyAccounts?.contains(saved.account) == true else { return false }
            guard let accounts else { return true }
            let peers = accounts.filter { $0.provider == target.provider }
            guard !peers.contains(where: { $0.account == saved.account }) else { return false }
            let matches = peers.filter { $0.legacyAccounts?.contains(saved.account) == true }
            return matches.count == 1 && matches[0].account == target.account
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
        guard !saved.isProviderOnly else { return nil }
        let aliases = accounts.filter { $0.aliases.contains(saved.account) }
        return aliases.count == 1 ? aliases.first : nil
    }

    static func available(in snapshot: UsageSnapshot?, at now: Date = .now) -> [Self] {
        guard let report = snapshot?.report else { return [] }
        let accounts = report.quotaAccounts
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
                targets.append(QuotaPlanTarget(provider: quota.provider, account: quota.account, window: nil, title: tr("积分余额")))
            }
            guard !targets.isEmpty else { continue }
            let title = UsageReport.quotaOrdinal(quota, among: accounts) ?? tr("当前账号")
            byProvider[quota.provider, default: []].append(.init(id: quota.account, title: title,
                                                          aliases: quota.legacyAccounts ?? [], targets: targets))
        }
        for provider in report.planningProviders ?? [] where byProvider[provider] == nil {
            let target = QuotaPlanTarget(provider: provider, account: "", window: nil, title: tr("按模型计算"))
            byProvider[provider] = [.init(id: "", title: target.title, aliases: [], targets: [target])]
        }
        return byProvider.keys.sorted { ProviderNames.label($0).localizedStandardCompare(ProviderNames.label($1)) == .orderedAscending }
            .map { Self(id: $0, accounts: byProvider[$0] ?? []) }
    }

    static func forPlan(_ plan: LocalQuotaPlan, choices: [Self], sameSource: Bool) -> Self {
        let provider = plan.provider ?? ""
        guard let saved = plan.configurations.first?.target else { return Self(id: provider, accounts: []) }
        if sameSource && !saved.isProviderOnly {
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
    static func canCreate(in snapshot: UsageSnapshot?) -> Bool {
        !QuotaPlanChoice.available(in: snapshot).isEmpty
    }

    private struct Editor: Identifiable {
        let id = UUID()
        let plan: LocalQuotaPlan
        let choices: [QuotaPlanChoice]
        let isNew: Bool
    }

    private struct PlanActions: Identifiable {
        let plan: LocalQuotaPlan
        let choice: QuotaPlanChoice
        var id: UUID { plan.id }
    }

    private struct Preview: Equatable {
        let plan: LocalQuotaPlan
        let configurations: [LocalQuotaPlan.Configuration]
        let observed: Date?
        let sameSource: Bool
        let online: Bool
        let retry: Int
        let fingerprints: [TargetFingerprint]

        struct TargetFingerprint: Equatable {
            let targetID: [String]
            let resetAt: String?
            let readingObservedAt: Date?
            let budgetMicros: Int64?
            let balance: String?
            let balanceUnit: String?
        }
    }

    let model: MobileModel
    let layout: MobileLayout
    @Binding var showsNewPlan: Bool
    var initialPlanID: UUID? = nil
    @AppStorage(LocalQuotaPlan.storageKey) private var data = Data()
    @Environment(\.dynamicTypeSize) private var type
    @State private var selectedProvider: String?
    @State private var selection: UUID?
    @State private var editor: Editor?
    @State private var removing: LocalQuotaPlan?
    @State private var actionSheet: PlanActions?
    @State private var pendingAction: (QuotaPlanActionsSheet.Action, PlanActions)?
    @State private var retry = 0

    var body: some View {
        let plans = LocalQuotaPlan.read(data)
        let providers = Array(Set(plans.compactMap(\.provider))).sorted()
        let initialPlan = plans.first { $0.id == initialPlanID }
        let provider = selectedProvider.flatMap { providers.contains($0) ? $0 : nil } ?? initialPlan?.provider ?? plans.first?.provider
        let providerPlans = plans.filter { $0.provider == provider }
        let plan = providerPlans.first { $0.id == (selection ?? initialPlanID) } ??
            providerPlans.first { $0.isDefault && $0.source == model.snapshot?.sourceID } ?? providerPlans.first
        let choices = QuotaPlanChoice.available(in: model.snapshot)
        let sameSource = plan?.source == model.snapshot?.sourceID
        let online = sameSource && model.snapshot?.offlineSince == nil
        let choice = plan.map { QuotaPlanChoice.forPlan($0, choices: choices, sameSource: sameSource) }
        let request = plan.flatMap { plan in choice.map { preview(plan, choice: $0, sameSource: sameSource, online: online) } }
        MeterScroll(layout: layout) {
            SourceNotice(model: model)
            if model.awaitsFirstReading {
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .rows(3))
            } else {
                if let plan, let provider, let choice, let request {
                    planControls(plan, provider: provider, providers: providers, providerPlans: providerPlans, choice: choice)
                    let account = choice.account(for: plan)
                    if !sameSource {
                        MeterNotice(tr("暂未取得估算"), tr("连接此方案原来的来源后可查看估算。"))
                    } else if account == nil {
                        if choice.accounts.isEmpty {
                            MeterNotice(tr("暂无参考额度"), tr("来源还没有此供应商的额度读数。"))
                        } else {
                            let message = choice.accounts.count > 1
                                ? tr("此供应商有多个账号。选一个账号继续估算。")
                                : mobileText("原参考账号已变更。选一个账号继续估算。",
                                             "The saved reference account changed. Choose an account to continue estimating.")
                            MeterNotice(title: tr("请选择参考账号"), message: message) {
                                Button(tr("选择账号")) { editor = Editor(plan: plan, choices: [choice], isNew: false) }
                                    .modifier(MeterAction(.link))
                            }
                        }
                    } else {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            planContent(plan: plan, choice: choice, request: request, now: context.date)
                        }
                    }
                } else {
                    MeterNotice(tr("暂无方案"), choices.isEmpty ? tr("连接额度来源后可创建方案。")
                                : tr("选择供应商和模型后，可按目标 Token 数量或参考额度预估 API 费用。"))
                }
            }
        }
        .onChange(of: showsNewPlan) { _, shown in
            guard shown else { return }
            showsNewPlan = false
            guard let source = model.snapshot?.sourceID, !choices.isEmpty else { return }
            editor = Editor(plan: LocalQuotaPlan(source: source, id: UUID(), name: "", configurations: []),
                            choices: choices, isNew: true)
        }
        .task(id: request) {
            read(request)
        }
        .sheet(item: $actionSheet, onDismiss: performPendingAction) { context in
            QuotaPlanActionsSheet(plan: context.plan, provider: context.choice.id) { action in
                pendingAction = (action, context)
                actionSheet = nil
            }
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
                    .navigationTitle(tr("选择供应商"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("取消")) { self.editor = nil } } }
                    .navigationDestination(for: String.self) { provider in
                        if let choice = editor.choices.first(where: { $0.id == provider }) {
                            form(editor, choice: choice, plans: plans)
                        }
                    }
                } else if let choice = editor.choices.first {
                    form(editor, choice: choice, plans: plans)
                }
            }
            .presentationDragIndicator(.visible)
            .modifier(MeterSheetSurface())
        }
        .confirmationDialog(tr("删除这个方案？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            presenting: removing) { plan in
            Button(tr("删除方案"), role: .destructive) {
                model.removeQuotaPlanEstimates(planID: plan.id)
                save(plans.filter { $0.id != plan.id })
            }
        }
        .refreshable { await model.refresh() }
    }

    private func planSummary(_ estimates: [QuotaModelPlan]) -> some View {
        let tokens = estimates.compactMap(\.totalTokens)
        let costs = estimates.compactMap(\.totalCostMicros)
        let tokenTotal = tokens.reduce(0, +)
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: 6))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(mobileText("预计可用总 Token", "Estimated Available Tokens")).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                MeterFigure(value: tokens.count == estimates.count ? UsageText.tokens(tokenTotal, singleDay: tokenTotal < 1_000_000_000) : "—", ink: MeterColors.token, size: 30)
            }
            if !type.isAccessibilitySize { Spacer(minLength: 3) }
            VStack(alignment: type.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                Text(mobileText("预计 API 等值", "Estimated API Equivalent")).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                MeterFigure(value: costs.count == estimates.count ? UsageText.estimate(costs.reduce(0, +)) : "—", ink: MeterColors.cost, size: 18)
            }
        }
    }


    private func planControls(_ plan: LocalQuotaPlan, provider: String, providers: [String],
                              providerPlans: [LocalQuotaPlan], choice: QuotaPlanChoice) -> some View {
        let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 7))
        let providerSelection = Binding(get: { provider }, set: { next in
            selectedProvider = next
            selection = nil
        })
        let planSelection = Binding(get: { plan.id }, set: { selection = $0 })
        return row {
            MeterMenu(title: tr("供应商"), value: ProviderNames.label(provider), identifier: "quota-plan-provider-filter") {
                Picker(tr("供应商"), selection: providerSelection) {
                    ForEach(providers, id: \.self) { next in
                        Text(ProviderNames.label(next)).tag(next)
                    }
                }
            } label: {
                selectorLabel(ProviderNames.label(provider), dot: ModelUsageRollup.vendor(provider)?.indicator ?? MeterColors.provider(provider))
            }
            MeterMenu(title: tr("方案"), value: plan.name, identifier: "quota-plan-saved-filter") {
                Picker(tr("方案"), selection: planSelection) {
                    ForEach(providerPlans) { saved in
                        Text(saved.isDefault ? "★ " + saved.name : saved.name).tag(saved.id)
                    }
                }
            } label: {
                selectorLabel(plan.isDefault ? "★ " + plan.name : plan.name)
            }
            Button {
                actionSheet = PlanActions(plan: plan, choice: choice)
            } label: {
                MeterRoundActionIcon(symbol: "ellipsis")
            }
            .buttonStyle(MeterGlassButtonStyle())
            .accessibilityLabel(tr("方案操作"))
            .accessibilityIdentifier("quota-plan-actions")
        }
    }

    private func performPendingAction() {
        guard let (action, context) = pendingAction else { return }
        pendingAction = nil
        let plans = LocalQuotaPlan.read(data)
        guard let plan = plans.first(where: { $0.id == context.id }) else { return }
        switch action {
        case .toggleDefault:
            selection = plan.id
            save(plans.map { saved in
                guard saved.sharesDefaultAccount(with: plan) else { return saved }
                var updated = saved
                updated.isDefault = saved.id == plan.id && !plan.isDefault
                return updated
            })
        case .edit:
            editor = Editor(plan: plan, choices: [context.choice], isNew: false)
        case .delete:
            removing = plan
        }
    }

    private func selectorLabel(_ text: String, dot: Color? = nil) -> some View {
        HStack(spacing: 6) {
            if let dot { MeterDot(ink: dot) }
            Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.title).lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(MeterColors.muted)
        }
        .padding(.horizontal, 9).frame(maxWidth: dot == nil ? .infinity : 132, minHeight: 34)
        .modifier(MeterInset(radius: 9, fill: MeterColors.surface, outlined: true))
    }

    private func form(_ editor: Editor, choice: QuotaPlanChoice, plans: [LocalQuotaPlan]) -> some View {
        QuotaPlanEditor(model: model, layout: layout, seed: editor.plan, choice: choice, isNew: editor.isNew) { plan in
            var updated = plans.map { saved -> LocalQuotaPlan in
                guard saved.id != plan.id else { return plan }
                var other = saved
                if plan.isDefault && saved.sharesDefaultAccount(with: plan) { other.isDefault = false }
                return other
            }
            if !updated.contains(where: { $0.id == plan.id }) { updated.append(plan) }
            save(updated)
            selectedProvider = plan.provider
            selection = plan.id
            self.editor = nil
        }
    }

    private func save(_ plans: [LocalQuotaPlan]) {
        if let updated = try? JSONEncoder().encode(plans) { data = updated }
        model.reconcileQuotaPlanEstimates(plans: plans)
    }

    private func preview(_ plan: LocalQuotaPlan, choice: QuotaPlanChoice, sameSource: Bool, online: Bool) -> Preview {
        let account = choice.account(for: plan)
        let configurations = plan.configurations.compactMap { config -> LocalQuotaPlan.Configuration? in
            guard let reference = account?.reference(for: config.target.pool, saved: config.target) else { return nil }
            return .init(target: reference, entries: config.entries)
        }
        let fingerprints = configurations.map { config -> Preview.TargetFingerprint in
            let context = quotaContext(for: config.target)
            let readingObservedAt = config.target.window != nil
                ? context.window.flatMap { context.quota?.observed($0) }
                : (!config.target.isProviderOnly ? context.quota?.observation : nil)
            let budgetMicros = config.target.window != nil
                ? context.window?.projection?.fullCostMicros
                : (!config.target.isProviderOnly ? context.quota?.balanceEstimate?.costMicros : nil)
            return Preview.TargetFingerprint(
                targetID: config.target.id,
                resetAt: context.window?.resetAt,
                readingObservedAt: readingObservedAt,
                budgetMicros: budgetMicros,
                balance: context.quota?.balance,
                balanceUnit: context.quota?.balanceUnit
            )
        }
        return Preview(plan: plan, configurations: configurations, observed: model.snapshot?.receivedAt,
                       sameSource: sameSource, online: online, retry: retry, fingerprints: fingerprints)
    }

    private func planContent(plan: LocalQuotaPlan, choice: QuotaPlanChoice, request: Preview, now: Date) -> some View {
        let resolved = request.configurations.map { config in
            (config: config, outcome: resolveResult(for: config, request: request, now: now))
        }
        let estimates = resolved.compactMap { item -> QuotaModelPlan? in
            if case .estimate(let value) = item.outcome.result { return value }
            return nil
        }
        let anyCached = resolved.contains { $0.outcome.cachedAt != nil }
        return VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    if plan.isDefault {
                        MeterBadge(title: mobileText("★ 默认方案", "★ Default Plan"), tone: .accent, size: 9, radius: 5)
                    }
                    if anyCached {
                        MeterBadge(title: tr("缓存"), tone: .warning, size: 9, radius: 5)
                    }
                    Text(choice.title + (choice.isAntigravity ? mobileText(" 双池预估", " Dual-Pool Estimate") : " · " + plan.name))
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(MeterColors.secondary)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 3)
                    Button(tr("编辑")) { editor = Editor(plan: plan, choices: [choice], isNew: false) }
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.token)
                        .buttonStyle(.plain).accessibilityIdentifier("quota-plan-edit")
                }
                if !estimates.isEmpty, estimates.count == request.configurations.count {
                    planSummary(estimates)
                }
                if choice.isAntigravity {
                    ForEach(AntigravityQuotaPool.allCases, id: \.self) { pool in
                        let config = request.configurations.first { $0.target.pool == pool }
                        if plan.configurations.contains(where: { $0.target.pool == pool }) {
                            result(for: config, request: request, now: now)
                        } else {
                            HStack {
                                MeterDot(ink: pool == .gemini ? MeterColors.google : MeterColors.anthropic)
                                Text(pool.title).font(.system(size: 12, weight: .semibold))
                                Spacer()
                                MeterMeta(tr("尚未配置模型"))
                            }.padding(10).modifier(MeterInset(radius: 12, outlined: true))
                        }
                    }
                } else {
                    result(for: request.configurations.first, request: request, now: now)
                }
            }
            .modifier(MeterCard(padding: 13))
            Text(mobileText("按近期观测的缓存命中率与读写比例折算每百万 Token 综合单价。",
                            "Blended rates use observed cache hits and the read/write mix."))
                .font(.system(size: 10)).foregroundStyle(MeterColors.muted)
        }
    }

    private func quotaContext(for target: QuotaPlanTarget) -> (quota: UsageReport.Quota?, window: UsageReport.Quota.Window?) {
        guard !target.isProviderOnly else { return (nil, nil) }
        let quota = model.snapshot?.report.quotaAccounts.first {
            $0.provider == target.provider && $0.account == target.account
        }
        let window = target.window.flatMap { id in quota?.windows?.first { $0.id == id } }
        return (quota, window)
    }

    private func resolveResult(
        for config: LocalQuotaPlan.Configuration,
        request: Preview,
        now: Date
    ) -> QuotaPlanDisplayState {
        let context = quotaContext(for: config.target)
        return model.quotaPlanDisplayState(
            plan: request.plan,
            configuration: config,
            quota: context.quota,
            window: context.window,
            at: now,
            offlineMessage: tr("连接此方案原来的来源后可查看估算。")
        )
    }

    @ViewBuilder
    private func result(for config: LocalQuotaPlan.Configuration?, request: Preview, now: Date) -> some View {
        if let config {
            let target = config.target
            let resolved = resolveResult(for: config, request: request, now: now)
            switch resolved.result {
            case .estimate(let estimate):
                let context = quotaContext(for: target)
                let remaining = resolved.matchesCurrentReading
                    ? context.window.flatMap { $0.hasReset(at: now) ? nil : $0.remainingPercent }
                    : nil
                QuotaPlanPoolResult(
                    plan: estimate,
                    target: target,
                    entries: config.entries,
                    remaining: remaining,
                    cachedAt: resolved.cachedAt,
                    date: now
                )
            case .unavailable(let message):
                MeterNotice(title: tr("暂未取得估算"), message: message) {
                    Button(tr("重试")) {
                        Task {
                            await model.refresh()
                            model.retryQuotaPlanEstimates(planID: request.plan.id)
                            retry += 1
                        }
                    }
                    .modifier(MeterAction(.link))
                }
            case nil:
                MeterSkeleton(shape: .summary, label: tr("正在读取估算"))
            }
        } else {
            MeterMeta(tr("来源暂无这组参考额度"))
        }
    }

    private func read(_ request: Preview?) {
        guard let request, request.online else { return }
        let now = Date.now
        for config in request.configurations {
            let context = quotaContext(for: config.target)
            model.ensureQuotaPlanEstimate(
                plan: request.plan,
                configuration: config,
                quota: context.quota,
                window: context.window,
                at: now
            )
        }
    }
}

private struct QuotaPlanActionsSheet: View {
    enum Action { case toggleDefault, edit, delete }

    let plan: LocalQuotaPlan
    let provider: String
    let perform: (Action) -> Void
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .headline) private var planNameSize = 16.0
    @ScaledMetric(relativeTo: .subheadline) private var titleSize = 14.0
    @ScaledMetric(relativeTo: .caption) private var detailSize = 11.0
    @State private var rowsHeight: CGFloat = 219
    @State private var headerHeight: CGFloat = 61

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                VStack(spacing: 0) {
                    row(.toggleDefault, title: plan.isDefault ? tr("取消默认") : tr("设为默认"),
                        detail: plan.isDefault ? mobileText("不再在额度卡片自动展示预估", "Stop showing estimates on quota cards")
                            : mobileText("在额度卡片直接按此方案预估余量", "Show this plan's estimate on quota cards"),
                        symbol: plan.isDefault ? "star.slash" : "star", tone: plan.isDefault ? .neutral : .accent,
                        defaultBadge: plan.isDefault, identifier: "quota-plan-set-default")
                    MeterDivider().padding(.leading, 58)
                    row(.edit, title: mobileText("编辑方案", "Edit Plan"),
                        detail: mobileText("调整模型配比、参考账号或方案名称", "Adjust model mix, reference account, or name"),
                        symbol: "pencil", identifier: "quota-plan-action-edit")
                }
                .modifier(MeterCard(padding: 0, radius: 15))
                row(.delete, title: tr("删除方案"),
                    detail: mobileText("仅移除本地预估方案，不影响用量数据", "Removes this local plan only; usage data stays intact"),
                    symbol: "trash", tone: .danger, identifier: "quota-plan-action-delete")
                    .modifier(MeterCard(padding: 0, radius: 15, border: MeterColors.danger.opacity(0.28)))
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { rowsHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar(metrics: .compact, solid: true) {
                MeterDot(ink: MeterColors.provider(provider), size: 8)
                let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                    : AnyLayout(HStackLayout(spacing: 9))
                layout {
                    Text(plan.name)
                        .font(.system(size: planNameSize, weight: .bold))
                        .foregroundStyle(MeterColors.title)
                        .lineLimit(1).truncationMode(.tail)
                        .accessibilityAddTraits(.isHeader)
                    Text(tr("方案操作"))
                        .font(type.isAccessibilitySize ? .caption.weight(.medium) : .system(size: 12, weight: .medium))
                        .foregroundStyle(MeterColors.muted)
                        .layoutPriority(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityIdentifier("quota-plan-actions-heading")
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { headerHeight = $0 }
        }
        .presentationDetents(type.isAccessibilitySize ? [.medium, .large] : [.height(rowsHeight + headerHeight)])
        .presentationDragIndicator(.visible)
        .presentationBackground(MeterColors.canvas)
    }

    private func row(_ action: Action, title: String, detail: String, symbol: String,
                     tone: MeterTone = .accent, defaultBadge: Bool = false, identifier: String) -> some View {
        Button(role: action == .delete ? .destructive : nil) {
            perform(action)
        } label: {
            HStack(spacing: 10) {
                MeterIcon(symbol: symbol, tone: tone)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: titleSize, weight: .semibold))
                        .foregroundStyle(action == .delete ? MeterColors.danger : MeterColors.title)
                    Text(detail)
                        .font(.system(size: detailSize))
                        .foregroundStyle(MeterColors.muted)
                        .lineLimit(type.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                    if defaultBadge && type.isAccessibilitySize { currentDefaultBadge }
                }
                Spacer(minLength: 0)
                if defaultBadge {
                    if !type.isAccessibilitySize { currentDefaultBadge }
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(action == .delete ? MeterColors.danger.opacity(0.75) : MeterColors.muted)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(MeterCardPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }

    private var currentDefaultBadge: some View {
        MeterBadge(title: mobileText("当前默认", "Default"), tone: .accent, size: 10, radius: 6)
    }
}

private struct QuotaPlanDraft: Identifiable {
    struct Line: Identifiable {
        let id = UUID()
        var modelId: String
        var mode: LocalQuotaPlan.Entry.Mode
        var text: String
        private var otherAmount = ""

        mutating func setMode(_ value: LocalQuotaPlan.Entry.Mode) {
            guard mode != value else { return }
            mode = value
            swap(&text, &otherAmount)
        }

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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var name: String
    @State private var isDefault: Bool
    @State private var account: QuotaPlanAccount?
    @State private var drafts: [QuotaPlanDraft]
    @State private var catalogues: [[String]: QuotaPlanResponse] = [:]
    @State private var issues: [[String]: String] = [:]
    @State private var previews: [String: QuotaPlanDraftPreview] = [:]
    @State private var retry = 0
    @State private var expandedPool: String?
    @State private var preferredMode: LocalQuotaPlan.Entry.Mode?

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
        _isDefault = State(initialValue: seed.isDefault)
        _account = State(initialValue: account)
        _drafts = State(initialValue: account.map { QuotaPlanDraft.groups(for: $0, isAntigravity: choice.isAntigravity, saved: seed.configurations) } ?? [])
    }

    var body: some View {
        let request = Request(targets: drafts.compactMap(\.target), retry: retry)
        MeterScroll(layout: layout, top: 10) {
            VStack(alignment: .leading, spacing: 8) {
                Text(tr("方案名称")).font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                TextField(tr("方案名称"), text: $name).modifier(QuotaPlanField())
                    .accessibilityIdentifier("quota-plan-name")
                MeterDivider()
                HStack {
                    Text(tr("参考账号")).font(.system(size: 12, weight: .semibold))
                    Spacer(minLength: 4)
                    MeterMenu(title: tr("参考账号"), value: account?.title ?? tr("未选择"), identifier: "quota-plan-account") {
                        let selected = Binding(get: { account?.id }, set: { id in
                            if let candidate = choice.accounts.first(where: { $0.id == id }) { selectAccount(candidate) }
                        })
                        Picker(tr("参考账号"), selection: selected) {
                            ForEach(choice.accounts) { candidate in
                                Text(candidate.title).tag(Optional(candidate.id))
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            MeterDot(ink: MeterColors.provider(choice.id))
                            Text(account?.title ?? tr("选择账号")).lineLimit(1)
                            Image(systemName: "chevron.down").foregroundStyle(MeterColors.muted)
                        }
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.title)
                        .padding(.horizontal, 8).frame(minHeight: 26).modifier(MeterInset(radius: 8, outlined: true))
                        .frame(minHeight: 32).contentShape(.rect)
                    }
                    .disabled(choice.accounts.count <= 1 && account != nil)
                }
                MeterDivider()
                Toggle(isOn: $isDefault) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(mobileText("设为默认方案", "Set as Default Plan")).font(.system(size: 12, weight: .semibold))
                        Text(mobileText("在额度卡片直接按此方案预估余量", "Use this plan on the quota cards"))
                            .font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                    }
                }.tint(MeterColors.primary)
            }
            .modifier(MeterCard(padding: 13, radius: 14))

            if drafts.isEmpty {
                MeterMeta(choice.accounts.isEmpty ? tr("来源暂无此供应商的额度读数。") : tr("选择参考账号后可继续编辑模型。"))
            } else {
                if drafts.contains(where: { $0.target?.isProviderOnly == false }) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(tr("分配方式")).font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                        MeterChoice(title: tr("分配方式"), choices: LocalQuotaPlan.Entry.Mode.allCases, selection: allocationMode,
                                    label: \.label, density: .raised)
                    }
                }
                ForEach($drafts) { $draft in
                    let targetID = draft.target?.id ?? []
                    QuotaPlanPoolEditor(model: model, source: seed.source, planID: seed.id, draft: $draft,
                                        catalogue: catalogues[targetID], issue: issues[targetID],
                                        preview: $previews[draft.id], expanded: activePool == draft.id,
                                        preferredMode: allocationMode.wrappedValue, toggle: {
                        expandedPool = draft.id
                        preferredMode = nil
                    }) {
                        issues.removeValue(forKey: targetID)
                        retry += 1
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar(showsClose: false, metrics: .editor) {
                Button { dismiss() } label: {
                    Text(tr("取消")).font(.system(size: 13, weight: .medium)).foregroundStyle(MeterColors.secondary)
                        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 6)
                Text(isNew ? mobileText("新建方案", "New Plan") : tr("编辑方案"))
                    .font(.system(size: 15, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                Button {
                    guard let configurations else { return }
                    save(LocalQuotaPlan(source: seed.source, id: seed.id, name: cleanName,
                                        configurations: configurations, isDefault: isDefault))
                } label: {
                    MeterCapsuleActionLabel(title: tr("保存"), prominent: true)
                }
                .buttonStyle(MeterGlassButtonStyle())
                .disabled(cleanName.isEmpty || cleanName.utf8.count > 240 || configurations == nil)
                .accessibilityIdentifier("quota-plan-save")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let filled = drafts.filter { !$0.lines.isEmpty }
            if !filled.isEmpty { liveEstimate(filled) }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: request) { await load(request) }
    }

    private var activePool: String? { expandedPool ?? drafts.first?.id }

    private var allocationMode: Binding<LocalQuotaPlan.Entry.Mode> {
        Binding(get: {
            preferredMode ?? drafts.first { $0.id == activePool }?.lines.first?.mode ?? .share
        }, set: { mode in
            preferredMode = mode
            guard let index = drafts.firstIndex(where: { $0.id == activePool }), drafts[index].target?.isProviderOnly == false else { return }
            for line in drafts[index].lines.indices { drafts[index].lines[line].setMode(mode) }
        })
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func liveEstimate(_ filled: [QuotaPlanDraft]) -> some View {
        let estimates = filled.compactMap(currentPreview)
        let tokens = estimates.compactMap(\.totalTokens)
        let costs = estimates.compactMap(\.totalCostMicros)
        let count = filled.count
        let tokenTotal = tokens.reduce(0, +)
        let tokenLabel = UsageText.tokens(tokenTotal, singleDay: tokenTotal < 1_000_000_000)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(tr("实时预估")).font(.system(size: 10, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                Spacer(minLength: 3)
                MeterAPIBadge()
            }
            HStack(spacing: 8) {
                Text(tokens.count == count ? mobileText("预计可用 " + tokenLabel + " Token", tokenLabel + " Tokens estimated") : "—")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(MeterColors.token)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 3)
                MeterFigure(value: costs.count == count ? UsageText.estimate(costs.reduce(0, +)) : "—",
                            ink: MeterColors.cost, size: 16)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if reduceTransparency {
                MeterColors.canvas.ignoresSafeArea(edges: .bottom)
            } else {
                Rectangle().fill(.regularMaterial)
                    .overlay(MeterColors.canvas.opacity(0.58)).ignoresSafeArea(edges: .bottom)
            }
        }
        .overlay(alignment: .top) { MeterDivider() }
    }

    private func currentPreview(_ draft: QuotaPlanDraft) -> QuotaModelPlan? {
        guard let preview = previews[draft.id], preview.request.configuration == draft.configuration,
              let snapshot = model.snapshot, snapshot.sourceID == seed.source, snapshot.offlineSince == nil,
              preview.request.observed == snapshot.receivedAt, case .estimate(let plan) = preview.result else { return nil }
        return plan
    }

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
                    issues[target.id] = tr("来源未记录这里可用的模型。")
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

private struct QuotaPlanDraftPreview {
    struct Request: Equatable {
        let configuration: LocalQuotaPlan.Configuration
        let observed: Date
        let retry: Int
    }

    let request: Request
    let result: QuotaPlanPreviewResult
}

private struct QuotaPlanPoolEditor: View {
    let model: MobileModel
    let source: String
    let planID: UUID
    @Binding var draft: QuotaPlanDraft
    let catalogue: QuotaPlanResponse?
    let issue: String?
    @Binding var preview: QuotaPlanDraftPreview?
    let expanded: Bool
    let preferredMode: LocalQuotaPlan.Entry.Mode
    let toggle: () -> Void
    let retry: () -> Void

    @State private var previewRetry = 0

    var body: some View {
        let request = previewRequest
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                MeterDot(ink: draft.pool == .thirdParty ? MeterColors.anthropic : MeterColors.provider(draft.target?.provider ?? ""))
                Text(draft.pool?.title ?? draft.target?.windowTitle ?? tr("模型"))
                    .font(.system(size: 12, weight: .bold)).foregroundStyle(MeterColors.title)
                Spacer(minLength: 4)
                if expanded && draft.lines.contains(where: { $0.mode == .share }) {
                    let sum = draft.lines.filter { $0.mode == .share }.compactMap(\.quantity).reduce(0, +)
                    let valid = draft.configuration != nil
                    let value = draft.autoShare != nil && valid ? "100%" : (Double(sum) / 10_000).formatted(.percent)
                    MeterBadge(title: mobileText("合计 " + value, "Total " + value), tone: valid ? .success : .warning, size: 9, radius: 5)
                } else if !expanded {
                    Button(action: toggle) {
                        HStack(spacing: 7) {
                            Text(draft.lines.map(lineSummary).joined(separator: " · "))
                                .font(.system(size: 10)).foregroundStyle(MeterColors.secondary).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(MeterColors.muted)
                        }
                        .frame(minHeight: 25).contentShape(.rect)
                    }.buttonStyle(.plain)
                    .accessibilityLabel(draft.pool?.title ?? tr("选择模型"))
                }
            }
            if expanded {
                if let target = draft.target {
                    if let issue {
                        MeterNotice(title: tr("可选模型暂不可用"), message: issue) {
                            Button(tr("重试"), action: retry).modifier(MeterAction(.link))
                        }
                    } else if catalogue == nil && draft.lines.isEmpty {
                        MeterSkeleton(shape: .rows(1), label: tr("正在读取模型"))
                    }
                    ForEach($draft.lines) { $line in
                        lineEditor($line, target: target)
                    }
                    if draft.lines.count < 24, let catalogue {
                        let available = catalogue.models.filter { model in !draft.lines.contains { $0.modelId == model.id } }
                        if !available.isEmpty {
                            let title = draft.lines.isEmpty ? tr("选择模型") : tr("添加模型")
                            MeterMenu(title: title, identifier: identifier("quota-plan-add-model")) {
                                ForEach(available) { model in
                                    Button(model.label) {
                                        let line = preferredMode == .tokens ? QuotaPlanDraft.Line(modelId: model.id, mode: .tokens)
                                            : draft.newLine(model.id, budget: catalogue.budgetMicros)
                                        draft.lines.append(line)
                                    }
                                }
                            } label: {
                                Label(title, systemImage: draft.lines.isEmpty ? "chevron.up.chevron.down" : "plus")
                                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.token)
                                    .lineLimit(1).frame(maxWidth: .infinity, minHeight: 34)
                                    .modifier(MeterInset(radius: 8, outlined: true))
                            }
                        }
                    }
                    if draft.lines.count > 1 && draft.lines.contains(where: { $0.mode == .share }) && (draft.configuration == nil || draft.autoShare != nil) {
                        MeterMeta(draft.autoShare == nil ? tr("预算比例合计需为 100%。") : tr("最后一项比例使用扣除固定 Token 费用后的剩余预算。"))
                    }
                    if let request, case .unavailable = preview?.result { previewContent(request) }
                } else {
                    MeterMeta(tr("暂无此额度读数"))
                }
            }
        }
        .modifier(MeterCard(padding: 12, radius: 14))
        .task(id: request) {
            if let request { await readPreview(request) }
        }
    }

    private func lineSummary(_ line: QuotaPlanDraft.Line) -> String {
        let model = ModelUsageRollup.key(line.modelId)
        let parts = model.split(separator: "-")
        let name = parts.first == "claude" && parts.count > 1 ? parts[1].capitalized : (catalogue?.models.first { $0.id == line.modelId }?.label ?? line.modelId)
        return name + " " + line.text + line.mode.unit
    }

    private var previewRequest: QuotaPlanDraftPreview.Request? {
        guard let configuration = draft.configuration, let catalogue,
              configuration.entries.allSatisfy({ entry in catalogue.models.contains { $0.id == entry.modelId } }),
              let snapshot = model.snapshot, snapshot.sourceID == source, snapshot.offlineSince == nil else { return nil }
        return .init(configuration: configuration, observed: snapshot.receivedAt, retry: previewRetry)
    }

    @ViewBuilder
    private func previewContent(_ request: QuotaPlanDraftPreview.Request) -> some View {
        switch preview?.request == request ? preview?.result : nil {
        case .estimate(let estimate):
            QuotaModelPlanReport(plan: estimate, hasReference: !request.configuration.target.isProviderOnly)
                .accessibilityIdentifier(identifier("quota-plan-preview"))
        case .unavailable(let message):
            MeterNotice(title: tr("暂未取得估算"), message: message) {
                Button(tr("重试")) { previewRetry += 1 }.modifier(MeterAction(.link))
            }
        case nil:
            MeterSkeleton(shape: .summary, label: tr("正在读取估算"))
        }
    }

    private func readPreview(_ request: QuotaPlanDraftPreview.Request) async {
        do {
            try await Task.sleep(for: .milliseconds(350))
            let estimate = try await model.estimateQuotaPlan(source: source, id: planID, name: tr("方案预估"), configuration: request.configuration)
            try Task.checkCancellation()
            preview = .init(request: request, result: estimate.map(QuotaPlanPreviewResult.estimate) ?? .unavailable(tr("来源暂未返回方案结果。")))
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            preview = .init(request: request, result: .unavailable(error.localizedDescription))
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
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                MeterMenu(title: tr("模型"), value: labels[entry.modelId] ?? entry.modelId, identifier: identifier("quota-plan-model")) {
                    Picker(tr("模型"), selection: line.modelId) {
                        ForEach(ids, id: \.self) { id in Text(labels[id] ?? id).tag(id) }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(labels[entry.modelId] ?? entry.modelId)
                            .font(.system(size: 11, weight: .medium, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 3)
                        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(MeterColors.muted)
                    }.foregroundStyle(MeterColors.title)
                    .padding(.horizontal, 9).frame(minHeight: 36).modifier(MeterInset(radius: 8, outlined: true))
                }
                HStack(spacing: 2) {
                    if entry.id == draft.autoShare {
                        Text(tr("剩余")).font(.system(size: 9)).foregroundStyle(MeterColors.secondary).lineLimit(1)
                    } else {
                        TextField(entry.mode == .share ? "0–100" : tr("数量"), text: line.text)
                            .keyboardType(.decimalPad).font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .accessibilityLabel(entry.mode.label).accessibilityIdentifier(identifier("quota-plan-amount"))
                    }
                    MeterMenu(title: tr("分配方式"), value: entry.mode.label) {
                        let selected = Binding(get: { line.wrappedValue.mode }, set: { line.wrappedValue.setMode($0) })
                        Picker(tr("分配方式"), selection: selected) {
                            ForEach(LocalQuotaPlan.Entry.Mode.allCases, id: \.self) { mode in Text(mode.label).tag(mode) }
                        }
                    } label: {
                        Text(entry.mode == .share ? "%" : "M").font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(MeterColors.muted).frame(minWidth: 19, minHeight: 36)
                    }.disabled(target.isProviderOnly)
                }.padding(.horizontal, 6).frame(width: 69, height: 36).modifier(MeterInset(radius: 8, outlined: true))
                Button(role: .destructive) { draft.lines.removeAll { $0.id == entry.id } } label: {
                    Image(systemName: "trash").font(.system(size: 14)).foregroundStyle(MeterColors.muted)
                        .frame(width: 44, height: 44).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityLabel(tr("移除模型"))
            }
            if catalogue != nil && missing { MeterMeta(tr("此额度暂不可选用该模型")) }
        }
    }
}

private struct QuotaPlanField: ViewModifier {
    func body(content: Content) -> some View {
        content.textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(minHeight: 36).modifier(MeterInset(radius: 9, outlined: true))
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
            MeterSection(tr("方案预估"))
            if let tokens = plan.totalTokens {
                MeterValue(label: tr("预计 Token"), value: UsageText.tokens(tokens), color: MeterColors.token,
                           font: .system(.title2, design: .monospaced, weight: .semibold))
            }
            if let cost = plan.totalCostMicros {
                detailRow(tr("预计费用（API 等值）"), UsageText.estimate(cost), color: MeterColors.cost)
            }
            if let budget = plan.budgetMicros {
                detailRow(tr("参考额度折算金额"), UsageText.dollars(budget, unknown: 0))
            }
            if let difference = plan.differenceMicros, difference != 0 {
                detailRow(difference < 0 ? tr("超出参考额度") : tr("参考额度余额"),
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
            return tr("参考额度还没有金额预估，暂时无法按比例分配。填写 Token 数量可以直接估算费用。")
        }
        if plan.differenceMicros == nil {
            return tr("固定 Token 项的费用还没有估出，暂时无法分配剩余额度。")
        }
        return nil
    }

    private func modelReport(_ allocation: QuotaModelPlan.Allocation) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(allocation.label).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                .lineLimit(1).minimumScaleFactor(0.82).truncationMode(.middle)
            if let tokens = allocation.tokens {
                detailRow(allocation.mode == "tokens" ? tr("目标用量") : tr("预计用量"),
                          UsageText.tokens(tokens) + " Token", color: MeterColors.token)
            }
            if let cost = allocation.costMicros {
                detailRow(tr("预计费用"), UsageText.estimate(cost), color: MeterColors.cost)
            }
            if let price = allocation.apiPrice {
                apiPrices(price)
            }
            if let price = allocation.usdPerMillion {
                detailRow(tr("按历史用量估算"), priceLabel(price) + tr(" / 100 万 Token"))
            }
            MeterDivider()
            if let cache = allocation.promptCache {
                let hit = cache.medianHitRate.formatted(.percent.precision(.fractionLength(0...2)).locale(MobileStrings.locale))
                detailRow(tr("历史缓存命中率"), tr("\(String(describing: hit)) · \(String(describing: cache.days)) 天中位数"))
            } else {
                MeterMeta(tr("暂无该模型的缓存记录"))
            }
            if let cachedTokens = allocation.cacheReadTokens {
                detailRow(tr("预计缓存读取"), UsageText.tokens(cachedTokens) + " Token")
            }
            if let issue = allocation.issue, issue != tr("暂无可分配的 API 预算") || budgetMessage == nil {
                MeterMeta(issue, icon: "info.circle")
            }
        }
        .modifier(MeterCard(padding: 12))
    }

    @ViewBuilder
    private func apiPrices(_ price: QuotaModelPlan.Allocation.APIPrice) -> some View {
        let rates: [(String, Double?)] = [(tr("输入"), price.inputPerMTok), (tr("输出"), price.outputPerMTok),
                                           (tr("缓存读取"), price.cacheReadPerMTok), (tr("缓存写入"), price.cacheWritePerMTok)]
        if rates.contains(where: { $0.1 != nil }) {
            VStack(alignment: .leading, spacing: 5) {
                MeterDivider()
                detailRow(tr("API 单价"), tr("每 100 万 Token"))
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

}

private func priceLabel(_ value: Double, fractionDigits: ClosedRange<Int> = 0...4) -> String {
    let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(fractionDigits))
        .locale(MobileStrings.locale)
    return "$" + value.formatted(style)
}

private struct QuotaPlanPoolResult: View {
    let plan: QuotaModelPlan
    let target: QuotaPlanTarget
    let entries: [LocalQuotaPlan.Entry]
    let remaining: Double?
    var cachedAt: Date? = nil
    var date: Date = .now

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                MeterDot(ink: target.pool == .thirdParty ? MeterColors.anthropic : MeterColors.provider(target.provider))
                Text(target.pool?.title ?? target.windowTitle).font(.system(size: 12, weight: .bold)).lineLimit(1)
                let remainder = remaining.flatMap { (0...100).contains($0) ? $0 : nil }.map { " · " + mobileText("剩 \(Int($0.rounded()))%", "\(Int($0.rounded()))% left") } ?? ""
                if !target.isProviderOnly {
                    Text(mobileText("参考 ", "Ref. ") + target.windowTitle + remainder)
                        .font(.system(size: 9)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 2)
                MeterFigure(value: plan.totalTokens.map { UsageText.tokens($0, singleDay: $0 < 1_000_000_000) } ?? "—", ink: MeterColors.token, size: 11)
                MeterFigure(value: plan.totalCostMicros.map { UsageText.estimate($0) } ?? "—", ink: MeterColors.cost, size: 10)
            }
            if let cachedAt {
                MeterMeta(tr("缓存 · ") + MeterDate.cardStamp(cachedAt, now: date), icon: "clock")
            }
            ForEach(plan.allocations) { allocation in
                MeterDivider()
                allocationRow(allocation)
            }
            DisclosureGroup(mobileText("估算明细", "Estimate Details")) {
                QuotaModelPlanReport(plan: plan, hasReference: !target.isProviderOnly)
            }
            .font(.system(size: 9, weight: .medium)).tint(MeterColors.secondary)
        }
        .padding(10).modifier(MeterInset(radius: 12, outlined: true))
    }

    private func allocationRow(_ allocation: QuotaModelPlan.Allocation) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(allocation.label).font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                if let entry = entries.first(where: { $0.modelId == allocation.modelId }),
                   entry.mode == .share, let quantity = entry.quantity {
                    MeterBadge(title: (Double(quantity) / 10_000).formatted(.percent), size: 8, radius: 4)
                }
                Spacer(minLength: 3)
                MeterFigure(value: allocation.tokens.map { UsageText.tokens($0, singleDay: $0 < 1_000_000_000) } ?? "—", ink: MeterColors.token, size: 11)
            }
            HStack(spacing: 4) {
                if let cache = allocation.promptCache {
                    let hit = cache.medianHitRate.formatted(.percent.precision(.fractionLength(1)).locale(MobileStrings.locale))
                    Text(mobileText("缓存命中 \(hit) · \(cache.days)天观测", "\(hit) cache hit · \(cache.days)d observed"))
                        .foregroundStyle(MeterColors.success)
                } else {
                    Text(mobileText("缓存命中 —", "Cache hit —")).foregroundStyle(MeterColors.muted)
                }
                Spacer(minLength: 3)
                if let rate = allocation.usdPerMillion {
                    Text(priceLabel(rate, fractionDigits: 2...4) + " / 1M")
                        .monospacedDigit().foregroundStyle(MeterColors.muted)
                }
            }.font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.78)
            if let issue = allocation.issue {
                Text(issue).font(.system(size: 9)).foregroundStyle(MeterColors.warning)
            }
        }
    }
}
