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
            case .removePath: "移除此路径？"
            case .switchSource: "切换当前来源？"
            }
        }

        var message: String {
            switch self {
            case .removePath: "配对授权和设备账本均可继续使用。"
            case .switchSource: "读取成功后，将使用这台设备共享的账本。"
            }
        }

        var action: String {
            switch self {
            case .removePath: "移除路径"
            case .switchSource: "切换来源"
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
        MeterScroll(layout: layout) {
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
                MeterHeading(title: "连接详情")
                MeterNotice("连接已移除", "可从「设备」重新添加来源。")
            }
        }
        .navigationTitle("连接详情")
        .toolbar {
            if let source {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("测试全部路径", systemImage: "arrow.clockwise") { testRequest = UUID() }
                        .disabled(testing == source.id)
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
        .confirmationDialog(action?.title ?? "管理连接", isPresented: Binding(
            get: { action != nil }, set: { if !$0 { action = nil } }
        ), titleVisibility: .visible, presenting: action) { action in
            Button(action.action, role: action.role) {
                if let source { Task { await run(action, for: source) } }
            }
            Button("取消", role: .cancel) { }
        } message: { action in
            Text(action.message)
        }
    }

    private func detail(_ source: PairedSource) -> some View {
        let plan = model.paths.plan(for: source)
        let state = model.paths.state(for: source.id)
        return VStack(alignment: .leading, spacing: 11) {
            MeterHeading(title: source.name, subtitle: "连接详情 · 只读授权")
            hero(plan: plan, state: state)
            connectionIssue(source, state: state)
            MeterSection("连接路径")
            VStack(spacing: 0) {
                ForEach(plan.paths) { path in
                    HStack(spacing: 0) {
                        PathRow(path: path, check: state.checks[path.id], active: state.active == path.id)
                        pathMenu(path, in: plan)
                    }
                    MeterDivider().padding(.horizontal, 12)
                }
                Button { editor = PathEdit(path: nil) } label: {
                    setting("添加路径", symbol: "plus", opensPage: true)
                }
                .buttonStyle(.plain)
                .disabled(plan.paths.count >= 8)
                .accessibilityIdentifier("path-add")
            }
            .modifier(MeterCard(padding: 0))
            if plan.paths.count >= 8 { MeterMeta("已达到 8 条路径。请先移除一条再添加。") }
            strategy(source, plan: plan, state: state)
            connectionActions(source)
        }
    }

    private func hero(plan: PathPlan, state: PathState) -> some View {
        let path = plan.paths.first { $0.id == state.active }
        let offline = path == nil && state.checkedAt != nil
        return VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    MeterBadge(title: offline ? "暂时离线" : path == nil ? "等待验证" : "已连接",
                               tone: offline ? .warning : .success, icon: offline ? "exclamationmark.circle" : "checkmark.shield")
                    Spacer(minLength: 8)
                    MeterBadge(title: plan.mode.title, tone: .accent)
                }
                VStack(alignment: .leading, spacing: 5) {
                    MeterBadge(title: offline ? "暂时离线" : path == nil ? "等待验证" : "已连接",
                               tone: offline ? .warning : .success)
                    MeterBadge(title: plan.mode.title, tone: .accent)
                }
            }
            MeterDivider()
            HStack(alignment: .firstTextBaseline) {
                MeterValue(label: path == nil ? "数据状态" : "当前路径",
                           value: path?.title ?? (offline ? "保留上次读数" : "尚未验证"),
                           color: MeterColors.title, font: .headline)
                if let id = path?.id, let latency = state.checks[id]?.latency {
                    Text(latency).font(.system(.title3, design: .monospaced, weight: .medium))
                        .foregroundStyle(MeterColors.token)
                }
            }
            MeterMeta(plan.mode.summary)
        }
        .modifier(MeterCard(hero: true))
        .accessibilityIdentifier("path-status")
    }

    @ViewBuilder
    private func connectionIssue(_ source: PairedSource, state: PathState) -> some View {
        if state.checkedAt != nil && state.active == nil {
            let last = model.lastReads[source.id].map { "上次成功读取 · \(MeterDate.absolute($0))。" } ?? ""
            MeterNotice(title: "所有路径均不可达", message: last + "设备恢复连接后可继续读取。", tone: .warning,
                        icon: "exclamationmark.circle") {
                Button("重试", systemImage: "arrow.clockwise") { testRequest = UUID() }
                    .modifier(MeterAction(.secondary))
                    .disabled(testing == source.id)
            }
        }
        if let issue = model.issue, model.snapshot?.sourceID != source.id {
            MeterNotice("切换来源未完成", issue, tone: .warning, icon: "exclamationmark.circle")
        }
    }

    private func strategy(_ source: PairedSource, plan: PathPlan, state: PathState) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(spacing: 0) {
                LabeledContent {
                    Picker("连接策略", selection: Binding(get: { plan.mode }, set: { mode in
                        model.paths.setStrategy(mode, for: source)
                        Task { await check(source) }
                    })) {
                        ForEach(PathStrategy.allCases, id: \.self) { mode in Text(mode.title).tag(mode) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                } label: {
                    Label("连接策略", systemImage: "arrow.triangle.branch")
                        .font(.subheadline.weight(.medium))
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 10)
                if plan.mode == .ordered && plan.paths.count > 1 {
                    MeterDivider().padding(.horizontal, 12)
                    Button { editingOrder = true } label: { setting("编辑顺序", symbol: "arrow.up.arrow.down", opensPage: true) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("path-edit-order")
                }
                MeterDivider().padding(.horizontal, 12)
                Button { testRequest = UUID() } label: { setting("测试全部路径", symbol: "waveform.path") }
                    .buttonStyle(.plain)
                    .disabled(testing == source.id)
                    .accessibilityIdentifier("path-test-all")
            }
            .modifier(MeterCard(padding: 0))
            if let date = state.checkedAt {
                MeterMeta("最近测试 · \(MeterDate.stamp(date, relativeTo: .now, includeDay: true))")
            }
            MeterMeta("延迟为连接检测耗时。测试路径与用量刷新分别执行。")
        }
    }

    private func connectionActions(_ source: PairedSource) -> some View {
        VStack(spacing: 0) {
            if model.snapshot?.sourceID != source.id {
                Button { action = .switchSource } label: { setting("使用这台设备作为来源", symbol: "link") }
                    .buttonStyle(.plain)
                    .disabled(model.isRefreshing || model.isRemoving)
                MeterDivider().padding(.horizontal, 12)
            }
            Button(role: .destructive) { confirmingRemoval = true } label: {
                setting("移除设备", symbol: "trash", ink: MeterColors.danger)
            }
            .buttonStyle(.plain)
            .disabled(model.isRemoving)
            .confirmationDialog("移除设备？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("移除设备", role: .destructive) {
                    Task {
                        await model.remove(source)
                        if !model.sources.contains(where: { $0.id == source.id }) { dismiss() }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将移除本机到该设备的授权连接和缓存。")
            }
        }
        .modifier(MeterCard(padding: 0))
    }

    @ViewBuilder
    private func pathMenu(_ path: DevicePath, in plan: PathPlan) -> some View {
        if path.kind != .relay || plan.paths.count > 1 {
            Menu {
                if path.kind != .relay {
                    Button("编辑路径", systemImage: "pencil") { editor = PathEdit(path: path) }
                }
                if plan.paths.count > 1 {
                    Button("移除路径", systemImage: "trash", role: .destructive) { action = .removePath(path) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel(path.title + "操作")
            .accessibilityIdentifier("path-menu-" + path.id)
        }
    }

    private func setting(_ label: String, symbol: String, opensPage: Bool = false, ink: Color = MeterColors.token) -> some View {
        HStack {
            Label(label, systemImage: symbol).foregroundStyle(ink)
            Spacer(minLength: 5)
            if opensPage {
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(MeterColors.muted).accessibilityHidden(true)
            }
        }
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .contentShape(.rect)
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

private enum TestFeedback: Equatable {
    case testing, success, offline, failed

    var title: String {
        switch self {
        case .testing: "正在测试路径"
        case .success: "路径测试完成"
        case .offline: "所有路径均不可达"
        case .failed: "暂时无法测试路径"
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
        HStack(spacing: 7) {
            icon
                .frame(width: 24, height: 24)
                .background(status.tone.fill, in: .circle)
                .foregroundStyle(status.tone.ink)
                .accessibilityHidden(true)
            Text(status.title)
                .font(.caption.weight(.medium))
                .foregroundStyle(MeterColors.title)
                .contentTransition(.opacity)
        }
        .padding(.leading, 5).padding(.trailing, 10).padding(.vertical, 4)
        .background(MeterColors.raised, in: .capsule)
        .overlay { Capsule().strokeBorder(status.tone.ink.opacity(0.25), lineWidth: 1) }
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
        HStack(spacing: 8) {
            MeterIcon(symbol: path.symbol, tone: active ? .accent : .neutral)
            VStack(alignment: .leading, spacing: 3) {
                Text(path.title).font(.subheadline.weight(.semibold)).foregroundStyle(MeterColors.title)
                    .lineLimit(2)
                if path.displayAddress != path.title {
                    Text(path.displayAddress).font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(MeterColors.muted).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if let check {
                VStack(alignment: .trailing, spacing: 3) {
                    if let latency = check.latency {
                        Text(latency).font(.system(.caption, design: .monospaced, weight: .semibold))
                    }
                    MeterMeta(active ? "当前使用" : check.status.label)
                }
                .foregroundStyle(active ? MeterColors.token : MeterColors.muted)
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
                Text(path == nil ? "添加路径" : "编辑路径")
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
            MeterMeta("名称（选填）")
            TextField("例如 家里", text: $name)
                .focused($focus, equals: .name)
                .submitLabel(.next)
                .onSubmit { focus = .address }
                .frame(minHeight: 32)
                .accessibilityLabel("路径名称")
                .accessibilityIdentifier("path-name")
            MeterDivider()
            MeterMeta("地址")
            TextField("IP 或域名:端口", text: $address)
                .font(.system(.body, design: .monospaced))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focus, equals: .address)
                .onSubmit { start() }
                .accessibilityLabel("IP 或域名（含端口）")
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
                Label("已验证为\(source.name)", systemImage: "checkmark.shield")
                    .foregroundStyle(MeterColors.success)
                if let latency = verification.latency { MeterMeta("连接延迟 · \(latency)") }
                Button("修改信息") { clear(); focus = .address }.modifier(MeterAction(.link))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MeterCard())
        } else if duplicate || failure != nil {
            MeterNotice(duplicate ? "此地址已添加" : failure?.label ?? "", failureText,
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
                Label("保存路径", systemImage: "checkmark")
            }
            .modifier(MeterAction())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityIdentifier("path-save")
        } else if request != nil {
            Button { request = nil } label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("取消测试")
                }
            }
            .modifier(MeterAction())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityHint("正在验证设备身份与读取权限")
        } else {
            Button(action: start) {
                Label(failure == nil ? "测试连接" : "重新测试", systemImage: "waveform.path")
            }
            .modifier(MeterAction())
            .frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || request != nil)
            .accessibilityIdentifier("path-verify")
        }
    }

    private var failureText: String {
        if duplicate { return "该连接地址已属于这台设备。" }
        switch failure {
        case .invalid: return "请填写有效的 IP 或域名和端口。"
        case .mismatch: return "该地址的设备身份与\(source.name)不一致。请检查地址和端口。"
        case .unauthorized: return "请在桌面 TokenMeter 检查这台移动设备的只读授权。"
        default: return "请检查端口、网络和桌面设备状态后重试。"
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
                Text("优先连接排在最上方的可达路径。")
                    .foregroundStyle(MeterColors.muted)
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.editMode, .constant(.active))
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            MeterDrawerBar {
                Text("编辑路径顺序").accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成") { save(draft); dismiss() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MeterColors.token)
                    .frame(minHeight: 44)
            }
        }
        .presentationDetents([.pathEditor, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .modifier(MeterSheetSurface(tint: 0.92))
    }

    private func orderRow(_ path: DevicePath, position: Int) -> some View {
        HStack(spacing: 10) {
            Text(position.formatted())
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(position == 1 ? MeterColors.token : MeterColors.muted)
                .frame(width: 28, height: 28)
                .background(MeterColors.selection, in: .rect(cornerRadius: 8))
                .accessibilityLabel("优先级 \(position)")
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
