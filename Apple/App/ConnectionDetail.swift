import SwiftUI

struct ConnectionDetail: View {
    let model: MobileModel
    let layout: MobileLayout
    let addSource: () -> Void

    private struct PathEdit: Identifiable {
        let id = UUID()
        let path: DevicePath?
    }

    private enum Action {
        case removePath(DevicePath), switchSource

        var title: String {
            switch self {
            case .removePath: tr("移除此路径？")
            case .switchSource: tr("切换当前来源？")
            }
        }

        var message: String {
            switch self {
            case .removePath: tr("配对授权和设备账本均可继续使用。")
            case .switchSource: tr("读取成功后，将使用这台设备共享的账本。")
            }
        }

        var action: String {
            switch self {
            case .removePath: tr("移除路径")
            case .switchSource: tr("切换来源")
            }
        }

        var role: ButtonRole? { if case .switchSource = self { nil } else { .destructive } }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sourceID: String
    @State private var editor: PathEdit?
    @State private var editingOrder = false
    @State private var action: Action?
    @State private var confirmingRemoval = false
    @State private var testing: String?
    @State private var testRequest: UUID?
    @State private var testFeedback: TestFeedback?

    init(model: MobileModel, layout: MobileLayout, sourceID: String, addSource: @escaping () -> Void) {
        self.model = model
        self.layout = layout
        self.addSource = addSource
        _sourceID = State(initialValue: sourceID)
    }

    private var source: PairedSource? { model.sources.first { $0.id == sourceID } }

    var body: some View {
        MeterScroll(layout: layout, spacing: 10) {
            if let source {
                if layout.columns {
                    HStack(alignment: .top, spacing: 17) {
                        SourceConnections(model: model, selection: source.id, add: addSource, open: chooseSource)
                            .frame(maxWidth: 320)
                        detail(source).frame(maxWidth: .infinity)
                    }
                } else {
                    detail(source)
                }
            } else {
                MeterHeading(title: tr("连接详情"))
                MeterNotice(tr("连接已移除"), tr("可从「设备」重新添加来源。"))
            }
        }
        .navigationTitle(tr("连接路径"))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let source { removal(source).padding(.horizontal, layout.gutter).padding(.vertical, 6).background(MeterColors.canvas) }
        }
        .toolbar {
            if let source {
                ToolbarItem(placement: .topBarTrailing) {
                    addPathButton(disabled: model.paths.plan(for: source).paths.count >= 8)
                }
            }
        }
        .task(id: sourceID) {
            if let source, model.paths.state(for: source.id).checkedAt == nil { await check(source) }
        }
        .task(id: testRequest) {
            if testRequest != nil, let source { await check(source, announcesResult: true) }
        }
        .task(id: testFeedback) {
            guard let feedback = testFeedback, feedback != .testing else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled, testFeedback == feedback { testFeedback = nil }
        }
        .onDisappear { clearFeedback() }
        .overlay(alignment: .bottom) {
            ZStack {
                if let testFeedback {
                    PathTestFeedback(status: testFeedback)
                        .transition(reduceMotion ? .opacity : .offset(y: 8).combined(with: .opacity))
                }
            }
            .padding(.horizontal, layout.gutter)
            .padding(.bottom, 18)
            .animation(reduceMotion ? .easeOut(duration: 0.14) : .smooth(duration: 0.24), value: testFeedback)
            .allowsHitTesting(false)
        }
        .onChange(of: testFeedback) {
            if let testFeedback { AccessibilityNotification.Announcement(testFeedback.title).post() }
        }
        .sheet(item: $editor) { edit in
            if let source {
                PathEditor(model: model, source: source, path: edit.path)
            }
        }
        .sheet(isPresented: $editingOrder) {
            if let source {
                PathOrderEditor(paths: model.paths.plan(for: source).paths) { paths in
                    model.paths.setOrder(paths, for: source)
                    Task { await check(source) }
                }
            }
        }
        .confirmationDialog(action?.title ?? tr("管理连接"), isPresented: Binding(
            get: { action != nil }, set: { if !$0 { action = nil } }
        ), titleVisibility: .visible, presenting: action) { action in
            Button(action.action, role: action.role) {
                if let source { Task { await run(action, for: source) } }
            }
            Button(tr("取消"), role: .cancel) { }
        } message: { action in
            Text(action.message)
        }
    }

    private func detail(_ source: PairedSource) -> some View {
        let plan = model.paths.plan(for: source)
        let state = model.paths.state(for: source.id)
        return VStack(alignment: .leading, spacing: 11) {
            hero(source: source, plan: plan, state: state)
            connectionIssue(source, state: state)
            HStack {
                Text(mobileText("可用路径", "Available Routes") + " (\(plan.paths.count))")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(MeterColors.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button(mobileText("添加直连", "Add Direct")) { editor = PathEdit(path: nil) }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(MeterColors.token)
                    .disabled(plan.paths.count >= 8).accessibilityIdentifier("path-add")
            }
            VStack(spacing: 0) {
                ForEach(plan.paths) { path in
                    if path.id != plan.paths.first?.id { MeterDivider().padding(.horizontal, 13) }
                    HStack(spacing: 0) {
                        PathRow(path: path, check: state.checks[path.id], active: state.active == path.id)
                        pathMenu(path, in: plan)
                    }
                }
            }
            .modifier(MeterCard(padding: 0))
            if plan.paths.count >= 8 { MeterMeta(tr("已达到 8 条路径。请先移除一条再添加。")) }
            strategy(source, plan: plan)
            if model.snapshot?.sourceID != source.id {
                Button { action = .switchSource } label: {
                    Label(tr("使用这台设备作为来源"), systemImage: "link")
                }
                .modifier(MeterAction(.secondary))
                .disabled(model.isRefreshing || model.isRemoving)
            }
        }
    }

    private func hero(source: PairedSource, plan: PathPlan, state: PathState) -> some View {
        let path = plan.paths.first { $0.id == state.active }
        let offline = path == nil && state.checkedAt != nil
        let stateTitle = offline ? tr("暂时离线") : path == nil ? tr("等待验证") : tr("已连接")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                let tone: MeterTone = path == nil ? .neutral : .success
                Image(systemName: "laptopcomputer").font(.system(size: 17, weight: .semibold)).foregroundStyle(tone.ink)
                    .frame(width: 40, height: 40).modifier(MeterInset(radius: 10, fill: tone.fill))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(source.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    let checked = state.checkedAt?.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(MobileStrings.locale))
                    Text([mobileText("已配对来源", "Paired Source"), checked].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10)).foregroundStyle(MeterColors.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                let latency = path.flatMap { state.checks[$0.id]?.latency }
                MeterBadge(title: latency ?? stateTitle, tone: offline ? .warning : path == nil ? .neutral : .success, dot: true)
            }
            let actions = layout.stackMetrics ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            let isTesting = testing == source.id
            let isRefreshingSource = model.isRefreshing && (model.pendingSourceID ?? model.snapshot?.sourceID) == source.id
            actions {
                Button { testRequest = UUID() } label: {
                    PathHeroActionLabel(title: tr("立即测速"), symbol: "waveform.path", solid: false, loading: isTesting)
                }
                .buttonStyle(MeterCardPressStyle())
                .disabled(isTesting)
                .accessibilityLabel(isTesting ? tr("正在测试路径") : tr("立即测速"))
                .accessibilityIdentifier("path-test-all")
                Button {
                    Task { await model.refresh(preferred: source.id) }
                } label: {
                    PathHeroActionLabel(title: tr("刷新用量"), symbol: "arrow.clockwise", solid: true, loading: isRefreshingSource)
                }
                .buttonStyle(MeterCardPressStyle())
                .disabled(model.isRefreshing || model.snapshot?.sourceID != source.id)
                .accessibilityLabel(isRefreshingSource ? tr("正在刷新") : tr("刷新用量"))
            }
        }
        .modifier(MeterCard(padding: 14))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("path-status")
    }

    @ViewBuilder
    private func connectionIssue(_ source: PairedSource, state: PathState) -> some View {
        if state.checkedAt != nil && state.active == nil {
            let last = model.lastReads[source.id].map { tr("上次成功读取 · \(String(describing: MeterDate.absolute($0)))。") } ?? ""
            MeterNotice(title: tr("所有路径均不可达"), message: last + tr("设备恢复连接后可继续读取。"), tone: .warning,
                        icon: "exclamationmark.circle") {
                Button(tr("重试"), systemImage: "arrow.clockwise") { testRequest = UUID() }
                    .modifier(MeterAction(.secondary))
                    .disabled(testing == source.id)
            }
        }
        if let issue = model.issue, model.snapshot?.sourceID != source.id {
            MeterNotice(tr("切换来源未完成"), issue, tone: .warning, icon: "exclamationmark.circle")
        }
    }

    private func strategy(_ source: PairedSource, plan: PathPlan) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(mobileText("选路策略", "Route Strategy")).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MeterColors.secondary).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 6) {
                let mode = Binding(get: { plan.mode }, set: { next in
                    model.paths.setStrategy(next, for: source)
                    Task { await check(source) }
                })
                MeterChoice(title: tr("连接策略"), choices: PathStrategy.allCases, selection: mode,
                            label: { $0 == .auto ? mobileText("自动择优", "Automatic") : mobileText("按优先级顺序", "Priority Order") })
                MeterMeta(plan.mode.summary)
                if plan.mode == .ordered && plan.paths.count > 1 {
                    Button(tr("编辑顺序"), systemImage: "list.number") { editingOrder = true }
                        .modifier(MeterAction(.link))
                        .accessibilityIdentifier("path-edit-order")
                }
            }
            .modifier(MeterCard())
        }
    }

    private func removal(_ source: PairedSource) -> some View {
        Button(role: .destructive) { confirmingRemoval = true } label: {
            Label(mobileText("移除此数据源", "Remove This Source"), systemImage: "trash")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(MeterColors.danger)
                .frame(maxWidth: .infinity, minHeight: 44)
                .modifier(MeterInset(radius: 12, fill: MeterColors.dangerFill))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MeterColors.danger.opacity(0.35)))
        }
        .buttonStyle(.plain)
        .disabled(model.isRemoving)
        .confirmationDialog(tr("移除设备？"), isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button(tr("移除设备"), role: .destructive) {
                Task {
                    await model.remove(source)
                    if !model.sources.contains(where: { $0.id == source.id }) { dismiss() }
                }
            }
            Button(tr("取消"), role: .cancel) {}
        } message: {
            Text(tr("将移除本机到该设备的授权连接和缓存。"))
        }
    }

    @ViewBuilder
    private func pathMenu(_ path: DevicePath, in plan: PathPlan) -> some View {
        if path.kind != .relay || plan.paths.count > 1 {
            Menu {
                if path.kind != .relay {
                    Button(tr("编辑路径"), systemImage: "pencil") { editor = PathEdit(path: path) }
                }
                if plan.paths.count > 1 {
                    Button(tr("移除路径"), systemImage: "trash", role: .destructive) { action = .removePath(path) }
                }
            } label: {
                MeterRoundActionIcon(symbol: "ellipsis")
            }
            .padding(.trailing, 8)
            .accessibilityLabel(path.title + tr("操作"))
            .accessibilityIdentifier("path-menu-" + path.id)
        }
    }

    @ViewBuilder
    private func addPathButton(disabled: Bool) -> some View {
        if #available(iOS 26.0, *) {
            Button { editor = PathEdit(path: nil) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .medium))
            }
            .tint(MeterColors.title)
            .accessibilityLabel(tr("添加路径"))
            .disabled(disabled)
        } else {
            Button { editor = PathEdit(path: nil) } label: {
                MeterRoundActionIcon(symbol: "plus")
            }
            .buttonStyle(MeterGlassButtonStyle())
            .accessibilityLabel(tr("添加路径"))
            .disabled(disabled)
        }
    }

    private func chooseSource(_ id: String) {
        guard id != sourceID else { return }
        clearFeedback()
        action = nil
        confirmingRemoval = false
        sourceID = id
    }

    private func clearFeedback() {
        testRequest = nil
        testFeedback = nil
    }

    private func check(_ source: PairedSource, announcesResult: Bool = false) async {
        guard testing != source.id else { return }
        testing = source.id
        let clock = ContinuousClock()
        let startedAt = clock.now
        if announcesResult { testFeedback = .testing }
        defer { if testing == source.id { testing = nil } }
        let result: TestFeedback
        do {
            try await model.paths.test(source, client: model.client)
            result = model.paths.state(for: source.id).active == nil ? .offline : .success
        } catch is CancellationError {
            return
        } catch {
            result = .failed
        }
        guard announcesResult else { return }
        try? await clock.sleep(until: startedAt.advanced(by: .milliseconds(360)))
        guard !Task.isCancelled, source.id == sourceID else { return }
        testFeedback = result
    }

    private func run(_ action: Action, for source: PairedSource) async {
        switch action {
        case .removePath(let path):
            model.paths.remove(path, from: source)
            await check(source)
        case .switchSource:
            await model.refresh(preferred: source.id)
        }
    }
}

private struct PathHeroActionLabel: View {
    let title: String
    let symbol: String
    let solid: Bool
    let loading: Bool

    @Environment(\.isEnabled) private var enabled

    private var disabledAppearance: Bool { !enabled && !loading }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        let ink = disabledAppearance ? MeterColors.muted : (solid ? MeterColors.onPrimary : MeterColors.title)
        let fill = disabledAppearance ? MeterColors.raised : (solid ? MeterColors.primary : MeterColors.raised)
        let border: Color? = disabledAppearance ? MeterColors.line : (solid ? nil : MeterColors.edge)
        HStack(spacing: 6) {
            ZStack {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .opacity(loading ? 0 : 1)
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ink)
                }
            }
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 12, weight: solid ? .bold : .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(fill, in: shape)
        .overlay {
            if let border {
                shape.strokeBorder(border).allowsHitTesting(false)
            }
        }
        .contentShape(shape)
    }
}

private enum TestFeedback: Equatable {
    case testing, success, offline, failed

    var title: String {
        switch self {
        case .testing: tr("正在测试路径")
        case .success: tr("路径测试完成")
        case .offline: tr("所有路径均不可达")
        case .failed: tr("暂时无法测试路径")
        }
    }

    var tone: MeterTone {
        switch self {
        case .testing: .accent
        case .success: .success
        case .offline, .failed: .warning
        }
    }
}

private struct PathTestFeedback: View {
    let status: TestFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        MeterFeedback(title: status.title, tone: status.tone, shape: Capsule()) { icon }
            .accessibilityIdentifier("path-test-feedback")
    }

    @ViewBuilder
    private var icon: some View {
        if status == .testing {
            if reduceMotion {
                Image(systemName: "ellipsis").font(.caption.weight(.semibold))
            } else {
                ProgressView().controlSize(.mini).tint(status.tone.ink)
            }
        } else if status == .success {
            PathSuccessMark()
                .transition(.opacity)
        } else {
            Image(systemName: "exclamationmark").font(.caption.weight(.semibold))
                .transition(.opacity)
        }
    }
}

private struct PathSuccessMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var traced = false

    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 1.5, y: 7))
            path.addLine(to: CGPoint(x: 5, y: 10.5))
            path.addLine(to: CGPoint(x: 11.5, y: 3.5))
        }
        .trim(from: 0, to: reduceMotion || traced ? 1 : 0)
        .stroke(style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        .frame(width: 13, height: 13)
        .onAppear { withAnimation(.easeOut(duration: 0.23)) { traced = true } }
    }
}

private struct PathRow: View {
    let path: DevicePath
    var check: PathCheck? = nil
    var active = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(path.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(MeterColors.title).lineLimit(2)
                MeterBadge(title: active ? tr("当前使用") : tr("备用"), tone: active ? .accent : .neutral, size: 9, radius: 4)
                Spacer(minLength: 2)
            }
            if path.displayAddress != path.title {
                Text(path.displayAddress).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(MeterColors.muted).lineLimit(2)
            }
            if let check {
                let healthy = check.status == .available
                HStack(spacing: 4) {
                    MeterDot(ink: healthy ? MeterColors.success : MeterColors.warning, size: 5)
                    Text([check.status.label, check.latency].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(healthy ? MeterColors.success : MeterColors.warning)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private extension PresentationDetent {
    static let pathEditor = Self.fraction(2.0 / 3)
}

private struct PathEditor: View {
    private enum Field: Hashable { case name, address }
    let model: MobileModel
    let source: PairedSource
    let path: DevicePath?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @State private var name: String
    @State private var address: String
    @State private var request: DevicePath?
    @State private var verification: PathCheck?
    @State private var failure: PathCheck.Status?
    @State private var duplicate = false
    @State private var detent: PresentationDetent = .pathEditor
    @State private var proposedID = UUID().uuidString.lowercased()

    init(model: MobileModel, source: PairedSource, path: DevicePath?) {
        self.model = model
        self.source = source
        self.path = path
        _name = State(initialValue: path?.name ?? "")
        _address = State(initialValue: path?.address ?? "")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                addressCard
                verificationCard
                pathAction
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 15)
        }
        .foregroundStyle(MeterColors.text)
        .tint(MeterColors.token)
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar {
                Text(path == nil ? tr("添加路径") : tr("编辑路径"))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 5)
                MeterMeta(source.name, icon: "laptopcomputer").lineLimit(1)
            }
        }
        .presentationDetents([.pathEditor, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .modifier(MeterSheetSurface(tint: 0.92))
        .onChange(of: focus) { if focus != nil { detent = .large } }
        .task(id: request) {
            if let request { await verify(request) }
        }
    }

    private var addressCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            MeterMeta(tr("名称（选填）"))
            TextField(tr("例如 家里"), text: $name)
                .focused($focus, equals: .name)
                .submitLabel(.next)
                .onSubmit { focus = .address }
                .frame(minHeight: 32)
                .accessibilityLabel(tr("路径名称"))
                .accessibilityIdentifier("path-name")
            MeterDivider()
            MeterMeta(tr("地址"))
            TextField(tr("IP 或域名:端口"), text: $address)
                .font(.system(.body, design: .monospaced))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focus, equals: .address)
                .onSubmit { start() }
                .accessibilityLabel(tr("IP 或域名（含端口）"))
                .accessibilityIdentifier("path-address")
                .frame(minHeight: 34)
        }
        .disabled(request != nil || verification != nil)
        .modifier(MeterCard(padding: 15))
    }

    @ViewBuilder
    private var verificationCard: some View {
        if let verification {
            VStack(alignment: .leading, spacing: 4) {
                Label(tr("已验证为\(String(describing: source.name))"), systemImage: "checkmark.shield")
                    .foregroundStyle(MeterColors.success)
                if let latency = verification.latency { MeterMeta(tr("连接延迟 · \(String(describing: latency))")) }
                Button(tr("修改信息")) { clear(); focus = .address }.modifier(MeterAction(.link))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MeterCard())
        } else if duplicate || failure != nil {
            MeterNotice(duplicate ? tr("此地址已添加") : failure?.label ?? "", failureText,
                        tone: .warning, icon: "exclamationmark.circle")
        }
    }

    @ViewBuilder
    private var pathAction: some View {
        if let verification {
            Button {
                if model.paths.save(verification, for: source) { dismiss() }
                else { clear(); duplicate = true }
            } label: {
                Label(tr("保存路径"), systemImage: "checkmark")
            }
            .modifier(MeterAction())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityIdentifier("path-save")
        } else if request != nil {
            Button { request = nil } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(tr("取消测试"))
                }
            }
            .modifier(MeterAction())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityHint(tr("正在验证设备身份与连接权限"))
        } else {
            Button(action: start) {
                Label(failure == nil ? tr("测试连接") : tr("重新测试"), systemImage: "waveform.path")
            }
            .modifier(MeterAction())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || request != nil)
            .accessibilityIdentifier("path-verify")
        }
    }

    private var failureText: String {
        if duplicate { return tr("该连接地址已属于这台设备。") }
        switch failure {
        case .invalid: return tr("请填写有效的 IP 或域名和端口。")
        case .mismatch: return tr("该地址的设备身份与\(String(describing: source.name))不一致。请检查地址和端口。")
        case .unauthorized: return tr("请在电脑的 TokenMeter 中检查此设备的连接授权。")
        default: return tr("请检查端口、网络和桌面设备状态后重试。")
        }
    }

    private func clear() {
        verification = nil
        failure = nil
        duplicate = false
    }

    private func start() {
        guard request == nil, verification == nil else { return }
        clear()
        focus = nil
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        request = DevicePath(id: path?.id ?? proposedID, kind: .direct, address: address, name: label.isEmpty ? nil : label)
    }

    private func verify(_ candidate: DevicePath) async {
        defer { if !Task.isCancelled && request == candidate { request = nil } }
        do {
            let checks = try await model.client.checkPaths(source: source.id, paths: [candidate])
            guard !Task.isCancelled, request == candidate, let result = checks.first else { return }
            if result.status != .available { failure = result.status }
            else if model.paths.hasDuplicate(result.path, in: model.paths.plan(for: source).paths) { duplicate = true }
            else { verification = result }
        } catch {
            if !Task.isCancelled && request == candidate { failure = .unreachable }
        }
    }
}

private struct PathOrderEditor: View {
    let save: ([DevicePath]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [DevicePath]
    @State private var detent: PresentationDetent = .pathEditor

    init(paths: [DevicePath], save: @escaping ([DevicePath]) -> Void) {
        _draft = State(initialValue: paths)
        self.save = save
    }

    var body: some View {
        List {
            Section {
                ForEach(Array(draft.enumerated()), id: \.element.id) { index, path in
                    orderRow(path, position: index + 1)
                        .listRowInsets(EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12))
                        .listRowBackground(MeterColors.hero)
                        .listRowSeparatorTint(MeterColors.line)
                }
                .onMove { from, to in draft.move(fromOffsets: from, toOffset: to) }
            } footer: {
                Text(tr("优先连接排在最上方的可达路径。"))
                    .foregroundStyle(MeterColors.muted)
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, .constant(.active))
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar {
                Text(tr("编辑路径顺序")).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { save(draft); dismiss() } label: {
                    Text(tr("完成")).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.token)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .presentationDetents([.pathEditor, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .modifier(MeterSheetSurface(tint: 0.92))
    }

    private func orderRow(_ path: DevicePath, position: Int) -> some View {
        HStack(spacing: 10) {
            Text(position.formatted(.number.locale(MobileStrings.locale)))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(position == 1 ? MeterColors.token : MeterColors.muted)
                .frame(width: 28, height: 28)
                .background(MeterColors.selection, in: .rect(cornerRadius: 8))
                .accessibilityLabel(tr("优先级 \(String(describing: position))"))
            VStack(alignment: .leading, spacing: 3) {
                Text(path.title).font(.subheadline.weight(.semibold))
                    .foregroundStyle(MeterColors.title).lineLimit(1)
                if path.displayAddress != path.title {
                    Text(path.displayAddress).font(.caption2.monospaced())
                        .foregroundStyle(MeterColors.muted).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("path-order-" + path.id)
    }
}
