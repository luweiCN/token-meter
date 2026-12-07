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

struct QuotaMeter: View {
    let fraction: Double
    let ink: Color
    var segments = 20
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.meterStaticRendering) private var staticRendering
    @Environment(\.meterIsScrolling) private var isScrolling
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let filled = (min(1, max(0, fraction)) * Double(segments)).rounded()
        let animateUpdates = !reduceMotion && !staticRendering && !isScrolling
        MeterEntrance(duration: 0.72) { progress in
            QuotaMeterCells(segments: segments, visible: Double(segments), direction: direction)
                .fill(MeterColors.selection)
                .overlay {
                    QuotaMeterCells(segments: segments, visible: filled * progress, direction: direction)
                        .fill(ink)
                        .animation(animateUpdates ? .easeOut(duration: 0.24) : nil, value: filled)
                }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

private struct QuotaMeterCells: Shape {
    let segments: Int
    var visible: Double
    let direction: LayoutDirection

    var animatableData: Double {
        get { visible }
        set { visible = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard segments > 0, visible.isFinite else { return Path() }
        let gap: CGFloat = min(2, rect.width / CGFloat(segments) / 2)
        let width = (rect.width - CGFloat(segments - 1) * gap) / CGFloat(segments)
        let count = Int(min(Double(segments), max(0, visible)).rounded())
        var path = Path()
        for index in 0..<count {
            let offset = CGFloat(index) * (width + gap)
            let x = direction == .rightToLeft ? rect.maxX - width - offset : rect.minX + offset
            path.addPath(Capsule().path(in: CGRect(x: x, y: rect.minY, width: width, height: rect.height)))
        }
        return path
    }
}

func quotaTone(_ window: UsageReport.Quota.Window, at date: Date) -> MeterTone {
    guard !window.hasReset(at: date), let percent = window.remainingPercent else { return .neutral }
    if percent <= 0 { return .danger }
    return percent <= 35 ? .warning : .success
}

private struct QuotaItem: Identifiable {
    let quota: UsageReport.Quota
    let window: UsageReport.Quota.Window
    var id: QuotaWindowReference { QuotaWindowReference(quota, window) }
    var name: String { quota.name + " · " + quota.displayName(for: window) }

    func resetText(at date: Date) -> String {
        if let reset = window.resetDate, reset > date { return "下次重置 · " + MeterDate.absolute(reset) }
        let previous = window.resetDate ?? window.previousResetAt.flatMap(UsageDay.timestamp)
        return previous.map { "上次重置 · " + MeterDate.absolute($0) } ?? "重置时间未知"
    }

}

struct QuotaSummary: View {
    let snapshot: UsageSnapshot
    let date: Date
    let layout: MobileLayout
    @AppStorage(QuotaDisplayOrder.key) private var preferences = Data()

    var body: some View {
        let report = snapshot.report
        let accounts = report.quotaAccounts
        let rows = QuotaDisplayOrder(preferences).accounts(in: report, at: date).prefix(4)
        Group {
            if rows.isEmpty {
                MeterMeta("暂无套餐额度").modifier(MeterCard())
            } else {
                let minimumWidth: CGFloat = layout.isPad ? 180 : 142
                let column = layout.type.isAccessibilitySize ? GridItem(.flexible())
                    : GridItem(.adaptive(minimum: minimumWidth), spacing: 8, alignment: .top)
                LazyVGrid(columns: [column], alignment: .leading, spacing: 8) {
                    ForEach(rows) { row in quotaCard(row, label: UsageReport.quotaOrdinal(row, among: accounts)) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("overview-quota-summary")
    }

    private func quotaCard(_ quota: UsageReport.Quota, label: String?) -> some View {
        let window = quota.summaryWindow(at: date)
        let amount = window.map(quotaAmount) ?? quota.balance.map { QuotaBalanceLine.formattedBalance($0, quota: quota) } ?? "未知"
        let ink = window.map { quotaTone($0, at: date).ink } ?? (quota.balance == nil ? MeterColors.muted : MeterColors.cost)
        let period = window.map(quota.displayName(for:)) ?? (quota.balance == nil ? "余量" : quota.isCreditBalance ? "积分余额" : "账户余额")
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                AgentBrandMark(providerId: quota.provider, size: 18)
                QuotaProviderName(provider: quota.provider).font(.subheadline.weight(.semibold))
                if let label {
                    Spacer(minLength: 0)
                    Text(label).font(.caption2).foregroundStyle(MeterColors.muted)
                        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(amount).font(.title3.monospacedDigit().weight(.semibold))
                    .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.7)
                    .modifier(MeterNumberMotion(value: amount))
                Spacer(minLength: 0)
                Text(period).font(.caption.monospacedDigit()).foregroundStyle(MeterColors.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            if let percent = window?.remainingPercent {
                UsageShareBar(share: percent / 100, ink: ink)
            } else {
                Color.clear.frame(height: 4).accessibilityHidden(true)
            }
        }
        .foregroundStyle(MeterColors.title)
        .modifier(MeterCard(padding: 12))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("overview-quota-account-" + quota.id)
    }
}

struct AccountQuotaPage: View {
    private struct ProviderGroup: Identifiable {
        var accounts: [UsageReport.Quota]
        var id: String { accounts[0].id }
        var provider: String { accounts[0].provider }
    }

    let model: MobileModel
    let layout: MobileLayout
    let addDevice: () -> Void
    let openWindow: (QuotaWindowReference) -> Void
    let openPlanning: () -> Void
    @State private var showsOrder = false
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
                ConnectPrompt(title: "连接后查看账户额度", add: addDevice)
            }
        }
        .refreshable { await model.refresh() }
        .sheet(isPresented: $showsOrder) { QuotaOrderSheet(model: model) }
    }

    private func quotaSections(_ snapshot: UsageSnapshot, now: Date) -> some View {
        let report = snapshot.report
        let accounts = report.quotaAccounts
        let display = QuotaDisplayOrder(preferences)
        let groups = display.accounts(in: report, at: now).reduce(into: [ProviderGroup]()) { groups, account in
            if let last = groups.indices.last, groups[last].provider == account.provider {
                groups[last].accounts.append(account)
            } else {
                groups.append(ProviderGroup(accounts: [account]))
            }
        }
        let arrangement = layout.columns ? AnyLayout(HStackLayout(alignment: .top, spacing: 17))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        return arrangement {
            VStack(alignment: .leading, spacing: 12) {
                planningCard
                UpcomingQuotaResets(report: report, now: now, open: openWindow)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 10) {
                MeterSection(title: "账户额度") {
                    if !groups.isEmpty {
                        Button("排序", systemImage: "arrow.up.arrow.down") { showsOrder = true }
                            .modifier(MeterAction(.link))
                            .accessibilityIdentifier("quota-order")
                    }
                }
                if groups.isEmpty {
                    MeterMeta("暂无账户额度").modifier(MeterCard())
                }
                ForEach(groups) { group in
                    QuotaProviderCard(provider: group.provider, accounts: group.accounts, allAccounts: accounts,
                                      report: report, windowOrder: display.windows(for: group.provider, in: report),
                                      date: now, open: openWindow)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var planningCard: some View {
        Button(action: openPlanning) {
            HStack(spacing: 11) {
                Image(systemName: "slider.horizontal.3")
                    .font(.headline).foregroundStyle(MeterColors.token)
                    .frame(width: 38, height: 38)
                    .background(MeterColors.selection, in: .rect(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("额度预估").font(.headline).foregroundStyle(MeterColors.title)
                    MeterMeta("按模型方案查看 Token 和缓存预估")
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(MeterColors.muted)
                    .accessibilityHidden(true)
            }
            .modifier(MeterCard(hero: true, padding: 13))
            .contentShape(.rect)
        }
        .buttonStyle(MeterCardPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quota-planning")
    }
}

private struct UpcomingQuotaResets: View {
    let report: UsageReport
    let now: Date
    let open: (QuotaWindowReference) -> Void

    var body: some View {
        let rows = UsageReport.upcomingResets(in: report.quotaAccounts, at: now).prefix(3).map {
            QuotaItem(quota: $0.quota, window: $0.window)
        }
        VStack(alignment: .leading, spacing: 10) {
            MeterSection("接下来三次重置")
            VStack(alignment: .leading, spacing: 2) {
                if rows.isEmpty { MeterMeta("暂无重置时间").padding(.vertical, 6) }
                ForEach(rows) { item in
                    if item.id != rows.first?.id { MeterDivider() }
                    if let reset = item.window.resetDate { resetRow(item, reset: reset) }
                }
            }
            .modifier(MeterCard(padding: 13))
        }
    }

    private func resetRow(_ item: QuotaItem, reset: Date) -> some View {
        Button { open(item.id) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    AgentBrandMark(providerId: item.quota.provider, size: 15)
                    ViewThatFits(in: .horizontal) {
                        Text(item.name).fixedSize(horizontal: true, vertical: false)
                        Text(ProviderNames.shortLabel(item.quota.provider) + " · " + item.quota.displayName(for: item.window))
                            .lineLimit(1)
                    }
                    .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    Text(MeterDate.remaining(until: reset, from: now, compact: true))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(MeterColors.token)
                        .lineLimit(1).fixedSize()
                }
                if let device = report.quotaDeviceName(item.quota, window: item.window) {
                    ViewThatFits(in: .horizontal) {
                        resetMetadata(device: device, stamp: MeterDate.absolute(reset), fitName: true)
                        resetMetadata(device: device, stamp: MeterDate.shortStamp(reset, relativeTo: now))
                    }
                } else {
                    resetMetadata(device: nil, stamp: MeterDate.shortStamp(reset, relativeTo: now))
                }
            }
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 49, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func resetMetadata(device: String?, stamp: String, fitName: Bool = false) -> some View {
        HStack(spacing: 7) {
            if let device {
                Label(device, systemImage: "laptopcomputer")
                    .lineLimit(1)
                    .fixedSize(horizontal: fitName, vertical: false)
            }
            Spacer(minLength: 4)
            Label(stamp, systemImage: "clock")
                .lineLimit(1)
                .fixedSize()
        }
        .font(.caption)
        .foregroundStyle(MeterColors.muted)
    }
}

private struct QuotaProviderCard: View {
    let provider: String
    let accounts: [UsageReport.Quota]
    let allAccounts: [UsageReport.Quota]
    let report: UsageReport
    let windowOrder: [String]
    let date: Date
    let open: (QuotaWindowReference) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                AgentBrandMark(providerId: provider, size: 20)
                QuotaProviderName(provider: provider)
            }
            .font(.headline)
            .foregroundStyle(MeterColors.title)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("quota-provider-" + provider)
            ForEach(accounts) { quota in
                if quota.id != accounts.first?.id { MeterDivider() }
                account(quota)
            }
        }
        .modifier(MeterCard())
    }

    private func account(_ quota: UsageReport.Quota) -> some View {
        let windows = (quota.windows ?? []).sorted {
            (windowOrder.firstIndex(of: $0.id) ?? .max) < (windowOrder.firstIndex(of: $1.id) ?? .max)
        }
        return Button {
            open(QuotaWindowReference(account: quota.id, window: nil, isBalance: windows.isEmpty))
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    if let label = report.quotaLabel(quota, among: allAccounts) {
                        MeterMeta(label)
                    }
                    ForEach(windows) { window in
                        windowLine(quota, window: window)
                    }
                    if let balance = quota.balance {
                        QuotaBalanceLine(quota: quota, balance: balance)
                    }
                }
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    .foregroundStyle(MeterColors.muted)
                    .padding(.top, 4)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(MeterCardPressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("查看额度估算和采集记录")
        .accessibilityIdentifier("quota-account-" + quota.id)
    }

    private func windowLine(_ quota: UsageReport.Quota, window: UsageReport.Quota.Window) -> some View {
        let tone = quotaTone(window, at: date)
        let amount = quotaAmount(window)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(quota.displayName(for: window)).font(.subheadline.weight(.medium))
                    .foregroundStyle(MeterColors.title).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 1)
                if let reset = window.resetDate, reset > date {
                    Text(MeterDate.shortStamp(reset, relativeTo: date) + " 重置")
                        .font(.caption2).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityLabel("下次重置 " + MeterDate.absolute(reset))
                }
                Text(amount).font(.system(.subheadline, design: .monospaced, weight: .semibold))
                    .foregroundStyle(tone.ink).fixedSize(horizontal: true, vertical: false)
                    .modifier(MeterNumberMotion(value: amount))
            }
            if let remaining = window.remainingPercent {
                QuotaMeter(fraction: remaining / 100, ink: tone.ink)
            }
            if window.hasReset(at: date) {
                let stamp = quota.observed(window).map { " · " + MeterDate.absolute($0) } ?? ""
                MeterMeta("上次读数" + stamp, icon: "clock")
            }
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
        let title = quota.isCreditBalance ? "积分余额" : quota.balanceUnit == "USD" ? "美元余额" : "账户余额"
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(MeterColors.title)
            Spacer(minLength: 4)
            Text(Self.formattedBalance(balance, quota: quota))
                .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                .foregroundStyle(MeterColors.cost)
        }
    }

    static func formattedBalance(_ balance: String, quota: UsageReport.Quota) -> String {
        let decimal = Decimal(string: balance, locale: Locale(identifier: "en_US_POSIX"))
        let amount = decimal.map { value in
            if quota.isCreditBalance { return UsageFormatter.creditAmount(value) }
            return value != 0 && value.magnitude < Decimal(1) / 100 ? "<0.01" :
                value.formatted(.number.precision(.fractionLength(0...2)))
        } ?? (balance == "unlimited" ? "不限" : balance)
        let unit = quota.isCreditBalance ? "积分" : quota.balanceUnit
        return [amount, unit].compactMap { $0 }.joined(separator: " ")
    }
}

func quotaAmount(_ window: UsageReport.Quota.Window) -> String {
    let amount = UsageText.quota(window)
    return amount.isEmpty ? "未知" : amount
}

struct QuotaDetailSheet: View {
    private enum Scope: Hashable {
        case window(String), balance
    }

    let model: MobileModel
    let reference: QuotaWindowReference

    @State private var scope: Scope?
    @State private var detent: PresentationDetent = .fraction(0.8)
    @AppStorage(QuotaDisplayOrder.key) private var preferences = Data()
    @AppStorage(LocalQuotaPlan.storageKey) private var plans = Data()

    var body: some View {
        Group {
            if let report = model.snapshot?.report, let account = report.quotaAccount(matching: reference.account) {
                detail(account, report: report)
            } else {
                MeterMeta("暂无窗口读数").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .presentationDetents([.fraction(0.8), .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .modifier(MeterSheetSurface())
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
            LazyVStack(alignment: .leading, spacing: 13) {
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
                        MeterMeta("采集于 " + MeterDate.absolute(observed), icon: "clock")
                    }
                    if model.snapshot?.isToday(at: .now) == true, let totals = account.todayUsage {
                        VStack(alignment: .leading, spacing: 8) {
                            MeterSection("本账户今日用量")
                            UsageMetrics(totals, singleDay: true)
                        }
                        .modifier(MeterCard())
                    }
                } else {
                    MeterMeta("暂无窗口读数")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .foregroundStyle(MeterColors.text)
        }
        .modifier(MeterScrollMotion())
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar {
                AgentBrandMark(providerId: account.provider, size: 22)
                QuotaProviderName(provider: account.provider)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("quota-window-heading")
                Spacer(minLength: 4)
                if let label = report.quotaLabel(account, among: report.quotaAccounts) {
                    MeterMeta(label).lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func scopeControl(_ account: UsageReport.Quota, windows: [UsageReport.Quota.Window], choices: [Scope], current: Scope) -> some View {
        let selection = Binding(get: { current }, set: { scope = $0 })
        let title: (Scope) -> String = { value in
            if value == .balance { return "余额" }
            return windows.first { value == .window($0.id) }.map(account.displayName(for:)) ?? ""
        }
        let compact = choices.count == 2 && windows.allSatisfy { account.displayName(for: $0).count <= 7 }
        HStack {
            MeterMeta("额度窗口")
            Spacer(minLength: 8)
            if compact {
                MeterChoice(title: "额度窗口", choices: choices, selection: selection, label: title, compact: true)
            } else {
                MeterMenuChoice(title: "额度窗口", choices: choices, selection: selection, label: title)
            }
        }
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
        VStack(alignment: .leading, spacing: 8) {
            MeterValue(label: item.window.hasReset(at: date) ? "上次官方余量" : "官方余量", value: amount, color: tone.ink)
            if let remaining = item.window.remainingPercent {
                QuotaMeter(fraction: remaining / 100, ink: tone.ink)
                    .id(item.window.id)
                let used = min(1, max(0, 1 - remaining / 100)).formatted(.percent.precision(.fractionLength(0...1)))
                MeterMeta("本窗已用 \(used)")
            } else if let used = item.window.usedAmount, let total = item.window.totalAmount {
                MeterMeta("本窗已用 \(used) / \(total)" + (item.window.unit.map { " \($0)" } ?? ""))
            }
        }
        .modifier(MeterCard(hero: true))
        if let plan, let config = plan.configuration(for: item.quota, window: item.window), !item.window.hasReset(at: date) {
            DefaultQuotaWindowEstimate(model: model, plan: plan, config: config, observed: item.quota.observed(item.window))
        }
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("重置与读数").font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                Spacer(minLength: 2)
                if let reset = item.window.resetDate, reset > date {
                    MeterMeta("\(MeterDate.remaining(until: reset, from: date))后重置")
                }
            }
            MeterDivider()
            MeterMeta(item.resetText(at: date), icon: "clock")
            if let previous = item.window.previousResetAt.flatMap(UsageDay.timestamp), !item.window.hasReset(at: date) {
                MeterMeta("上次重置 · " + MeterDate.absolute(previous), icon: "clock.arrow.circlepath")
            }
            if let observation = item.quota.observed(item.window) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        if let device { MeterMeta(device, icon: "laptopcomputer") }
                        MeterMeta("采集于 " + MeterDate.absolute(observation))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if let device { MeterMeta(device, icon: "laptopcomputer") }
                        MeterMeta("采集于 " + MeterDate.absolute(observation))
                    }
                }
            }
            if item.window.hasReset(at: date) { MeterMeta("重置后尚未收到新读数") }
        }
        .modifier(MeterCard())
        if !item.window.hasReset(at: date), let usage = item.window.recordedUsage {
            QuotaWindowModels(usage: usage)
        }
        QuotaWindowActivity(window: item.window, now: date)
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
    @State private var loaded: (Request, QuotaPlanPreviewResult)?

    var body: some View {
        let request = Request(plan: plan, config: config, observed: observed, online: model.snapshot?.offlineSince == nil)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                MeterSection("整窗估算")
                Spacer(minLength: 8)
                MeterMeta(plan.name, icon: "star.fill").lineLimit(1)
            }
            switch loaded?.0 == request ? loaded?.1 : nil {
            case .estimate(let estimate):
                if let tokens = estimate.windowTokens {
                    MeterValue(label: "预计可用 Token", value: UsageText.tokens(tokens), color: MeterColors.token,
                               font: .system(.title2, design: .monospaced, weight: .semibold))
                } else {
                    MeterMeta(estimate.error ?? "当前方案暂无可用的整窗估算")
                }
            case .unavailable(let message):
                MeterMeta(message)
            case nil:
                MeterSkeleton(shape: .summary, label: "正在读取整窗估算")
            }
        }
        .modifier(MeterCard())
        .accessibilityIdentifier("quota-default-window-estimate")
        .task(id: request) {
            do {
                let estimate = try await model.estimateQuotaPlan(source: plan.source, id: plan.id, name: plan.name, configuration: config)
                try Task.checkCancellation()
                loaded = (request, estimate.map(QuotaPlanPreviewResult.estimate) ?? .unavailable("当前方案暂无可用的整窗估算"))
            } catch {
                guard !Task.isCancelled else { return }
                loaded = (request, .unavailable(error.localizedDescription))
            }
        }
    }
}

private struct QuotaWindowModels: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let usage: QuotaWindowUsage

    var body: some View {
        let from = UsageDay.timestamp(usage.from)
        let through = UsageDay.timestamp(usage.through)
        VStack(alignment: .leading, spacing: 10) {
            MeterSection("本窗模型用量")
            if let from, let through {
                let end = Calendar.current.isDate(from, inSameDayAs: through) ? MeterDate.clock(through) : MeterDate.absolute(through)
                MeterMeta("\(MeterDate.absolute(from)) – \(end)")
            }
            if usage.partial == true { MeterMeta("从首条读数起统计") }
            if usage.models.isEmpty {
                MeterMeta("暂无可归入本窗口的模型用量")
            } else {
                let singleDay = from.flatMap { start in through.map { $0.timeIntervalSince(start) <= 86_400 } } ?? false
                ForEach(usage.models) { model in
                    MeterDivider()
                    modelRow(model, singleDay: singleDay)
                }
            }
        }
        .modifier(MeterCard())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quota-window-models")
    }

    private func modelRow(_ model: QuotaWindowUsage.Model, singleDay: Bool) -> some View {
        let cacheRate = model.cacheHitRate.map { $0.formatted(.percent.precision(.fractionLength(0...1))) } ?? "未知"
        let unknown = model.unknownCost ?? 0
        let fee = UsageText.dollars(model.costMicros, unknown: unknown)
        let feeText: String
        if unknown == 0 {
            feeText = "估算 \(fee)"
        } else {
            feeText = model.costMicros > 0 ? "已计价 \(fee)" : fee
        }
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.model == "unknown" ? "未知模型" : model.model)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MeterColors.title)
                    .lineLimit(stacked ? nil : 1)
                    .truncationMode(.middle)
                MeterMeta("缓存命中 \(cacheRate)")
            }
            if !stacked { Spacer(minLength: 0) }
            VStack(alignment: stacked ? .leading : .trailing, spacing: 4) {
                Text(UsageText.tokens(model.tokens, singleDay: singleDay) + " Token")
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(MeterColors.token)
                MeterMeta(feeText)
            }
            .fixedSize(horizontal: !stacked, vertical: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quota-window-model-row")
    }
}

private struct QuotaWindowActivity: View {
    private struct Interval: Identifiable {
        let id: String
        let start: Date
        let end: Date
        let from: Double
        var to: Double
        var tokens: Int64?
        var costMicros: Int64?
    }

    let window: UsageReport.Quota.Window
    let now: Date

    var body: some View {
        let basis = window.basis
        let legacy = window.hasReset(at: now) ? [] : window.estimate?.samples.filter { $0.historical != true } ?? []
        VStack(alignment: .leading, spacing: 10) {
            MeterSection("估算依据")
            if let basis {
                QuotaBasisTrend(basis: basis).id(window.id)
            }
            period("本窗口", cycle: basis?.current, samples: basis.map { $0.current.samples ?? [] } ?? legacy,
                   empty: window.hasReset(at: now) ? "重置后暂无新读数" : "暂无额度消耗分段")
            MeterDivider()
            period("上个窗口", cycle: basis?.previous, samples: basis?.previous?.samples ?? [],
                   empty: basis?.previous == nil ? "暂无上个窗口读数" : "暂无额度消耗分段")
        }
        .modifier(MeterCard())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quota-window-activity")
    }

    private func period(_ title: String, cycle: QuotaWindowBasis.Cycle?, samples: [QuotaValuation.Sample], empty: String) -> some View {
        let rows = intervals(samples)
        let first = cycle?.readings.first.flatMap { UsageDay.timestamp($0.at) }
        let last = cycle?.readings.last.flatMap { UsageDay.timestamp($0.at) }
        return VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                .accessibilityAddTraits(.isHeader)
            if let first, let last {
                let end = Calendar.current.isDate(first, inSameDayAs: last) ? MeterDate.clock(last) : MeterDate.absolute(last)
                MeterMeta(first == last ? MeterDate.absolute(first) : "\(MeterDate.absolute(first)) – \(end)")
            }
            if rows.isEmpty {
                MeterMeta(empty)
            } else {
                ForEach(rows) { row in
                    MeterDivider()
                    activityRow(row)
                }
            }
        }
    }

    private func activityRow(_ row: Interval) -> some View {
        let start = MeterDate.absolute(row.start)
        let end = Calendar.current.isDate(row.start, inSameDayAs: row.end) ? MeterDate.clock(row.end) : MeterDate.absolute(row.end)
        let time = row.start == row.end ? start : "\(start) – \(end)"
        let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0...1))
        let increase = "\((row.from / 100).formatted(percent)) → \((row.to / 100).formatted(percent))"
        return HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                Text(increase).font(.subheadline.monospacedDigit().weight(.semibold)).foregroundStyle(MeterColors.title)
                MeterMeta(time)
            }
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 4) {
                let fee = row.costMicros.map { UsageText.dollars($0, unknown: 0) } ?? "未知"
                Text(fee).font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(row.costMicros == nil ? MeterColors.muted : MeterColors.cost)
                if let tokens = row.tokens {
                    MeterMeta(UsageText.tokens(tokens, singleDay: Calendar.current.isDate(row.start, inSameDayAs: row.end)) + " Token")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quota-window-activity-row")
    }

    private func intervals(_ samples: [QuotaValuation.Sample]) -> [Interval] {
        let valid = samples.compactMap { sample -> Interval? in
            guard sample.from >= 0, sample.to > sample.from, sample.to <= 100.01,
                  let start = sample.fromAt.flatMap(UsageDay.timestamp), let end = sample.toAt.flatMap(UsageDay.timestamp),
                  start <= end else { return nil }
            return Interval(id: sample.id, start: start, end: end, from: sample.from, to: min(100, sample.to),
                            tokens: sample.tokens, costMicros: sample.costMicros)
        }
        let merged = valid.reduce(into: [Interval]()) { rows, item in
            if let last = rows.indices.last, rows[last].end == item.end, abs(rows[last].to - item.from) < 0.001 {
                rows[last].to = item.to
                rows[last].tokens = sum(rows[last].tokens, item.tokens)
                rows[last].costMicros = sum(rows[last].costMicros, item.costMicros)
            } else {
                rows.append(item)
            }
        }
        return Array(merged.reversed())
    }

    private func sum(_ lhs: Int64?, _ rhs: Int64?) -> Int64? {
        guard let lhs, let rhs else { return nil }
        let result = lhs.addingReportingOverflow(rhs)
        return result.overflow ? nil : result.partialValue
    }
}
