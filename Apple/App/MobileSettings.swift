import SwiftUI

enum MobileAppearance: String, CaseIterable, Identifiable {
    case dark, light, system

    var id: Self { self }

    var title: String {
        switch self {
        case .dark: tr("深色")
        case .light: tr("浅色")
        case .system: tr("跟随系统")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

struct MobileSettings: View {
    let model: MobileModel
    let layout: MobileLayout
    @Binding var appearance: MobileAppearance
    @Binding var language: MobileLanguage
    let showWidgets: () -> Void
    let showConnection: () -> Void

    var body: some View {
        MeterScroll(layout: layout, spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                section(tr("外观与语言"))
                VStack(alignment: .leading, spacing: 11) {
                    VStack(alignment: .leading, spacing: 8) {
                        controlLabel(tr("主题外观"), symbol: appearance == .dark ? "moon" : "sun.max")
                        MeterChoice(title: tr("主题外观"), choices: [.system, .dark, .light], selection: $appearance,
                                    label: \.title, styled: true, prominent: true, raised: true)
                            .accessibilityIdentifier("appearance-picker")
                    }
                    MeterDivider()
                    VStack(alignment: .leading, spacing: 8) {
                        controlLabel(tr("界面语言"), symbol: "globe")
                        MeterChoice(title: tr("界面语言"), choices: MobileLanguage.allCases, selection: $language,
                                    label: \.title, styled: true, raised: true)
                            .accessibilityIdentifier("language-picker")
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 11)
                .modifier(MeterCard(padding: 0))
            }
            VStack(alignment: .leading, spacing: 7) {
                section(tr("数据连接"))
                VStack(spacing: 0) {
                    setting(tr("当前来源"), symbol: "laptopcomputer", value: sourceName,
                            status: sourceStatus, action: showConnection)
                    divider
                    setting(tr("连接路径"), symbol: "link", value: pathTitle, action: showConnection)
                    divider
                    settingRow(tr("用量同步"), symbol: "clock.arrow.circlepath", value: lastRead)
                }
                .modifier(MeterCard(padding: 0))
                Text(mobileText("点按来源或路径可测速、切换直连与中继优先级。",
                                "Tap source or paths to test latency and switch routes."))
                    .font(.system(size: 11)).foregroundStyle(MeterColors.muted)
            }
            VStack(alignment: .leading, spacing: 7) {
                section(tr("额度"))
                CodexAutoEntry(model: model, entry: .settings)
                    .modifier(MeterCard(padding: 0))
            }
            VStack(alignment: .leading, spacing: 7) {
                section(tr("小组件"))
                setting(tr("小组件预览"), symbol: "square.grid.2x2",
                        value: mobileText("全彩 · 浅色 · 锁屏", "Color · Light · Lock"), action: showWidgets)
                    .modifier(MeterCard(padding: 0))
                    .accessibilityIdentifier("widget-preview")
            }
            settingRow("TokenMeter", symbol: "info.circle",
                       value: (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { "v" + $0 })
                .modifier(MeterCard(padding: 0))
        }
    }

    private var sourceName: String {
        model.snapshot?.sourceName ?? model.sources.first?.name ?? tr("未连接")
    }

    private var sourceStatus: MeterTone? {
        guard let snapshot = model.snapshot else { return model.sources.isEmpty ? nil : .warning }
        return snapshot.offlineSince == nil ? .success : .warning
    }

    private var lastRead: String {
        guard let snapshot = model.snapshot else { return tr("未读取") }
        let now = Date.now
        let stamp = snapshot.receivedAt.formatted(.relative(presentation: .named).locale(MobileStrings.locale))
        let freshness = snapshot.isStale(at: now) ? stamp + tr(" · 缓存") : stamp
        guard let quotaRead = snapshot.report.quotaAccounts.flatMap({ quota in
            [quota.observation].compactMap { $0 } + (quota.windows ?? []).compactMap(\.observation)
        }).max() else { return freshness }
        let quota = quotaRead.formatted(.relative(presentation: .named).locale(MobileStrings.locale))
        return freshness + mobileText(" · 额度 ", " · Quotas ") + quota
    }

    private var pathTitle: String {
        guard let source = model.sources.first(where: { $0.id == model.snapshot?.sourceID }) ?? model.sources.first else {
            return tr("未连接")
        }
        let state = model.paths.state(for: source.id)
        let paths = model.paths.plan(for: source).paths
        if let path = paths.first(where: { $0.id == state.active }) ?? (paths.count == 1 ? paths.first : nil) {
            let kind = path.kind == .relay ? mobileText("公网中继", "Relay") : mobileText("直连", "Direct")
            let name = path.name ?? state.checks[path.id]?.name ?? kind
            return [name, state.checks[path.id]?.milliseconds.map { "\($0)ms" }].compactMap { $0 }.joined(separator: " · ")
        }
        return paths.isEmpty ? mobileText("无可用路径", "No paths") : mobileText("\(paths.count) 条路径", "\(paths.count) paths")
    }

    private var divider: some View { MeterDivider().padding(.horizontal, 13) }

    private func section(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold))
            .foregroundStyle(MeterColors.secondary).accessibilityAddTraits(.isHeader)
    }

    private func controlLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(MeterColors.token)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(MeterColors.title)
        }
    }

    private func setting(_ title: String, symbol: String, value: String, status: MeterTone? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            settingRow(title, symbol: symbol, value: value, status: status, link: true)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func settingRow(_ title: String, symbol: String, value: String? = nil, status: MeterTone? = nil, link: Bool = false) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                .foregroundStyle(MeterColors.token).frame(width: 28, height: 28)
                .background(MeterColors.selection, in: .rect(cornerRadius: 8))
                .accessibilityHidden(true)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(MeterColors.title)
                .layoutPriority(1)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if let status {
                    Circle().fill(status.ink).frame(width: 6, height: 6)
                        .accessibilityLabel(status == .success ? mobileText("在线", "Online") : mobileText("离线", "Offline"))
                }
                if let value {
                    Text(value).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(status == nil ? MeterColors.muted : MeterColors.title)
                        .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
                }
                if link {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MeterColors.muted).accessibilityHidden(true)
                }
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 5)
        .frame(minHeight: 46)
        .contentShape(.rect)
    }
}
