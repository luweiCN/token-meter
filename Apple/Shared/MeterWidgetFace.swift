import SwiftUI
import WidgetKit

enum MeterWidgetKind: String {
    case usage, todayCost, models, devices, reset, topDays, quota, heatmap, circular, rectangular

    var isLockScreen: Bool { self == .circular || self == .rectangular }

    var title: String {
        switch self {
        case .usage: tr("今日用量")
        case .todayCost: tr("今日费用")
        case .models: tr("今日模型排行")
        case .devices: tr("今日设备用量")
        case .reset: tr("下一次重置")
        case .topDays: tr("七日消耗排行")
        case .quota: tr("账户额度")
        case .heatmap: tr("365 天用量")
        case .circular, .rectangular: tr("锁屏额度")
        }
    }

    var symbol: String {
        switch self {
        case .usage: "waveform.path"
        case .todayCost: "dollarsign.circle"
        case .models: "chart.bar.xaxis"
        case .devices: "laptopcomputer"
        case .reset: "clock.arrow.circlepath"
        case .topDays: "chart.bar.fill"
        case .quota, .circular, .rectangular: "gauge.with.dots.needle.33percent"
        case .heatmap: "calendar"
        }
    }

    func url(snapshot: UsageSnapshot?, at date: Date, item: String? = nil, compact: Bool = false) -> URL? {
        guard let snapshot else { return MobileRoute.url(page: "devices") }
        switch self {
        case .usage, .todayCost:
            return MobileRoute.url(page: "overview", section: "today")
        case .models:
            return MobileRoute.url(page: "models")
        case .devices:
            return MobileRoute.url(page: "devices")
        case .topDays:
            return MobileRoute.url(page: "overview", item: DailyUsage.highestDays(in: snapshot).first?.day, section: "trend")
        case .heatmap:
            return MobileRoute.url(page: "overview", section: "calendar")
        case .reset:
            let next = UsageReport.upcomingResets(in: snapshot.report.quotaAccounts, at: date).first
            return MobileRoute.url(page: "quotas", item: next?.quota.id, window: next?.window.id)
        case .quota where !compact:
            return MobileRoute.url(page: "quotas")
        case .quota, .circular, .rectangular:
            let next = snapshot.report.widgetQuotaWindow(on: date, account: item, percentOnly: self == .circular)
            return MobileRoute.url(page: "quotas", item: next?.quota.id, window: next?.window.id)
        }
    }
}

extension UsageSnapshot {
    static func widgetExample(at date: Date) -> Self {
        let formatter = ISO8601DateFormatter()
        let resetAt = formatter.string(from: date.addingTimeInterval(45 * 60))
        let quota = UsageReport.Quota(
            provider: "claude-code", account: "", observedAt: formatter.string(from: date),
            windows: [.init(id: "five-hour", label: tr("5 小时"), remainingPercent: 24,
                            resetAt: resetAt, usedAmount: nil, remainingAmount: nil, totalAmount: nil, unit: nil)],
            balance: nil, balanceUnit: nil
        )
        let report = UsageReport(
            devices: [.init(id: "studio", name: "Mac Studio", os: "darwin", observed: date.timeIntervalSince1970,
                            tokens: 18_420_000, costMicros: 6_280_000, unknownCost: 0, unknownTokens: 0, partialSources: nil)],
            agents: [.init(agent: "codex", model: "GPT-5.4", input: 12_120_000, output: 0, cacheRead: 0, cacheWrite: 0,
                           unknownTokens: 0, costMicros: 4_150_000, unknownCost: 0),
                     .init(agent: "claude-code", model: "Claude Sonnet", input: 6_300_000, output: 0, cacheRead: 0, cacheWrite: 0,
                           unknownTokens: 0, costMicros: 2_130_000, unknownCost: 0)],
            quotas: [quota], tokens: 18_420_000, costMicros: 6_280_000, unknownCost: 0, unknownTokens: 0
        )
        let history = (1...364).reversed().compactMap { offset -> UsageDayReading? in
            guard let day = Calendar.current.date(byAdding: .day, value: -offset, to: date) else { return nil }
            let tokens = offset.isMultiple(of: 4) ? 0 : Int64((offset * 13 % 43) * 27_000_000)
            let reading = UsageReport(devices: [], agents: [], quotas: [], tokens: tokens,
                                      costMicros: tokens / 8, unknownCost: 0, unknownTokens: 0)
            return UsageDayReading(day: UsageDay.key(at: day), totals: UsageTotals(reading))
        }
        return Self(sourceID: "", sourceName: tr("示例设备"), day: UsageDay.key(at: date),
                    receivedAt: date, report: report, dailyReadings: history, historyReadAt: date)
    }
}

struct MeterWidgetFace: View {
    let kind: MeterWidgetKind
    let snapshot: UsageSnapshot?
    let date: Date
    var item: String? = nil
    var compact = false
    var large = false
    var monochrome = false
    var preferPrimaryWindow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var luminanceReduced

    private var updateAnimation: Animation? {
        reduceMotion || luminanceReduced ? nil : .smooth(duration: 0.28)
    }

    var body: some View {
        Group {
            if let snapshot {
                switch kind {
                case .usage: usage(snapshot)
                case .todayCost: todayCost(snapshot)
                case .models: rankings(snapshot, devices: false)
                case .devices: rankings(snapshot, devices: true)
                case .reset: reset(snapshot)
                case .topDays: topDays(snapshot)
                case .quota: quota(snapshot)
                case .heatmap: heatmap(snapshot)
                case .circular: circular(snapshot)
                case .rectangular: rectangular(snapshot)
                }
            } else if kind == .circular {
                Image(systemName: "link").accessibilityLabel(tr("前往连接"))
            } else {
                VStack(alignment: kind.isLockScreen ? .center : .leading, spacing: 4) {
                    heading(kind.title)
                    Text(tr("连接设备后查看")).font(kind.isLockScreen ? .caption2 : .caption)
                }
                .multilineTextAlignment(kind.isLockScreen ? .center : .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .foregroundStyle(monochrome ? Color.primary : MeterColors.title)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: kind.isLockScreen ? .center : .topLeading)
        .privacySensitive()
    }

    private var token: Color { monochrome ? .primary : MeterColors.token }
    private var cost: Color { monochrome ? .primary : MeterColors.cost }
    private var secondary: Color { monochrome ? .secondary : MeterColors.muted }

    private func heading(_ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: kind.symbol).foregroundStyle(token).accessibilityHidden(true)
            Text(title).foregroundStyle(monochrome ? secondary : MeterColors.secondary)
        }
        .font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.72)
    }

    private func rankingHeading(_ title: String, snapshot: UsageSnapshot) -> some View {
        HStack(spacing: 5) {
            heading(title)
            Spacer(minLength: 0)
            if snapshot.isStale(at: date) {
                Text(tr("缓存")).font(.caption2).foregroundStyle(monochrome ? secondary : MeterColors.warning)
            }
        }
    }

    @ViewBuilder
    private func usage(_ snapshot: UsageSnapshot) -> some View {
        let report = snapshot.report
        let device = item.flatMap { id in report.devices.first { $0.id == id } }
        let title = snapshot.isToday(at: date) ? kind.title : snapshot.displayDay + " · " + tr("用量")
        let totals = device.map {
            UsageTotals(tokens: $0.tokens, costMicros: $0.costMicros, unknownTokens: $0.unknownTokens, unknownCost: $0.unknownCost)
        } ?? UsageTotals(report)
        if !compact && item == nil {
            dailyRankingFace(title, snapshot: snapshot, totals: totals) { padding in
                modelRows(report, byCost: false, padding: padding)
            }
        } else {
            VStack(alignment: .leading, spacing: compact ? 7 : 5) {
                rankingHeading(title, snapshot: snapshot)
                if compact && (item == nil || device != nil) {
                    Spacer(minLength: 2)
                    usageNumbers(totals, stacked: true)
                    Spacer(minLength: 2)
                    HStack(spacing: 3) {
                        Text(device?.name ?? tr("\(String(describing: report.devices.count)) 台设备"))
                            .foregroundStyle(secondary)
                        Spacer(minLength: 0)
                        Text(mobileText("API 等值", "API eq.")).font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(cost).padding(.horizontal, 4).padding(.vertical, 2)
                            .background(monochrome ? Color.secondary.opacity(0.12) : MeterColors.costFill, in: .rect(cornerRadius: 4))
                    }.font(.caption2).lineLimit(1).minimumScaleFactor(0.75)
                } else if let device {
                    usageNumbers(totals)
                    let share = report.tokens > 0 ? Double(device.tokens) / Double(report.tokens) : nil
                    HStack {
                        Label(device.name, systemImage: "laptopcomputer").lineLimit(1)
                        Spacer(minLength: 5)
                        if let share { Text(share.formatted(.percent.precision(.fractionLength(0...1)))) }
                    }
                    .font(.caption).foregroundStyle(secondary)
                    if let share { ProgressView(value: min(1, share)).tint(token) }
                    Spacer(minLength: 0)
                } else {
                    Text(tr("暂无所选设备的用量")).font(.caption2)
                }
            }
        }
    }

    private func usageNumbers(_ totals: UsageTotals, stacked: Bool = false, mediumSize: Font.TextStyle = .title) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        return layout {
            number(UsageText.tokens(totals.tokens, unknown: totals.unknownTokens, singleDay: true),
                   ink: token, size: stacked ? .largeTitle : mediumSize)
                .accessibilityLabel(totals.unknownTokens > 0 && totals.tokens == 0 ? tr("Token 未知") : "\(totals.tokens) Token")
                .widgetAccentable()
            number(UsageText.estimate(totals.costMicros, unknown: totals.unknownCost), ink: cost, size: .headline)
            if stacked && totals.unknownCost > 0 { unpriced(totals.unknownCost) }
        }
    }

    private func todayCost(_ snapshot: UsageSnapshot) -> some View {
        let report = snapshot.report
        return dailyRankingFace(snapshot.isToday(at: date) ? kind.title : snapshot.displayDay + " · " + tr("费用"),
                                snapshot: snapshot, totals: UsageTotals(report), costOnly: true) { padding in
            modelRows(report, byCost: true, padding: padding)
        }
    }

    private func rankings(_ snapshot: UsageSnapshot, devices: Bool) -> some View {
        let report = snapshot.report
        let title = snapshot.isToday(at: date) ? kind.title : snapshot.displayDay + " · " + (devices ? tr("设备用量") : tr("模型排行"))
        return dailyRankingFace(title, snapshot: snapshot, totals: UsageTotals(report)) { padding in
            if devices {
                let rows = report.devices.filter { $0.tokens > 0 || $0.costMicros > 0 }.sorted { $0.tokens > $1.tokens }
                if rows.isEmpty { Text(tr("暂无设备用量")).font(.caption) }
                if report.devices.count == 1, let device = rows.first {
                    rankingRow(device.name, symbol: "laptopcomputer", padding: padding)
                    modelRows(report, byCost: false, limit: 2, padding: padding)
                } else {
                    ForEach(rows.prefix(3)) { device in
                        rankingRow(device.name, symbol: "laptopcomputer",
                                   tokens: UsageText.tokens(device.tokens, unknown: device.unknownTokens, singleDay: true),
                                   fee: UsageText.dollars(device.costMicros, unknown: device.unknownCost), padding: padding)
                    }
                }
            } else {
                modelRows(report, byCost: false, padding: padding)
            }
        }
    }

    private func dailyRankingFace<Rows: View>(_ title: String, snapshot: UsageSnapshot, totals: UsageTotals,
                                             costOnly: Bool = false, @ViewBuilder rows: @escaping (CGFloat) -> Rows) -> some View {
        GeometryReader { geometry in
            let roomy = geometry.size.height >= 124
            VStack(alignment: .leading, spacing: roomy ? 5 : 3) {
                HStack {
                    rankingHeading(title, snapshot: snapshot)
                    if totals.unknownCost > 0 { unpriced(totals.unknownCost) }
                }
                if costOnly {
                    number(UsageText.estimate(totals.costMicros, unknown: totals.unknownCost),
                           ink: cost, size: roomy ? .title : .title2).widgetAccentable()
                } else {
                    usageNumbers(totals, mediumSize: roomy ? .title2 : .title3)
                }
                VStack(spacing: roomy ? 4 : 3) { rows(roomy ? 4 : 3) }
                    .frame(maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
    }

    @ViewBuilder
    private func modelRows(_ report: UsageReport, byCost: Bool, limit: Int = 3, padding: CGFloat) -> some View {
        let rows = report.agents.filter { byCost ? $0.costMicros > 0 : $0.tokens > 0 }.sorted {
            byCost ? $0.costMicros > $1.costMicros : $0.tokens > $1.tokens
        }
        ForEach(rows.prefix(limit)) { model in
            rankingRow(model.model, brand: model.agent,
                       tokens: byCost ? nil : UsageText.tokens(model.tokens, unknown: model.unknownTokens, singleDay: true),
                       fee: byCost ? UsageText.dollars(model.costMicros, unknown: model.unknownCost) : nil, padding: padding)
        }
    }

    private func rankingRow(_ name: String, brand: String? = nil, symbol: String? = nil,
                            tokens: String? = nil, fee: String? = nil, padding: CGFloat) -> some View {
        HStack(spacing: 6) {
            if let brand, !monochrome { AgentBrandMark(providerId: brand, size: 13) }
            if let symbol { Image(systemName: symbol).font(.caption2).foregroundStyle(secondary) }
            Text(name).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            if let tokens { number(tokens, ink: token, size: .footnote) }
            if let fee { number(fee, ink: cost, size: .footnote) }
        }
        .modifier(WidgetRowCard(monochrome: monochrome, vertical: padding, subtle: true))
        .accessibilityElement(children: .combine)
    }

    private func reset(_ snapshot: UsageSnapshot) -> some View {
        let report = snapshot.report
        let next = UsageReport.upcomingResets(in: report.quotaAccounts, at: date).first
        let reading = next.map { AccountReading(quota: $0.quota, window: $0.window, report: report) }
        return VStack(alignment: .leading, spacing: 6) {
            quotaHeading(snapshot, readings: reading.map { [$0] } ?? [])
            if let next, let reading {
                Spacer(minLength: 2)
                shortAccount(reading)
                countdown(next.reset)
                let amount = value(next.window)
                Text(next.window.remainingPercent == nil ? amount : mobileText("剩余 " + amount, amount + " left"))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(quotaInk(next.window))
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                absoluteReset(next.reset)
            } else {
                Text(tr("重置时间未知")).font(.caption)
            }
        }
    }

    private func topDays(_ snapshot: UsageSnapshot) -> some View {
        let rows = DailyUsage.highestDays(in: snapshot).prefix(large ? 7 : 3)
        return VStack(alignment: .leading, spacing: large ? 12 : 7) {
            rankingHeading(large ? kind.title : tr("七日消耗 Top 3"), snapshot: snapshot)
            if rows.isEmpty {
                Text(tr("暂无近七日用量")).font(.caption)
            } else {
                VStack(spacing: large ? 7 : 4) {
                    ForEach(rows) { reading in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(UsageDay.display(reading.day))
                                .font((large ? Font.subheadline : .caption).weight(.medium)).foregroundStyle(secondary)
                                .lineLimit(1).minimumScaleFactor(0.76)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                number(UsageText.tokens(reading.totals.tokens, unknown: reading.totals.unknownTokens, singleDay: true),
                                       ink: token, size: large ? .body : .subheadline)
                                Text("Token").font(.caption2).foregroundStyle(secondary).lineLimit(1).minimumScaleFactor(0.75)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .accessibilityLabel("\(reading.totals.tokens) Token")
                            number(UsageText.dollars(reading.totals.costMicros, unknown: reading.totals.unknownCost),
                                   ink: cost, size: large ? .body : .subheadline)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .modifier(WidgetRowCard(monochrome: monochrome, vertical: large ? 7 : 5))
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxHeight: .infinity, alignment: large ? .top : .center)
            }
        }
    }

    private struct AccountReading: Identifiable {
        let quota: UsageReport.Quota
        let window: UsageReport.Quota.Window
        let accountLabel: String?
        var id: String { quota.id }
        var observedAt: Date? { quota.observed(window) }

        init(quota: UsageReport.Quota, window: UsageReport.Quota.Window, report: UsageReport) {
            self.quota = quota
            self.window = window
            accountLabel = report.quotaLabel(quota, among: report.quotaAccounts)
        }

        func title(_ provider: String) -> String {
            accountLabel.map { provider + " " + $0 } ?? provider
        }

        func isCached(in snapshot: UsageSnapshot, at date: Date) -> Bool {
            snapshot.offlineSince != nil || window.hasReset(at: date) ||
            (observedAt.map { date.timeIntervalSince($0) >= UsageSnapshot.staleInterval } ?? true)
        }
    }

    private func quotaHeading(_ snapshot: UsageSnapshot, readings: [AccountReading]) -> some View {
        let cached = readings.filter { $0.isCached(in: snapshot, at: date) }
        return HStack(spacing: 4) {
            heading(compact && kind == .quota ? tr("额度") : kind.title)
            Spacer(minLength: 0)
            if !cached.isEmpty {
                let prefix = cached.count == readings.count ? tr("缓存") : tr("含缓存")
                let oldest = cached.compactMap(\.observedAt).min()
                let stamp = oldest.map { MeterDate.shortStamp($0, relativeTo: date) }
                ViewThatFits(in: .horizontal) {
                    if !compact, let stamp { Text("\(prefix) · \(stamp)").fixedSize() }
                    Text(prefix).fixedSize()
                }
                .font(.caption2).foregroundStyle(monochrome ? secondary : MeterColors.warning)
                .lineLimit(1)
                .accessibilityLabel(oldest.map { "\(prefix) · \(MeterDate.absolute($0))" } ?? prefix)
            } else if kind == .quota && !compact {
                Text(mobileText("\(readings.count) 个账户", "\(readings.count) accounts"))
                    .font(.system(size: 9)).foregroundStyle(secondary).lineLimit(1)
            }
        }
    }

    private func quota(_ snapshot: UsageSnapshot) -> some View {
        let report = snapshot.report
        let allAccounts = report.quotaAccounts
        let accounts = item.map { [report.quotaAccount(matching: $0)].compactMap { $0 } } ?? allAccounts
        let rows: [AccountReading]
        if compact {
            rows = report.widgetQuotaWindow(on: date, account: item).map {
                [AccountReading(quota: $0.quota, window: $0.window, report: report)]
            } ?? []
        } else {
            let reading = accounts.compactMap { quota in
                let window = item == nil ? quota.summaryWindow(at: date) : report.widgetQuotaWindow(on: date, account: quota.id)?.window
                return window.map { AccountReading(quota: quota, window: $0, report: report) }
            }
            if item == nil, reading.count >= 4 {
                let leading = ["claude-code", "codex"].compactMap { provider in reading.first { $0.quota.provider == provider } }
                rows = Array((leading + reading.filter { candidate in !leading.contains { $0.id == candidate.id } }).prefix(5))
            } else {
                rows = Array(reading.prefix(5))
            }
        }
        return VStack(alignment: .leading, spacing: 7) {
            quotaHeading(snapshot, readings: rows)
            if compact, let row = rows.first {
                VStack(alignment: .leading, spacing: 6) {
                    Spacer(minLength: 0)
                    quotaNumber(row, size: .largeTitle)
                    quotaProgress(row)
                    Spacer(minLength: 0)
                    account(row)
                }
                .accessibilityElement(children: .combine)
            } else if rows.count == 1, let row = rows.first {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        account(row)
                        Spacer(minLength: 4)
                        quotaNumber(row, size: .largeTitle)
                    }
                    quotaProgress(row)
                    if snapshot.isToday(at: date), let today = row.quota.todayUsage {
                        HStack(spacing: 6) {
                            Text(tr("今日")).font(.caption2).foregroundStyle(secondary)
                            number(UsageText.tokens(today.tokens, unknown: today.unknownTokens, singleDay: true), ink: token, size: .caption)
                            Spacer(minLength: 5)
                            number(UsageText.dollars(today.costMicros, unknown: today.unknownCost), ink: cost, size: .caption)
                        }
                    }
                }
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .modifier(WidgetRowCard(monochrome: monochrome, vertical: 5, subtle: true))
                .accessibilityElement(children: .combine)
            } else if rows.count == 2 {
                HStack(spacing: 7) {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            account(row)
                            quotaNumber(row, size: .title2)
                            quotaProgress(row)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .modifier(WidgetRowCard(monochrome: monochrome, vertical: 5, subtle: true))
                        .accessibilityElement(children: .combine)
                    }
                }
            } else if rows.count == 3 {
                VStack(spacing: 4) { ForEach(rows) { quotaListTile($0) } }
            } else if rows.isEmpty {
                Text(tr("暂无额度读数")).font(.caption2)
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(stride(from: 0, to: rows.count, by: 2)), id: \.self) { index in
                        HStack(spacing: 6) {
                            quotaListTile(rows[index], showsProgress: rows.count == 4)
                            if index + 1 < rows.count { quotaListTile(rows[index + 1], showsProgress: rows.count == 4) }
                        }
                    }
                }
            }
        }
    }

    private func quotaListTile(_ row: AccountReading, showsProgress: Bool = false) -> some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                shortAccount(row)
                    .frame(maxWidth: .infinity, alignment: .leading)
                quotaNumber(row, size: .subheadline).layoutPriority(1)
            }
            if showsProgress { quotaProgress(row) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(WidgetRowCard(monochrome: monochrome, vertical: 4, subtle: true))
        .accessibilityElement(children: .combine)
    }

    private func quotaNumber(_ row: AccountReading, size: Font.TextStyle) -> some View {
        number(value(row.window), ink: quotaInk(row.window), size: size).widgetAccentable()
    }

    @ViewBuilder
    private func quotaProgress(_ row: AccountReading) -> some View {
        if let percent = row.window.remainingPercent {
            QuotaMeter(fraction: percent / 100, ink: quotaInk(row.window))
                .animation(updateAnimation, value: percent)
                .accessibilityHidden(true)
        }
    }

    private func shortAccount(_ row: AccountReading) -> some View {
        let quota = row.quota
        return HStack(spacing: 4) {
            if !monochrome {
                Circle().fill(MeterColors.provider(quota.provider)).frame(width: 5, height: 5).accessibilityHidden(true)
            }
            let name = quota.provider == "claude-code" ? "Claude" : ProviderNames.shortLabel(quota.provider)
            Text(row.title(name) + " · " + quota.shortWindow(row.window))
                .font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.73).truncationMode(.middle)
        }
    }

    private func countdown(_ reset: Date) -> some View {
        Text(MeterDate.remaining(until: reset, from: date, compact: true, unitSymbols: true))
            .font(.system(size: 25, weight: .bold, design: .monospaced))
            .foregroundStyle(token)
            .environment(\.locale, UsageDay.displayLocale)
            .lineLimit(1)
            .minimumScaleFactor(0.67)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func absoluteReset(_ reset: Date) -> some View {
        Text(MeterDate.shortStamp(reset, relativeTo: date))
            .font(.system(size: 10)).foregroundStyle(secondary).lineLimit(1).minimumScaleFactor(0.72)
            .accessibilityLabel(MeterDate.absolute(reset))
    }

    private func heatmap(_ snapshot: UsageSnapshot) -> some View {
        let end = UsageDay.key(at: date)
        return VStack(alignment: .leading, spacing: 6) {
            if let year = UsageYear(through: end), let first = year.days.first {
                let readings = DailyUsage.readings(for: snapshot, history: snapshot.dailyReadings ?? [])
                let active = year.days.filter { (readings[$0]?.tokens ?? 0) > 0 }.count
                HStack(spacing: 4) {
                    heading(kind.title)
                    Spacer(minLength: 4)
                    number(active.formatted(.number.locale(MobileStrings.locale)), ink: token, size: .caption)
                    Text(mobileText("天有用量", "active days")).font(.system(size: 9)).foregroundStyle(secondary)
                }.lineLimit(1)
                WidgetYearHeatmap(year: year, readings: readings, today: end, monochrome: monochrome, folded: large)
                HStack(spacing: 3) {
                    let period = [first, end].compactMap(UsageDay.date).map {
                        $0.formatted(.dateTime.year().month(.abbreviated).locale(MobileStrings.locale))
                    }.joined(separator: " – ")
                    Text(period).font(.system(size: 8, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.68)
                    Spacer(minLength: 2)
                    if snapshot.isStale(at: date) { Text(tr("缓存")).foregroundStyle(monochrome ? secondary : MeterColors.warning) }
                    Text(tr("低"))
                    ForEach(MeterPalette.activityBands, id: \.minimumTokens) { band in
                        HeatmapTile(reading: .known(band.minimumTokens), monochrome: monochrome)
                            .frame(width: 7, height: 7)
                    }
                    Text(tr("高"))
                }
                .font(.system(size: 8)).foregroundStyle(secondary)
                .accessibilityHint(year.days.contains(where: { readings[$0] == nil }) ? tr("有未读取日期") : "")
            } else { heading(kind.title) }
        }
    }

    private func lockReading(_ snapshot: UsageSnapshot, percentOnly: Bool = false) -> (quota: UsageReport.Quota, window: UsageReport.Quota.Window)? {
        let report = snapshot.report
        if preferPrimaryWindow, let item, let quota = report.quotaAccount(matching: item),
           let window = quota.summaryWindow(at: date), !percentOnly || window.remainingPercent != nil {
            return (quota, window)
        }
        return report.widgetQuotaWindow(on: date, account: item, percentOnly: percentOnly)
    }

    private func circular(_ snapshot: UsageSnapshot) -> some View {
        let next = lockReading(snapshot, percentOnly: true)
        let reading = next.map { AccountReading(quota: $0.quota, window: $0.window, report: snapshot.report) }
        let percent = next?.window.remainingPercent ?? 0
        return Group {
            if monochrome {
                Gauge(value: min(100, max(0, percent)), in: 0...100) {
                    EmptyView()
                } currentValueLabel: {
                    Text(next.map { value($0.window) } ?? "—").lineLimit(1).minimumScaleFactor(0.5)
                }.gaugeStyle(.accessoryCircular)
            } else {
                ZStack {
                    Circle().strokeBorder(MeterColors.edge, lineWidth: 4)
                    Circle().trim(from: 0, to: min(1, max(0, percent / 100)))
                        .stroke(next.map { quotaInk($0.window) } ?? secondary, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .padding(2).rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text(next.map { value($0.window) } ?? "—")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                        if let next {
                            Text(next.quota.provider == "antigravity" ? "AGY" : next.quota.shortWindow(next.window))
                                .font(.system(size: 8)).foregroundStyle(secondary)
                        }
                    }.lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
        .tint(next.map { quotaInk($0.window) } ?? secondary)
        .accessibilityLabel(reading.map { "\($0.title($0.quota.name)) \($0.quota.displayName(for: $0.window)) \(value($0.window))" } ?? tr("余量未知"))
        .accessibilityValue(reading.map { quotaReadStatus($0, in: snapshot) } ?? "")
    }

    private func rectangular(_ snapshot: UsageSnapshot) -> some View {
        Group {
            if let next = lockReading(snapshot) {
                let row = AccountReading(quota: next.quota, window: next.window, report: snapshot.report)
                HStack(alignment: .center, spacing: 7) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title(next.quota.name)).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        HStack(spacing: 4) {
                            Text(next.quota.shortWindow(next.window) + (next.window.resetDate.map {
                                " · " + MeterDate.remaining(until: $0, from: date, compact: true, unitSymbols: true)
                            } ?? "")).font(.caption2.monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.75)
                            if row.isCached(in: snapshot, at: date) { Text(tr("缓存")).font(.caption2) }
                        }
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    number(value(next.window), ink: monochrome ? .primary : MeterColors.title, size: .title2)
                        .layoutPriority(1).widgetAccentable()
                }
                .frame(maxHeight: .infinity)
                .accessibilityHint(quotaReadStatus(row, in: snapshot))
            } else {
                VStack(spacing: 4) {
                    heading(kind.title)
                    Text(tr("余量未知")).font(.caption2)
                }
                .multilineTextAlignment(.center)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func quotaReadStatus(_ row: AccountReading, in snapshot: UsageSnapshot) -> String {
        let prefix = row.isCached(in: snapshot, at: date) ? tr("缓存") : tr("读取")
        return row.observedAt.map { "\(prefix) · \(MeterDate.absolute($0))" } ?? prefix
    }

    private func account(_ row: AccountReading) -> some View {
        let quota = row.quota
        let provider = HStack(spacing: 4) {
            if !monochrome { AgentBrandMark(providerId: quota.provider, size: 12) }
            Text(row.title(quota.name))
                .font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.77)
        }
        let scope = Text(quota.displayName(for: row.window))
            .font(.caption2.monospacedDigit()).foregroundStyle(secondary).lineLimit(1).minimumScaleFactor(0.75)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                provider
                scope
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                provider
                scope
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func number(_ value: String, ink: Color, size: Font.TextStyle = .caption2) -> some View {
        Text(value).font(.system(size, design: .monospaced, weight: .semibold))
            .foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.6)
            .contentTransition(updateAnimation == nil ? .identity : .numericText())
            .animation(updateAnimation, value: value)
    }

    private func unpriced(_ count: Int64) -> some View {
        Text(UsageText.unpriced(count)).font(.caption2.weight(.semibold))
            .foregroundStyle(monochrome ? secondary : MeterColors.warning)
            .lineLimit(1).minimumScaleFactor(0.7)
    }

    private func value(_ window: UsageReport.Quota.Window) -> String {
        let amount = UsageText.quota(window)
        return amount.isEmpty ? tr("未知") : amount
    }

    private func quotaInk(_ window: UsageReport.Quota.Window) -> Color {
        guard !monochrome else { return .primary }
        return quotaTone(window, at: date).ink
    }

    private func freshness(_ snapshot: UsageSnapshot, at dateOverride: Date? = nil) -> some View {
        let reading = dateOverride ?? snapshot.receivedAt
        let stale = snapshot.isStale(at: date) || date.timeIntervalSince(reading) >= UsageSnapshot.staleInterval
        let stamp = MeterDate.stamp(reading, relativeTo: date, includeDay: true)
        return Text((stale ? tr("缓存 · ") : tr("读取 · ")) + stamp)
            .font(.caption2).foregroundStyle(stale && !monochrome ? MeterColors.warning : secondary)
            .lineLimit(1).minimumScaleFactor(0.72)
    }
}

private struct WidgetRowCard: ViewModifier {
    let monochrome: Bool
    let vertical: CGFloat
    var subtle = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        content
            .padding(.horizontal, 7)
            .padding(.vertical, vertical)
            .background(monochrome ? Color.primary.opacity(subtle ? 0.05 : 0.09) : MeterColors.raised.opacity(subtle ? 0.70 : 1), in: shape)
            .overlay { shape.strokeBorder(monochrome ? Color.primary.opacity(subtle ? 0.07 : 0.12) : MeterColors.edge.opacity(subtle ? 0.23 : 0.48)) }
    }
}

private struct WidgetYearHeatmap: View {
    let year: UsageYear
    let readings: [String: UsageTotals]
    let today: String
    let monochrome: Bool

    var folded = true

    var body: some View {
        let days = Array<String?>(repeating: nil, count: year.leadingDays) + year.days.map(Optional.some)
        let weeks = stride(from: 0, to: days.count, by: 7).map { offset in
            let week = Array(days[offset..<min(offset + 7, days.count)])
            return week + Array<String?>(repeating: nil, count: 7 - week.count)
        }
        let halfway = (weeks.count + 1) / 2
        Group {
            if folded {
                VStack(spacing: 12) {
                    grid(Array(weeks[..<halfway]), columns: halfway)
                    grid(Array(weeks[halfway...]), columns: halfway)
                }
            } else {
                grid(weeks, columns: weeks.count)
            }
        }
        .accessibilityRepresentation {
            Text(tr("过去 365 天用量热力图，打开总览查看每日详情。"))
        }
    }

    private func grid(_ weeks: [[String?]], columns: Int) -> some View {
        GeometryReader { geometry in
            let spacing: CGFloat = folded ? 2 : 1
            let width = max(1, (geometry.size.width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
            let height = max(1, (geometry.size.height - (folded ? 15 : 0) - 6 * spacing) / 7)
            HStack(alignment: .top, spacing: spacing) {
                ForEach(weeks.indices, id: \.self) { index in
                    let dates = weeks[index]
                    let month = dates.compactMap { $0 }.first { $0.hasSuffix("-01") }
                        ?? (index == 0 ? dates.compactMap { $0 }.first : nil)
                    VStack(spacing: spacing) {
                        if folded {
                            Color.clear.frame(height: 13)
                                .overlay(alignment: .leading) {
                                    if let month, let value = Int(month.dropFirst(5).prefix(2)) {
                                        Text(tr("\(String(describing: value))月")).font(.system(size: 8)).fixedSize()
                                            .foregroundStyle(.secondary)
                                    }
                                }
                        }
                        ForEach(dates.indices, id: \.self) { row in
                            if let day = dates[row] {
                                HeatmapTile(reading: HeatmapReading(day: day, today: today, totals: readings[day]),
                                            monochrome: monochrome, today: day == today)
                                    .frame(height: height)
                            } else {
                                Color.clear.frame(height: height)
                            }
                        }
                    }
                    .frame(width: width)
                }
            }
        }
    }
}

private struct HeatmapTile: View {
    let reading: HeatmapReading
    let monochrome: Bool
    var today = false

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2)
        let colors = HeatmapDay.palette(for: reading, dark: scheme == .dark, monochrome: monochrome)
        shape.fill(colors.fill)
            .overlay {
                switch reading {
                case .unread, .unknown:
                    shape.strokeBorder(colors.ink.opacity(0.55), style: StrokeStyle(lineWidth: 0.6, dash: [1.3, 1]))
                default:
                    if today { shape.strokeBorder(.primary, lineWidth: 1) }
                }
            }
            .widgetAccentable()
    }
}
