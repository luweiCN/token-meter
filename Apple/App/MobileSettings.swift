import SwiftUI

enum MobileAppearance: String, CaseIterable, Identifiable {
    case dark, light, system

    var id: Self { self }

    var title: String {
        switch self {
        case .dark: "深色"
        case .light: "浅色"
        case .system: "跟随系统"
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
    let showWidgets: () -> Void
    let showTabs: () -> Void

    var body: some View {
        MeterScroll(layout: layout) {
            VStack(alignment: .leading, spacing: 7) {
                MeterSection("外观")
                LabeledContent {
                    Picker("主题", selection: $appearance) {
                        ForEach(MobileAppearance.allCases) { item in Text(item.title).tag(item) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                } label: {
                    Label("主题", systemImage: "sun.max").font(.subheadline.weight(.medium))
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
                .modifier(MeterCard(padding: 9))
                .accessibilityIdentifier("appearance-picker")
            }
            VStack(alignment: .leading, spacing: 7) {
                MeterSection("数据连接")
                VStack(spacing: 0) {
                    settingRow("当前来源", symbol: "laptopcomputer", value: model.snapshot?.sourceName ?? "未连接")
                    divider
                    settingRow("用量同步", symbol: "clock", value: lastRead)
                    if let quotaRead {
                        divider
                        settingRow("额度更新", symbol: "gauge.with.dots.needle.33percent", value: quotaRead)
                    }
                }
                .modifier(MeterCard(padding: 0))
            }
            if !layout.isPad {
                VStack(alignment: .leading, spacing: 7) {
                    MeterSection("导航")
                    setting("底部导航", symbol: "rectangle.bottomthird.inset.filled", action: showTabs)
                        .modifier(MeterCard(padding: 0))
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                MeterSection("小组件")
                setting("小组件预览", symbol: "square.grid.2x2", action: showWidgets)
                    .modifier(MeterCard(padding: 0))
                    .accessibilityIdentifier("widget-preview")
            }
        }
    }

    private var lastRead: String {
        guard let snapshot = model.snapshot else { return "未读取" }
        let stamp = MeterDate.stamp(snapshot.receivedAt, relativeTo: .now, includeDay: true)
        return snapshot.isStale(at: .now) ? stamp + " · 缓存" : stamp
    }

    private var quotaRead: String? {
        model.snapshot?.report.quotaAccounts.compactMap(\.observation).max().map {
            MeterDate.stamp($0, relativeTo: .now, includeDay: true)
        }
    }

    private var divider: some View { MeterDivider().padding(.horizontal, 13) }

    private func setting(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            settingRow(title, symbol: symbol, link: true)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private func settingRow(_ title: String, symbol: String, value: String? = nil, link: Bool = false) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: symbol).foregroundStyle(MeterColors.token).frame(width: 21)
                .accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(MeterColors.title)
            Spacer(minLength: 6)
            if let value { MeterMeta(value).multilineTextAlignment(.trailing) }
            if link {
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(MeterColors.muted)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 5)
        .frame(minHeight: 46)
        .contentShape(.rect)
    }
}

struct MobileTabSettings: View {
    @Binding var tabs: [MobileTab]

    var body: some View {
        List {
            Section("拖动调整顺序") {
                ForEach(tabs) { entry in
                    Label(entry.title, systemImage: entry.symbol)
                        .accessibilityIdentifier("tab-order-" + entry.rawValue)
                }
                .onMove { offsets, index in tabs.move(fromOffsets: offsets, toOffset: index) }
            }
            Section("可选入口 · 最多 \(MobileTab.maximumVisible) 个") {
                ForEach(MobileTab.allCases.filter { !MobileTab.required.contains($0) }) { entry in
                    Toggle(isOn: binding(for: entry)) { Label(entry.title, systemImage: entry.symbol) }
                        .disabled(tabs.count >= MobileTab.maximumVisible && !tabs.contains(entry))
                        .accessibilityIdentifier("tab-toggle-" + entry.rawValue)
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("底部导航")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                MeterMeta("预览")
                HStack(spacing: 3) {
                    ForEach(tabs) { entry in
                        VStack(spacing: 4) {
                            Image(systemName: entry.symbol).font(.headline)
                            Text(entry.title).font(.caption2.weight(.medium)).lineLimit(1)
                        }
                        .foregroundStyle(entry == .overview ? MeterColors.token : MeterColors.muted)
                        .frame(maxWidth: .infinity, minHeight: 42)
                    }
                }
                .padding(4)
                .background(MeterColors.raised, in: .capsule)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("tab-order-preview")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(.regularMaterial)
        }
    }

    private func binding(for entry: MobileTab) -> Binding<Bool> {
        Binding(get: { tabs.contains(entry) }, set: { visible in
            if visible, !tabs.contains(entry), tabs.count < MobileTab.maximumVisible { tabs.append(entry) }
            if !visible { tabs.removeAll { $0 == entry } }
        })
    }
}
