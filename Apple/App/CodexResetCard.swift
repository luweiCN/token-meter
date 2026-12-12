import SwiftUI

extension MeterDate {
    static func cardStamp(_ date: Date, now: Date) -> String {
        let chinese = MobileLanguage.current.isChinese
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        var format = Date.FormatStyle(locale: MobileStrings.locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(chinese ? .wide : .abbreviated).day()
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { format = format.year() }
        let time = Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: MobileStrings.locale, timeZone: calendar.timeZone, calendar: calendar
        )
        return date.formatted(format) + (chinese ? " " : " at ") + date.formatted(time)
    }
}

struct CodexResetCard: View {
    private enum SummaryLayout { case inline, separateSource, separateCountdown }

    let model: MobileModel
    let key: CodexResetKey
    let accountName: String
    let now: Date

    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    @AccessibilityFocusState private var focused: Bool
    @ScaledMetric(relativeTo: .footnote) private var titleSize = 13.0
    @ScaledMetric(relativeTo: .caption2) private var detailSize = 11.0
    @ScaledMetric(relativeTo: .caption) private var buttonSize = 12.0
    @ScaledMetric(relativeTo: .caption2) private var badgeSize = 10.0

    private var source: String {
        if let paired = model.sources.first(where: { $0.id == key.source }) { return paired.name }
        guard let snapshot = model.snapshot, snapshot.sourceID == key.source else { return "" }
        return snapshot.sourceName
    }
    private var large: Bool { type.isAccessibilitySize }
    private var resets: CodexResets { model.codexResets }

    var body: some View {
        let state = resets.state(for: key, in: model, now: now)
        let reading = state.reading
        let actionable = state.status != .offline &&
            (state.status == .ready || state.activity == .preparing || state.activity == .sending)
        let expandable = (reading?.count ?? 0) > 1 && reading?.expirations.isEmpty == false &&
            (actionable || (state.operation == nil && state.status != .uncertain &&
                            state.status != .succeeded && state.status != .unsupportedSource))
        VStack(alignment: .leading, spacing: large ? 12 : 4) {
            if actionable, let reading {
                ViewThatFits(in: .horizontal) {
                    if !large {
                        actionRow(reading, state, layout: .inline)
                        actionRow(reading, state, layout: .separateSource)
                        actionRow(reading, state, layout: .separateCountdown)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        summary(reading, layout: .separateCountdown)
                        useButton(state, fullWidth: true)
                    }
                }
            } else if state.status == nil && reading == nil && state.operation == nil {
                MeterSkeleton(shape: .rows(1))
            } else {
                disclosure(enabled: expandable) {
                    CodexResetStatus(state: state, source: source, now: now, expanded: expandable ? expanded : nil,
                                     titleSize: titleSize, detailSize: detailSize)
                }
                .accessibilityFocused($focused)
                .task(id: resets.pageVisible && state.operation?.succeeded == true ? state.operation?.id : nil) {
                    if !Task.isCancelled, let operation = state.operation, operation.succeeded {
                        resets.presentedSuccess(for: key, operationID: operation.id)
                    }
                }
            }
            if expandable, expanded, let reading {
                details(reading, ready: state.status == .ready && state.activity != .sending)
            }
            CodexAutoEntry(model: model, entry: .quota(key))
        }
        .monospacedDigit()
        .onChange(of: expandable) { _, enabled in if !enabled { expanded = false } }
        .onChange(of: resets.restoredFocus) { _, target in
            if target == key { focused = true }
        }
    }

    private func actionRow(_ reading: CodexCardReading, _ state: CodexCardState, layout: SummaryLayout) -> some View {
        HStack(spacing: layout == .inline ? 12 : 10) {
            summary(reading, layout: layout)
            useButton(state, fullWidth: false, narrow: layout != .inline)
        }
    }

    private func summary(_ reading: CodexCardReading, layout: SummaryLayout) -> some View {
        let multiple = reading.count > 1
        let count = String(reading.count)
        return disclosure(enabled: multiple) {
            VStack(alignment: .leading, spacing: large ? 6 : 4) {
                HStack(spacing: large ? 8 : 6) {
                    Text(multiple ? tr("重置卡") : mobileText("重置卡", "Reset card"))
                        .foregroundStyle(MeterColors.text)
                    Text(tr("\(count) 张可用")).foregroundStyle(MeterColors.token)
                    if multiple {
                        chevron(expanded, size: large ? 18 : 14, ink: MeterColors.token)
                    }
                    if layout == .inline { computer.padding(.leading, 4) }
                }
                .font(.system(size: titleSize, weight: .semibold))
                .frame(minHeight: 18)
                if layout != .inline {
                    computer.frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
                if !multiple || !expanded, let expiry = reading.expirations.first {
                    let date = reading.expiryTitle(expiry, now: now)
                    let left = timeLeft(expiry)
                    if layout == .separateCountdown {
                        Text(date)
                        Text(left)
                    } else {
                        Text(date + " · " + left)
                    }
                }
            }
            .font(.system(size: detailSize, weight: .medium))
            .foregroundStyle(MeterColors.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var computer: some View {
        HStack(spacing: large ? 6 : 4) {
            Image(systemName: "desktopcomputer").resizable().scaledToFit()
                .frame(width: large ? 16 : 12, height: large ? 16 : 12)
                .foregroundStyle(MeterColors.muted)
                .accessibilityHidden(true)
            Text(source)
                .font(.system(size: detailSize, weight: .medium))
                .foregroundStyle(MeterColors.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    @ViewBuilder
    private func disclosure<Content: View>(enabled: Bool, @ViewBuilder content: () -> Content) -> some View {
        if enabled {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                content().frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? tr("已展开") : tr("已收起"))
        } else {
            content()
        }
    }

    private func useButton(_ state: CodexCardState, fullWidth: Bool, narrow: Bool = false) -> some View {
        let progress = state.activity != .idle
        let title = state.activity == .sending ? tr("提交中") : progress ? tr("核对中") : tr("使用一张")
        let minimum: CGFloat = narrow ? 98 : MobileLanguage.current.isChinese ? 80 : 92
        return Button {
            resets.prepare(key, accountName: accountName, in: model)
        } label: {
            ZStack {
                // Reserve the same footprint for all three labels, including the busy indicator.
                Group {
                    Text(tr("使用一张"))
                    Text(tr("核对中")).padding(.leading, 18)
                    Text(tr("提交中")).padding(.leading, 18)
                }.hidden().accessibilityHidden(true)
                HStack(spacing: 5) {
                    if progress { resetProgress }
                    Text(title)
                }
            }
            .font(.system(size: buttonSize, weight: .semibold))
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .frame(minWidth: minimum, maxWidth: fullWidth ? .infinity : nil, minHeight: fullWidth ? 44 : 30)
            .background(progress ? MeterColors.selection : MeterColors.primary, in: .capsule)
            .foregroundStyle(progress ? MeterColors.token : MeterColors.onPrimary)
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(progress)
        .accessibilityLabel(title)
        .accessibilityFocused($focused)
    }

    private func details(_ reading: CodexCardReading, ready: Bool) -> some View {
        let unknown = reading.count - reading.expirations.count
        return VStack(spacing: 0) {
            ForEach(reading.expiryRows, id: \.self) { row in
                let first = row.date == reading.expirations.first && row.occurrence == 0
                if !first { MeterDivider() }
                let date = MeterDate.cardStamp(row.date, now: now)
                detailLine(title: tr("\(date) 到期"), subtitle: timeLeft(row.date),
                           preferred: ready && first && row.date > now)
            }
            if unknown > 0 {
                MeterDivider()
                let count = String(unknown)
                let title = unknown == 1 ? mobileText(large ? "另有 1 张" : "另 1 张", "1 more card") :
                    mobileText(large ? "另有 \(count) 张" : "另 \(count) 张", "\(count) more cards")
                detailLine(title: title, subtitle: tr("到期时间未知"), unknown: true)
            }
        }
        .padding(.horizontal, large ? 12 : 10)
        .background(MeterColors.raised, in: .rect(cornerRadius: 10))
    }

    private func detailLine(title: String, subtitle: String, preferred: Bool = false, unknown: Bool = false) -> some View {
        let date = Text(title).font(.system(size: buttonSize, weight: .medium))
            .foregroundStyle(unknown ? MeterColors.secondary : MeterColors.text)
        let remaining = Text(subtitle).font(.system(size: detailSize, weight: .medium))
            .foregroundStyle(MeterColors.secondary)
        let badge = Text(tr("优先使用"))
            .font(.system(size: badgeSize, weight: .semibold)).foregroundStyle(MeterColors.token)
            .padding(.horizontal, 6).padding(.vertical, large ? 3 : 2)
            .background(MeterColors.selection, in: .rect(cornerRadius: 5))
        return ViewThatFits(in: .horizontal) {
            if !large {
                HStack(spacing: 8) {
                    date
                    if preferred { badge }
                    Spacer(minLength: 0)
                    remaining
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                date
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        remaining
                        if preferred { badge }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        remaining
                        if preferred { badge }
                    }
                }
            }.padding(.vertical, large ? 16 : 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: large ? 78 : 32, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func timeLeft(_ expiry: Date) -> String {
        guard expiry > now else { return tr("已到期") }
        let value = MeterDate.remaining(until: expiry, from: now, compact: true)
        return tr("剩 \(value)")
    }
}

private func chevron(_ expanded: Bool, size: CGFloat, ink: Color) -> some View {
    Image(systemName: expanded ? "chevron.up" : "chevron.down")
        .font(.system(size: size * 0.7, weight: .semibold))
        .frame(width: size, height: size).foregroundStyle(ink).accessibilityHidden(true)
}

private var resetProgress: some View {
    ProgressView().controlSize(.mini).tint(MeterColors.token).frame(width: 13, height: 13)
        .accessibilityHidden(true)
}

private extension CodexCardReading {
    struct ExpiryRow: Hashable {
        let date: Date
        let occurrence: Int
    }

    var expiryRows: [ExpiryRow] {
        var occurrences: [Date: Int] = [:]
        return expirations.map { date in
            defer { occurrences[date, default: 0] += 1 }
            return ExpiryRow(date: date, occurrence: occurrences[date, default: 0])
        }
    }

    func expiryTitle(_ date: Date, now: Date) -> String {
        let stamp = MeterDate.cardStamp(date, now: now)
        if count == 1 { return tr("\(stamp) 到期") }
        return expirations.count < count ? tr("已知最早到期 \(stamp)") : tr("最早到期 \(stamp)")
    }
}

private struct CodexResetStatus: View {
    let state: CodexCardState
    let source: String
    let now: Date
    let expanded: Bool?
    let titleSize: CGFloat
    let detailSize: CGFloat

    private var reading: CodexCardReading? { state.reading }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if state.status == .succeeded || state.operation?.succeeded == true {
                heading(tr("已使用 1 张 · 读数待更新"), ink: MeterColors.success)
                Text(tr("暂时无法更新额度和张数，稍后下拉刷新。"))
                lastReading(includeCount: true)
            } else if let operation = state.operation {
                receipt(operation)
            } else {
                availability
            }
        }
        .font(.system(size: detailSize, weight: .medium))
        .foregroundStyle(MeterColors.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var availability: some View {
        switch state.status {
        case .empty where reading?.count == 0:
            heading(tr("0 张可用"), showSource: true)
        case .missingDetails where reading != nil:
            if let reading {
                let count = String(reading.count)
                heading(reading.count == 1 ? mobileText("共 1 张", "1 card") : tr("共 \(count) 张"), ink: MeterColors.text)
                Text(tr("到期时间未知，暂时无法使用。"))
            }
        case .unsupportedSource:
            heading(tr("来源版本较旧"), ink: MeterColors.warning)
            Text(tr("请更新\(source)上的 TokenMeter。"))
        case .unsupportedCLI:
            heading(tr("当前版本不支持指定重置卡"), ink: MeterColors.warning)
            Text(tr("请更新\(source)上的 Codex CLI。"))
            lastReading()
        case .offline:
            if let reading {
                let count = String(reading.count)
                ViewThatFits(in: .horizontal) {
                    VStack(alignment: .leading, spacing: 4) {
                        heading(tr("离线 · 缓存 \(count) 张"), ink: MeterColors.warning)
                        cachedExpiry(reading)
                        Text(lastStamp(reading) + " · " + tr("\(source)重连后刷新"))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        heading(tr("缓存 \(count) 张"), ink: MeterColors.warning)
                        Text(tr("\(source)已离线。电脑重新连接后，请下拉刷新。"))
                        cachedExpiry(reading)
                        lastReading()
                    }
                }
            } else {
                heading(tr("来源离线 · 没有可用缓存"), ink: MeterColors.warning)
            }
        case .needsLogin where state.historical:
            heading(lastCount(prefix: tr("仅历史读数")))
            Text(tr("\(source)未登录此账号，无法使用。"))
            lastReading()
        case .stale, .expired, .noCredit, .quotaChanged, .nothingToReset:
            heading(lastCount(prefix: tr("待刷新")), ink: MeterColors.warning)
            if let expiry = reading?.expirations.first, expiry <= now {
                let date = MeterDate.cardStamp(expiry, now: now)
                Text(tr("这张卡已于 \(date) 到期，下拉刷新。"))
            }
            lastReading()
        case .uncertain:
            heading(tr("结果待核对"), ink: MeterColors.warning)
            Text(tr("来源「\(source)」"))
            Text(tr("暂未查到本次使用结果，下拉刷新继续核对。"))
            lastReading(includeCount: true)
        case .missingReading:
            heading(tr("数量未知"))
            Text(tr("未收到重置卡信息，下拉刷新。"))
            lastReading(includeCount: true)
        case nil:
            heading(lastCount(prefix: tr("正在读取")))
            lastReading()
        default:
            heading(tr("暂不可用"), ink: MeterColors.warning, previous: true)
            if state.status == .unauthorized {
                Text(tr("请在电脑的 TokenMeter 中检查此设备的连接授权。"))
            } else {
                Text(tr("无法核实\(source)上的账号，下拉刷新。"))
            }
            if let reading {
                if let expiry = reading.expirations.first, expiry > now, expanded != true {
                    Text(lastStamp(reading) + " · " + reading.expiryTitle(expiry, now: now))
                } else {
                    lastReading()
                }
            }
        }
    }

    @ViewBuilder
    private func receipt(_ operation: CodexResetOperation) -> some View {
        let target = operation.expiresAt.map { tr("本次卡片到期时间 \(MeterDate.cardStamp($0, now: now))") }
        if state.status == .offline {
            heading(tr("结果待核对"), ink: MeterColors.warning)
            if let target { Text(target) }
            Text(tr("\(source)已离线，重连后将核对本次使用结果。"))
        } else if state.activity == .checking {
            heading(tr("正在核对结果"), ink: MeterColors.token, busy: true)
            if let target { Text(target) }
            Text(tr("正在向\(source)核对本次使用结果。"))
        } else {
            heading(tr("结果待核对"), ink: MeterColors.warning)
            Text((target.map { $0 + " · " } ?? "") + tr("来源「\(source)」"))
            Text(tr("暂未查到本次使用结果，下拉刷新继续核对。"))
        }
        lastReading(includeCount: true)
    }

    private func heading(_ text: String, ink: Color = MeterColors.secondary,
                         showSource: Bool = false, previous: Bool = false, busy: Bool = false) -> some View {
        let label = Text(tr("重置卡")).foregroundStyle(MeterColors.text)
        let value = HStack(spacing: 7) {
            if previous, let reading {
                let count = String(reading.count)
                Text(tr("上次 \(count) 张"))
            }
            if busy { resetProgress }
            Text(text).foregroundStyle(ink)
            if let expanded { chevron(expanded, size: 14, ink: MeterColors.secondary) }
        }
        let computer = HStack(spacing: 4) {
            Image(systemName: "desktopcomputer").resizable().scaledToFit()
                .frame(width: 12, height: 12).foregroundStyle(MeterColors.muted)
                .accessibilityHidden(true)
            Text(source)
        }.font(.system(size: detailSize, weight: .medium))
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                label
                value
                if showSource { computer.padding(.leading, 3) }
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                value
                if showSource { computer }
            }
        }
        .font(.system(size: titleSize, weight: .semibold))
        .frame(minHeight: 18)
    }

    private func lastCount(prefix: String) -> String {
        guard let reading else { return prefix }
        let count = String(reading.count)
        return prefix + " · " + tr("上次 \(count) 张")
    }

    private func lastStamp(_ reading: CodexCardReading) -> String {
        tr("上次读数") + " " + MeterDate.cardStamp(reading.fetchedAt, now: now)
    }

    @ViewBuilder
    private func lastReading(includeCount: Bool = false) -> some View {
        if let reading {
            let count = String(reading.count)
            let cards = reading.count == 1 ? mobileText("1 张", "1 card") : tr("\(count) 张")
            Text(lastStamp(reading) + (includeCount ? " · " + cards : ""))
        }
    }

    @ViewBuilder
    private func cachedExpiry(_ reading: CodexCardReading) -> some View {
        if let expiry = reading.expirations.first, expanded != true {
            let remaining = MeterDate.remaining(until: expiry, from: now, compact: true)
            Text(reading.expiryTitle(expiry, now: now) + " · " + (expiry > now ? tr("剩 \(remaining)") : tr("已到期")))
        }
    }
}

struct CodexResetNotice: View {
    let model: MobileModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let feedback = model.codexResets.feedback
        ZStack {
            if let feedback, feedback.key.source == model.snapshot?.sourceID {
                let content = message(feedback.kind)
                MeterFeedback(title: content.text, tone: content.tone, shape: RoundedRectangle(cornerRadius: 16)) {
                    Image(systemName: content.icon).font(.system(size: 14))
                }
                .fixedSize(horizontal: false, vertical: true)
                .id(feedback.id)
                .transition(reduceMotion ? .opacity : .offset(y: 8).combined(with: .opacity))
                .task(id: feedback.id) {
                    guard !Task.isCancelled, model.codexResets.present(feedback) else { return }
                    AccessibilityNotification.Announcement(content.text).post()
                    try? await Task.sleep(for: .seconds(content.tone == .warning ? 3.5 : 2))
                    if !Task.isCancelled { model.codexResets.dismiss(feedback) }
                }
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.18), value: feedback?.id)
    }

    private func message(_ kind: CodexResetFeedback.Kind) -> (text: String, tone: MeterTone, icon: String) {
        switch kind {
        case .used: (tr("已使用 1 张重置卡"), .success, "checkmark")
        case .unnecessary: (tr("当前额度无需重置，未使用重置卡"), .accent, "info.circle")
        case .unavailable: (tr("这张卡已不可用，下拉刷新"), .warning, "exclamationmark.circle")
        case .accountChanged: (tr("账号已切换，未使用重置卡"), .warning, "exclamationmark.circle")
        case .sourceChanged: (tr("来源已切换，未使用重置卡"), .warning, "exclamationmark.circle")
        case .disconnected: (tr("连接中断，未提交。请重新连接"), .warning, "wifi.slash")
        }
    }
}
