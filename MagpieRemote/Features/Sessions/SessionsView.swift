import SwiftUI
import UIKit

/// 历史会话页：1:1 对齐官方 Web / 客户端设计。
/// 支持 Agent 品牌标识、Token 开销、花费、检索以及完整 Transcript 对话流查看。
struct SessionsView: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if let client = app.client {
            SessionsPage(client: client)
                .id(ObjectIdentifier(client))
        } else {
            ContentUnavailableView(String(localized: "未连接"), systemImage: "wifi.slash")
        }
    }
}

private struct SessionsPage: View {
    let client: MagpieAPIClient
    @Environment(AppModel.self) private var app
    @Namespace private var zoomNamespace
    @State private var viewModel = SessionsViewModel()
    @State private var refreshID = 0
    @State private var lastRefreshID = 0
    @State private var position = ScrollPosition(idType: String.self)
    @State private var showingManage = SessionsPage.devOpensManage

    /// DEBUG 联调：`MAGPIE_DEV_SESSIONS_MANAGE=1` 启动即打开会话管理。
    private static var devOpensManage: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["MAGPIE_DEV_SESSIONS_MANAGE"] == "1"
        #else
        return false
        #endif
    }

    var body: some View {
        @Bindable var model = viewModel
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let error = viewModel.errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text(error)
                        }
                        .font(.subheadline)
                        .foregroundStyle(MagpieTheme.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .magpieCard()
                    }

                    statsCard
                    SessionAgentFilter(model: viewModel)

                    if !viewModel.query.isEmpty {
                        saidSearchSection
                    }
                    sessionResults
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .padding(.bottom, 28)
                .magpieReadableContent()
            }
            .magpiePageBackground()
            .scrollPosition($position, anchor: .top)
            .scrollDismissesKeyboard(.interactively)
            .searchable(text: $model.searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: String(localized: "搜索会话标题、对话内容或 Agent…"))
            .onChange(of: viewModel.searchRevision) { position.scrollTo(edge: .top) }
            .onChange(of: app.isConnected) { _, online in
                if online {
                    refreshID += 1
                    viewModel.retrySearchAfterReconnect()
                }
            }
            .task(id: viewModel.localRevision) {
                guard viewModel.filtering else { return }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                await viewModel.filterLocally()
            }
            .task(id: viewModel.searchRevision) {
                guard viewModel.isSearchingSaid else { return }
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                await viewModel.searchSaid(client: client)
            }
            .navigationTitle(String(localized: "会话"))
            .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
            .navigationDestination(for: SessionDTO.self) { session in
                SessionDetailView(session: session, client: client)
                    .id(session.listID)
                    .environment(viewModel)
                    .navigationTransition(.zoom(sourceID: session.listID, in: zoomNamespace))
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            refreshID += 1
                        } label: {
                            Label(String(localized: "刷新"), systemImage: "arrow.clockwise")
                        }
                        Button {
                            showingManage = true
                        } label: {
                            Label(String(localized: "会话管理…"), systemImage: "slider.horizontal.3")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.body.weight(.medium))
                    }
                }
            }
            .sheet(isPresented: $showingManage) {
                SessionsManageSheet()
            }
            .overlay {
                if viewModel.isLoading && viewModel.index.sessions.isEmpty {
                    ProgressView(String(localized: "加载会话中…"))
                }
            }
            .task(id: refreshID) {
                if !viewModel.loaded || refreshID != lastRefreshID {
                    lastRefreshID = refreshID
                    await viewModel.load(client: client)
                }
            }
            .refreshable { await viewModel.load(client: client) }
            .onDisappear { viewModel.cancelLoad() }
        }
    }

    @ViewBuilder
    private var sessionResults: some View {
        let sessions = viewModel.index.sessions
        let count = viewModel.result.rows.count
        if count > 0 {
            if !viewModel.saidHits.isEmpty {
                MagpieSectionLabel(title: String(localized: "匹配标题的会话"), detail: String(count))
            }
            let rows = viewModel.visibleRows
            LazyVStack(spacing: 10) {
                ForEach(rows) { row in
                    let session = sessions[row.offset]
                    NavigationLink(value: session) {
                        SessionCard(session: session, currency: app.currency)
                    }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: row.id, in: zoomNamespace)
                }
                if rows.count < count {
                    ProgressView()
                        .id(rows.count)
                        .onAppear { viewModel.showMore() }
                }
            }
            .scrollTargetLayout()
        } else if viewModel.loaded && !viewModel.filtering && viewModel.saidHits.isEmpty && !viewModel.isSearchingSaid {
            if viewModel.query.isEmpty && viewModel.selectedAgent.isEmpty {
                emptyState
            } else {
                Text(String(localized: "没有匹配的本地会话"))
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
    }

    private var statsCard: some View {
        HStack(spacing: 0) {
            sessionStat(String(localized: "会话"), "\(viewModel.result.rows.count)", tint: MagpieTheme.accent)
            divider
            sessionStat(String(localized: "Tokens"), UsageDTO.formatTokens(viewModel.result.tokens), tint: MagpieTheme.purple)
            divider
            sessionStat(String(localized: "费用"), app.currency.formatSummary(viewModel.result.cost), tint: MagpieTheme.green)
            divider
            sessionStat(String(localized: "智能体"), "\(viewModel.index.agents.count)", tint: MagpieTheme.cyan)
        }
        .magpieLiquidCard(padding: 13, cornerRadius: 18)
    }

    private func sessionStat(_ title: String, _ value: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            MagpieGradientNumber(text: value, tint: tint, size: 18)
            Text(title)
                .font(.system(size: 9.5))
                .foregroundStyle(MagpieTheme.textMuted)
        }
        .frame(maxWidth: .infinity)
    }

    private var divider: some View {
        Rectangle()
            .fill(MagpieTheme.borderSubtle)
            .frame(width: 1, height: 24)
    }

    @ViewBuilder
    private var saidSearchSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                MagpieSectionLabel(
                    title: String(localized: "对话内容匹配"),
                    detail: viewModel.saidHits.isEmpty ? nil : "\(viewModel.saidHits.count)\(viewModel.saidCut ? "+" : "")"
                )
                Spacer()
                if viewModel.isSearchingSaid {
                    ProgressView().controlSize(.small)
                }
            }

            if let error = viewModel.saidError {
                Text(String(localized: "全文搜索失败，仍显示本地匹配结果。") + " " + error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !viewModel.saidHits.isEmpty {
                LazyVStack(spacing: 8) {
                    ForEach(viewModel.saidHits) { item in
                        NavigationLink(value: item.asSessionDTO()) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 7) {
                                    MagpieIconView(icon: item.agent, name: item.agent, size: 18, cornerRadius: 5)
                                    Text(item.displayTitle)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(MagpieTheme.textPrimary)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    if let role = item.hit.role, !role.isEmpty {
                                        MagpieStatusChip(text: role, color: MagpieTheme.cyan)
                                    }
                                }

                                let before = item.hit.before ?? ""
                                let match = item.hit.match ?? ""
                                let after = item.hit.after ?? ""
                                Text("\(Text(before).foregroundStyle(MagpieTheme.textMuted))\(Text(match).foregroundStyle(MagpieTheme.accent).bold())\(Text(after).foregroundStyle(MagpieTheme.textMuted))")
                                    .font(.caption)
                                    .lineLimit(3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .magpieLiquidCard(padding: 11, cornerRadius: 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 72, height: 72)
                    .overlay(Circle().stroke(.white.opacity(0.16), lineWidth: 0.8))
                    .shadow(color: MagpieTheme.accent.opacity(0.1), radius: 10, y: 4)
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 28))
                    .foregroundStyle(MagpieTheme.textMuted)
            }
            Text(String(localized: "暂无会话历史"))
                .font(.headline)
                .foregroundStyle(MagpieTheme.textPrimary)
            Text(String(localized: "当有 Agent 通过 magpie 网关发起调用时，历史记录将自动归集在此。"))
                .font(.subheadline)
                .foregroundStyle(MagpieTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

extension SessionsView {
    // MARK: 筛选条排布

    static let chipSpacing: CGFloat = 7
    fileprivate static let moreChevronSize: CGFloat = 8
    fileprivate static let moreChevronGap: CGFloat = 3
    private static let chipFont = UIFont.systemFont(ofSize: 11, weight: .semibold)

    /// 与 `agentChip` 的样式一致：文字宽 + 左右各 11pt 内边距，再留 2pt 余量给描边与取整。
    static func chipWidth(_ title: String) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: chipFont]).width) + 22 + 2
    }

    static func moreChipWidth(_ title: String) -> CGFloat {
        chipWidth(title) + moreChevronGap + moreChevronSize + 4
    }

    /// 一行里能完整显示几个筛选项。全放得下就全显示；否则给「更多」留位，至少保留「全部」。
    /// `moreWidth` 接收可见数量，返回此时「更多」按钮的宽度（选中项被收起时按钮显示它的名字）。
    static func visibleChipCount(
        widths: [CGFloat],
        available: CGFloat,
        spacing: CGFloat,
        moreWidth: (Int) -> CGFloat
    ) -> Int {
        guard !widths.isEmpty else { return 0 }
        let total = widths.reduce(0, +) + spacing * CGFloat(widths.count - 1)
        if total <= available { return widths.count }

        var used: CGFloat = 0
        var count = 0
        for width in widths {
            let next = used + (count > 0 ? spacing : 0) + width
            if next + spacing + moreWidth(count + 1) > available { break }
            used = next
            count += 1
        }
        return max(count, 1)
    }

    static func chipLayout(titles: [String], selected: Int?, available: CGFloat) -> (count: Int, title: String, width: CGFloat) {
        let more = String(localized: "更多")
        let widths = titles.map(chipWidth)
        let defaultWidth = moreChipWidth(more)
        let budget = max(0, available - (widths.first ?? 0) - chipSpacing)
        // 名字连同「全部」也放不下时，菜单回退到短标题，完整选中项仍在菜单和辅助功能中。
        let selection = selected.flatMap { i in
            titles.indices.contains(i) && moreChipWidth(titles[i]) <= budget ? titles[i] : nil
        }
        let selectedWidth = selection.map(moreChipWidth) ?? defaultWidth
        let count = visibleChipCount(widths: widths, available: available, spacing: chipSpacing) { visible in
            (selected ?? -1) >= visible ? selectedWidth : defaultWidth
        }
        let remaining = available - widths.prefix(count).reduce(0, +) - CGFloat(count) * chipSpacing
        let title = (selected ?? -1) >= count ? selection ?? more : more
        return (count, title, min(moreChipWidth(title), max(0, remaining)))
    }
}

private struct SessionAgentFilter: View {
    /// 一行放不下的 Agent 收进末尾的「更多」菜单，不再横向滚出屏幕。
    let model: SessionsViewModel
    @State private var filterWidth: CGFloat = 0

    var body: some View {
        let items: [(id: String, title: String)] = [("", String(localized: "全部"))] + model.index.agents
        let layout = SessionsView.chipLayout(
            titles: items.map(\.title), selected: items.firstIndex { $0.id == model.selectedAgent }, available: filterWidth
        )
        let overflow = Array(items.dropFirst(layout.count))
        return HStack(spacing: SessionsView.chipSpacing) {
            ForEach(items.prefix(layout.count), id: \.id) { item in
                agentChip(item.id, item.title)
            }
            if !overflow.isEmpty {
                moreAgentsChip(overflow, title: layout.title, width: layout.width)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { filterWidth = $0 }
    }

    private func moreAgentsChip(_ overflow: [(id: String, title: String)], title: String, width: CGFloat) -> some View {
        let selected = overflow.first { $0.id == model.selectedAgent }
        let isActive = selected != nil
        return Menu {
            ForEach(overflow, id: \.id) { item in
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        model.selectedAgent = item.id
                    }
                    MagpieHaptics.light()
                } label: {
                    if item.id == model.selectedAgent {
                        Label(item.title, systemImage: "checkmark")
                    } else {
                        Text(item.title)
                    }
                }
            }
        } label: {
            HStack(spacing: SessionsView.moreChevronGap) {
                Text(title)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: SessionsView.moreChevronSize, weight: .bold))
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(isActive ? MagpieTheme.accentSoft : MagpieTheme.pill)
            .foregroundStyle(isActive ? MagpieTheme.accent : MagpieTheme.textSecondary)
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(
                    isActive ? MagpieTheme.accent.opacity(0.3) : MagpieTheme.borderSubtle,
                    lineWidth: 0.7
                )
            )
            .frame(maxWidth: width)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "更多 Agent"))
        .accessibilityValue(selected?.title ?? "")
    }

    private func agentChip(_ id: String, _ title: String) -> some View {
        Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                model.selectedAgent = id
            }
            MagpieHaptics.light()
        } label: {
            Text(title)
                .lineLimit(1)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(model.selectedAgent == id ? MagpieTheme.accentSoft : MagpieTheme.pill)
                .foregroundStyle(model.selectedAgent == id ? MagpieTheme.accent : MagpieTheme.textSecondary)
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(
                        model.selectedAgent == id ? MagpieTheme.accent.opacity(0.3) : MagpieTheme.borderSubtle,
                        lineWidth: 0.7
                    )
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 原版风格 Session 卡片
private struct SessionCard: View {
    let session: SessionDTO
    var currency: MagpieCurrency = .usd

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                MagpieIconView(icon: session.agent, name: session.displayAgent, size: 20, cornerRadius: 5)

                Text(session.displayAgent)
                    .lineLimit(1)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MagpieTheme.textPrimary)

                Spacer()

                if let last = session.lastLocalText {
                    Text(last)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MagpieTheme.textMuted)
                }
            }

            Text(session.displayTitle)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(MagpieTheme.textPrimary)
                .lineLimit(2)

            Divider().background(MagpieTheme.borderSubtle)

            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Image(systemName: "number")
                    Text(session.formattedTokens)
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(MagpieTheme.textMuted)

                Text(session.formattedCost(in: currency))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(MagpieTheme.green)

                if session.subagentCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "person.2.wave.2")
                        Text("\(session.subagentCount)")
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(MagpieTheme.cyan)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MagpieTheme.textMuted)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
        .magpieLiquidCard(padding: 12, cornerRadius: 18)
    }
}

// MARK: - 会话详细对话流查看器 (Transcript View)
private struct SessionDetailView: View {
    let session: SessionDTO
    @Environment(AppModel.self) private var app
    @Environment(SessionsViewModel.self) private var viewModel
    let client: MagpieAPIClient
    @State private var detail = SessionTranscriptModel()
    @State private var attempt = 0
    private var transcript: TranscriptDTO? { detail.transcript }
    @State private var isExporting = false
    @State private var exportPath: String?
    @State private var carryResult: SessionCarryResultDTO?
    @State private var actionError: String?
    @State private var isCopiedResume = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // 顶部会话元数据指标卡
                headerMetricsCard

                // 对话流列表
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(String(localized: "完整对话流"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MagpieTheme.textMuted)
                        if let turns = transcript?.turns, turns > 0 {
                            MagpieStatusChip(text: String(localized: "共 \(turns) 轮"), color: MagpieTheme.cyan)
                        }
                        Spacer()
                        if detail.loading && transcript == nil {
                            ProgressView().controlSize(.small)
                        }
                    }

                    if let transcript, !transcript.parts.isEmpty {
                        LazyVStack(spacing: 12) {
                            ForEach(transcript.parts) { part in
                                messageBubble(part)
                            }
                        }

                        if let error = detail.error {
                            Text(String(localized: "加载剩余对话失败") + " · " + error)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if transcript.cut == true {
                            Button {
                                attempt += 1
                            } label: {
                                HStack(spacing: 6) {
                                    if detail.loading {
                                        ProgressView().controlSize(.small)
                                    } else {
                                        Image(systemName: "arrow.down.circle")
                                    }
                                    Text(detail.error == nil ? String(localized: "加载剩余对话") : String(localized: "重试"))
                                }
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .foregroundStyle(MagpieTheme.accent)
                            }
                            .buttonStyle(.plain)
                            .magpieCard(padding: 0)
                            .disabled(detail.loading)
                        }
                    } else if let error = detail.error {
                        Text(String(localized: "加载对话失败") + " · " + error)
                            .foregroundStyle(.secondary)
                        Button(String(localized: "重试")) { attempt += 1 }
                    } else if transcript != nil {
                        Text(String(localized: "暂无对话内容"))
                            .foregroundStyle(.secondary)
                        fallbackOverview
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .padding(.bottom, 28)
            .magpieReadableContent()
        }
        .magpiePageBackground()
        .navigationTitle(String(localized: "会话详情"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        copyMarkdown(onlySaid: false)
                    } label: {
                        Label(String(localized: "复制 Markdown"), systemImage: "doc.on.doc")
                    }

                    Button {
                        copyMarkdown(onlySaid: true)
                    } label: {
                        Label(String(localized: "复制纯对话 Markdown"), systemImage: "text.quote")
                    }

                    Button {
                        exportToServer(onlySaid: false)
                    } label: {
                        Label(String(localized: "导出到服务器 Downloads"), systemImage: "tray.and.arrow.down")
                    }

                    Button {
                        exportToServer(onlySaid: true)
                    } label: {
                        Label(String(localized: "导出纯对话到 Downloads"), systemImage: "doc.text")
                    }

                    if let resume = session.resume, !resume.isEmpty {
                        Button {
                            UIPasteboard.general.string = resume
                            MagpieHaptics.success()
                        } label: {
                            Label(String(localized: "复制恢复命令"), systemImage: "terminal")
                        }
                    }

                    if let carry = session.carry, !carry.isEmpty {
                        Menu {
                            ForEach(carry) { item in
                                Button(item.agent) {
                                    carrySession(to: item.agent)
                                }
                            }
                        } label: {
                            Label(String(localized: "转换为其他 Agent"), systemImage: "arrow.triangle.swap")
                        }
                    }
                } label: {
                    if isExporting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                .disabled(isExporting)
            }
        }
        .alert(
            String(localized: "已导出"),
            isPresented: Binding(
                get: { exportPath != nil },
                set: { if !$0 { exportPath = nil } }
            )
        ) {
            Button(String(localized: "复制路径")) {
                if let path = exportPath { UIPasteboard.general.string = path }
                exportPath = nil
            }
            Button(String(localized: "完成"), role: .cancel) { exportPath = nil }
        } message: {
            Text(exportPath ?? "")
        }
        .alert(
            String(localized: "已转换为新会话"),
            isPresented: Binding(
                get: { carryResult != nil },
                set: { if !$0 { carryResult = nil } }
            )
        ) {
            Button(String(localized: "复制启动命令")) {
                if let command = carryResult?.command { UIPasteboard.general.string = command }
                carryResult = nil
            }
            Button(String(localized: "完成"), role: .cancel) { carryResult = nil }
        } message: {
            Text(carryResult?.command ?? carryResult?.id ?? "")
        }
        .alert(
            String(localized: "操作失败"),
            isPresented: Binding(
                get: { actionError != nil },
                set: { if !$0 { actionError = nil } }
            )
        ) {
            Button(String(localized: "好"), role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
        .task(id: attempt) {
            await detail.load(client: client, session: session, more: transcript != nil)
        }
    }

    /// 官方 `/api/sessions/markdown`：把整段或纯对话内容导出为 Markdown 文本。
    private func copyMarkdown(onlySaid: Bool = false) {
        guard let client = app.client else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            if let text = await viewModel.fetchMarkdown(
                client: client,
                agent: session.agent,
                id: session.id,
                onlySaid: onlySaid
            ), !text.isEmpty {
                UIPasteboard.general.string = text
                MagpieHaptics.success()
            } else {
                MagpieHaptics.medium()
                actionError = viewModel.errorMessage ?? String(localized: "读取 Markdown 失败")
            }
        }
    }

    private func exportToServer(onlySaid: Bool = false) {
        guard let client = app.client else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            if let path = await viewModel.exportMarkdown(
                client: client,
                agent: session.agent,
                id: session.id,
                onlySaid: onlySaid
            ) {
                exportPath = path
                MagpieHaptics.success()
            } else {
                actionError = viewModel.errorMessage ?? String(localized: "导出失败")
            }
        }
    }

    private func carrySession(to target: String) {
        guard let client = app.client else { return }
        isExporting = true
        Task {
            defer { isExporting = false }
            if let result = await viewModel.carry(
                client: client,
                agent: session.agent,
                id: session.id,
                to: target
            ) {
                carryResult = result
                MagpieHaptics.success()
            } else {
                actionError = viewModel.errorMessage ?? String(localized: "转换失败")
            }
        }
    }

    private var headerMetricsCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                MagpieIconView(icon: session.agent, name: session.displayAgent, size: 38, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.displayAgent)
                        .font(.headline)
                        .foregroundStyle(MagpieTheme.textPrimary)
                    Text(session.id)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MagpieTheme.textMuted)
                }
                Spacer()
                if let resume = session.resume, !resume.isEmpty {
                    Button {
                        UIPasteboard.general.string = resume
                        isCopiedResume = true
                        MagpieHaptics.success()
                        Task {
                            try? await Task.sleep(for: .milliseconds(1500))
                            isCopiedResume = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isCopiedResume ? "checkmark" : "terminal")
                                .font(.system(size: 10, weight: .semibold))
                            Text(isCopiedResume ? String(localized: "已复制") : String(localized: "恢复命令"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(isCopiedResume ? MagpieTheme.greenSoft : MagpieTheme.accentSoft, in: Capsule())
                        .foregroundStyle(isCopiedResume ? MagpieTheme.green : MagpieTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().background(MagpieTheme.borderSubtle)

            HStack {
                metricCol(title: String(localized: "总消耗"), value: session.formattedTokens, color: MagpieTheme.accent)
                Spacer()
                metricCol(title: String(localized: "预估费用"), value: session.formattedCost(in: app.currency), color: MagpieTheme.green)
                Spacer()
                if let day = session.lastLocalDay {
                    metricCol(title: String(localized: "时间"), value: day, color: MagpieTheme.textMuted)
                }
            }
        }
        .magpieCard()
    }

    private func metricCol(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(MagpieTheme.textMuted)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(color)
        }
    }

    // 单个消息片段
    @ViewBuilder
    private func messageBubble(_ part: TranscriptPartDTO) -> some View {
        if part.role == "user" {
            HStack {
                Spacer(minLength: 48)
                TranscriptRichTextView(text: part.text, isUserBubble: true)
                    .padding(13)
                    .background(MagpieTheme.accent.opacity(0.94))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .frame(maxWidth: 680, alignment: .trailing)
            }
        } else if part.kind == "thinking" {
            DisclosureGroup {
                Text(part.text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(MagpieTheme.textSecondary)
                    .textSelection(.enabled)
                    .padding(.top, 4)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "brain.head.profile")
                        .font(.caption)
                    Text(String(localized: "思考过程"))
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(MagpieTheme.textMuted)
            }
            .padding(10)
            .background(MagpieTheme.pill.opacity(0.6))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        } else if part.kind == "tool_use" || part.kind == "tool_result" {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .font(.caption2)
                    Text(part.name ?? String(localized: "工具调用"))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                    Spacer()
                    Text(part.kind == "tool_use" ? String(localized: "调用") : String(localized: "结果"))
                        .font(.system(size: 9, weight: .medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(MagpieTheme.pill)
                        .clipShape(Capsule())
                }
                .foregroundStyle(MagpieTheme.accent)

                ScrollView(.horizontal, showsIndicators: false) {
                    Text(part.text)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MagpieTheme.textPrimary)
                        .lineLimit(8)
                }
            }
            .padding(10)
            .background(MagpieTheme.cardSecondary)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(MagpieTheme.borderSubtle, lineWidth: 1)
            )
        } else {
            // Assistant 文本气泡
            HStack {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        MagpieIconView(icon: session.agent, name: session.displayAgent, size: 16, cornerRadius: 4)
                        Text(session.displayAgent)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(MagpieTheme.textMuted)
                    }

                    TranscriptRichTextView(text: part.text, isUserBubble: false)
                }
                .padding(13)
                .background(MagpieTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(MagpieTheme.borderSubtle, lineWidth: 1)
                )
                .frame(maxWidth: 720, alignment: .leading)
                Spacer(minLength: 48)
            }
        }
    }

    private var fallbackOverview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "首条提问 / 标题"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(MagpieTheme.textMuted)
            Text(session.displayTitle)
                .font(.body)
                .foregroundStyle(MagpieTheme.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .magpieCard()
    }

}

// MARK: - 支持围栏代码块横向滚动的轻量消息渲染器

struct TranscriptRichTextView: View {
    struct Block: Identifiable, Equatable {
        let id: Int
        let isCode: Bool
        let language: String
        let content: String
    }

    let text: String
    let isUserBubble: Bool

    static func parseBlocks(_ raw: String) -> [Block] {
        guard raw.contains("```") else {
            return [Block(id: 0, isCode: false, language: "", content: raw)]
        }
        var blocks: [Block] = []
        let lines = raw.components(separatedBy: "\n")
        var inCode = false
        var currentLang = ""
        var buffer: [String] = []
        var idx = 0

        func flush(asCode: Bool, lang: String) {
            let joined = buffer.joined(separator: "\n")
            buffer.removeAll(keepingCapacity: true)
            if asCode || !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(Block(id: idx, isCode: asCode, language: lang, content: joined))
                idx += 1
            }
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flush(asCode: true, lang: currentLang)
                    inCode = false
                    currentLang = ""
                } else {
                    flush(asCode: false, lang: "")
                    inCode = true
                    currentLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            } else {
                buffer.append(line)
            }
        }
        if !buffer.isEmpty {
            flush(asCode: inCode, lang: currentLang)
        }
        return blocks.isEmpty ? [Block(id: 0, isCode: false, language: "", content: raw)] : blocks
    }

    var body: some View {
        let blocks = Self.parseBlocks(text)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                if block.isCode {
                    TranscriptCodeFenceCard(
                        language: block.language,
                        code: block.content,
                        isUserBubble: isUserBubble
                    )
                } else {
                    Text(block.content)
                        .font(.system(size: 14))
                        .lineSpacing(2)
                        .foregroundStyle(isUserBubble ? Color.white : MagpieTheme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

private struct TranscriptCodeFenceCard: View {
    let language: String
    let code: String
    let isUserBubble: Bool
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isUserBubble ? Color.white.opacity(0.75) : MagpieTheme.textMuted)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    MagpieHaptics.light()
                    Task {
                        try? await Task.sleep(for: .milliseconds(1200))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(copied ? String(localized: "已复制") : String(localized: "复制"))
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(isUserBubble ? Color.white.opacity(0.85) : MagpieTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isUserBubble ? Color.black.opacity(0.24) : MagpieTheme.pill.opacity(0.75))

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(isUserBubble ? Color.white.opacity(0.95) : MagpieTheme.textPrimary)
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(isUserBubble ? Color.black.opacity(0.18) : MagpieTheme.cardSecondary)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isUserBubble ? Color.white.opacity(0.16) : MagpieTheme.borderSubtle, lineWidth: 0.8)
        )
    }
}
