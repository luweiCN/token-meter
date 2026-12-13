import SwiftUI

private var autoUseName: String { mobileText("到期前自动使用", "Auto-use before expiry") }
private var resetCardsTitle: String { mobileText("Codex 重置卡", "Codex reset cards") }
private var expiryWarning: String {
    mobileText("这张卡已临近到期，设置生效后下次检查就可能使用。",
               "This card is close to expiry. It may be used at the next check once the setting takes effect.")
}

private extension CodexAutoSettings.State {
    var summary: String {
        if closingOn != nil { return mobileText("关闭待确认", "Turn-off pending") }
        if checking != nil || (verifying && issue != .offline) { return mobileText("正在核对设置", "Checking settings") }
        if saving != nil { return mobileText("保存中", "Saving") }
        switch issue {
        case .offline: return mobileText("未连接到来源", "Not connected to the source")
        case .unsupportedSource: return tr("来源版本较旧")
        case .some: return mobileText("暂不可用", "Unavailable")
        case nil: break
        }
        guard let value else { return mobileText("读取中", "Loading") }
        return value.confirmed ? value.summary : mobileText("已保存 · 待确认", "Saved · Awaiting confirmation")
    }

    var reference: String? {
        guard verifying, let readAt else { return nil }
        let stamp = Calendar.current.isDateInToday(readAt)
            ? readAt.formatted(.dateTime.hour().minute().locale(MobileStrings.locale))
            : MeterDate.cardStamp(readAt, now: .now)
        if issue == .offline {
            return mobileText("未连接到来源，仅显示 \(stamp) 的设置。重连后更新。",
                              "Not connected to the source. Showing settings from \(stamp). They’ll refresh when you reconnect.")
        }
        return mobileText("正在核对设置，仅显示 \(stamp) 的设置。", "Checking settings. Showing settings from \(stamp).")
    }

    func problem(source: String) -> String? {
        if let reference { return reference }
        guard let issue else { return nil }
        switch issue {
        case .unsupportedSource:
            return mobileText("请更新\(source)上的 TokenMeter 以同步设置。",
                              "Update TokenMeter on \(source) to sync settings.")
        case .offline, .unauthorized, .sourceChanged:
            return mobileText("暂时无法读取设置，请连接已配对的电脑。", "Settings unavailable. Connect to a paired computer.")
        default:
            return mobileText("无法确认执行电脑，请核对电脑上的 Codex 账号。",
                              "Can’t confirm which computer runs auto-use. Check the Codex account on the computer.")
        }
    }

    var warning: String? {
        if let name = closingOn {
            return mobileText("关闭已保存，\(name) 尚未确认，仍可能按原设置用卡。",
                              "Saved the request to turn off auto-use. \(name) hasn’t confirmed it yet and may still use cards under the previous settings.")
        }
        guard let value else { return nil }
        if checking == .enabled(false) {
            return mobileText("正在核对关闭设置，\(value.executorName) 仍可能按原设置用卡。",
                              "Checking whether turning off auto-use was saved. \(value.executorName) may still use cards under the previous settings.")
        }
        if checking != nil || saving != nil { return summary }
        guard issue == nil, !verifying else { return nil }
        if !value.confirmed {
            return mobileText("已保存，等待 \(value.executorName) 确认。", "Saved. Waiting for confirmation from \(value.executorName).")
        }
        return nil
    }

    var spoken: String {
        guard let value else { return summary }
        let selected = closingOn == nil && checking == nil && saving == nil && issue == nil && !verifying && value.confirmed
            ? value.summary : value.leadMinutes.title
        return [value.accountLabel, selected, warning, reference].compactMap { $0 }.joined(separator: " · ")
    }
}

struct CodexAutoPresentation: ViewModifier {
    let model: MobileModel
    let visible: Bool
    @State private var origin: CodexAutoSettings.Entry?

    private struct Scope: Equatable {
        let visible: Bool
        let online: Bool
        let networkRevision: Int
        let source: String?
        let entry: CodexAutoSettings.Entry?
    }

    func body(content: Content) -> some View {
        @Bindable var auto = model.codexAuto
        let scope = Scope(visible: visible, online: auto.networkAvailable, networkRevision: auto.networkRevision,
                          source: model.autoSource?.id, entry: auto.entry)
        content
            .task(id: scope) {
                guard visible else { auto.invalidate(); return }
                guard scope.online else { return }
                while !Task.isCancelled {
                    await auto.sync(in: model)
                    try? await Task.sleep(for: .seconds(15))
                }
            }
            .onChange(of: auto.entry) { _, entry in
                if let entry { origin = entry }
            }
            .sheet(item: $auto.entry, onDismiss: {
                auto.restoredFocus = origin
                origin = nil
            }) { entry in
                CodexAutoSheet(model: model, entry: entry)
            }
            .overlay(alignment: .bottom) {
                if auto.entry == nil { CodexAutoFailure(auto: auto) }
            }
    }
}

struct CodexAutoEntry: View {
    let model: MobileModel
    let entry: CodexAutoSettings.Entry
    @AccessibilityFocusState private var focused: Bool
    @FocusState private var keyboardFocused: Bool
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .footnote) private var labelSize = 13.0
    @ScaledMetric(relativeTo: .caption) private var statusSize = 12.0

    private var settings: Bool { entry == .settings }

    var body: some View {
        let auto = model.codexAuto
        let state = auto.state(for: entry, source: model.autoSource)
        let name = settings ? resetCardsTitle : autoUseName
        let ink = !settings && state.value?.enabled == true && !state.verifying && state.issue == nil && state.warning == nil
            ? MeterColors.token : MeterColors.secondary
        let size: CGFloat = type.isAccessibilitySize ? 18 : 14
        let label = Text(name).foregroundStyle(MeterColors.title)
            .font(.system(size: settings || type.isAccessibilitySize ? labelSize : statusSize, weight: .medium))
        let status = Text(state.summary).font(.system(size: statusSize, weight: .medium))
            .foregroundStyle(state.closingOn == nil ? ink : MeterColors.warning)
        Button { auto.open(entry) } label: {
            HStack(spacing: 0) {
                if settings {
                    AutoSettingIcon(symbol: "ticket").padding(.trailing, 10)
                } else {
                    Image(systemName: "timer").resizable().scaledToFit().frame(width: size, height: size)
                        .foregroundStyle(MeterColors.token).padding(.trailing, type.isAccessibilitySize ? 8 : 6)
                }
                ViewThatFits(in: .horizontal) {
                    if !type.isAccessibilitySize {
                        HStack(spacing: 0) {
                            label.fixedSize()
                            Spacer(minLength: 6)
                            status.fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        label.fontWeight(.semibold)
                        status
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "chevron.right").font(.system(size: size - 4, weight: .medium))
                    .foregroundStyle(MeterColors.muted).frame(width: size, height: size)
                    .padding(.leading, settings ? 6 : type.isAccessibilitySize ? 8 : 5)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, settings ? 13 : 0)
            .frame(minHeight: settings ? 46 : type.isAccessibilitySize ? 54 : 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(state.spoken)
        .accessibilityFocused($focused)
        .focused($keyboardFocused)
        .onChange(of: auto.restoredFocus, initial: true) { _, target in
            if target == entry {
                focused = true
                keyboardFocused = true
                auto.restoredFocus = nil
            }
        }
    }
}

private struct AutoSettingIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(MeterColors.token)
            .frame(width: 26, height: 26)
            .background(MeterColors.selection, in: .rect(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}

private struct CodexAutoSheet: View {
    let model: MobileModel
    let entry: CodexAutoSettings.Entry
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @AccessibilityFocusState private var titleFocused: Bool
    @AccessibilityFocusState private var spokenLead: CodexAutoLead?
    @FocusState private var focusedLead: CodexAutoLead?
    @State private var pressingFive = false
    @State private var selectingFive: CodexAutoValue?
    @ScaledMetric(relativeTo: .headline) private var heading = 16.0
    @ScaledMetric(relativeTo: .footnote) private var label = 13.0
    @ScaledMetric(relativeTo: .caption) private var scaledDetail = 12.0

    private var detail: CGFloat { type >= .xxLarge ? max(15, scaledDetail) : scaledDetail }
    private var leadHeading: CGFloat { type >= .xxLarge ? max(16, scaledDetail + 1) : scaledDetail }

    private var auto: CodexAutoSettings { model.codexAuto }
    private var divider: some View { MeterDivider().padding(.horizontal, 13) }

    var body: some View {
        let source = model.autoSource
        let state = auto.state(for: entry, source: source)
        let name = source?.name ?? tr("未连接")
        VStack(spacing: 0) {
            MeterDrawerBar(metrics: .resetSettings, solid: true) {
                Text(resetCardsTitle).font(.system(size: heading, weight: .bold))
                    .accessibilityAddTraits(.isHeader).accessibilityFocused($titleFocused)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            GeometryReader { geometry in
                let stacked = geometry.size.width <= 350 || type.isAccessibilitySize
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: stacked ? 19 : 16) {
                            if let value = state.value {
                                identity(value, source: name, state: state, stacked: stacked)
                                let local = model.codexResets.state(for: value.key, in: model, now: .now)
                                TimelineView(.explicit(warningDates(value, local: local, state: state))) { tick in
                                    let now = max(tick.date, Date.now)
                                    let card = cardEvidence(local, state: state, now: now)
                                    let remaining = card?.expiry?.timeIntervalSince(now)
                                    VStack(alignment: .leading, spacing: stacked ? 19 : 16) {
                                        controls(value, state: state, stacked: stacked, card: card, now: now)
                                        leadOptions(value, state: state, stacked: stacked, remaining: remaining, proxy: proxy)
                                    }
                                }
                            } else if let problem = state.problem(source: name) {
                                note(problem, warning: true)
                            } else {
                                MeterSkeleton(shape: .rows(2))
                                MeterSkeleton(shape: .rows(2))
                                MeterSkeleton(shape: .rows(5))
                            }
                        }
                        .padding(.horizontal, geometry.size.width <= 350 ? 12 : 16)
                        .padding(.vertical, 12)
                        .frame(maxWidth: 660).frame(maxWidth: .infinity)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .contentMargins(.bottom, auto.failure == nil ? 0 : 88, for: .scrollContent)
                    .overlay(alignment: .bottom) { CodexAutoFailure(auto: auto) }
                }
            }
        }
        .monospacedDigit()
        .foregroundStyle(MeterColors.title)
        .background(MeterColors.canvas)
        .modifier(MeterSheetSurface())
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(26)
        .presentationDetents(type.isAccessibilitySize ? [.large] : [.height(604), .large])
        .accessibilityAction(.escape) { dismiss() }
        .onAppear { titleFocused = true }
        .onChange(of: state.editable) { _, editable in
            if !editable { selectingFive = nil; pressingFive = false }
        }
        .onChange(of: state.spoken) { _, message in
            if auto.failure == nil { AccessibilityNotification.Announcement(message).post() }
        }
    }

    private func note(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.system(size: detail, weight: .medium)).lineSpacing(detail * 0.15)
            .foregroundStyle(warning ? MeterColors.warning : MeterColors.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func info(_ title: String, _ value: String, symbol: String, stacked: Bool) -> some View {
        HStack(spacing: 10) {
            AutoSettingIcon(symbol: symbol)
            ViewThatFits(in: .horizontal) {
                if !stacked {
                    HStack(spacing: 0) {
                        Text(title).fixedSize()
                        Spacer(minLength: 10)
                        Text(value).fixedSize().foregroundStyle(MeterColors.secondary)
                    }.font(.system(size: label, weight: .medium))
                }
                VStack(alignment: .leading, spacing: 3) {
                    note(title)
                    Text(value).font(.system(size: label, weight: .semibold))
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 13).padding(.vertical, 6)
        .frame(minHeight: stacked ? 66 : 46)
        .accessibilityElement(children: .combine)
    }

    private func identity(_ value: CodexAutoValue, source: String, state: CodexAutoSettings.State, stacked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(spacing: 0) {
                info(mobileText("账号", "Account"), value.accountLabel, symbol: "person", stacked: stacked)
                divider
                info(mobileText("当前来源", "Active source"), source, symbol: "laptopcomputer", stacked: stacked)
            }.modifier(MeterCard(padding: 0))
            if let problem = state.problem(source: source) {
                note(problem, warning: true)
            } else {
                note(mobileText("此账号在各设备上共用一份设置。", "These settings sync across devices for this account."))
            }
        }
    }

    private func controls(_ value: CodexAutoValue, state: CodexAutoSettings.State, stacked: Bool,
                          card: CodexAutoSettings.CardEvidence?, now: Date) -> some View {
        let enabled = value.enabled
        let near = card?.expiry.map { expiry in
            expiry > now && (enabled ? value.leadMinutes != .hour && expiry.timeIntervalSince(now) <= 3600
                                     : expiry.timeIntervalSince(now) <= Double(value.leadMinutes.rawValue * 60))
        } == true
        return VStack(alignment: .leading, spacing: 7) {
            VStack(spacing: 0) {
                Toggle(isOn: Binding(get: { enabled }, set: { auto.set(.enabled($0), from: value, in: model) })) {
                    HStack(spacing: 10) {
                        if !stacked { AutoSettingIcon(symbol: "timer") }
                        Text(autoUseName).font(.system(size: label, weight: stacked ? .semibold : .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(MeterColors.primary).controlSize(.small)
                .disabled(!state.editable || state.closingOn != nil || selectingFive != nil)
                .accessibilityLabel([autoUseName, value.accountLabel, value.executorName, state.warning,
                                     state.reference, near ? expiryWarning : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                .padding(.horizontal, 13)
                .frame(minHeight: stacked ? 68 : 46)
                divider
                info(mobileText("执行电脑", "Runs on"), value.executorName, symbol: "desktopcomputer", stacked: stacked)
            }.modifier(MeterCard(padding: 0))
            if let message = state.warning {
                note(message, warning: true)
            } else if state.issue == nil, !state.verifying {
                note(enabled
                     ? mobileText("只有这台电脑会自动用卡，手机应用关闭后仍会检查。", "Only this computer uses cards automatically. You can close the app.")
                     : mobileText("开启后，只有这台电脑会自动用卡，手机应用无需保持打开。",
                                  "When enabled, only this computer uses cards automatically. You can close the phone app."))
                if enabled, value.confirmed, let status = value.checkStatus,
                   let checked = value.checkedAt.flatMap(UsageDay.timestamp), checked <= now {
                    checkNote(status, value: value, card: card, checked: checked, now: now)
                }
            }
            if near { note(expiryWarning, warning: true) }
        }
    }

    private static let checkLifetime: TimeInterval = 120

    private func warningDates(_ value: CodexAutoValue, local: CodexCardState, state: CodexAutoSettings.State) -> [Date] {
        let now = Date.now
        var dates = [now]
        if let checked = value.checkedAt.flatMap(UsageDay.timestamp) {
            dates.append(checked.addingTimeInterval(Self.checkLifetime))
        }
        var expirations = local.reading?.expirations ?? []
        if let expiry = state.card?.expiry { expirations.append(expiry) }
        for expiry in expirations where expiry > now {
            dates.append(expiry)
            dates += CodexAutoLead.allCases.map { expiry.addingTimeInterval(-Double($0.rawValue * 60)) }
        }
        return dates.filter { $0 >= now }.sorted()
    }

    private func cardEvidence(_ local: CodexCardState, state: CodexAutoSettings.State,
                              now: Date) -> CodexAutoSettings.CardEvidence? {
        guard state.editable else { return nil }
        guard local.operation == nil, local.status != .succeeded, local.status != .uncertain else { return nil }
        if let reading = local.reading, reading.fetchedAt <= now,
           reading.fetchedAt >= (state.card?.observedAt ?? .distantPast) {
            if local.status == .empty && reading.count == 0 { return nil }
            if local.status == .ready || local.status == .stale || (local.status == nil && !local.historical) {
                if let expiry = reading.expirations.first(where: { $0 > now }) {
                    return .init(observedAt: reading.fetchedAt, expiry: expiry)
                }
                if reading.expirations.count == reading.count { return nil }
            }
        }
        return state.card
    }

    @ViewBuilder
    private func checkNote(_ status: String, value: CodexAutoValue, card: CodexAutoSettings.CardEvidence?,
                           checked: Date, now: Date) -> some View {
        switch status {
        case "waiting":
            if value.waitingForExpiry == true, now.timeIntervalSince(checked) < Self.checkLifetime,
               card?.observedAt == checked, let date = value.expiresAt.flatMap(UsageDay.timestamp), date == card?.expiry,
               date.timeIntervalSince(now) > Double(value.leadMinutes.rawValue * 60) {
                note(mobileText("等待到期前 \(value.leadMinutes.title)", "Waiting until \(value.leadMinutes.short) before expiry"))
            } else { note(mobileText("等待检查", "Waiting for a check")) }
        case "paused": note(mobileText("已暂停自动使用", "Auto-use paused"), warning: true)
        case "needsLogin": note(mobileText("请在执行电脑上登录此账号。", "Sign in to this account on the computer that runs auto-use."), warning: true)
        case "uncertain": note(tr("结果待核对"), warning: true)
        case "unavailable", "unsupportedCLI", "missingDetails":
            note(mobileText("暂不可用", "Unavailable"), warning: true)
        default: EmptyView()
        }
    }

    private func leadOptions(_ value: CodexAutoValue, state: CodexAutoSettings.State, stacked: Bool,
                             remaining: TimeInterval?, proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(mobileText("提前时间", "Time before expiry"))
                .font(.system(size: leadHeading, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(CodexAutoLead.allCases, id: \.self) { lead in
                    if lead != .five { divider }
                    let selected = lead == value.leadMinutes
                    let near = value.enabled && lead.rawValue > value.leadMinutes.rawValue &&
                        remaining.map { $0 > 0 && $0 <= Double(lead.rawValue * 60) } == true
                    Button {
                        guard !selected else { return }
                        if lead == .five { selectingFive = value }
                        else { auto.set(.lead(lead), from: value, in: model) }
                    } label: {
                        HStack {
                            Text(lead.title).font(.system(size: label, weight: selected ? .semibold : .medium))
                                .lineLimit(1).minimumScaleFactor(0.8)
                            Spacer()
                            if state.saving == .lead(lead) {
                                ProgressView().controlSize(.small)
                            } else if selected {
                                Image(systemName: "checkmark").font(.system(size: stacked ? 19 : 17, weight: .medium))
                            }
                        }
                        .foregroundStyle(selected ? MeterColors.token : MeterColors.title)
                        .padding(.horizontal, 13).frame(minHeight: stacked ? 52 : 46)
                        .contentShape(.rect)
                    }
                    .buttonStyle(LeadPressStyle(shortest: lead == .five, pressingFive: $pressingFive))
                    .focused($focusedLead, equals: lead)
                    .accessibilityFocused($spokenLead, equals: lead)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityLabel([lead.title, lead == .five ? retryWarning : nil, near ? expiryWarning : nil,
                                         state.warning].compactMap { $0 }.joined(separator: " · "))
                    .disabled(!state.editable || selectingFive != nil)
                }
            }.modifier(MeterCard(padding: 0))
            if value.leadMinutes == .five || state.saving == .lead(.five) || selectingFive != nil ||
                pressingFive || focusedLead == .five || spokenLead == .five {
                note(retryWarning)
                    .id("auto-retry-warning")
                    .task(id: selectingFive?.version) {
                        if focusedLead == .five || spokenLead == .five || selectingFive != nil {
                            proxy.scrollTo("auto-retry-warning")
                        }
                        guard let selected = selectingFive else { return }
                        defer { selectingFive = nil }
                        try? await Task.sleep(for: .milliseconds(150))
                        guard !Task.isCancelled else { return }
                        auto.set(.lead(.five), from: selected, in: model)
                    }
            }
        }
    }

    private var retryWarning: String {
        mobileText("提前 5 分钟，重试时间较短。", "A 5-minute window leaves less time to retry.")
    }
}

private struct LeadPressStyle: ButtonStyle {
    let shortest: Bool
    @Binding var pressingFive: Bool
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.85 : 1)
            .onChange(of: configuration.isPressed) { _, pressed in
                if shortest { pressingFive = pressed }
            }
    }
}

private struct CodexAutoFailure: View {
    let auto: CodexAutoSettings
    var body: some View {
        if let id = auto.failure {
            let message = mobileText("未能保存，已恢复原设置。请重试。", "Couldn’t save. Previous settings restored. Try again.")
            MeterFeedback(title: message, tone: .warning, shape: RoundedRectangle(cornerRadius: 16)) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 14))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .allowsHitTesting(false)
            .task(id: id) {
                AccessibilityNotification.Announcement(message).post()
                try? await Task.sleep(for: .seconds(3.5))
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.18)) { auto.clearFailure(id) } }
            }
        }
    }
}
