import SwiftUI

enum ConversationGrouping: String, CaseIterable {
    case agent, project

    var title: String {
        switch self {
        case .agent: tr("按 Agent")
        case .project: tr("按项目")
        }
    }
}

struct DeviceActivityTotals: View {
    let activity: UsageReport.Activity?
    let agents: Int
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout {
            total(tr("项目数"), count: activity?.projectCount)
            total(tr("Agent 数"), count: activity?.agentCount ?? agents)
            total(tr("对话数"), count: activity?.conversationCount)
        }
    }

    private func total(_ title: String, count: Int?) -> some View {
        MeterValue(label: title, value: count?.formatted(.number.locale(MobileStrings.locale)) ?? tr("暂无统计"),
                   font: .system(.subheadline, design: .monospaced, weight: .semibold))
    }
}

struct ConversationDistribution: View {
    let activity: UsageReport.Activity?
    @State private var grouping: ConversationGrouping = .project

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MeterSection(title: tr("项目与会话")) {
                MeterMenuChoice(title: tr("对话分组"), choices: ConversationGrouping.allCases,
                                selection: $grouping, label: \.title)
                    .accessibilityIdentifier("conversation-grouping")
            }
            VStack(alignment: .leading, spacing: 12) {
                if let activity {
                    let rows = grouping == .agent ? activity.byAgent : activity.byProject
                    if rows.isEmpty { MeterMeta(activity.partial == true ? tr("暂无可用的分组统计") : tr("这个日期范围暂无对话")) }
                    ForEach(rows) { row in
                        HStack(alignment: .firstTextBaseline) {
                            if grouping == .agent { AgentBrandMark(providerId: row.name) }
                            Text(grouping == .agent ? ProviderNames.label(row.name) : row.name)
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength: 8)
                            Text(tr("\(String(describing: row.conversations.formatted(.number.locale(MobileStrings.locale)))) 个会话")).font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(MeterColors.token)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if activity.partial == true {
                        MeterMeta(tr("有些对话未记录分组。"), icon: "info.circle")
                    }
                } else {
                    MeterMeta(tr("来源暂无这个日期范围的对话统计。"))
                }
            }
            .modifier(MeterCard())
        }
    }
}
