import SwiftUI

struct PairingPage: View {
    let client: DeviceClient
    let initialInvitation: String
    let widePad: Bool
    let onPaired: (String) -> Void
    let finish: () -> Void

    private struct Submission: Hashable {
        let id = UUID()
        let code: String
    }

    @Environment(\.dynamicTypeSize) private var type
    @FocusState private var fieldFocused: Bool
    @State private var name: String?
    @State private var invitation = ""
    @State private var submission: Submission?
    @State private var event: PairEvent?
    @State private var error: String?
    @State private var expired = false

    var body: some View {
        GeometryReader { proxy in
            let layout = MobileLayout(width: proxy.size.width, height: proxy.size.height, isPad: UIDevice.current.userInterfaceIdiom == .pad, type: type)
            MeterScroll(layout: layout) {
                if let name {
                    success(name)
                } else if let code = event?.verification {
                    verification(code)
                } else if submission != nil {
                    MeterSkeleton(shape: .summary, label: tr("正在验证配对邀请"))
                    MeterSkeleton(shape: .rows(2))
                } else {
                    let available = min(proxy.size.width, layout.contentWidth) - 2 * layout.gutter
                    let sideBySide = widePad && available >= 880
                    let arrangement = sideBySide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                    arrangement {
                        instructions.frame(maxWidth: .infinity)
                        codeEntry.frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: sideBySide ? .infinity : 580)
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle(tr("添加设备"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if !initialInvitation.isEmpty, invitation.isEmpty { begin(initialInvitation) }
        }
        .task(id: submission) {
            if let submission { await connect(submission) }
        }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 13) {
                MeterIcon(symbol: "desktopcomputer")
                Image(systemName: "ellipsis").foregroundStyle(MeterColors.muted)
                Image(systemName: "link").foregroundStyle(MeterColors.token)
                Image(systemName: "ellipsis").foregroundStyle(MeterColors.muted)
                MeterIcon(symbol: "iphone", tone: .neutral)
            }
            .accessibilityHidden(true)
            MeterDivider()
            Text(tr("在电脑上获取配对码")).font(.headline).foregroundStyle(MeterColors.title)
            Text(tr("在桌面 TokenMeter 的「设备 → 添加设备」中创建邀请。"))
                .font(.subheadline)
            MeterMeta(tr("配对后可查看用量汇总，也可通过这台电脑使用 Codex 重置卡。"), icon: "checkmark.shield")
        }
        .modifier(MeterCard(hero: true, padding: 17))
    }

    private var codeEntry: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                MeterSection(tr("输入配对码"))
                MeterMeta(tr("输入或粘贴电脑显示的 12 位配对码。"))
                HStack(spacing: 6) {
                    TextField(tr("配对码"), text: $invitation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .submitLabel(.go)
                        .focused($fieldFocused)
                        .onSubmit { begin(invitation) }
                        .font(.system(.body, design: .monospaced))
                        .accessibilityIdentifier("pair-input")
                    PasteButton(payloadType: String.self) { values in
                        if let value = values.first { invitation = value }
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel(tr("粘贴配对码"))
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 44)
                .background(MeterColors.raised, in: .rect(cornerRadius: 11))
            }
            .modifier(MeterCard())
            failure
            Button(tr("继续")) { begin(invitation) }
                .modifier(MeterAction())
                .disabled(invitation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("pair-continue")
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .defaultFocus($fieldFocused, true)
    }

    @ViewBuilder
    private var failure: some View {
        if let error {
            MeterNotice(title: expired ? tr("邀请已过期") : tr("暂时无法连接"),
                        message: error, tone: .danger, icon: "exclamationmark.circle") { EmptyView() }
            .accessibilityIdentifier("pair-error")
        }
    }

    private func verification(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            MeterIcon(symbol: "checkmark.shield")
            MeterSection(tr("在电脑上核对"))
            Text(tr("确认电脑和这台设备的校验码一致。然后在「\(String(describing: event?.name ?? tr("来源设备")))」点确认配对。"))
                .font(.subheadline)
            Text(code).font(.system(.largeTitle, design: .monospaced, weight: .semibold))
                .foregroundStyle(MeterColors.token)
                .accessibilityLabel(tr("校验码 \(String(describing: code))"))
                .accessibilityIdentifier("pair-verification")
            ProgressView(tr("等待电脑确认")).font(.footnote)
        }
        .modifier(MeterCard(hero: true))
    }

    private func success(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            MeterIcon(symbol: "checkmark", tone: .success)
            MeterSection(tr("设备已连接"))
            MeterMeta(tr("已获准读取「\(String(describing: name))」共享的用量与额度。"))
            Button(action: finish) {
                Text(tr("返回总览")).frame(maxWidth: .infinity)
            }
            .modifier(MeterAction())
            .accessibilityIdentifier("pair-success")
        }
        .modifier(MeterCard(hero: true))
    }

    private func begin(_ input: String) {
        guard submission == nil else { return }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        let url = URL(string: value)
        let isInvitationLink = url?.scheme == "tokenmeter" && url?.host == "pair"
        let code = value.filter { !$0.isWhitespace && $0 != "-" }
        invitation = value
        expired = false
        guard isInvitationLink || (code.count == 12 && code.utf8.allSatisfy { $0 < 128 }) else {
            error = tr("请检查电脑显示的 12 位配对码。")
            return
        }
        fieldFocused = false
        error = nil
        event = nil
        submission = Submission(code: value)
    }

    private func connect(_ request: Submission) async {
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        do {
            for try await update in client.pair(request.code, name: device) {
                guard !Task.isCancelled, submission == request else { return }
                switch update.state {
                case "confirm":
                    event = update
                case "paired":
                    if let id = update.id {
                        name = update.name ?? event?.name ?? tr("来源设备")
                        event = nil
                        submission = nil
                        onPaired(id)
                        return
                    }
                case "rejected", "error", "expired", "cancelled":
                    expired = update.state == "expired"
                    error = update.message ?? tr("请在电脑上重新创建邀请。")
                default:
                    break
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        guard !Task.isCancelled, submission == request else { return }
        event = nil
        submission = nil
        if error == nil { error = tr("配对未完成，请检查邀请后重试。") }
    }
}
