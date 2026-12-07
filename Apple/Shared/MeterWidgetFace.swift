import SwiftUI
import WidgetKit

enum MeterWidgetKind: String {
    case usage, todayCost, models, devices, reset, topDays, quota, heatmap, circular, rectangular

    var isLockScreen: Bool { self == .circular || self == .rectangular }

    var title: String {
        switch self {
        case .usage: "今日用量"
        case .todayCost: "今日费用"
        case .models: "今日模型排行"
        case .devices: "今日设备用量"
        case .reset: "下一次重置"
        case .topDays: "七日消耗排行"
        case .quota: "账户额度"
        case .heatmap: "365 天用量"
        case .circular, .rectangular: "锁屏额度"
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
            windows: [.init(id: "five-hour", label: "5 小时", remainingPercent: 24,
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
        return Self(sourceID: "", sourceName: "示例设备", day: UsageDay.key(at: date),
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
                Image(systemName: "link").accessibilityLabel("前往连接")
            } else {
                VStack(alignment: kind.isLockScreen ? .center : .leading, spacing: 4) {
                    heading(kind.title)
                    Text("连接设备后查看").font(kind.isLockScreen ? .caption2 : .caption)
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
        Label(title, systemImage: kind.symbol)
            .font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.72)
    }

    private func rankingHeading(_ title: String, snapshot: UsageSnapshot) -> some View {
        HStack(spacing: 5) {
            heading(title)
            Spacer(minLength: 0)
            if snapshot.isStale(at: date) {
                Text("缓存").font(.caption2).foregroundStyle(monochrome ? secondary : MeterColors.warning)
            }
        }
    }

    @ViewBuilder
    private func usage(_ snapshot: UsageSnapshot) -> some View {
        let report = snapshot.report
        let device = item.flatMap { id in report.devices.first { $0.id == id } }
        let title = snapshot.isToday(at: date) ? kind.title : snapshot.displayDay + "用量"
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
                    Text(device?.name ?? "\(report.devices.count) 台设备")
                        .font(.caption).foregroundStyle(secondary).lineLimit(1)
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
                    Text("暂无所选设备的用量").font(.caption2)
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
                .accessibilityLabel(totals.unknownTokens > 0 && totals.tokens == 0 ? "Token 未知" : "\(totals.tokens) Token")
                .widgetAccentable()
            number(UsageText.dollars(totals.costMicros, unknown: totals.unknownCost), ink: cost, size: .headline)
        }
    }

    private func todayCost(_ snapshot: UsageSnapshot) -> some View {
        let report = snapshot.report
        return dailyRankingFace(snapshot.isToday(at: date) ? kind.title : snapshot.displayDay + "费用",
                                snapshot: snapshot, totals: UsageTotals(report), costOnly: true) { padding in
            modelRows(report, byCost: true, padding: padding)
        }
    }

    private func rankings(_ snapshot: UsageSnapshot, devices: Bool) -> some View {
        let report = snapshot.report
        let title = snapshot.isToday(at: date) ? kind.title : snapshot.displayDay + (devices ? "设备用量" : "模型排行")
        return dailyRankingFace(title, snapshot: snapshot, totals: UsageTotals(report)) { padding in
            if devices {
                let rows = report.devices.filter { $0.tokens > 0 || $0.costMicros > 0 }.sorted { $0.tokens > $1.tokens }
                if rows.isEmpty { Text("暂无设备用量").font(.caption) }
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
                rankingHeading(title, snapshot: snapshot)
                if costOnly {
                    number(UsageText.dollars(totals.costMicros, unknown: totals.unknownCost),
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
        let next = UsageReport.upcomingResets(in: snapshot.report.quotaAccounts, at: date).first
        return VStack(alignment: .leading, spacing: 6) {
            quotaHeading(snapshot, readings: next.map { [AccountReading(quota: $0.quota, window: $0.window)] } ?? [])
            if let next {
                Spacer(minLength: 2)
                account(next.quota, window: next.window)
                countdown(next.reset)
                Spacer(minLength: 2)
                absoluteReset(next.reset)
            } else {
                Text("重置时间未知").font(.caption)
            }
        }
    }

    private func topDays(_ snapshot: UsageSnapshot) -> some View {
        let rows = DailyUsage.highestDays(in: snapshot).prefix(large ? 7 : 3)
        return VStack(alignment: .leading, spacing: large ? 12 : 7) {
            rankingHeading(large ? kind.title : "七日消耗 Top 3", snapshot: snapshot)
            if rows.isEmpty {
                Text("暂无近七日用量").font(.caption)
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
        var id: String { quota.id }
        var observedAt: Date? { quota.observed(window) }

        func isCached(in snapshot: UsageSnapshot, at date: Date) -> Bool {
            snapshot.offlineSince != nil || window.hasReset(at: date) ||
            (observedAt.map { date.timeIntervalSince($0) >= UsageSnapshot.staleInterval } ?? true)
        }
    }

    private func quotaHeading(_ snapshot: UsageSnapshot, readings: [AccountReading]) -> some View {
        let cached = readings.filter { $0.isCached(in: snapshot, at: date) }
        return HStack(spacing: 4) {
            heading(kind.title)
            Spacer(minLength: 0)
            if !cached.isEmpty {
                let prefix = cached.count == readings.count ? "缓存" : "含缓存"
                let oldest = cached.compactMap(\.observedAt).min()
                let stamp = oldest.map { reading in
                    if compact, !Calendar.current.isDate(reading, inSameDayAs: date) { return MeterDate.shortDay(reading) }
                    return MeterDate.shortStamp(reading, relativeTo: date)
                }
                Text(stamp.map { "\(prefix) · \($0)" } ?? prefix)
                    .font(.caption2).foregroundStyle(monochrome ? secondary : MeterColors.warning)
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .accessibilityLabel(oldest.map { "\(prefix) · \(MeterDate.absolute($0))" } ?? prefix)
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
                [AccountReading(quota: $0.quota, window: $0.window)]
            } ?? []
        } else {
            rows = Array(accounts.compactMap { quota in
                report.widgetQuotaWindow(on: date, account: quota.id).map { AccountReading(quota: $0.quota, window: $0.window) }
            }.prefix(5))
        }
        return VStack(alignment: .leading, spacing: 7) {
            quotaHeading(snapshot, readings: rows)
            if compact, let row = rows.first {
                VStack(alignment: .leading, spacing: 6) {
                    Spacer(minLength: 0)
                    quotaNumber(row, size: .largeTitle)
                    quotaProgress(row)
                    Spacer(minLength: 0)
                    account(row.quota, window: row.window)
                }
                .accessibilityElement(children: .combine)
            } else if rows.count == 1, let row = rows.first {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        account(row.quota, window: row.window)
                        Spacer(minLength: 4)
                        quotaNumber(row, size: .largeTitle)
                    }
                    quotaProgress(row)
                    if snapshot.isToday(at: date), let today = row.quota.todayUsage {
                        HStack(spacing: 6) {
                            Text("今日").font(.caption2).foregroundStyle(secondary)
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
                            account(row.quota, window: row.window)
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
                Text("暂无额度读数").font(.caption2)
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
                account(row.quota, window: row.window)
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
            ProgressView(value: min(1, max(0, percent / 100))).tint(quotaInk(row.window))
                .animation(updateAnimation, value: percent)
                .accessibilityHidden(true)
        }
    }

    private func countdown(_ reset: Date) -> some View {
        Text(reset, style: .relative)
            .font(.system(.title2, design: .default, weight: .semibold).monospacedDigit())
            .foregroundStyle(token)
            .environment(\.locale, UsageDay.displayLocale)
            .lineLimit(1)
            .minimumScaleFactor(0.67)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func absoluteReset(_ reset: Date) -> some View {
        Label(MeterDate.absolute(reset), systemImage: "clock")
            .font(.caption2).foregroundStyle(secondary).lineLimit(1).minimumScaleFactor(0.72)
    }

    private func heatmap(_ snapshot: UsageSnapshot) -> some View {
        let end = UsageDay.key(at: date)
        return VStack(alignment: .leading, spacing: 10) {
            if let year = UsageYear(through: end), let first = year.days.first {
                HStack(spacing: 6) {
                    heading(kind.title)
                    Spacer(minLength: 3)
                    Text(UsageDay.display(first) + " – " + UsageDay.display(end))
                        .font(.caption2).foregroundStyle(secondary).lineLimit(1).minimumScaleFactor(0.75)
                }
                let readings = DailyUsage.readings(for: snapshot, history: snapshot.dailyReadings ?? [])
                let active = year.days.filter { (readings[$0]?.tokens ?? 0) > 0 }.count
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    number(active.formatted(), ink: token, size: .title)
                    Text("天有用量").font(.subheadline).foregroundStyle(secondary)
                    Spacer(minLength: 2)
                    if year.days.contains(where: { readings[$0] == nil }) {
                        Text("有未读取日期").font(.caption2).foregroundStyle(secondary)
                    }
                }
                WidgetYearHeatmap(year: year, readings: readings, today: end, monochrome: monochrome)
                HStack(spacing: 4) {
                    if snapshot.isStale(at: date) { freshness(snapshot, at: snapshot.historyReadAt) }
                    Spacer()
                    Text("低")
                    ForEach(CoolnightPalette.activityBands, id: \.minimumTokens) { band in
                        HeatmapTile(reading: .known(band.minimumTokens), monochrome: monochrome)
                            .frame(width: 8, height: 8)
                    }
                    Text("高")
                }
                .font(.caption2)
                .foregroundStyle(secondary)
            } else {
                heading(kind.title)
            }
        }
    }

    private func circular(_ snapshot: UsageSnapshot) -> some View {
        let next = snapshot.report.widgetQuotaWindow(on: date, account: item, percentOnly: true)
        let percent = next?.window.remainingPercent ?? 0
        return Gauge(value: min(100, max(0, percent)), in: 0...100) {
            EmptyView()
        } currentValueLabel: {
            if let next { Text(value(next.window)).lineLimit(1).minimumScaleFactor(0.5) }
            else { Text("—") }
        }
        .gaugeStyle(.accessoryCircular)
        .accessibilityLabel(next.map { "\($0.quota.name) \($0.quota.displayName(for: $0.window)) \(value($0.window))" } ?? "余量未知")
        .accessibilityValue(next.map {
            let row = AccountReading(quota: $0.quota, window: $0.window)
            return quotaReadStatus(row, in: snapshot)
        } ?? "")
    }

    private func rectangular(_ snapshot: UsageSnapshot) -> some View {
        Group {
            if let next = snapshot.report.widgetQuotaWindow(on: date, account: item) {
                let row = AccountReading(quota: next.quota, window: next.window)
                HStack(alignment: .center, spacing: 7) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(next.quota.name).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        HStack(spacing: 4) {
                            Text(next.quota.displayName(for: next.window)).font(.caption2.monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.75)
                            if row.isCached(in: snapshot, at: date) { Text("缓存").font(.caption2) }
                        }
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    number(value(next.window), ink: .primary, size: .title2)
                        .layoutPriority(1).widgetAccentable()
                }
                .frame(maxHeight: .infinity)
                .accessibilityHint(quotaReadStatus(row, in: snapshot))
            } else {
                VStack(spacing: 4) {
                    heading(kind.title)
                    Text("余量未知").font(.caption2)
                }
                .multilineTextAlignment(.center)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func quotaReadStatus(_ row: AccountReading, in snapshot: UsageSnapshot) -> String {
        let prefix = row.isCached(in: snapshot, at: date) ? "缓存" : "读取"
        return row.observedAt.map { "\(prefix) · \(MeterDate.absolute($0))" } ?? prefix
    }

    private func account(_ quota: UsageReport.Quota, window: UsageReport.Quota.Window) -> some View {
        let provider = HStack(spacing: 4) {
            if !monochrome { AgentBrandMark(providerId: quota.provider, size: 12) }
            Text(quota.name)
                .font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.77)
        }
        let scope = Text(quota.displayName(for: window))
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

    private func value(_ window: UsageReport.Quota.Window) -> String {
        let amount = UsageText.quota(window)
        return amount.isEmpty ? "未知" : amount
    }

    private func quotaInk(_ window: UsageReport.Quota.Window) -> Color {
        guard !monochrome else { return .primary }
        if window.hasReset(at: date) { return secondary }
        if let percent = window.remainingPercent, percent <= 35 { return MeterColors.warning }
        return token
    }

    private func freshness(_ snapshot: UsageSnapshot, at dateOverride: Date? = nil) -> some View {
        let reading = dateOverride ?? snapshot.receivedAt
        let stale = snapshot.isStale(at: date) || date.timeIntervalSince(reading) >= UsageSnapshot.staleInterval
        let stamp = MeterDate.stamp(reading, relativeTo: date, includeDay: true)
        return Text((stale ? "缓存 · " : "读取 · ") + stamp)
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

    var body: some View {
        let days = Array<String?>(repeating: nil, count: year.leadingDays) + year.days.map(Optional.some)
        let weeks = stride(from: 0, to: days.count, by: 7).map { offset in
            let week = Array(days[offset..<min(offset + 7, days.count)])
            return week + Array<String?>(repeating: nil, count: 7 - week.count)
        }
        let halfway = (weeks.count + 1) / 2
        VStack(spacing: 12) {
            grid(Array(weeks[..<halfway]), columns: halfway)
            grid(Array(weeks[halfway...]), columns: halfway)
        }
        .accessibilityRepresentation {
            Text("过去 365 天用量热力图，打开总览查看每日详情。")
        }
    }

    private func grid(_ weeks: [[String?]], columns: Int) -> some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 2
            let width = max(1, (geometry.size.width - CGFloat(columns - 1) * spacing) / CGFloat(columns))
            let height = max(1, (geometry.size.height - 15 - 6 * spacing) / 7)
            HStack(alignment: .top, spacing: spacing) {
                ForEach(weeks.indices, id: \.self) { index in
                    let dates = weeks[index]
                    let month = dates.compactMap { $0 }.first { $0.hasSuffix("-01") }
                        ?? (index == 0 ? dates.compactMap { $0 }.first : nil)
                    VStack(spacing: spacing) {
                        Color.clear.frame(height: 13)
                            .overlay(alignment: .leading) {
                                if let month, let value = Int(month.dropFirst(5).prefix(2)) {
                                    Text("\(value)月").font(.system(size: 8)).fixedSize()
                                        .foregroundStyle(.secondary)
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
