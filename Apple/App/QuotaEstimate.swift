import SwiftUI

private var historyLabel: String { mobileText("历史估算", "Historical estimate") }
private var tokenUnit: String { mobileText(" Token", " tokens") }
private var unknownPrice: String { mobileText("API 价格未知", "API price unknown") }

private func tokensNotReported(size: CGFloat) -> some View {
    Text(mobileText("Token 未上报", "Tokens not reported"))
        .font(.system(size: size, weight: .medium))
        .foregroundStyle(MeterColors.muted)
}

struct QuotaEstimateSummary: View {
    private enum OverviewBadge {
        case history
        case comparison(QuotaSegmentComparison)
        case issue(String)
        case danger
    }

    let window: UsageReport.Quota.Window
    let date: Date
    var overview = false
    var wide = false
    var narrow = false
    var cached = false
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .title) private var overviewScale: CGFloat = 10
    @ScaledMetric(relativeTo: .largeTitle) private var overviewBadgeScale: CGFloat = 9

    @ViewBuilder var body: some View {
        if overview {
            overviewBody
        } else if window.hasReset(at: date) {
            MeterBadge(title: tr("待刷新"), size: 10, radius: 5)
        } else if window.projection != nil {
            ViewThatFits(in: .horizontal) {
                row(size: 11)
                VStack(alignment: .leading, spacing: 5) {
                    amounts(size: 11)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 0) { full.fixedSize(); Spacer(minLength: 4); badge.fixedSize() }
                        VStack(alignment: .leading, spacing: 5) { full; badge }
                    }
                }
            }
            .monospacedDigit()
        } else if !window.summaryIssueCodes.isEmpty {
            badge
        } else if window.hasUnknownPrice {
            Text(unknownPrice).font(.system(size: 11, weight: .medium)).foregroundStyle(MeterColors.muted)
        } else if let previous = window.previousReading {
            QuotaEarlierReading(reading: previous, detail: false)
        } else if window.collecting && !cached {
            MeterBadge(title: tr("样本积累中"), size: 10, radius: 5)
                .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            badge
        }
    }

    private var overviewPrimarySize: CGFloat { wide ? overviewScale * 1.1 : overviewScale }
    private var overviewTightSize: CGFloat { overviewScale * 0.9 }
    private var overviewBadgeSize: CGFloat {
        narrow || type.isAccessibilitySize ? overviewBadgeScale * 8.5 / 9 : overviewBadgeScale
    }
    private var overviewSingleLineMinHeight: CGFloat { narrow || type.isAccessibilitySize ? 0 : 18 }

    private var overviewBadgeKind: OverviewBadge? {
        if window.usesHistory { return .history }
        if let comparison = window.segmentComparison(at: date) { return .comparison(comparison) }
        if let issue = quotaIssueLabels(window.summaryIssueCodes).first { return .issue(issue) }
        if QuotaHealth(window, at: date) == .danger { return .danger }
        return nil
    }

    @ViewBuilder private var overviewBody: some View {
        if window.hasReset(at: date) {
            MeterBadge(title: tr("待刷新"), size: overviewBadgeSize, radius: 4,
                       ink: MeterColors.secondary, compact: !wide)
                .frame(maxWidth: .infinity, minHeight: overviewSingleLineMinHeight, alignment: .leading)
        } else if let value = window.projection, value.tokens != nil || value.costMicros != nil || window.hasUnknownPrice {
            let prefix = wide ? mobileText("可用 ", "Available ") : ""
            let tokens = value.tokens.map { prefix + (wide ? "≈ " : "") + UsageText.tokens($0, singleDay: true) + tokenUnit }
            let cost = value.costMicros.map { (value.tokens == nil ? prefix : "") + UsageText.estimate($0, fractionDigits: 0...2) }
            let unknown = value.costMicros == nil && window.hasUnknownPrice
            let badgeKind = overviewBadgeKind
            let amountGap: CGFloat = type.isAccessibilitySize ? 8 : wide ? 7 : 5
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 0) {
                    overviewAmounts(tokens: tokens, cost: cost, unknown: unknown,
                                    size: overviewPrimarySize, gap: amountGap)
                    if let badgeKind {
                        Spacer(minLength: 4)
                        overviewBadge(badgeKind).fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: overviewSingleLineMinHeight, alignment: .leading)
                if !wide && !narrow && !type.isAccessibilitySize, let badgeKind {
                    HStack(alignment: .center, spacing: 0) {
                        overviewAmounts(tokens: tokens, cost: cost, unknown: unknown,
                                        size: overviewTightSize, gap: 4)
                        Spacer(minLength: 4)
                        overviewBadge(badgeKind).fixedSize()
                    }
                    .frame(maxWidth: .infinity, minHeight: overviewSingleLineMinHeight, alignment: .leading)
                }
                if !narrow, let badgeKind, tokens != nil, cost != nil || unknown {
                    VStack(alignment: .leading, spacing: 2) {
                        overviewAmounts(tokens: tokens, cost: cost, unknown: unknown,
                                        size: overviewPrimarySize, gap: amountGap)
                        overviewBadge(badgeKind).fixedSize()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 2) {
                    if let tokens {
                        Text(tokens)
                            .font(.system(size: overviewPrimarySize, weight: .semibold))
                            .foregroundStyle(MeterColors.token)
                            .lineLimit(1).minimumScaleFactor(0.75)
                    }
                    if let cost {
                        Text(cost)
                            .font(.system(size: overviewPrimarySize, weight: .semibold,
                                          design: narrow || type.isAccessibilitySize ? .monospaced : .default))
                            .foregroundStyle(MeterColors.cost)
                            .lineLimit(1).minimumScaleFactor(0.75)
                        if window.hasMissingTokens {
                            tokensNotReported(size: overviewPrimarySize)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if unknown {
                        Text(unknownPrice)
                            .font(.system(size: overviewPrimarySize, weight: .semibold))
                            .foregroundStyle(MeterColors.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let badgeKind {
                        overviewBadge(badgeKind)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .monospacedDigit()
        } else if window.hasUnknownPrice && window.summaryIssueCodes.isEmpty {
            let badgeKind = overviewBadgeKind
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 0) {
                    Text(unknownPrice)
                        .font(.system(size: overviewPrimarySize, weight: .medium))
                        .foregroundStyle(MeterColors.muted)
                        .fixedSize()
                    if let badgeKind {
                        Spacer(minLength: 4)
                        overviewBadge(badgeKind).fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, minHeight: overviewSingleLineMinHeight, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(unknownPrice)
                        .font(.system(size: overviewPrimarySize, weight: .medium))
                        .foregroundStyle(MeterColors.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let badgeKind {
                        overviewBadge(badgeKind)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .monospacedDigit()
        } else if let badgeKind = overviewBadgeKind {
            overviewBadge(badgeKind)
                .frame(maxWidth: .infinity, minHeight: overviewSingleLineMinHeight, alignment: .leading)
        }
    }

    @ViewBuilder private func overviewAmounts(tokens: String?, cost: String?, unknown: Bool,
                                              size: CGFloat, gap: CGFloat) -> some View {
        HStack(alignment: .center, spacing: gap) {
            if let tokens {
                Text(tokens)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(MeterColors.token)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if let cost {
                Text(cost)
                    .font(.system(size: size, weight: .semibold,
                                  design: narrow || type.isAccessibilitySize ? .monospaced : .default))
                    .foregroundStyle(MeterColors.cost)
                    .fixedSize(horizontal: true, vertical: false)
                if window.hasMissingTokens {
                    tokensNotReported(size: size).fixedSize(horizontal: true, vertical: false)
                }
            } else if unknown {
                Text(unknownPrice)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(MeterColors.muted)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    @ViewBuilder private func overviewBadge(_ kind: OverviewBadge) -> some View {
        switch kind {
        case .history:
            MeterBadge(title: historyLabel, size: overviewBadgeSize, radius: wide ? 5 : 4,
                       ink: MeterColors.secondary, compact: !wide)
        case .comparison(let comparison):
            comparisonBadge(comparison, size: overviewBadgeSize, radius: wide ? 5 : 4, compact: !wide)
        case .issue(let issue):
            issueBadge(issue, size: overviewBadgeSize, radius: wide ? 5 : 4, compact: !wide)
        case .danger:
            MeterBadge(title: tr("低余量"), tone: .danger, size: overviewBadgeSize,
                       radius: wide ? 5 : 4, compact: !wide)
        }
    }

    private func row(size: CGFloat) -> some View {
        HStack(spacing: 0) {
            amounts(size: size).fixedSize()
            full.fixedSize().padding(.leading, 6)
            Spacer(minLength: 4)
            badge.fixedSize()
        }
    }

    private func amounts(size: CGFloat) -> some View {
        QuotaAvailable(window: window, size: size)
    }

    @ViewBuilder private var full: some View {
        if let value = window.projection {
            let amount = value.fullCostMicros.map { UsageText.estimate($0, fractionDigits: 0...2) }
                ?? value.fullTokens.map { "≈ " + UsageText.tokens($0, singleDay: true) + tokenUnit }
            if let amount {
                Text(mobileText("整窗 ", "Full ") + amount)
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(MeterColors.secondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
    }

    @ViewBuilder private var badge: some View {
        if window.usesHistory {
            MeterBadge(title: historyLabel, size: 10, radius: 5, ink: MeterColors.secondary)
        } else if let comparison = window.segmentComparison(at: date) {
            comparisonBadge(comparison)
        } else if let issue = quotaIssueLabels(window.summaryIssueCodes).first {
            issueBadge(issue, size: 10, radius: 5)
        }
    }

    private func issueBadge(_ issue: String, size: CGFloat, radius: CGFloat, compact: Bool = false) -> some View {
        MeterBadge(title: issue, tone: window.isMutedSummaryIssue ? .neutral : .warning,
                   size: size, radius: radius, compact: compact)
    }

    private func comparisonBadge(_ comparison: QuotaSegmentComparison, size: CGFloat = 10,
                                 radius: CGFloat = 5, compact: Bool = false) -> some View {
        let value = comparison.formattedDelta(locale: MobileStrings.locale)
        return MeterBadge(title: mobileText("较上段 \(value)", "\(value) vs. prior segment"),
                          tone: comparison.isDecrease ? .warning : .success,
                          size: size, radius: radius, compact: compact)
    }
}

struct QuotaAvailable: View {
    @Environment(\.dynamicTypeSize) private var type
    let window: UsageReport.Quota.Window
    let size: CGFloat
    var detail = false
    private var spacing: CGFloat {
        detail && !window.usesHistory ? 5 : 6
    }

    var body: some View {
        if let value = window.projection, value.tokens != nil || value.costMicros != nil {
            ViewThatFits(in: .horizontal) {
                if !type.isAccessibilitySize {
                    HStack(spacing: spacing) {
                        amounts(value)
                    }.fixedSize()
                }
                VStack(alignment: .leading, spacing: detail ? 6 : 4) { amounts(value) }
            }
            .font(.system(size: size, weight: detail ? .bold : .semibold)).monospacedDigit()
        } else if detail && window.hasUnknownPrice && (window.projection != nil || window.summaryIssueCodes.isEmpty) {
            Text(unknownPrice).font(.system(size: size * 0.8, weight: .semibold)).foregroundStyle(MeterColors.muted)
        }
    }

    @ViewBuilder private func amounts(_ value: QuotaValuation) -> some View {
        let prefix = mobileText("可用 ", "Available ")
        if let tokens = value.tokens {
            Text(prefix + "≈ " + UsageText.tokens(tokens, singleDay: true) + tokenUnit)
                .foregroundStyle(MeterColors.token).lineLimit(1).minimumScaleFactor(0.7)
        }
        if let cost = value.costMicros {
            HStack(spacing: spacing) {
                Text((value.tokens == nil ? prefix : "") + UsageText.estimate(cost, fractionDigits: 0...2))
                    .foregroundStyle(MeterColors.cost).lineLimit(1).minimumScaleFactor(0.7)
                MeterAPIBadge(size: detail ? (window.usesHistory ? 9.5 : 8) : 9)
            }
            if window.hasMissingTokens {
                tokensNotReported(size: size * 0.8)
                    .fixedSize(horizontal: false, vertical: true)
            } else if detail && value.tokens == nil {
                Text(mobileText("暂无 Token 估值", "Token estimate unavailable"))
                    .font(.system(size: size * 0.8, weight: .medium)).foregroundStyle(MeterColors.secondary)
            }
        } else if window.hasUnknownPrice || detail {
            let missing = window.hasUnknownPrice
            Text(missing ? unknownPrice : mobileText("暂无 API 等值估算", "API estimate unavailable"))
                .font(.system(size: detail ? size * 0.8 : size, weight: missing ? .semibold : .medium))
                .foregroundStyle(missing ? MeterColors.muted : MeterColors.secondary)
        }
    }
}

struct QuotaFullWindow: View {
    let window: UsageReport.Quota.Window
    let value: QuotaValuation
    @ScaledMetric(relativeTo: .footnote) private var figure = 13.0
    @ScaledMetric(relativeTo: .caption2) private var note = 11.0
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: type.isAccessibilitySize ? 10 : 8) {
            if window.usesHistory {
                let badge = MeterBadge(title: historyLabel, size: note, radius: 5, ink: MeterColors.secondary)
                let dates = Text(basisDates).font(.system(size: note, weight: .medium))
                    .foregroundStyle(MeterColors.secondary)
                ViewThatFits(in: .horizontal) {
                    if !type.isAccessibilitySize {
                        HStack(spacing: 0) { badge.fixedSize(); Spacer(minLength: 8); dates.fixedSize() }
                    }
                    VStack(alignment: .leading, spacing: 6) { badge; dates }
                }
            }
            if value.fullTokens != nil || value.fullCostMicros != nil {
                let title = Text(mobileText("整窗估算", "Full window")).font(.system(size: figure, weight: .semibold))
                ViewThatFits(in: .horizontal) {
                    if !type.isAccessibilitySize {
                        HStack(spacing: 0) {
                            title.fixedSize()
                            Spacer(minLength: 8)
                            HStack(spacing: 12) { figures }.fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        title
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { figures }.fixedSize()
                            VStack(alignment: .leading, spacing: 4) { figures }
                        }
                    }
                }
                .font(.system(size: type.isAccessibilitySize ? figure * 19 / 17 : figure, weight: .semibold, design: .monospaced))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .modifier(MeterCard(padding: 0))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var figures: some View {
        if let tokens = value.fullTokens {
            Text("≈ " + UsageText.tokens(tokens, singleDay: true) + tokenUnit).foregroundStyle(MeterColors.token)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        if let cost = value.fullCostMicros {
            Text(UsageText.estimate(cost, fractionDigits: 0...2)).foregroundStyle(MeterColors.cost)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private var basisDates: String {
        let dates = window.historyDates
        guard let start = dates.first, let end = dates.last else { return "" }
        let calendar = Calendar(identifier: .gregorian)
        let format = Date.FormatStyle(locale: MobileStrings.locale, calendar: calendar, timeZone: .current)
        let chinese = MobileLanguage.current.isChinese
        let span: String
        if calendar.isDate(start, inSameDayAs: end) {
            let first = MeterDate.cardStamp(start, now: .now)
            span = start == end ? first : first + "–" + MeterDate.clock(end)
        } else if !calendar.isDate(start, equalTo: end, toGranularity: .year) {
            let day = format.year().month(.abbreviated).day()
            span = start.formatted(day) + "–" + end.formatted(day)
        } else {
            let sameMonth = calendar.isDate(start, equalTo: end, toGranularity: .month)
            var day = format.month(chinese ? .wide : .abbreviated).day()
            if chinese && !calendar.isDate(start, equalTo: .now, toGranularity: .year) { day = day.year() }
            let last = sameMonth ? String(calendar.component(.day, from: end)) + (chinese ? "日" : "")
                : end.formatted(format.month(.abbreviated).day())
            span = start.formatted(day) + "–" + last + (chinese ? "" : ", " + end.formatted(format.year()))
        }
        return mobileText("依据 \(span)的分段", "Based on \(span)")
    }
}

struct QuotaEarlierReading: View {
    let reading: QuotaEstimateContext.Previous
    let detail: Bool
    var expired = false
    @ScaledMetric(relativeTo: .caption2) private var caption = 11.0

    var body: some View {
        if let date = UsageDay.timestamp(reading.at) {
            let adjacent = !expired && reading.adjacent == true
            let percent = reading.remainingPercent.map {
                " " + ($0 / 100).formatted(.percent.precision(.fractionLength(0...1)).locale(MobileStrings.locale))
            } ?? ""
            let title = adjacent ? mobileText("上个窗口", "Previous window") : mobileText("历史读数", "Past reading")
            let day = Date.FormatStyle(locale: MobileStrings.locale).month(.abbreviated).day()
            let sameYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
            let stamp = MobileLanguage.current.isChinese ? MeterDate.cardStamp(date, now: .now)
                : date.formatted(sameYear ? day : day.year()) + ", " + date.formatted(.dateTime.hour().minute().locale(MobileStrings.locale))
            let compact = MobileLanguage.current.isChinese && Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
                ? MeterDate.shortDay(date) + " " + MeterDate.clock(date) : stamp
            let suffix = adjacent ? mobileText("末次读数", "Last reading") : ""
            let label = adjacent ? mobileText("上个窗口末次读数", "Previous window’s last reading") : title
            ViewThatFits(in: .horizontal) {
                if detail {
                    HStack(spacing: 0) {
                        Text(title).fontWeight(.semibold).fixedSize()
                        Spacer(minLength: 5)
                        Text((percent.isEmpty ? "" : (suffix + percent + " · ")) + stamp)
                            .font(.system(size: caption * 10 / 11, weight: .medium)).foregroundStyle(MeterColors.muted)
                            .fixedSize()
                    }
                    .fixedSize(horizontal: false, vertical: true).lineLimit(1)
                } else {
                    Text(label + percent + " · " + compact).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(label + percent)
                    Text(stamp)
                }
            }
            .font(.system(size: caption, weight: .medium)).monospacedDigit()
            .foregroundStyle(MeterColors.secondary)
            .frame(minHeight: 18, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label + percent + " · " + stamp)
        }
    }
}
