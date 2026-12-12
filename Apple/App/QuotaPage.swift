import SwiftUI

struct QuotaWindowReference: Identifiable, Hashable {
    let account: String
    let window: String?
    let isBalance: Bool
    var id: Self { self }

    init(account: String, window: String?, isBalance: Bool = false) {
        self.account = account
        self.window = window
        self.isBalance = isBalance
    }

    init(_ quota: UsageReport.Quota, _ window: UsageReport.Quota.Window) {
        self.init(account: quota.id, window: window.id)
    }
}

private struct QuotaItem: Identifiable {
    let quota: UsageReport.Quota
    let window: UsageReport.Quota.Window
    var id: QuotaWindowReference { QuotaWindowReference(quota, window) }
}

struct QuotaSummary: View {
    let snapshot: UsageSnapshot
    let date: Date
    let layout: MobileLayout
    let open: (QuotaWindowReference) -> Void
    @AppStorage(QuotaDisplayOrder.key) private var preferences = Data()

    var body: some View {
        let report = snapshot.report
        let accounts = report.quotaAccounts
        let rows = QuotaDisplayOrder(preferences).accounts(in: report, at: date).prefix(4)
        Group {
            if rows.isEmpty {
                MeterMeta(tr("暂无套餐额度")).modifier(MeterCard())
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: layout.type.isAccessibilitySize ? 1 : 2)
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(rows) { quota in
                        let window = quota.summaryWindow(at: date)
                        Button {
                            open(QuotaWindowReference(account: quota.id, window: window?.id, isBalance: window == nil))
                        } label: {
                            quotaCard(quota, window: window, label: report.quotaLabel(quota, among: accounts))
                                .contentShape(.rect)
                        }
                        .buttonStyle(MeterCardPressStyle())
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("overview-quota-summary")
    }

    private func quotaCard(_ quota: UsageReport.Quota, window: UsageReport.Quota.Window?, label: String?) -> some View {
        let amount = window.map(quotaAmount) ?? quota.balance.map { QuotaBalanceLine.formattedBalance($0, quota: quota) } ?? tr("未知")
        let ink = window.map { quotaTone($0, at: date).ink } ?? (quota.balance == nil ? MeterColors.muted : MeterColors.cost)
        let period = window.map(quota.displayName(for:)) ?? (quota.balance == nil ? tr("余量") : quota.isCreditBalance ? tr("积分余额") : tr("账户余额"))
        let countdown = window?.resetDate.flatMap { $0 > date ? MeterDate.remaining(until: $0, from: date, compact: true, unitSymbols: true) : nil }
        return VStack(alignment: .leading, spacing: layout.columns ? 8 : 6) {
            HStack(spacing: 4) {
                Circle().fill(MeterColors.provider(quota.provider)).frame(width: 6, height: 6)
                Text(accountTitle(quota, label: label))
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 1)
                Text(window.map {
                    if let pool = AntigravityQuotaPool(window: $0.id) { return pool.title + (layout.columns ? " · " + quota.shortWindow($0) : "") }
                    return layout.columns ? windowTitle(quota, $0) : quota.shortWindow($0)
                } ?? period)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(amount).font(.system(size: layout.columns ? 22 : 20, weight: .bold, design: .monospaced))
                    .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 1)
                if let countdown {
                    Text(countdown + (layout.columns ? mobileText(" 重置", " reset") : ""))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(window.map { quotaTone($0, at: date) == .danger } == true ? MeterColors.danger : MeterColors.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            QuotaMeter(fraction: (window?.remainingPercent ?? 0) / 100, ink: ink, height: layout.columns ? 6 : 5)
            if let window {
                HStack(spacing: 4) {
                    if !window.hasReset(at: date), let available = window.estimate?.costMicros {
                        Text((layout.columns ? mobileText("可用 ", "Available ") : "") + UsageText.estimate(available, fractionDigits: 0...2)).font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(MeterColors.cost).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                    QuotaSignal(window: window, date: date, compact: true)
                }.frame(minHeight: 14)
            }
        }
        .foregroundStyle(MeterColors.title)
        .padding(.horizontal, layout.columns ? 13 : 12).padding(.vertical, layout.columns ? 14 : 11)
        .modifier(MeterCard(padding: 0, radius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("overview-quota-account-" + quota.id)
    }
}

private struct QuotaSignal: View {
    let window: UsageReport.Quota.Window
    let date: Date
    var compact = false

    var body: some View {
        if window.hasReset(at: date) {
            MeterBadge(title: tr("待刷新"), size: compact ? 9 : 10, radius: compact ? 4 : 5)
        } else if let comparison = QuotaComparison(window.basis) {
            let value = (comparison.deltaPercent / 100).formatted(
                .percent.precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false)).locale(MobileStrings.locale)
            )
            let title = comparison.isStable ? tr("稳定 \(String(describing: value))") : tr("较近\(String(describing: comparison.referenceRounds))轮 \(String(describing: value))")
            MeterBadge(title: title, tone: comparison.isShrink ? .warning : .success, size: compact ? 9 : 10, radius: compact ? 4 : 5)
        } else if compact && QuotaHealth(window, at: date) == .danger {
            MeterBadge(title: tr("低余量"), tone: .danger, size: 9, radius: 4)
        } else if !compact && window.estimate == nil {
            MeterBadge(title: tr("样本积累中"), size: 10, radius: 5)
        }
    }
}

struct AccountQuotaPage: View {
    let model: MobileModel
    let layout: MobileLayout
    let addDevice: () -> Void
    let openWindow: (QuotaWindowReference) -> Void
    let showPlans: (UUID) -> Void
    @Binding var showsOrder: Bool
    @AppStorage(QuotaDisplayOrder.key) private var preferences = Data()

    var body: some View {
        MeterScroll(layout: layout) {
            SourceNotice(model: model)
            if let snapshot = model.snapshot {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    quotaSections(snapshot, now: context.date)
                }
            } else if model.awaitsFirstReading {
                MeterSkeleton(shape: .rows(3))
                MeterSkeleton(shape: .summary)
                MeterSkeleton(shape: .summary)
            } else if model.sources.isEmpty && model.isLoaded && model.issue == nil {
                ConnectPrompt(title: tr("连接后查看账户额度"), add: addDevice)
            }
        }
        .refreshable { await model.refresh(refreshResetCards: true) }
        .overlay(alignment: .bottom) {
            CodexResetNotice(model: model)
                .padding(.horizontal, layout.gutter)
                .padding(.bottom, 18)
        }
        .sheet(isPresented: $showsOrder) { QuotaOrderSheet(model: model) }
    }

    private func quotaSections(_ snapshot: UsageSnapshot, now: Date) -> some View {
        let report = snapshot.report
        let accounts = report.quotaAccounts
        let display = QuotaDisplayOrder(preferences)
        let ordered = display.accounts(in: report, at: now)
        return VStack(alignment: .leading, spacing: 12) {
            UpcomingQuotaResets(report: report, now: now, open: openWindow)
            if ordered.isEmpty {
                MeterMeta(tr("暂无账户额度")).modifier(MeterCard())
            }
            ForEach(ordered) { account in
                QuotaAccountCard(model: model, sourceID: snapshot.sourceID, quota: account, label: report.quotaLabel(account, among: accounts),
                                 windowOrder: display.windows(for: account.provider, in: report),
                                 date: now, open: openWindow, showPlans: showPlans)
            }
        }
    }
}

struct UpcomingQuotaResets: View {
    let report: UsageReport
    let now: Date
    var stacked = false
    var sourceName: String? = nil
    let open: (QuotaWindowReference) -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let rows = UsageReport.upcomingResets(in: report.quotaAccounts, at: now).prefix(3).map {
            QuotaItem(quota: $0.quota, window: $0.window)
        }
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return Group {
            if stacked {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("即将重置")).font(.system(size: 12, weight: .bold)).foregroundStyle(MeterColors.title)
                        .accessibilityAddTraits(.isHeader)
                    if rows.isEmpty { MeterMeta(tr("暂无重置时间")) }
                    ForEach(rows) { item in
                        if item.id != rows.first?.id { MeterDivider() }
                        if let reset = item.window.resetDate { wideResetRow(item, reset: reset) }
                    }
                }.modifier(MeterCard(padding: 13, radius: 14))
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    Text(tr("即将重置")).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(MeterColors.secondary).accessibilityAddTraits(.isHeader)
                    if rows.isEmpty { MeterMeta(tr("暂无重置时间")).modifier(MeterCard()) }
                    layout {
                        ForEach(rows) { item in
                            if let reset = item.window.resetDate { resetRow(item, reset: reset) }
                        }
                    }
                }
            }
        }
    }

    private func wideResetRow(_ item: QuotaItem, reset: Date) -> some View {
        let tone = quotaTone(item.window, at: now)
        return Button { open(item.id) } label: {
            HStack(spacing: 6) {
                MeterDot(ink: MeterColors.provider(item.quota.provider))
                VStack(alignment: .leading, spacing: 3) {
                    let name = accountTitle(item.quota, label: UsageReport.quotaOrdinal(item.quota, among: report.quotaAccounts))
                    Text(name + " · " + item.quota.shortWindow(item.window))
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.title)
                        .lineLimit(1).truncationMode(.middle)
                    Text([sourceName, MeterDate.shortStamp(reset, relativeTo: now)].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 9)).foregroundStyle(MeterColors.muted).lineLimit(1)
                }
                Spacer(minLength: 3)
                VStack(alignment: .trailing, spacing: 3) {
                    MeterFigure(value: MeterDate.remaining(until: reset, from: now, compact: true, unitSymbols: true),
                                ink: tone == .danger ? MeterColors.danger : MeterColors.title, size: 11)
                    let amount = quotaAmount(item.window)
                    Text(item.window.remainingPercent == nil ? amount : mobileText("剩 " + amount, amount + " left"))
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(tone.ink)
                }
            }.frame(minHeight: 42).contentShape(.rect)
        }.buttonStyle(MeterCardPressStyle()).accessibilityElement(children: .combine)
    }

    private func resetRow(_ item: QuotaItem, reset: Date) -> some View {
        Button { open(item.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Circle().fill(MeterColors.provider(item.quota.provider)).frame(width: 5, height: 5)
                    let provider = item.quota.provider == "claude-code" ? "Claude" : ProviderNames.shortLabel(item.quota.provider)
                    let window = AntigravityQuotaPool(window: item.window.id)?.title ?? item.quota.shortWindow(item.window)
                    Text(provider + " · " + window)
                        .font(.system(size: 10, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                }.foregroundStyle(MeterColors.secondary)
                let tone = quotaTone(item.window, at: now)
                Text(MeterDate.remaining(until: reset, from: now, compact: true, unitSymbols: true))
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundStyle(tone == .danger ? MeterColors.danger : MeterColors.title).lineLimit(1).minimumScaleFactor(0.7)
                let amount = quotaAmount(item.window)
                Text(item.window.remainingPercent == nil ? amount : mobileText("剩 " + amount, amount + " left"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tone.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 9)
            .modifier(MeterCard(padding: 0, radius: 12))
            .contentShape(.rect)
        }
        .buttonStyle(MeterCardPressStyle())
        .accessibilityElement(children: .combine)
    }
}

private func accountTitle(_ quota: UsageReport.Quota, label: String?) -> String {
    let provider = quota.provider == "claude-code" ? "Claude" : ProviderNames.shortLabel(quota.provider)
    return label.map { provider + " " + $0 } ?? quota.name
}

private func windowTitle(_ quota: UsageReport.Quota, _ window: UsageReport.Quota.Window) -> String {
    let name = quota.displayName(for: window)
    guard name == quota.shortWindow(window), quota.provider == "claude-code" || quota.provider == "codex" else { return name }
    switch name {
    case "7d": return mobileText("7d 主窗口", "7d Primary")
    case "5h": return mobileText("5h 突发窗口", "5h Burst")
    default: return name
    }
}

private struct QuotaAccountCard: View {
    let model: MobileModel
    let sourceID: String
    @AppStorage(LocalQuotaPlan.storageKey) private var savedPlans = Data()
    let quota: UsageReport.Quota
    let label: String?
    let windowOrder: [String]
    let date: Date
    let open: (QuotaWindowReference) -> Void
    let showPlans: (UUID) -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let windows = (quota.windows ?? []).sorted {
            (windowOrder.firstIndex(of: $0.id) ?? .max) < (windowOrder.firstIndex(of: $1.id) ?? .max)
        }
        let plan = LocalQuotaPlan.read(savedPlans).first { plan in
            plan.source == model.snapshot?.sourceID && plan.isDefault &&
                windows.contains { plan.configuration(for: quota, window: $0) != nil }
        }
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                Circle().fill(MeterColors.provider(quota.provider)).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(accountTitle(quota, label: label))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(MeterColors.title)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("quota-provider-" + quota.provider)
                if let observation = quota.observation ?? windows.compactMap(\.observation).max() {
                    Text(observation.formatted(.relative(presentation: .named).locale(MobileStrings.locale)))
                        .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                if let balance = quota.balance {
                    Button {
                        open(QuotaWindowReference(account: quota.id, window: nil, isBalance: true))
                    } label: {
                        Text(QuotaBalanceLine.formattedBalance(balance, quota: quota, unitFirst: quota.isCreditBalance))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(MeterColors.cost)
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(MeterColors.costFill, in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                } else if let plan {
                    Button { showPlans(plan.id) } label: {
                        Label(mobileText("★ 默认方案", "★ Default plan"), systemImage: "chevron.right")
                            .labelStyle(MeterTrailingIcon())
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MeterColors.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(MeterColors.raised, in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
            ForEach(windows) { window in
                if window.id != windows.first?.id { MeterDivider() }
                VStack(alignment: .leading, spacing: 5) {
                    Button { open(QuotaWindowReference(quota, window)) } label: {
                        windowLine(quota, window: window)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(MeterCardPressStyle())
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("quota-window-" + window.id)
                    if model.snapshot?.offlineSince == nil, !window.hasReset(at: date),
                       let plan, let config = plan.configuration(for: quota, window: window) {
                        DefaultQuotaWindowEstimate(model: model, plan: plan, config: config,
                                                   observed: quota.observed(window), compact: true)
                    }
                }
            }
            if quota.provider == "codex" {
                let key = CodexResetKey(source: sourceID, account: quota.account)
                MeterDivider()
                CodexResetCard(model: model, key: key, accountName: accountTitle(quota, label: label), now: date)
                    .id(key)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .modifier(MeterCard(padding: 0))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quota-account-" + quota.id)
    }

    private func windowLine(_ quota: UsageReport.Quota, window: UsageReport.Quota.Window) -> some View {
        let tone = quotaTone(window, at: date)
        let amount = quotaAmount(window)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(windowTitle(quota, window)).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MeterColors.title).lineLimit(1).minimumScaleFactor(0.75)
                if let reset = window.resetDate, reset > date {
                    let time = MeterDate.remaining(until: reset, from: date, compact: true, unitSymbols: true)
                    Text(mobileText(time + " 重置", time))
                        .font(.system(size: 10)).foregroundStyle(tone == .danger ? MeterColors.danger : MeterColors.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityLabel(tr("下次重置 ") + MeterDate.absolute(reset))
                }
                Spacer(minLength: 1)
                Text(amount).font(.system(size: 17, weight: .bold, design: .monospaced))
                    .foregroundStyle(tone.ink).fixedSize(horizontal: true, vertical: false)
                    .modifier(MeterNumberMotion(value: amount))
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MeterColors.muted).accessibilityHidden(true)
            }
            if let remaining = window.remainingPercent {
                QuotaMeter(fraction: remaining / 100, ink: tone.ink, height: 6)
            }
            let arrangement = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 6))
            arrangement {
                estimateLine(window)
                if !type.isAccessibilitySize { Spacer(minLength: 2) }
                QuotaSignal(window: window, date: date)
                    .layoutPriority(1)
            }
            if window.hasReset(at: date) {
                let stamp = quota.observed(window).map { " · " + MeterDate.absolute($0) } ?? ""
                MeterMeta(tr("上次读数") + stamp, icon: "clock")
            }
        }
    }

    @ViewBuilder
    private func estimateLine(_ window: UsageReport.Quota.Window) -> some View {
        if !window.hasReset(at: date), let estimate = window.estimate {
            HStack(spacing: 5) {
                if let available = estimate.costMicros {
                    Text(tr("可用") + " " + UsageText.estimate(available, fractionDigits: 0...2)).foregroundStyle(MeterColors.cost)
                }
                if let full = estimate.fullCostMicros {
                    Text(tr("整窗") + " " + UsageText.estimate(full, fractionDigits: 0...2)).foregroundStyle(MeterColors.secondary)
                }
            }
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }


}

struct QuotaProviderName: View {
    let provider: String

    var body: some View {
        let full = ProviderNames.label(provider)
        let short = ProviderNames.shortLabel(provider)
        if full == short {
            Text(full).lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                Text(full).fixedSize(horizontal: true, vertical: false)
                Text(short).lineLimit(1)
            }
        }
    }
}

private struct QuotaBalanceLine: View {
    let quota: UsageReport.Quota
    let balance: String

    var body: some View {
        let title = quota.isCreditBalance ? tr("积分余额") : quota.balanceUnit == "USD" ? tr("美元余额") : tr("账户余额")
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(MeterColors.title)
            Spacer(minLength: 4)
            Text(Self.formattedBalance(balance, quota: quota))
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .foregroundStyle(MeterColors.cost)
        }
    }

    static func formattedBalance(_ balance: String, quota: UsageReport.Quota, unitFirst: Bool = false) -> String {
        let decimal = Decimal(string: balance, locale: Locale(identifier: "en_US_POSIX"))
        let amount = decimal.map { value in
            if quota.isCreditBalance {
                return unitFirst && value.magnitude >= Decimal(1) / 100
                    ? value.formatted(.number.precision(.fractionLength(2)).locale(MobileStrings.locale))
                    : UsageFormatter.creditAmount(value)
            }
            return value != 0 && value.magnitude < Decimal(1) / 100 ? "<0.01" :
                value.formatted(.number.precision(.fractionLength(0...2)))
        } ?? (balance == "unlimited" ? tr("不限") : balance)
        let unit = quota.isCreditBalance ? (unitFirst ? "Credits" : tr("积分")) : quota.balanceUnit
        return (unitFirst ? [unit, amount] : [amount, unit]).compactMap { $0 }.joined(separator: " ")
    }
}

func quotaAmount(_ window: UsageReport.Quota.Window) -> String {
    let amount = UsageText.quota(window)
    return amount.isEmpty ? tr("未知") : amount
}

struct QuotaDetailSheet: View {
    private enum Scope: Hashable {
        case window(String), balance
    }

    let model: MobileModel
    let reference: QuotaWindowReference

    @State private var scope: Scope?
    @State private var detent: PresentationDetent = .large
    @AppStorage(QuotaDisplayOrder.key) private var preferences = Data()
    @AppStorage(LocalQuotaPlan.storageKey) private var plans = Data()

    var body: some View {
        Group {
            if let report = model.snapshot?.report, let account = report.quotaAccount(matching: reference.account) {
                detail(account, report: report)
            } else {
                MeterMeta(tr("暂无窗口读数")).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .presentationDetents([.fraction(0.8), .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackground(MeterColors.canvas)
    }

    private func detail(_ account: UsageReport.Quota, report: UsageReport) -> some View {
        let order = QuotaDisplayOrder(preferences).windows(for: account.provider, in: report)
        let windows = (account.windows ?? []).sorted {
            (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max)
        }
        let choices = windows.map { Scope.window($0.id) } + (account.balance == nil ? [] : [.balance])
        let preferred = account.preferredWindow(in: windows).map { Scope.window($0.id) } ?? .balance
        let requested = reference.isBalance ? Scope.balance : reference.window.map(Scope.window) ?? preferred
        let initial = choices.contains(requested) ? requested : preferred
        let current = scope.flatMap { choices.contains($0) ? $0 : nil } ?? initial
        let item = windows.first { current == .window($0.id) }.map { QuotaItem(quota: account, window: $0) }
        let plan = LocalQuotaPlan.read(plans).first {
            $0.isDefault && $0.source == model.snapshot?.sourceID && $0.provider == account.provider
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if choices.count > 1 {
                    scopeControl(account, windows: windows, choices: choices, current: current)
                }
                if let item {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        QuotaWindowDetails(model: model, item: item, plan: plan, date: context.date,
                                           device: report.quotaDeviceName(account, window: item.window))
                    }
                } else if current == .balance, let balance = account.balance {
                    QuotaBalanceLine(quota: account, balance: balance).modifier(MeterCard(hero: true))
                    if let observed = account.observation {
                        MeterMeta(tr("采集于 ") + MeterDate.absolute(observed), icon: "clock")
                    }
                    if model.snapshot?.isToday(at: .now) == true, let totals = account.todayUsage {
                        VStack(alignment: .leading, spacing: 8) {
                            MeterSection(tr("本账户今日用量"))
                            UsageMetrics(totals, singleDay: true)
                        }
                        .modifier(MeterCard())
                    }
                } else {
                    MeterMeta(tr("暂无窗口读数"))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .foregroundStyle(MeterColors.text)
        }
        .modifier(MeterScrollMotion())
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar(compact: true, solid: true) {
                Circle().fill(MeterColors.provider(account.provider)).frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(accountTitle(account, label: report.quotaLabel(account, among: report.quotaAccounts)))
                    .font(.system(size: 16, weight: .bold)).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("quota-window-heading")
                Text(mobileText("窗口详情", "Window details"))
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(MeterColors.muted).lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }

    private func scopeControl(_ account: UsageReport.Quota, windows: [UsageReport.Quota.Window], choices: [Scope], current: Scope) -> some View {
        let selection = Binding(get: { current }, set: { scope = $0 })
        let title: (Scope) -> String = { value in
            if value == .balance { return tr("余额") }
            guard let window = windows.first(where: { value == .window($0.id) }) else { return "" }
            return windowTitle(account, window)
        }
        return MeterChoice(title: tr("额度窗口"), choices: choices, selection: selection, label: title,
                           styled: true, prominent: true, scrollable: choices.count > 2)
            .accessibilityIdentifier("quota-window-choice")
    }
}

private struct QuotaWindowDetails: View {
    let model: MobileModel
    let item: QuotaItem
    let plan: LocalQuotaPlan?
    let date: Date
    let device: String?

    var body: some View {
        let tone = quotaTone(item.window, at: date)
        let amount = quotaAmount(item.window)
        let expired = item.window.hasReset(at: date)
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(expired ? tr("上次官方余量") : tr("官方余量")).foregroundStyle(MeterColors.muted)
                Spacer(minLength: 4)
                if let reset = item.window.resetDate, reset > date {
                    let time = MeterDate.remaining(until: reset, from: date, compact: true, unitSymbols: true)
                    Text(mobileText(time + " 后重置", "Resets in " + time) + " · " + MeterDate.shortStamp(reset, relativeTo: date))
                        .foregroundStyle(MeterColors.secondary).lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityLabel(tr("下次重置 ") + MeterDate.absolute(reset))
                }
            }
            .font(.system(size: 11))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(amount)
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .foregroundStyle(tone.ink).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 3)
                if !expired, let available = item.window.estimate?.costMicros {
                    Text(tr("可用") + " " + UsageText.estimate(available, fractionDigits: 0...2))
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(MeterColors.cost).lineLimit(1).minimumScaleFactor(0.7)
                    MeterAPIBadge()
                }
            }
            if let remaining = item.window.remainingPercent {
                QuotaMeter(fraction: remaining / 100, ink: tone.ink, height: 7).id(item.window.id)
            }
            HStack(spacing: 6) {
                if let remaining = item.window.remainingPercent {
                    let used = min(1, max(0, 1 - remaining / 100)).formatted(.percent.precision(.fractionLength(0...1)).locale(MobileStrings.locale))
                    Text(tr("本窗已用 \(String(describing: used))"))
                } else if let used = item.window.usedAmount, let total = item.window.totalAmount {
                    Text(tr("本窗已用 \(String(describing: used)) / \(String(describing: total))") + (item.window.unit.map { " \($0)" } ?? ""))
                }
                Spacer(minLength: 2)
                if let observation = item.quota.observed(item.window) {
                    let relative = observation.formatted(.relative(presentation: .named).locale(MobileStrings.locale))
                    Text(device.map { mobileText("采集自 " + $0, "From " + $0) + " · " + relative } ?? relative)
                        .lineLimit(1).truncationMode(.middle)
                        .accessibilityHint(MeterDate.absolute(observation))
                } else if let device {
                    Text(device).lineLimit(1).truncationMode(.middle)
                }
            }
            .font(.system(size: 10)).foregroundStyle(MeterColors.muted)
            if expired { MeterMeta(tr("重置后尚未收到新读数")) }
            else if item.window.resetDate == nil { MeterMeta(tr("重置时间未知")) }
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .modifier(MeterCard(padding: 0, radius: 15))
        QuotaWindowActivity(window: item.window, now: date).id(item.window.id)
        if !expired, let usage = item.window.recordedUsage {
            QuotaWindowModels(usage: usage)
        }
        if let previous = item.window.basis?.previous {
            QuotaSampleList(title: tr("上个窗口"), cycle: previous, samples: previous.samples ?? [],
                            empty: tr("暂无额度消耗分段"), recent: false)
                .padding(.horizontal, 14).padding(.vertical, 13)
                .modifier(MeterCard(padding: 0, radius: 15))
        }
        if !expired, let plan, let config = plan.configuration(for: item.quota, window: item.window) {
            DefaultQuotaWindowEstimate(model: model, plan: plan, config: config, observed: item.quota.observed(item.window))
        }
    }

}

private struct DefaultQuotaWindowEstimate: View {
    private struct Request: Equatable {
        let plan: LocalQuotaPlan
        let config: LocalQuotaPlan.Configuration
        let observed: Date?
        let online: Bool
    }

    let model: MobileModel
    let plan: LocalQuotaPlan
    let config: LocalQuotaPlan.Configuration
    let observed: Date?
    var compact = false
    @State private var loaded: (Request, QuotaPlanPreviewResult)?

    var body: some View {
        let request = Request(plan: plan, config: config, observed: observed, online: model.snapshot?.offlineSince == nil)
        VStack(spacing: 0) {
            if compact {
                if loaded?.0 == request, case .estimate(let estimate) = loaded?.1, let tokens = estimate.windowTokens {
                    HStack {
                        let terms = estimate.allocations.prefix(3).compactMap { item in
                            item.tokens.map { item.label + " " + UsageText.tokens($0, singleDay: true) }
                        }
                        Label(terms.isEmpty ? plan.name : terms.joined(separator: " · "), systemImage: "star.fill")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(MeterColors.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text(tr("预计") + " " + UsageText.tokens(tokens, singleDay: true))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(MeterColors.token).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(MeterColors.raised, in: .rect(cornerRadius: 8))
                }
            } else {
                fullEstimate(request)
            }
        }
        .task(id: request) {
            do {
                let estimate = try await model.estimateQuotaPlan(source: plan.source, id: plan.id, name: plan.name, configuration: config)
                try Task.checkCancellation()
                loaded = (request, estimate.map(QuotaPlanPreviewResult.estimate) ?? .unavailable(tr("当前方案暂无可用的整窗估算")))
            } catch {
                guard !Task.isCancelled else { return }
                loaded = (request, .unavailable(error.localizedDescription))
            }
        }
    }

    private func fullEstimate(_ request: Request) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                MeterSection(tr("整窗估算"))
                Spacer(minLength: 8)
                MeterMeta(plan.name, icon: "star.fill").lineLimit(1)
            }
            switch loaded?.0 == request ? loaded?.1 : nil {
            case .estimate(let estimate):
                if let tokens = estimate.windowTokens {
                    MeterValue(label: tr("预计可用 Token"), value: UsageText.tokens(tokens), color: MeterColors.token,
                               font: .system(.title2, design: .monospaced, weight: .semibold))
                } else {
                    MeterMeta(estimate.error ?? tr("当前方案暂无可用的整窗估算"))
                }
            case .unavailable(let message):
                MeterMeta(message)
            case nil:
                MeterSkeleton(shape: .summary, label: tr("正在读取整窗估算"))
            }
        }
        .modifier(MeterCard())
        .accessibilityIdentifier("quota-default-window-estimate")

    }
}

private struct QuotaWindowModels: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let usage: QuotaWindowUsage

    var body: some View {
        let from = UsageDay.timestamp(usage.from)
        let through = UsageDay.timestamp(usage.through)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(mobileText("本窗模型明细", "Window Models"))
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(MeterColors.title)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let from, let through {
                    let end = Calendar.current.isDate(from, inSameDayAs: through) ? MeterDate.clock(through) : MeterDate.absolute(through)
                    Text("\(MeterDate.absolute(from)) – \(end)")
                        .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            if usage.partial == true { MeterMeta(tr("从首条读数起统计")) }
            if usage.models.isEmpty {
                MeterMeta(tr("暂无可归入本窗口的模型用量"))
            } else {
                let singleDay = from.flatMap { start in through.map { $0.timeIntervalSince(start) <= 86_400 } } ?? false
                ForEach(usage.models) { model in
                    MeterDivider()
                    modelRow(model, singleDay: singleDay)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .modifier(MeterCard(padding: 0, radius: 15))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quota-window-models")
    }

    private func modelRow(_ model: QuotaWindowUsage.Model, singleDay: Bool) -> some View {
        let cacheRate = model.cacheHitRate.map { $0.formatted(.percent.precision(.fractionLength(0...1))) } ?? "—"
        let unknown = model.unknownCost ?? 0
        let fee = UsageText.dollars(model.costMicros, unknown: unknown)
        let feeText: String
        if unknown == 0 {
            feeText = UsageText.estimate(model.costMicros)
        } else {
            feeText = model.costMicros > 0 ? tr("已计价 \(String(describing: fee))") : fee
        }
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.model == "unknown" ? tr("未知模型") : model.model)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(MeterColors.title)
                    .lineLimit(stacked ? nil : 1)
                    .truncationMode(.middle)
                Text(mobileText("缓存 ", "Cache ") + cacheRate)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(model.cacheHitRate == nil ? MeterColors.muted : MeterColors.success)
            }
            if !stacked { Spacer(minLength: 0) }
            VStack(alignment: stacked ? .leading : .trailing, spacing: 3) {
                Text(UsageText.tokens(model.tokens, singleDay: singleDay) + " Token")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(MeterColors.token)
                Text(feeText).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(MeterColors.cost)
            }
            .fixedSize(horizontal: !stacked, vertical: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quota-window-model-row")
    }
}

private struct QuotaWindowActivity: View {
    let window: UsageReport.Quota.Window
    let now: Date
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let basis = window.basis
        let comparison = QuotaComparison(basis)
        let legacy = window.hasReset(at: now) ? [] : window.estimate?.samples.filter { $0.historical != true } ?? []
        if let comparison {
            comparisonSummary(comparison)
        }
        VStack(alignment: .leading, spacing: 7) {
            let rounds = basis.map { 1 + ($0.previous == nil ? 0 : 1) + ($0.earlier?.count ?? 0) } ?? 0
            Text(rounds > 1 ? mobileText("估算依据 · 近 \(rounds) 轮走势", "Valuation Basis · \(rounds) rounds") : tr("估算依据"))
                .font(.system(size: 13, weight: .bold)).foregroundStyle(MeterColors.title)
                .accessibilityAddTraits(.isHeader)
            if let basis {
                QuotaBasisTrend(basis: basis).id(window.id)
                MeterDivider().padding(.top, 5)
            }
            QuotaSampleList(title: tr("近期样本 · 5% 分段"), cycle: basis?.current,
                            samples: basis.map { $0.current.samples ?? [] } ?? legacy,
                            empty: window.hasReset(at: now) ? tr("重置后暂无新读数") : tr("暂无额度消耗分段"),
                            recent: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .modifier(MeterCard(padding: 0, radius: 15))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quota-window-activity")
    }

    private func comparisonSummary(_ comparison: QuotaComparison) -> some View {
        let delta = (comparison.deltaPercent / 100).formatted(
            .percent.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)).locale(MobileStrings.locale)
        )
        let arrangement = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return arrangement {
            comparisonCell(tr("本轮整窗"), projectedCost(comparison.currentMicros), ink: MeterColors.cost)
            comparisonCell(tr("近 \(String(describing: comparison.referenceRounds)) 轮均值"),
                           projectedCost(comparison.referenceMicros), ink: MeterColors.title)
            comparisonCell(tr("较均值"), delta, ink: comparison.isShrink ? MeterColors.warning : MeterColors.success,
                           border: comparison.isShrink ? MeterColors.warning.opacity(0.6) : nil)
        }
    }

    private func projectedCost(_ value: Double) -> String {
        Int64(exactly: value.rounded()).map { UsageText.estimate($0, fractionDigits: 0...2) } ?? "—"
    }

    private func comparisonCell(_ label: String, _ amount: String, ink: Color, border: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 10.5)).foregroundStyle(MeterColors.muted)
                .lineLimit(1).minimumScaleFactor(0.8)
            Text(amount).font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 11).padding(.vertical, 10)
        .modifier(MeterCard(padding: 0, radius: 13, border: border))
        .accessibilityElement(children: .combine)
    }
}

private struct QuotaSampleList: View {
    let title: String
    let cycle: QuotaWindowBasis.Cycle?
    let samples: [QuotaValuation.Sample]
    let empty: String
    let recent: Bool

    var body: some View {
        let rows = QuotaSampleInterval.intervals(samples)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if recent && rows.contains(where: { $0.models?.isEmpty == false }) {
                    Text(mobileText("点按展开模型用量", "Tap for model usage"))
                        .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1)
                }
            }
            if !recent, let first = cycle?.readings.first.flatMap({ UsageDay.timestamp($0.at) }),
               let last = cycle?.readings.last.flatMap({ UsageDay.timestamp($0.at) }) {
                let end = Calendar.current.isDate(first, inSameDayAs: last) ? MeterDate.clock(last) : MeterDate.absolute(last)
                MeterMeta(first == last ? MeterDate.absolute(first) : "\(MeterDate.absolute(first)) – \(end)")
            }
            if rows.isEmpty { MeterMeta(empty) }
            ForEach(rows) { row in
                SampleActivityRow(row: row, initiallyExpanded: row.id == rows.first?.id)
            }
        }
    }
}

private struct SampleActivityRow: View {
    let row: QuotaSampleInterval
    let initiallyExpanded: Bool
    @State private var expansion: Bool?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let models = row.models ?? []
        let expanded = !models.isEmpty && (expansion ?? initiallyExpanded)
        VStack(alignment: .leading, spacing: 8) {
            if models.isEmpty {
                sampleHeader(expanded: nil)
            } else {
                Button {
                    expansion = !expanded
                } label: {
                    sampleHeader(expanded: expanded)
                        .frame(maxWidth: .infinity, minHeight: type.isAccessibilitySize ? 44 : 36, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? mobileText("已展开", "Expanded") : mobileText("已折叠", "Collapsed"))
            }
            if expanded {
                MeterDivider()
                Text(tr("模型用量")).font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                ForEach(models, content: modelRow)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, expanded ? 10 : 8)
        .background(MeterColors.raised, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(expanded ? MeterColors.edge : MeterColors.line))
        .accessibilityIdentifier("quota-window-activity-row")
    }

    private func sampleHeader(expanded: Bool?) -> some View {
        let time = MeterDate.shortStamp(row.end, relativeTo: .now)
        let start = MeterDate.absolute(row.start)
        let end = MeterDate.absolute(row.end)
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0...1)).locale(MobileStrings.locale)
        let range = "\((row.from / 100).formatted(percent))–\((row.to / 100).formatted(percent))"
        let cache = row.cacheHitRate.map { $0.formatted(percent) } ?? "—"
        let cacheTitle = tr("缓存命中 \(String(describing: cache))")
        let summary = expanded == false ? row.models?.prefix(2).map { model in
            let parts = model.model.split(separator: "-")
            let family = parts.dropFirst().first.map(String.init)
            let name = (parts.first == "claude" ? family : nil)?.capitalized ?? model.model
            return name + " " + UsageText.tokens(model.tokens, singleDay: true)
        }.joined(separator: " · ") : nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text(range).font(.system(size: 12.5, weight: .bold, design: .monospaced)).foregroundStyle(MeterColors.title)
                Text(time)
                    .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.75)
                    .accessibilityLabel(start == end ? start : start + " – " + end)
                Spacer(minLength: 0)
                Text(row.costMicros.map { UsageText.dollars($0, unknown: 0) } ?? "—")
                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(row.costMicros == nil ? MeterColors.muted : MeterColors.cost)
                    .lineLimit(1)
                if let expanded {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(MeterColors.muted)
                        .accessibilityHidden(true)
                }
            }
            HStack(spacing: 5) {
                MeterBadge(title: cacheTitle, tone: row.cacheHitRate == nil ? .neutral : .success, size: 10.5, radius: 5)
                Spacer(minLength: 0)
                if let summary, !type.isAccessibilitySize {
                    Text(tr("模型用量") + ": " + summary)
                        .font(.system(size: 10)).foregroundStyle(MeterColors.muted)
                        .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.tail)
                }
                if let tokens = row.tokens {
                    Text(UsageText.tokens(tokens, singleDay: true) + " Token")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(MeterColors.token).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            if let summary, type.isAccessibilitySize {
                Text(tr("模型用量") + ": " + summary).font(.caption2).foregroundStyle(MeterColors.muted)
            }
        }
    }

    private func modelRow(_ model: QuotaWindowUsage.Model) -> some View {
        let vendor = ModelUsageRollup.vendor(model.model)
        let unknown = model.unknownCost ?? 0
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0...1)).locale(MobileStrings.locale)
        let cache = model.cacheHitRate.map { $0.formatted(percent) } ?? "—"
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle().fill(vendor?.indicator ?? MeterColors.muted).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(model.model).foregroundStyle(MeterColors.title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 1)
                Text(UsageText.tokens(model.tokens, singleDay: true)).foregroundStyle(MeterColors.token).lineLimit(1)
                Text(UsageText.dollars(model.costMicros, unknown: unknown)).foregroundStyle(MeterColors.cost).lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            HStack(spacing: 5) {
                Text(mobileText("缓存 " + cache, "Cache " + cache))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(model.cacheHitRate == nil ? MeterColors.muted : MeterColors.success)
                if unknown > 0 {
                    MeterBadge(title: UsageText.unpriced(unknown), tone: .warning, size: 10, radius: 5)
                }
            }
            .padding(.leading, 12)
        }
        .accessibilityElement(children: .combine)
    }
}
