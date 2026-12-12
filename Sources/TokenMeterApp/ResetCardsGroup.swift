import AppKit
import SwiftUI
import TokenMeterCore

enum ResetScrollTarget { case actions }

struct ResetCardAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct ResetText: ViewModifier {
    @ScaledMetric private var scale: CGFloat = 1
    let size: CGFloat
    let weight: Font.Weight
    let line: CGFloat
    let mono: Bool

    func body(content: Content) -> some View {
        content
            .font(.system(size: size * scale, weight: weight, design: mono ? .monospaced : .default))
            .lineSpacing(max(0, line - ceil(size * 1.2)) * scale)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: line * scale, alignment: .leading)
    }
}

private extension View {
    func resetText(_ size: CGFloat, _ weight: Font.Weight = .regular, line: CGFloat = 15, mono: Bool = false) -> some View {
        modifier(ResetText(size: size, weight: weight, line: line, mono: mono))
    }

    func resetFocus(_ focused: Bool, theme: MBTheme) -> some View {
        overlay {
            if focused {
                RoundedRectangle(cornerRadius: 9)
                    .stroke(theme.accent, lineWidth: 2)
                    .padding(-3)
                    .allowsHitTesting(false)
            }
        }
    }
}

private enum ResetAction {
    case use, preparing, using, check, checking, refresh, retry, cancel, confirm

    var busy: Bool { self == .preparing || self == .using || self == .checking }
    var secondary: Bool { self == .check || self == .checking || self == .refresh || self == .retry }

    func label(_ strings: MenuBarStrings) -> String {
        switch self {
        case .use: return strings("使用一张", "Use one")
        case .preparing, .checking: return strings("核对中", "Checking")
        case .using: return strings("使用中", "Using")
        case .check: return strings("核对状态", "Check status")
        case .refresh: return strings("刷新", "Refresh")
        case .retry: return strings(.retry)
        case .cancel: return strings("取消", "Cancel")
        case .confirm: return strings("确认使用一张", "Use one card")
        }
    }
}

private struct ResetButtonStyle: ButtonStyle {
    @Environment(\.mbTheme) private var theme
    @Environment(\.menuBarStrings) private var strings
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @ScaledMetric private var scale: CGFloat = 1
    let action: ResetAction
    var long = false

    private var minimumWidth: CGFloat {
        let compact = strings.isChinese && !long
        switch action {
        case .cancel: return compact ? 52 : 64
        case .confirm: return compact ? 90 : 104
        default: return compact ? 68 : 96
        }
    }

    private var foreground: Color {
        if action == .confirm { return theme.onAccent }
        return action == .cancel || action.secondary ? theme.fg : theme.accentText
    }

    private var background: Color {
        if action == .confirm { return theme.accent }
        return action == .cancel || action.secondary ? theme.surface2 : theme.tintAccent
    }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        let strong = Color(hex: theme == .light ? 0xCBD3DF : 0x2E3748)
        ZStack {
            if action != .cancel && action != .confirm {
                // 预留同一组状态的最大字宽，切换进度时不移动摘要。
                Text(ResetAction.checking.label(strings)).padding(.leading, 17).hidden()
                Text((action.secondary ? ResetAction.check : .use).label(strings)).hidden()
                if !action.secondary { Text(ResetAction.using.label(strings)).padding(.leading, 17).hidden() }
            }
            HStack(spacing: 5) {
                if action.busy {
                    ProgressView().controlSize(.mini).tint(foreground).frame(width: 12, height: 12).accessibilityHidden(true)
                }
                configuration.label
            }
        }
        .lineLimit(1)
        .resetText(11, .semibold)
        .foregroundStyle(foreground)
        .padding(.horizontal, strings.isChinese && !long ? 8 : 10)
        .frame(minWidth: minimumWidth, minHeight: max(24, 15 * scale + 9))
        .fixedSize()
        .background(shape.fill(background))
        .overlay {
            if action.secondary || action == .cancel {
                shape.strokeBorder(action.secondary ? strong : theme.border, lineWidth: 1)
            }
        }
        .contentShape(shape)
        .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.72 : hovering ? 0.88 : 1)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private struct ResetExpiry: View {
    @Environment(\.menuBarStrings) private var strings
    let item: ResetCreditDisplayItem
    let now: Date
    var partial = false
    var confirmation = false

    var body: some View {
        if let expires = item.credit.expiresAt {
            let date = strings.resetDate(expires, now: now, long: confirmation)
            let prefix = confirmation ? "" : strings(partial ? "已知最早 " : "最早 ", partial ? "Earliest known · " : "")
            let expiry = prefix + strings("\(date) 到期", "Expires \(date)")
            let lifetime = strings.resetCreditLifetime(item, now: now)
            let remaining = strings("剩 \(lifetime)", lifetime)
            let line: CGFloat = confirmation ? 16 : 14
            ViewThatFits(in: .horizontal) {
                if !partial && !strings.resetCrossesYear(expires, now: now) {
                    Text(verbatim: "\(expiry) · \(remaining)").fixedSize()
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: expiry).frame(minHeight: line)
                    Text(verbatim: remaining).frame(minHeight: line)
                }
            }
            .resetText(confirmation ? 11 : 10, confirmation ? .medium : .regular, line: line)
            .monospacedDigit()
        }
    }
}

struct ResetCardsGroup: View {
    let state: ResetCardState
    let cards: MenuResetCards?
    @Environment(\.mbTheme) private var theme
    @Environment(\.menuBarStrings) private var strings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric private var scale: CGFloat = 1
    @State private var expanded = false
    @State private var restingHeight: CGFloat?
    private enum Focus { case use, cancel, confirm, details }
    @FocusState private var focus: Focus?

    private var action: ResetAction? {
        if !state.online && state.status == .uncertain { return nil }
        switch state.activity {
        case .loading: return .use
        case .preparing: return .preparing
        case .using: return .using
        case .checking, .refreshing: return .checking
        case nil: break
        }
        switch state.status {
        case .uncertain: return .check
        case .succeeded: return .refresh
        case .missingReading, .stale, .unavailable, .offline, .needsLogin, .accountChanged, .sourceChanged:
            return state.online ? .retry : .use
        default: return .use
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let items = state.reading?.items(at: now) ?? []
            let count = state.reading?.summary.availableCount
            let unknown = max(0, (count ?? 0) - items.count)
            let summaryReplacesExpiry = state.pending || showsUpdateNotice
            let expandable = !items.isEmpty && ((count ?? 0) > 1 || summaryReplacesExpiry)
            VStack(spacing: 0) {
                if let cards, let choice = state.selection {
                    confirmation(choice, cards: cards, now: now)
                } else {
                    header(items: items, count: count, expandable: expandable, partial: unknown > 0, now: now)
                    if expanded && expandable {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(items, id: \.index) { item in
                                ResetCardRow(item: item, now: now)
                            }
                            if unknown > 0 {
                                Text(strings("另 \(unknown) 张到期时间未知",
                                             "Expiry unknown for \(unknown) other \(unknown == 1 ? "card" : "cards")"))
                                    .resetText(11)
                                    .foregroundStyle(theme.fg2)
                            }
                        }
                        .padding(EdgeInsets(top: 0, leading: 10, bottom: 10, trailing: 10))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if state.notice == nil && state.selection == nil { restingHeight = height }
            }
            .frame(height: state.notice == nil ? nil : restingHeight, alignment: .top)
            .clipped()
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(theme.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            .disabled(state.notice != nil)
            .anchorPreference(key: ResetCardAnchor.self, value: .bounds) { cards == nil ? nil : $0 }
            .onChange(of: Int(now.timeIntervalSince1970 / 60)) { _ in cards?.read() }
        }
        .onChange(of: state.status) { status in
            if state.pending {
                announceReset(status == .succeeded ? strings("已使用一张，张数和额度尚未更新。", "One card used. Card count and quotas pending.")
                                                  : strings("结果待核对", "Outcome unconfirmed"))
            }
        }
    }

    private func header(items: [ResetCreditDisplayItem], count: Int?, expandable: Bool, partial: Bool, now: Date) -> some View {
        let long = items.first?.credit.expiresAt.map { strings.resetCrossesYear($0, now: now) } ?? false
        let layout = scale > 1.4 ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
                                 : AnyLayout(HStackLayout(spacing: 8))
        let summary = HStack(spacing: 8) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 12, height: 12)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title(count: count)
                    .resetText(11.5)
                subtitle(first: items.first, count: count, partial: partial, now: now)
                    .foregroundStyle(theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if expandable {
                DisclosureChevron(isExpanded: expanded)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: expanded)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)

        return layout {
            if expandable {
                Button { expanded.toggle() } label: { summary }
                    .buttonStyle(.plain)
                    .focused($focus, equals: .details)
                    .resetFocus(focus == .details, theme: theme)
                    .accessibilityValue(expanded ? strings("已展开", "Expanded") : strings("已收起", "Collapsed"))
            } else {
                summary
            }
            if let cards, let action {
                Button(action.label(strings)) {
                    if action.secondary { cards.retry() }
                    else { cards.prepare(items.first?.credit) }
                }
                .buttonStyle(ResetButtonStyle(action: action, long: long))
                .focused($focus, equals: .use)
                .resetFocus(focus == .use, theme: theme)
                .disabled(state.activity != nil || !state.online || (!action.secondary && !state.canPrepare(at: now)))
            }
        }
        .redacted(reason: state.activity == .loading && count == nil ? .placeholder : [])
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10))
    }

    @ViewBuilder private func title(count: Int?) -> some View {
        if state.status == .uncertain {
            Text(strings("结果待核对", "Outcome unconfirmed")).foregroundStyle(theme.warn)
        } else if state.status == .succeeded {
            (Text(strings("已使用", "")) + Text(strings("一张", "One card")).fontWeight(.semibold) + Text(strings("", " used")))
                .foregroundStyle(theme.ok)
        } else if let count {
            if cards != nil && !state.online && state.activity == nil {
                (Text(strings("已离线 · 上次记录为 ", "Offline · Last recorded ")) + Text(strings.resetCount(count)).fontWeight(.semibold))
                    .foregroundStyle(theme.warn)
            } else {
                (Text(strings("重置卡 ", "Reset cards · ")) + Text(strings("\(count) 张", "\(count)")).fontWeight(.semibold))
                    .foregroundStyle(theme.fg)
            }
        } else {
            Text(strings("未能读取重置卡信息", "Could not load reset cards")).foregroundStyle(theme.fg)
        }
    }

    private var showsUpdateNotice: Bool {
        state.status == .unsupportedCLI || state.status == .unsupportedSource
    }

    @ViewBuilder private func subtitle(first: ResetCreditDisplayItem?, count: Int?, partial: Bool, now: Date) -> some View {
        let recorded = state.reading.map { strings.resetDate($0.fetchedAt, now: now) }
        VStack(alignment: .leading, spacing: 0) {
            if state.pending {
                if let recorded, let count {
                    Text(strings("上次记录 \(recorded)", "Last recorded \(recorded)") + " · " + strings.resetCount(count))
                }
                if state.status == .succeeded {
                    Text(strings("张数和额度尚未更新。", "Card count and quotas pending."))
                } else if !state.online {
                    Text(strings("恢复连接后核对本次使用。", "Check this request once reconnected."))
                } else if state.activity == .checking {
                    Text(strings("正在核对本次使用。", "Checking this request."))
                } else {
                    Text(strings("暂时无法核对本次使用。", "Could not confirm this request yet."))
                }
            } else if showsUpdateNotice {
                Text(strings.resetUpdate(state.status))
            } else if let recorded {
                if cards != nil && state.activity != .loading {
                    if !state.online {
                        Text(strings("上次更新 \(recorded)", "Last updated \(recorded)"))
                    } else if state.status != .ready && state.status != .missingDetails {
                        Text(strings("上次记录 \(recorded)", "Last recorded \(recorded)"))
                    }
                }
                if let first {
                    ResetExpiry(item: first, now: now, partial: partial)
                } else if count != 0 {
                    Text(strings("到期时间未知，暂时无法选卡。", "Expiry unknown. No card can be selected."))
                }
            } else {
                Text(strings("请检查本机 Codex 登录状态和网络连接。", "Check your Codex sign-in and connection."))
            }
        }
        .resetText(10, line: 14)
    }

    private func confirmation(_ choice: ResetCardState.Selection, cards: MenuResetCards, now: Date) -> some View {
        let item = ResetCreditDisplay.item(index: choice.item.index, credit: choice.item.credit, now: now)
        let long = item.credit.expiresAt.map { strings.resetCrossesYear($0, now: now) } ?? false
        let stacked = !strings.isChinese || long || cards.deviceName != nil || scale > 1.1
        let buttons = scale > 1.65 ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 8))
                                  : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 8) {
            Text(strings("在本机使用一张重置卡？", "Use one reset card on this device?"))
                .resetText(13, .semibold, line: 18)
                .foregroundStyle(theme.fg)
            VStack(alignment: .leading, spacing: 4) {
                if let name = cards.deviceName {
                    field(strings("设备", "Device"), stacked: true) { Text(verbatim: name) }
                }
                field(strings("Codex 账号", "Codex account"), stacked: stacked) { Text(verbatim: choice.label) }
                field(strings("本次使用", "Selected card"), stacked: stacked) {
                    ResetExpiry(item: item, now: now, confirmation: true)
                }
            }
            Text(strings("这张卡将用于重置 Codex 额度，使用后无法撤销。",
                         "This will spend one card to reset your Codex limits. You cannot undo this."))
                .resetText(11, line: 16)
                .foregroundStyle(theme.fg2)
            buttons {
                Button(ResetAction.cancel.label(strings)) {
                    cards.cancelSelection()
                    focus = .use
                }
                .buttonStyle(ResetButtonStyle(action: .cancel, long: stacked))
                .focused($focus, equals: .cancel)
                .resetFocus(focus == .cancel, theme: theme)
                .keyboardShortcut(.cancelAction)

                Button(ResetAction.confirm.label(strings)) { cards.confirm(choice.id) }
                    .buttonStyle(ResetButtonStyle(action: .confirm, long: stacked))
                    .focused($focus, equals: .confirm)
                    .resetFocus(focus == .confirm, theme: theme)
                    .disabled(!state.online || choice.validUntil <= now)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 2)
            .id(ResetScrollTarget.actions)
        }
        .padding(10)
        .defaultFocus($focus, .cancel)
        .onAppear { focus = .cancel }
        .onExitCommand {
            cards.cancelSelection()
            focus = .use
        }
    }

    private func field(_ label: String, stacked: Bool, @ViewBuilder value: () -> some View) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            Text(label)
                .resetText(11, line: 16)
                .foregroundStyle(theme.fg2)
                .frame(width: stacked ? nil : 64, alignment: .leading)
            value()
                .resetText(11, .medium, line: 16)
                .foregroundStyle(theme.fg)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ResetCardRow: View {
    @Environment(\.menuBarStrings) private var strings
    @Environment(\.mbTheme) private var theme
    let item: ResetCreditDisplayItem
    let now: Date

    private var lifetimeColor: Color {
        switch item.tone {
        case .ok: return theme.accent
        case .warning: return theme.warn
        case .bad: return theme.danger
        }
    }

    var body: some View {
        if let expires = item.credit.expiresAt {
            let crossYear = strings.resetCrossesYear(expires, now: now)
            let when = strings.resetDate(expires, now: now)
            let expiry = Text(strings("\(when) 到期", "Expires \(when)")).resetText(11).foregroundStyle(theme.fg2)
            let number = Text(verbatim: "#\(item.index)").resetText(11, mono: true).foregroundStyle(theme.muted)
            let remaining = Text(strings.resetCreditLifetime(item, now: now))
                .resetText(11, .semibold, mono: true)
                .foregroundStyle(item.tone == .ok ? theme.fg : lifetimeColor)
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    if !crossYear {
                        HStack(spacing: 8) {
                            number
                            issued(long: false)
                            expiry.frame(maxWidth: .infinity, alignment: .leading)
                            remaining.fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            number
                            issued(long: crossYear)
                            Spacer(minLength: 0)
                            remaining.fixedSize()
                        }
                        expiry
                    }
                }
                if let issued = item.credit.issuedAt, expires > issued {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.surface2)
                            Capsule().fill(lifetimeColor).frame(width: proxy.size.width * item.progress)
                        }
                    }
                    .frame(height: 4)
                }
            }
            .padding(.top, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private func issued(long: Bool) -> some View {
        if let issued = item.credit.issuedAt {
            let day = strings.resetDate(issued, now: now, time: false, long: long)
            Text(strings(long ? "\(day)发放" : "\(day) 发放", "Issued \(day)"))
                .resetText(11)
                .foregroundStyle(theme.fg2)
        }
    }
}

@MainActor private func announceReset(_ text: String) {
    NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
}

struct ResetNoticeOverlay: View {
    @Environment(\.mbTheme) private var theme
    @Environment(\.menuBarStrings) private var strings
    @State private var height: CGFloat = 40
    @FocusState private var closeFocused: Bool
    let anchor: Anchor<CGRect>
    let notice: CodexResetStatus
    let dismiss: () -> Void

    var body: some View {
        let success = notice == .succeeded || notice == .nothingToReset
        let light = theme == .light
        let background = success ? (light ? 0xEBF7F3 : 0x152929) : (light ? 0xFCEEEE : 0x2B2026)
        let stroke = success ? (light ? 0x95CBBF : 0x285F59) : (light ? 0xE39A9F : 0x783C4E)
        let message = strings.resetNotice(notice)

        GeometryReader { proxy in
            let rect = proxy[anchor]
            HStack(spacing: 8) {
                Image(systemName: success ? "checkmark.circle" : "exclamationmark.circle")
                    .resizable().scaledToFit().frame(width: 14, height: 14)
                    .foregroundStyle(success ? theme.okText : theme.quotaColors(.bad).text)
                    .accessibilityHidden(true)
                Text(verbatim: message)
                    .resetText(11.5, .medium, line: 16)
                    .foregroundStyle(theme.fg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13))
                        .foregroundStyle(theme.fg2)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($closeFocused)
                .resetFocus(closeFocused, theme: theme)
                .accessibilityLabel(strings("关闭", "Dismiss"))
            }
            .padding(EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 8))
            .frame(width: rect.width)
            .fixedSize(horizontal: false, vertical: true)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(hex: UInt32(background))))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(hex: UInt32(stroke)), lineWidth: 1))
            .contentShape(Rectangle())
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .offset(x: rect.minX, y: max(0, min(rect.minY, proxy.size.height - height)))
        }
        .task(id: notice) {
            announceReset(message)
            try? await Task.sleep(for: .seconds(success ? 2.4 : 6))
            if !Task.isCancelled { dismiss() }
        }
    }
}
