import SwiftUI

struct QuotaDisplayOrder: Codable {
    static let key = "mobile-quota-order"

    var providers: [String] = []
    var windows: [String: [String]] = [:]
    var accountIDs: [String]?

    init(_ data: Data) {
        if let saved = try? JSONDecoder().decode(Self.self, from: data) { self = saved }
    }

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    func providers(in report: UsageReport) -> [String] {
        ordered(report.quotaAccounts.map(\.provider).sorted(), by: providers)
    }

    func accounts(in report: UsageReport, at date: Date = .now) -> [UsageReport.Quota] {
        let ranked = report.quotaAccounts.map { account -> (account: UsageReport.Quota, accountRank: Int, providerRank: Int, current: Bool, remaining: Double) in
            let reference = account.summaryWindow(at: date)
            return (account, accountIDs?.firstIndex(where: account.matches) ?? .max,
                    providers.firstIndex(of: account.provider) ?? .max,
                    reference.map { !$0.hasReset(at: date) } ?? (account.balance != nil),
                    reference?.remainingPercent ?? .infinity)
        }
        return ranked.sorted { lhs, rhs in
            if lhs.accountRank != rhs.accountRank { return lhs.accountRank < rhs.accountRank }
            if lhs.providerRank != rhs.providerRank { return lhs.providerRank < rhs.providerRank }
            if lhs.current != rhs.current { return lhs.current }
            if lhs.remaining != rhs.remaining { return lhs.remaining < rhs.remaining }
            return lhs.account.id < rhs.account.id
        }.map(\.account)
    }

    func windows(for provider: String, in report: UsageReport) -> [String] {
        let values = report.quotaAccounts.filter { $0.provider == provider }.flatMap { $0.windows ?? [] }
        return ordered(values.map(\.id), by: windows[provider] ?? [])
    }

    private func ordered(_ values: [String], by saved: [String]) -> [String] {
        let available = Set(values)
        var used = Set<String>()
        return (saved + values).filter { available.contains($0) && used.insert($0).inserted }
    }
}

struct QuotaOrderSheet: View {
    let model: MobileModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(QuotaDisplayOrder.key) private var preferences = Data()

    var body: some View {
        List {
            if let report = model.snapshot?.report {
                let order = QuotaDisplayOrder(preferences)
                let providers = order.providers(in: report)
                let accounts = order.accounts(in: report)
                let groups = Dictionary(grouping: accounts, by: \.provider)
                Section(tr("账户")) {
                    ForEach(accounts) { account in
                        accountRow(account, peers: groups[account.provider] ?? [])
                            .listRowBackground(MeterColors.hero)
                            .accessibilityIdentifier("quota-order-account-" + account.id)
                    }
                    .onMove { offsets, index in
                        var updated = order
                        var sorted = accounts.map(\.id)
                        sorted.move(fromOffsets: offsets, toOffset: index)
                        let absent = (order.accountIDs ?? []).filter { id in !accounts.contains { $0.matches(id) } }
                        updated.accountIDs = sorted + absent
                        preferences = updated.data
                    }
                }
                ForEach(providers, id: \.self) { provider in
                    let windows = order.windows(for: provider, in: report)
                    if windows.count > 1 {
                        Section(ProviderNames.label(provider)) {
                            ForEach(windows, id: \.self) { id in
                                Text(label(for: id, accounts: groups[provider] ?? []))
                                    .listRowBackground(MeterColors.hero)
                            }
                            .onMove { offsets, index in
                                var updated = order
                                var sorted = windows
                                sorted.move(fromOffsets: offsets, toOffset: index)
                                updated.windows[provider] = sorted + (order.windows[provider] ?? []).filter { !sorted.contains($0) }
                                preferences = updated.data
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(.active))
        .foregroundStyle(MeterColors.title)
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar {
                Text(tr("额度顺序")).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: {
                    Text(tr("完成")).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.token)
                        .frame(minHeight: 40)
                        .contentShape(Rectangle().inset(by: -2))
                }
                .buttonStyle(.plain)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .modifier(MeterSheetSurface())
    }

    private func accountRow(_ quota: UsageReport.Quota, peers: [UsageReport.Quota]) -> some View {
        HStack(spacing: 8) {
            AgentBrandMark(providerId: quota.provider, size: 19)
            QuotaProviderName(provider: quota.provider).font(.subheadline.weight(.semibold))
            if let label = UsageReport.quotaOrdinal(quota, among: peers) {
                Text(label).font(.caption2).foregroundStyle(MeterColors.muted)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 4)
            if let window = quota.summaryWindow(at: .now) {
                Text(quota.displayName(for: window)).font(.caption.monospacedDigit()).foregroundStyle(MeterColors.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Text(quotaAmount(window)).font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(quotaTone(window, at: .now).ink)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    private func label(for id: String, accounts: [UsageReport.Quota]) -> String {
        for account in accounts {
            if let window = account.windows?.first(where: { $0.id == id }) { return account.displayName(for: window) }
        }
        return id
    }
}
