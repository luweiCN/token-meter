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
    private struct CardEntry: Identifiable {
        let quota: UsageReport.Quota
        let window: UsageReport.Quota.Window?
        let label: String?
        var id: String { quota.id }
    }

    let snapshot: UsageSnapshot
    let date: Date
    let layout: MobileLayout
    let open: (QuotaWindowReference) -> Void
    @AppStorage(QuotaDisplayOrder.key) private var preferences = Data()
    @ScaledMetric(relativeTo: .title) private var titleScale: CGFloat = 12
    @ScaledMetric(relativeTo: .largeTitle) private var compactScale: CGFloat = 10

    private var accessibility: Bool { layout.type.isAccessibilitySize }
    private var narrow: Bool { layout.width <= 350 && !accessibility }
    private var stackedHeader: Bool { narrow || accessibility }
    private var providerFontSize: CGFloat { narrow ? titleScale * 11 / 12 : titleScale }
    private var windowFontSize: CGFloat { narrow ? compactScale * 9.5 / 10 : compactScale }
    private var readingFontSize: CGFloat {
        if accessibility { return compactScale * 1.8 }
        if layout.columns { return compactScale * 2.2 }
        return narrow ? compactScale * 1.7 : compactScale * 2
    }
    private var headerMinHeight: CGFloat { stackedHeader ? 0 : (layout.columns ? 18 : 17) }
    private var readingMinHeight: CGFloat { accessibility ? 0 : (layout.columns ? 28 : narrow ? 23 : 26) }
    private var estimateMinHeight: CGFloat { accessibility ? compactScale * 1.8 : 18 }

    var body: some View {
        let report = snapshot.report
        let accounts = report.quotaAccounts
        let entries = QuotaDisplayOrder(preferences).accounts(in: report, at: date).prefix(4).map { quota in
            let window = quota.summaryWindow(at: date)
            return CardEntry(quota: quota, window: window, label: report.quotaLabel(quota, among: accounts))
        }
        Group {
            if entries.isEmpty {
                MeterMeta(tr("暂无套餐额度")).modifier(MeterCard())
            } else {
                let gap: CGFloat = layout.columns ? 10 : 8
                let columns = Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .top),
                                    count: accessibility ? 1 : 2)
                LazyVGrid(columns: columns, alignment: .leading, spacing: gap) {
                    ForEach(entries) { entry in
                        Button {
                            open(QuotaWindowReference(account: entry.quota.id, window: entry.window?.id,
                                                      isBalance: entry.window == nil))
                        } label: {
                            quotaCard(entry, among: entries)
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

    private func quotaCard(_ entry: CardEntry, among entries: [CardEntry]) -> some View {
        let ink = cardInk(entry)
        return VStack(alignment: .leading, spacing: layout.columns ? 7 : 6) {
            alignedSlot(for: entry, among: entries, alignment: stackedHeader ? .topLeading : .leading,
                        minHeight: headerMinHeight) { headerSlot($0) }
            alignedSlot(for: entry, among: entries, alignment: .leading,
                        minHeight: readingMinHeight) { readingSlot($0) }
            QuotaMeter(fraction: (entry.window?.remainingPercent ?? 0) / 100, ink: ink,
                       height: layout.columns ? 6 : 5)
            alignedSlot(for: entry, among: entries, alignment: .topLeading,
                        minHeight: estimateMinHeight) { estimateSlot($0) }
        }
        .foregroundStyle(MeterColors.title)
        .padding(.horizontal, layout.columns ? 13 : accessibility ? 12 : 11)
        .padding(.vertical, layout.columns || accessibility ? 11 : 10)
        .modifier(MeterCard(padding: 0, radius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("overview-quota-account-" + entry.quota.id)
    }

    private func alignedSlot<Content: View>(
        for entry: CardEntry,
        among entries: [CardEntry],
        alignment: Alignment,
        minHeight: CGFloat,
        @ViewBuilder content: @escaping (CardEntry) -> Content
    ) -> some View {
        // Hidden peers share the exact column width so all cards align each slot in one layout pass without state feedback loops.
        ZStack(alignment: alignment) {
            ForEach(entries.filter { $0.id != entry.id }) { peer in
                content(peer)
                    .hidden()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            content(entry)
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: alignment)
    }

    private func cardInk(_ entry: CardEntry) -> Color {
        entry.window.map { quotaTone($0, at: date).ink }
            ?? (entry.quota.balance == nil ? MeterColors.muted : MeterColors.cost)
    }

    @ViewBuilder private func headerSlot(_ entry: CardEntry) -> some View {
        let quota = entry.quota
        let window = entry.window
        let period = window.map {
            if let pool = AntigravityQuotaPool(window: $0.id) {
                return pool.title + (layout.columns ? " · " + quota.shortWindow($0) : "")
            }
            return layout.columns ? windowTitle(quota, $0) : quota.shortWindow($0)
        } ?? (quota.balance == nil ? tr("余量") : quota.isCreditBalance ? tr("积分余额") : tr("账户余额"))
        let providerRow = HStack(spacing: stackedHeader ? 4 : layout.columns ? 6 : 5) {
            Circle().fill(MeterColors.provider(quota.provider)).frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(accountTitle(quota, label: entry.label))
                .font(.system(size: providerFontSize, weight: .semibold))
                .lineLimit(1).truncationMode(.middle)
        }
        let periodLabel = Text(period)
            .font(.system(size: windowFontSize, weight: .medium,
                          design: !layout.columns && !stackedHeader ? .monospaced : .default))
            .foregroundStyle(MeterColors.muted)
            .lineLimit(1).minimumScaleFactor(0.8)
        if stackedHeader {
            VStack(alignment: .leading, spacing: 2) {
                providerRow
                periodLabel
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .center, spacing: 4) {
                providerRow
                Spacer(minLength: 1)
                periodLabel.layoutPriority(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func readingSlot(_ entry: CardEntry) -> some View {
        let quota = entry.quota
        let window = entry.window
        let amount = window.map(quotaAmount)
            ?? quota.balance.map { QuotaBalanceLine.formattedBalance($0, quota: quota) }
            ?? tr("未知")
        let ink = cardInk(entry)
        let countdown = window?.resetDate.flatMap { $0 > date ? MeterDate.remaining(until: $0, from: date, compact: true) : nil }
        let readingLabel = Text(amount)
            .font(.system(size: readingFontSize, weight: .bold, design: .monospaced))
            .foregroundStyle(ink)
            .accessibilityLabel(window.map { $0.usesHistory && QuotaHealth($0, at: date) == .danger } == true
                                ? amount + " · " + tr("低余量") : amount)
        let countdownText = countdown.map { $0 + mobileText("重置", layout.columns ? " reset" : "") }
        let countdownInk = window.map { quotaTone($0, at: date) == .danger } == true ? MeterColors.danger : MeterColors.muted
        let countdownFont: Font = .system(size: compactScale, weight: .medium,
                                          design: stackedHeader ? .monospaced : .default)
        if accessibility, let countdownText {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 4) {
                    readingLabel.fixedSize()
                    Spacer(minLength: 1)
                    Text(countdownText).font(countdownFont).monospacedDigit()
                        .foregroundStyle(countdownInk).fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    readingLabel.lineLimit(1).minimumScaleFactor(0.7)
                    Text(countdownText).font(countdownFont).monospacedDigit()
                        .foregroundStyle(countdownInk).lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            HStack(alignment: .center, spacing: 4) {
                readingLabel.lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 1)
                if let countdownText {
                    Text(countdownText).font(countdownFont).monospacedDigit()
                        .foregroundStyle(countdownInk)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func estimateSlot(_ entry: CardEntry) -> some View {
        if let window = entry.window {
            QuotaEstimateSummary(window: window, date: date, overview: true,
                                 wide: layout.columns, narrow: narrow)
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
        MeterScroll(layout: layout, spacing: 6, top: 5, bottom: 6, gutter: layout.width <= 350 ? 12 : nil) {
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
        return VStack(alignment: .leading, spacing: 6) {
            UpcomingQuotaResets(report: report, now: now, open: openWindow)
            if ordered.isEmpty {
                MeterMeta(tr("暂无账户额度")).modifier(MeterCard())
            }
            ForEach(ordered) { account in
                QuotaAccountCard(model: model, sourceID: snapshot.sourceID, quota: account, accounts: accounts,
                                 label: report.quotaLabel(account, among: accounts),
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
    let accounts: [UsageReport.Quota]
    let label: String?
    let windowOrder: [String]
    let date: Date
    let open: (QuotaWindowReference) -> Void
    let showPlans: (UUID) -> Void
    var body: some View {
        let windows = (quota.windows ?? []).sorted {
            (windowOrder.firstIndex(of: $0.id) ?? .max) < (windowOrder.firstIndex(of: $1.id) ?? .max)
        }
        let plan = LocalQuotaPlan.read(savedPlans).first { plan in
            plan.source == model.snapshot?.sourceID && plan.isDefault &&
                windows.contains { plan.configuration(for: quota, window: $0, among: accounts) != nil }
        }
        VStack(alignment: .leading, spacing: 7) {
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
                    if !window.hasReset(at: date),
                       let plan, let config = plan.configuration(for: quota, window: window, among: accounts) {
                        DefaultQuotaWindowEstimate(model: model, plan: plan, config: config,
                                                   quota: quota, window: window, date: date, compact: true)
                    }
                }
            }
            if quota.provider == "codex" {
                let key = CodexResetKey(source: sourceID, account: quota.account)
                VStack(spacing: 4) {
                    MeterDivider()
                    CodexResetCard(model: model, key: key, accountName: accountTitle(quota, label: label), now: date)
                        .id(key)
                }.padding(.horizontal, 1)
            }
        }
        .padding(.horizontal, 13).padding(.top, 11).padding(.bottom, quota.provider == "codex" ? 0 : 11)
        .modifier(MeterCard(padding: 0))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quota-account-" + quota.id)
    }

    private func windowLine(_ quota: UsageReport.Quota, window: UsageReport.Quota.Window) -> some View {
        let tone = quotaTone(window, at: date)
        let amount = quotaAmount(window)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(windowTitle(quota, window)).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(MeterColors.title).lineLimit(1).minimumScaleFactor(0.75)
                if let reset = window.resetDate, reset > date {
                    let time = MeterDate.remaining(until: reset, from: date, compact: true)
                    Text(mobileText(time + " 重置", time))
                        .font(.system(size: 10)).foregroundStyle(tone == .danger ? MeterColors.danger : MeterColors.muted)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .accessibilityLabel(tr("下次重置 ") + MeterDate.absolute(reset))
                }
                Spacer(minLength: 1)
                Text(amount).font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundStyle(tone.ink).fixedSize(horizontal: true, vertical: false)
                    .modifier(MeterNumberMotion(value: amount))
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(MeterColors.muted).accessibilityHidden(true)
            }
            if let remaining = window.remainingPercent {
                QuotaMeter(fraction: remaining / 100, ink: tone.ink, height: 6)
            }
            QuotaEstimateSummary(window: window, date: date, cached: model.snapshot?.isStale(at: date) != false)
            if window.hasReset(at: date) {
                let stamp = quota.observed(window).map { " · " + MeterDate.absolute($0) } ?? ""
                MeterMeta(tr("上次读数") + stamp, icon: "clock")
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

    @Environment(\.dynamicTypeSize) private var type
    @State private var scope: Scope?
    @State private var narrow = false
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
        .presentationCornerRadius(26)
        .presentationBackground(MeterColors.canvas)
        .onGeometryChange(for: Bool.self, of: { $0.size.width <= 350 }) { narrow = $0 }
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
        let accounts = report.quotaAccounts
        let plan = LocalQuotaPlan.read(plans).first { plan in
            plan.isDefault && plan.source == model.snapshot?.sourceID &&
                windows.contains { plan.configuration(for: account, window: $0, among: accounts) != nil }
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if choices.count > 1 {
                    scopeControl(account, windows: windows, choices: choices, current: current)
                }
                if let item {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        VStack(alignment: .leading, spacing: 12) {
                            QuotaWindowDetails(model: model, item: item, accounts: accounts, plan: plan, date: context.date,
                                               device: report.quotaDeviceName(account, window: item.window))
                        }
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
            .padding(.horizontal, narrow ? 12 : 16)
            .padding(.top, 12)
            .padding(.bottom, 24)
            .foregroundStyle(MeterColors.text)
        }
        .modifier(MeterScrollMotion())
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar(metrics: .windowDetail, solid: true) {
                Circle().fill(MeterColors.provider(account.provider)).frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                let title = Text(accountTitle(account, label: report.quotaLabel(account, among: report.quotaAccounts)))
                    .font(.system(size: 16, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("quota-window-heading")
                let subtitle = Text(mobileText("窗口详情", "Window details"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(MeterColors.muted)
                if type.isAccessibilitySize {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 9) {
                            title.fixedSize()
                            subtitle.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            title.fixedSize(horizontal: false, vertical: true)
                            subtitle.fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    HStack(spacing: 9) {
                        title.lineLimit(1).truncationMode(.middle)
                        subtitle.lineLimit(1).fixedSize()
                    }
                }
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
                           scrollable: choices.count > 2)
            .accessibilityIdentifier("quota-window-choice")
    }
}

private struct QuotaWindowDetails: View {
    let model: MobileModel
    let item: QuotaItem
    let accounts: [UsageReport.Quota]
    let plan: LocalQuotaPlan?
    let date: Date
    let device: String?
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .caption2) private var note = 11.0
    @ScaledMetric(relativeTo: .footnote) private var amountSize = 13.0
    @ScaledMetric(relativeTo: .title) private var percentSize = 28.0

    private var window: UsageReport.Quota.Window { item.window }
    private var expired: Bool { window.hasReset(at: date) }

    var body: some View {
        let comparison = window.segmentComparison(at: date)
        let compact = comparison != nil && !type.isAccessibilitySize
        VStack(alignment: .leading, spacing: compact ? 5 : type.isAccessibilitySize ? 9 : 7) {
            header(compact: compact)
            ViewThatFits(in: .horizontal) {
                if !type.isAccessibilitySize {
                    HStack(spacing: 0) {
                        remaining(compact: compact).fixedSize()
                        Spacer(minLength: 6)
                        available.fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    remaining(compact: compact)
                    available
                }
            }
            if let percent = window.remainingPercent {
                QuotaMeter(fraction: percent / 100, ink: quotaTone(window, at: date).ink, height: compact ? 6 : 7).id(window.id)
            }
            ViewThatFits(in: .horizontal) {
                if !type.isAccessibilitySize {
                    HStack(spacing: 0) {
                        used.fixedSize()
                        Spacer(minLength: 6)
                        observed.fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 4) { used; observed }
            }
            .font(.system(size: note * (compact ? 9 : 10) / 11, weight: .medium)).foregroundStyle(MeterColors.muted)
            if expired { MeterMeta(tr("重置后尚未收到新读数")) }
            else if window.resetDate == nil { MeterMeta(tr("重置时间未知")) }
            if !expired {
                let notices = quotaIssueLabels(window.summaryIssueCodes)
                if !notices.isEmpty {
                    let text = notices.joined(separator: " · ")
                    if window.isMutedSummaryIssue {
                        Text(text).font(.footnote).foregroundStyle(MeterColors.muted)
                    } else {
                        Label(text, systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(MeterColors.warning)
                    }
                }
            }
        }
        .monospacedDigit()
        .padding(.horizontal, compact ? 12 : 14).padding(.vertical, compact ? 9 : 13)
        .modifier(MeterCard(padding: 0, radius: compact ? 14 : 15))
        if !expired {
            if let value = window.projection, window.usesHistory ||
                (comparison == nil && (value.fullTokens != nil || value.fullCostMicros != nil)) {
                QuotaFullWindow(window: window, value: value)
            }
        }
        QuotaWindowActivity(window: window, comparison: comparison, expired: expired).id(window.id)
        if let usage = window.recordedUsage {
            QuotaWindowModels(usage: usage, historicalEstimate: window.usesHistory)
        }
        if let previous = window.previousReading {
            VStack(alignment: .leading, spacing: 7) {
                QuotaEarlierReading(reading: previous, detail: true, expired: expired)
                let samples = window.previousMatchesBasis ? window.basis?.previous?.samples ?? [] : []
                QuotaSampleList(title: nil, samples: samples, empty: tr("暂无额度消耗分段"), recent: false)
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .modifier(MeterCard(padding: 0))
        }
        if !window.previousMatchesBasis, let samples = window.basis?.previous?.samples, !samples.isEmpty {
            QuotaSampleList(title: mobileText("历史读数", "Past reading"), samples: samples,
                            empty: tr("暂无额度消耗分段"), recent: false)
                .padding(.horizontal, 14).padding(.vertical, 13)
                .modifier(MeterCard(padding: 0))
        }
        if let earlier = window.basis?.earlier {
            ForEach(earlier.indices, id: \.self) { index in
                let period = earlier[index]
                if let samples = period.samples, !samples.isEmpty {
                    DisclosureGroup {
                        QuotaSampleList(title: nil, samples: samples, empty: tr("暂无额度消耗分段"), recent: false)
                            .padding(.top, 7)
                    } label: {
                        MeterMeta(UsageDay.timestamp(period.through).map { MeterDate.cardStamp($0, now: date) }
                                  ?? mobileText("历史分段", "Historical segments"))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 13)
                    .modifier(MeterCard(padding: 0))
                }
            }
        }
        if !expired, let plan, let config = plan.configuration(for: item.quota, window: window, among: accounts) {
            DefaultQuotaWindowEstimate(model: model, plan: plan, config: config,
                                       quota: item.quota, window: window, date: date)
        }
    }

    private func header(compact: Bool) -> some View {
        let size = compact ? note * 10 / 11 : note
        let label = Text(expired ? tr("上次官方余量") : tr("官方余量"))
            .font(.system(size: type.isAccessibilitySize ? note * 16 / 15 : size,
                          weight: type.isAccessibilitySize ? .semibold : .medium))
            .foregroundStyle(compact || type.isAccessibilitySize ? MeterColors.secondary : MeterColors.muted)
        return Group {
            if let reset = window.resetDate, reset > date {
                let time = MeterDate.remaining(until: reset, from: date, compact: true)
                let relative = mobileText(time + "后重置", "Resets in " + time)
                let full = MeterDate.cardStamp(reset, now: date)
                let short = Calendar.current.isDate(reset, equalTo: date, toGranularity: .year)
                    ? MeterDate.shortStamp(reset, relativeTo: date) : full
                ViewThatFits(in: .horizontal) {
                    if !type.isAccessibilitySize {
                        HStack(spacing: 0) {
                            label.fixedSize()
                            Spacer(minLength: 5)
                            Text(relative + " · " + short).fixedSize().accessibilityLabel(tr("下次重置 ") + full)
                        }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        label
                        Text(relative)
                        Text(reset.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().locale(MobileStrings.locale)))
                    }
                }
            } else { label }
        }
        .font(.system(size: size, weight: .medium)).foregroundStyle(compact ? MeterColors.muted : MeterColors.secondary)
    }

    private func remaining(compact: Bool) -> some View {
        Text(quotaAmount(window))
            .font(.system(size: compact ? percentSize * 24 / 28 : percentSize, weight: .bold, design: .monospaced))
            .foregroundStyle(quotaTone(window, at: date).ink).lineLimit(1).minimumScaleFactor(0.7)
    }

    @ViewBuilder private var available: some View {
        if !expired {
            QuotaAvailable(window: window, size: amountSize, detail: true)
        }
    }

    @ViewBuilder private var used: some View {
        if !expired {
            if let progress = window.usedPercent {
                let used = (progress / 100).formatted(.percent.precision(.fractionLength(0...1)).locale(MobileStrings.locale))
                Text(tr("本窗已用 \(used)"))
            } else if let used = window.usedAmount, let total = window.totalAmount {
                Text(tr("本窗已用 \(used) / \(total)") + (window.unit.map { " \($0)" } ?? ""))
            }
        }
    }

    @ViewBuilder private var observed: some View {
        if let observation = item.quota.observed(window) {
            let relative = observation.formatted(.relative(presentation: .named).locale(MobileStrings.locale))
            Text(device.map { mobileText("采集自 " + $0, "From " + $0) + " · " + relative } ?? relative)
                .accessibilityHint(MeterDate.cardStamp(observation, now: date))
        } else if let device { Text(device) }
    }
}

private struct DefaultQuotaWindowEstimate: View {
    private struct Request: Equatable {
        let plan: LocalQuotaPlan
        let config: LocalQuotaPlan.Configuration
        let resetAt: String?
        let observed: Date?
        let snapshotReceivedAt: Date?
        let budgetMicros: Int64?
        let online: Bool
    }

    let model: MobileModel
    let plan: LocalQuotaPlan
    let config: LocalQuotaPlan.Configuration
    let quota: UsageReport.Quota
    let window: UsageReport.Quota.Window
    let date: Date
    var compact = false

    var body: some View {
        let observed = quota.observed(window)
        let snapshot = model.snapshot
        let online = snapshot?.sourceID == plan.source && snapshot?.offlineSince == nil
        let budgetMicros = window.projection?.fullCostMicros
        let request = Request(
            plan: plan,
            config: config,
            resetAt: window.resetAt,
            observed: observed,
            snapshotReceivedAt: snapshot?.receivedAt,
            budgetMicros: budgetMicros,
            online: online
        )
        let display = model.quotaPlanDisplayState(
            plan: plan,
            configuration: config,
            quota: quota,
            window: window,
            at: date
        )
        VStack(spacing: 0) {
            if compact {
                if case .estimate(let estimate) = display.result, let tokens = estimate.windowTokens {
                    let terms = estimate.allocations.prefix(3).compactMap { item in
                        item.tokens.map { item.label + " " + UsageText.tokens($0, singleDay: true) }
                    }
                    let summary = Label(terms.isEmpty ? plan.name : terms.joined(separator: " · "), systemImage: "star.fill")
                    let amount = Text(mobileText("方案整窗 ≈ ", "Full-window plan ≈ ") +
                                      UsageText.tokens(tokens, singleDay: true) + mobileText(" Token", " tokens"))
                        .fontWeight(.semibold).foregroundStyle(MeterColors.token).lineLimit(1).minimumScaleFactor(0.7)
                    VStack(alignment: .leading, spacing: 3) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 0) { summary.fixedSize(); Spacer(minLength: 4); amount.fixedSize() }
                            VStack(alignment: .leading, spacing: 4) {
                                if terms.isEmpty { summary }
                                ForEach(Array(terms.enumerated()), id: \.offset) { _, term in Text(term) }
                                amount
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let cachedAt = display.cachedAt {
                            Text(tr("缓存 · ") + MeterDate.shortStamp(cachedAt, relativeTo: date))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(MeterColors.warning)
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(MeterColors.secondary)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(MeterColors.raised, in: .rect(cornerRadius: 7))
                }
            } else {
                fullEstimate(display.result, cachedAt: display.cachedAt)
            }
        }
        .task(id: request) {
            guard request.online else { return }
            model.ensureQuotaPlanEstimate(
                plan: plan,
                configuration: config,
                quota: quota,
                window: window,
                at: date
            )
        }
    }

    private func fullEstimate(_ result: QuotaPlanPreviewResult?, cachedAt: Date?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                MeterSection(mobileText("方案整窗", "Full-window plan"))
                Spacer(minLength: 8)
                MeterMeta(plan.name, icon: "star.fill").lineLimit(1)
            }
            switch result {
            case .estimate(let estimate):
                if let tokens = estimate.windowTokens {
                    MeterValue(label: mobileText("整窗 Token", "Full-window tokens"), value: UsageText.tokens(tokens), color: MeterColors.token,
                               font: .system(.title2, design: .monospaced, weight: .semibold))
                } else {
                    MeterMeta(estimate.error ?? tr("当前方案暂无可用的整窗估算"))
                }
                if let cachedAt {
                    MeterMeta(tr("缓存 · ") + MeterDate.cardStamp(cachedAt, now: date), icon: "clock")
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
    let historicalEstimate: Bool
    private var stacked: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        let from = UsageDay.timestamp(usage.from)
        let through = UsageDay.timestamp(usage.through)
        VStack(alignment: .leading, spacing: historicalEstimate ? 9 : 6) {
            let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                Text(historicalEstimate ? mobileText("本轮已记录", "Recorded this window") : mobileText("本窗模型明细", "Window Models"))
                    .font(stacked ? .headline : .system(size: historicalEstimate ? 13 : 11, weight: historicalEstimate ? .bold : .semibold))
                    .foregroundStyle(MeterColors.title)
                    .accessibilityAddTraits(.isHeader)
                if !stacked { Spacer(minLength: 0) }
                if !historicalEstimate && !usage.models.isEmpty {
                    Text(mobileText("按用量排序", "By usage"))
                        .font(stacked ? .caption : .system(size: 9)).foregroundStyle(MeterColors.muted)
                } else if let from, let through {
                    let end = Calendar.current.isDate(from, inSameDayAs: through) ? MeterDate.clock(through) : MeterDate.cardStamp(through, now: .now)
                    Text("\(MeterDate.cardStamp(from, now: .now))–\(end)")
                        .font(stacked ? .caption : .system(size: 10, weight: .medium)).foregroundStyle(MeterColors.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if usage.partial == true { MeterMeta(tr("从首条读数起统计")) }
            if usage.models.isEmpty {
                MeterMeta(tr("暂无可归入本窗口的模型用量"))
            } else {
                let singleDay = from.flatMap { start in through.map { $0.timeIntervalSince(start) <= 86_400 } } ?? false
                ForEach(usage.models) { model in
                    if historicalEstimate || model.id != usage.models.first?.id { MeterDivider() }
                    modelRow(model, singleDay: singleDay)
                }
            }
        }
        .padding(.horizontal, historicalEstimate ? 14 : 12).padding(.vertical, historicalEstimate ? 13 : 9)
        .modifier(MeterCard(padding: 0, radius: historicalEstimate ? 15 : 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quota-window-models")
    }

    private func modelRow(_ model: QuotaWindowUsage.Model, singleDay: Bool) -> some View {
        let cacheRate = model.cacheHitRate.map { $0.formatted(.percent.precision(.fractionLength(0...1)).locale(MobileStrings.locale)) } ?? "—"
        let unknown = model.unknownCost ?? 0
        let fee = UsageText.dollars(model.costMicros, unknown: unknown)
        let feeText: String
        if unknown == 0 {
            feeText = UsageText.estimate(model.costMicros)
        } else {
            feeText = model.costMicros > 0 ? tr("已计价 \(String(describing: fee))") : fee
        }
        let inline = !historicalEstimate && !stacked && unknown == 0
        let name = model.model == "unknown" ? tr("未知模型") : model.model
        let tokens = UsageText.tokens(model.tokens, singleDay: singleDay)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: inline ? .center : .top, spacing: 0))
        let labels = inline ? AnyLayout(HStackLayout(spacing: 7)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
        let amounts = inline ? AnyLayout(HStackLayout(spacing: 7))
            : AnyLayout(VStackLayout(alignment: stacked ? .leading : .trailing, spacing: 3))
        let numberFont = stacked ? Font.caption.monospaced().weight(.semibold)
            : .system(size: inline ? 10 : 11, weight: .semibold, design: .monospaced)
        return layout {
            labels {
                Text(name)
                    .font(numberFont).foregroundStyle(MeterColors.title)
                    .lineLimit(stacked ? nil : 1)
                    .truncationMode(.middle)
                    .accessibilityLabel(name)
                Text(mobileText("缓存 ", "Cache ") + cacheRate)
                    .font(stacked ? .caption : .system(size: inline ? 9 : 10, weight: inline ? .regular : .medium))
                    .foregroundStyle(model.cacheHitRate == nil ? MeterColors.muted : MeterColors.success)
                    .fixedSize(horizontal: !stacked, vertical: true)
            }
            if !stacked { Spacer(minLength: 7) }
            amounts {
                Text(tokens + (inline ? "" : " Token"))
                    .font(numberFont).foregroundStyle(MeterColors.token)
                    .accessibilityLabel(tokens + mobileText(" Token", " tokens"))
                Text(feeText)
                    .font(stacked ? .caption.monospaced() : .system(size: inline ? 9 : 11, weight: inline ? .regular : .medium, design: .monospaced))
                    .foregroundStyle(MeterColors.cost)
                if unknown > 0 { MeterBadge(title: UsageText.unpriced(unknown), tone: .warning, size: 10, radius: 5) }
            }
            .fixedSize(horizontal: !stacked, vertical: false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quota-window-model-row")
    }
}

private struct QuotaWindowActivity: View {
    let window: UsageReport.Quota.Window
    let comparison: QuotaSegmentComparison?
    let expired: Bool
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let legacy = window.usesHistory ? [] : window.estimate?.samples ?? []
        let current = (window.basis?.current.samples ?? legacy).filter { $0.historical != true }
        let trend = window.basis.map {
            QuotaBasisTrend(basis: $0, progress: expired ? nil : window.usedPercent,
                            previousIsAdjacent: window.previousMatchesBasis && window.previousReading?.adjacent == true)
        }
        let rounds = trend?.roundCount ?? 0
        if let comparison, let current = window.projection?.fullCostMicros {
            comparisonSummary(comparison, current: current)
        }
        if !current.isEmpty || rounds > 0 {
            VStack(alignment: .leading, spacing: 7) {
                activityHeading(rounds: rounds)
                if rounds > 0 { trend }
                if !current.isEmpty {
                    QuotaSampleList(title: tr("近期样本 · 5% 分段"), samples: current,
                                    empty: tr("暂无额度消耗分段"), recent: true,
                                    active: !expired && (window.remainingPercent ?? 0) > QuotaValuation.Sample.tolerance)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .modifier(MeterCard(padding: 0, radius: 14))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("quota-window-activity")
        }
    }

    @ViewBuilder private func activityHeading(rounds: Int) -> some View {
        let title = Text(rounds > 1 ? mobileText("估算依据 · 近 \(rounds) 轮走势", "Valuation basis · \(rounds)-window trend") : tr("估算依据"))
            .font(type.isAccessibilitySize ? .headline : .system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.title)
            .accessibilityAddTraits(.isHeader)
        let labels = basisLabels
        if labels.count == 1, let basis = labels.first, !type.isAccessibilitySize {
            let badge = MeterBadge(title: basis, tone: .warning, size: 9, radius: 5)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) { title.fixedSize(); Spacer(minLength: 6); badge.fixedSize() }
                VStack(alignment: .leading, spacing: 4) { title; MeterMeta(basis) }
            }
        } else if !labels.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                title
                ForEach(labels, id: \.self) { MeterMeta($0) }
            }
        } else {
            title
        }
    }

    private var basisLabels: [String] {
        guard !expired, let context = window.estimateContext, context.kind == "current",
              let projection = window.projection else { return [] }
        let samples = projection.samples.filter { $0.historical != true }.map {
            QuotaEstimateBasis.Sample(from: $0.from, to: $0.to, fromAt: $0.fromAt, toAt: $0.toAt,
                                      costMicros: $0.costExcluded == true ? nil : $0.costMicros,
                                      tokens: $0.tokenExcluded == true ? nil : $0.tokens)
        }
        let basis = QuotaEstimateBasis(step: projection.step, from: context.from, through: context.through,
                                       costMicros: projection.stepCostMicros, tokens: projection.stepTokens,
                                       samples: samples)
        return basis?.labels(chinese: MobileLanguage.current.isChinese, locale: MobileStrings.locale,
                             money: { UsageText.dollars($0, unknown: 0) },
                             tokens: { UsageText.tokens($0, singleDay: true) + mobileText(" Token", " tokens") }) ?? []
    }

    private func comparisonSummary(_ comparison: QuotaSegmentComparison, current: Int64) -> some View {
        let delta = comparison.formattedDelta(locale: MobileStrings.locale)
        let arrangement = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 7)) : AnyLayout(HStackLayout(spacing: 7))
        return arrangement {
            comparisonCell(mobileText("本段推算整窗", "Latest segment · full window"), UsageText.estimate(current), ink: MeterColors.cost)
            comparisonCell(mobileText("上段推算整窗", "Prior segment · full window"),
                           UsageText.estimate(comparison.previousFullCostMicros), ink: MeterColors.title)
            comparisonCell(mobileText("较上段", "vs. prior segment"), delta,
                           ink: comparison.isDecrease ? MeterColors.warning : MeterColors.success,
                           border: comparison.isDecrease ? MeterColors.warning.opacity(0.4) : nil)
        }
    }

    private func comparisonCell(_ label: String, _ amount: String, ink: Color, border: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(MeterColors.muted)
                .lineLimit(2).minimumScaleFactor(0.8)
            Text(amount).font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(MeterCard(padding: 0, radius: 11, border: border))
        .accessibilityElement(children: .combine)
    }
}

private struct QuotaSampleList: View {
    let title: String?
    let samples: [QuotaValuation.Sample]
    let empty: String
    let recent: Bool
    var active = false

    var body: some View {
        let rows = QuotaSampleInterval.intervals(samples)
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if recent && rows.contains(where: { $0.models?.isEmpty == false }) {
                        Text(mobileText("点按展开模型用量", "Tap for model usage"))
                            .font(.system(size: 9)).foregroundStyle(MeterColors.muted)
                    }
                }
            }
            if rows.isEmpty {
                Text(empty).font(.system(size: 11, weight: .medium)).foregroundStyle(MeterColors.muted)
            }
            ForEach(rows) { row in
                let latest = row.id == rows.first?.id
                SampleActivityRow(row: row, initiallyExpanded: latest,
                                  inProgress: active && latest && row.isPartialStep &&
                                    row.to < 100 - QuotaValuation.Sample.tolerance)
            }
        }
    }
}

private struct SampleActivityRow: View {
    let row: QuotaSampleInterval
    let initiallyExpanded: Bool
    let inProgress: Bool
    @State private var expansion: Bool?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let models = row.models ?? []
        let expanded = !models.isEmpty && (expansion ?? initiallyExpanded)
        VStack(alignment: .leading, spacing: 5) {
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
                Text(tr("模型用量")).font(.system(size: 9, weight: .semibold)).foregroundStyle(MeterColors.muted)
                ForEach(models, content: modelRow)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, expanded ? 8 : 7)
        .background(MeterColors.raised, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(expanded ? MeterColors.edge : MeterColors.line))
        .accessibilityIdentifier("quota-window-activity-row")
    }

    private func sampleHeader(expanded: Bool?) -> some View {
        let time = row.end.map { Calendar.current.isDateInToday($0) ? MeterDate.clock($0) : MeterDate.cardStamp($0, now: .now) }
        let span = [row.start, row.end].compactMap { $0.map(MeterDate.absolute) }
        let spokenTime = span.first == span.last ? span.first : span.joined(separator: " – ")
        let issues = quotaIssueLabels(row.issues)
        let partial = mobileText("已知费用", "Known cost")
        let cost = row.costMicros.map {
            let amount = UsageText.dollars($0, unknown: 0)
            return row.hasPartialCost ? partial + " " + amount : amount
        }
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
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(range).font(.system(size: expanded == true ? 11 : 10, weight: .semibold)).foregroundStyle(MeterColors.title)
                if let time {
                    Text(time)
                        .font(.system(size: 9)).foregroundStyle(MeterColors.muted).lineLimit(2).minimumScaleFactor(0.75)
                        .accessibilityLabel(spokenTime ?? time)
                }
                Spacer(minLength: 0)
                Text(cost ?? "—")
                    .font(.system(size: expanded == true ? 11 : 10, weight: expanded == true ? .bold : .semibold, design: .monospaced))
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
            if inProgress || !issues.isEmpty {
                let progress = inProgress ? [mobileText("进行中", "In progress")] : []
                let hasFault = row.issues.contains(where: QuotaEstimateIssue.isActionableFault)
                Text((progress + issues).joined(separator: " · "))
                    .font(.caption2).foregroundStyle(hasFault ? MeterColors.warning : MeterColors.muted)
                    .fixedSize(horizontal: false, vertical: true)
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
