import SwiftUI

struct WidgetPreview: View {
    private enum Appearance: String, CaseIterable {
        case color, tinted, lock

        var title: String {
            switch self {
            case .color: tr("全彩")
            case .tinted: tr("系统着色")
            case .lock: tr("锁屏")
            }
        }
    }

    private enum Size: String {
        case small, medium, large, circular, rectangular

        var title: String {
            switch self {
            case .small: tr("小号")
            case .medium: tr("中号")
            case .large: tr("大号")
            case .circular: tr("圆形")
            case .rectangular: tr("矩形")
            }
        }

        var bounds: CGSize {
            switch self {
            case .small: CGSize(width: 158, height: 158)
            case .medium: CGSize(width: 338, height: 158)
            case .large: CGSize(width: 338, height: 354)
            case .circular: CGSize(width: 62, height: 62)
            case .rectangular: CGSize(width: 160, height: 62)
            }
        }

        var padding: CGFloat {
            switch self {
            case .circular: 4
            case .rectangular: 8
            default: 16
            }
        }
    }

    let model: MobileModel
    let layout: MobileLayout
    let open: (URL) -> Void

    @State private var appearance: Appearance = .color
    @State private var device: String?
    @State private var account: String?

    private static let example = UsageSnapshot.widgetExample(at: .now)
    private var showsExample: Bool { model.snapshot == nil && model.sources.isEmpty }

    var body: some View {
        MeterScroll(layout: layout, spacing: 10) {
            MeterChoice(title: tr("预览外观"), choices: Appearance.allCases, selection: $appearance, label: \.title, styled: true)
            if showsExample { MeterBadge(title: tr("示例数据")) }
            switch appearance {
            case .color, .tinted:
                let pair = layout.stackMetrics ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                pair {
                    preview(.usage, size: .small, target: tr("今日摘要"), item: device, caption: false)
                    preview(.reset, size: .small, target: tr("额度窗口"), caption: false)
                }.frame(maxWidth: .infinity)
                preview(.quota, size: .medium, target: tr("额度"), item: account, caption: false).frame(maxWidth: .infinity)
                preview(.heatmap, size: .medium, target: tr("用量日历"), caption: false).frame(maxWidth: .infinity)
                lockAccessories
                if let snapshot = model.snapshot { options(snapshot) }
                DisclosureGroup(mobileText("更多小组件尺寸", "More Widget Sizes")) {
                    VStack(spacing: 9) {
                        preview(.quota, size: .small, target: tr("额度窗口"), item: account)
                        preview(.usage, size: .medium, target: tr("今日摘要"), item: device)
                        preview(.topDays, size: .medium, target: tr("近七日趋势"))
                        preview(.todayCost, size: .medium, target: tr("今日摘要"))
                        preview(.models, size: .medium, target: tr("模型排行"))
                        preview(.devices, size: .medium, target: tr("设备用量"))
                        preview(.topDays, size: .large, target: tr("近七日趋势"))
                        preview(.heatmap, size: .large, target: tr("用量日历"))
                    }.padding(.top, 8)
                }.font(.subheadline.weight(.semibold)).tint(MeterColors.secondary)
            case .lock:
                lockAccessories
                if let snapshot = model.snapshot { options(snapshot) }
            }
        }
    }

    private var lockAccessories: some View {
        let snapshot = showsExample ? Self.example : model.widgetSnapshot
        let accounts = snapshot?.report.quotaAccounts ?? []
        let low = accounts.first { $0.provider == "antigravity" }?.id
        let primary = account ?? accounts.filter { $0.provider == "claude-code" }.max {
            ($0.summaryWindow(at: .now)?.remainingPercent ?? 0) < ($1.summaryWindow(at: .now)?.remainingPercent ?? 0)
        }?.id
        return VStack(alignment: .leading, spacing: 6) {
            Text(mobileText("锁屏小组件（圆形 · 矩形）", "Lock Screen Accessories"))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.secondary)
            let arrangement = layout.stackMetrics ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            arrangement {
                HStack(spacing: 8) {
                    preview(.circular, size: .circular, target: tr("额度窗口"), item: primary, caption: false)
                    if let low, primary != low {
                        preview(.circular, size: .circular, target: tr("额度窗口"), item: low, caption: false)
                    }
                }
                preview(.rectangular, size: .rectangular, target: tr("额度窗口"), item: primary, caption: false)
            }
        }.frame(maxWidth: 338, alignment: .leading).frame(maxWidth: .infinity)
    }

    private func options(_ snapshot: UsageSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(tr("设备"), selection: $device) {
                Text(tr("全部设备")).tag(nil as String?)
                ForEach(snapshot.report.devices) { Text($0.name).tag(Optional($0.id)) }
            }
            .pickerStyle(.menu)
            Picker(tr("账户"), selection: $account) {
                let accounts = snapshot.report.quotaAccounts
                Text(tr("全部账户")).tag(nil as String?)
                ForEach(accounts) { quota in
                    let label = snapshot.report.quotaLabel(quota, among: accounts)
                    Text([quota.name, label].compactMap { $0 }.joined(separator: " · ")).tag(Optional(quota.id))
                }
            }
            .pickerStyle(.menu)
        }
        .modifier(MeterCard(padding: 6))
    }

    private func preview(_ kind: MeterWidgetKind, size: Size, target: String, item: String? = nil, caption: Bool = true) -> some View {
        let compact = size == .small
        let snapshot = showsExample ? Self.example : model.widgetSnapshot
        let date = showsExample ? Self.example.receivedAt : Date.now
        return Button {
            if kind.isLockScreen, appearance == .color, account == nil, let current = model.snapshot,
               let item, let quota = current.report.quotaAccount(matching: item),
               let window = quota.summaryWindow(at: date),
               let url = MobileRoute.url(page: "quotas", item: quota.id, window: window.id) {
                open(url)
            } else if let url = kind.url(snapshot: model.snapshot, at: .now, item: item, compact: compact) { open(url) }
        } label: {
            VStack(alignment: kind.isLockScreen ? .center : .leading, spacing: 6) {
                let radius: CGFloat = size == .circular ? 31 : size == .rectangular ? 14 : 22
                let shape = RoundedRectangle(cornerRadius: radius)
                shape.fill(kind.isLockScreen ? MeterColors.raised : MeterColors.surface)
                    .overlay(shape.strokeBorder(kind.isLockScreen ? MeterColors.edge : MeterColors.line))
                    .aspectRatio(size.bounds.width / size.bounds.height, contentMode: .fit)
                    .frame(maxWidth: size.bounds.width)
                    .overlay {
                        MeterWidgetFace(kind: kind, snapshot: snapshot, date: date, item: item, compact: compact,
                                        large: size == .large, monochrome: appearance != .color,
                                        preferPrimaryWindow: kind.isLockScreen && appearance == .color && account == nil)
                        .padding(size.padding)
                    }
                if caption { MeterMeta(kind.isLockScreen ? size.title : "\(kind.title) · \(size.title) → \(model.snapshot == nil ? tr("前往连接") : target)") }
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint(model.snapshot == nil ? tr("前往连接") : target)
        .accessibilityIdentifier("widget-\(kind.rawValue)-\(size.rawValue)")
    }
}
