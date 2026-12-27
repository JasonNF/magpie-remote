import SwiftUI

// MARK: - 官方全量页面定义
/// 包含 Magpie Remote 支持的所有功能页面及其元数据与目标视图。
enum AppPage: String, Hashable, CaseIterable, Identifiable {
    case agents
    case sessions
    case library
    case providers
    case routing
    case groups
    case gateway
    case usage
    case masking
    case plugins
    case settings
    case about
    case more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .agents: return String(localized: "Agents")
        case .sessions: return String(localized: "会话")
        case .library: return String(localized: "知识库")
        case .providers: return String(localized: "模型")
        case .routing: return String(localized: "路由")
        case .groups: return String(localized: "路由组")
        case .gateway: return String(localized: "网关")
        case .usage: return String(localized: "用量统计")
        case .masking: return String(localized: "脱敏规则")
        case .plugins: return String(localized: "扩展插件")
        case .settings: return String(localized: "客户端设置")
        case .about: return String(localized: "关于")
        case .more: return String(localized: "更多")
        }
    }

    var shortTitle: String {
        switch self {
        case .agents: return String(localized: "Agents")
        case .sessions: return String(localized: "会话")
        case .library: return String(localized: "知识库")
        case .providers: return String(localized: "模型")
        case .routing: return String(localized: "路由")
        case .groups: return String(localized: "路由组")
        case .gateway: return String(localized: "网关")
        case .usage: return String(localized: "用量")
        case .masking: return String(localized: "脱敏")
        case .plugins: return String(localized: "插件")
        case .settings: return String(localized: "设置")
        case .about: return String(localized: "关于")
        case .more: return String(localized: "更多")
        }
    }

    var subtitle: String {
        switch self {
        case .agents: return String(localized: "智能体与执行器")
        case .sessions: return String(localized: "历史对话与记录")
        case .library: return String(localized: "技能、指令与记忆")
        case .providers: return String(localized: "模型接入与鉴权")
        case .routing: return String(localized: "实时决策链与备选")
        case .groups: return String(localized: "策略与负载均衡")
        case .gateway: return String(localized: "调用密钥与权限")
        case .usage: return String(localized: "消耗与配额走势")
        case .masking: return String(localized: "敏感数据过滤")
        case .plugins: return String(localized: "扩展插件与市场")
        case .settings: return String(localized: "服务器与偏好设置")
        case .about: return String(localized: "版本、致谢与隐私")
        case .more: return String(localized: "全部页面与系统设置")
        }
    }

    var icon: String {
        switch self {
        case .agents: return "terminal"
        case .sessions: return "bubble.left.and.bubble.right"
        case .library: return "books.vertical"
        case .providers: return "key.radiowaves.forward"
        case .routing: return "arrow.triangle.branch"
        case .groups: return "square.3.layers.3d"
        case .gateway: return "server.rack"
        case .usage: return "chart.bar.xaxis"
        case .masking: return "shield.lefthalf.filled"
        case .plugins: return "puzzlepiece.extension"
        case .settings: return "gearshape"
        case .about: return "info.circle"
        case .more: return "ellipsis.circle.fill"
        }
    }

    var colors: [Color] {
        switch self {
        case .agents: return [MagpieTheme.accent, Color(hex: "6366f1")]
        case .sessions: return [Color(hex: "0284c7"), Color(hex: "2563eb")]
        case .library: return [Color(hex: "8b5cf6"), Color(hex: "7c3aed")]
        case .providers: return [Color(hex: "f59e0b"), Color(hex: "d97706")]
        case .routing: return [Color(hex: "9333ea"), Color(hex: "6b21a8")]
        case .groups: return [Color(hex: "0ea5e9"), Color(hex: "0284c7")]
        case .gateway: return [Color(hex: "ea580c"), Color(hex: "c2410c")]
        case .usage: return [Color(hex: "10b981"), Color(hex: "059669")]
        case .masking: return [Color(hex: "14b8a6"), Color(hex: "0d9488")]
        case .plugins: return [Color(hex: "ec4899"), Color(hex: "db2777")]
        case .settings: return [Color(hex: "64748b"), Color(hex: "334155")]
        case .about: return [MagpieTheme.accent, MagpieTheme.purple]
        case .more: return [MagpieTheme.accent, MagpieTheme.purple]
        }
    }

    var primaryColor: Color {
        colors.first ?? MagpieTheme.accent
    }

    @MainActor
    @ViewBuilder
    var destination: some View {
        switch self {
        case .agents: AgentsView()
        case .sessions: SessionsView()
        case .library: LibraryView()
        case .providers: ProvidersView()
        case .routing: RoutingView()
        case .groups: GroupsView()
        case .gateway: GatewayView()
        case .usage: UsageView()
        case .masking: MaskingView()
        case .plugins: PluginsView()
        case .settings: SettingsView()
        case .about: AboutView()
        case .more: MoreView()
        }
    }
}

// MARK: - 底部 TabBar 自定义存储中心
@MainActor
@Observable
final class TabStore {
    static let shared = TabStore()

    static let minPinned = 2
    static let maxPinned = 4
    static let defaultPinned: [AppPage] = [.agents, .sessions, .routing, .providers]

    private let defaults: UserDefaults
    private let storageKey: String

    var pinnedTabs: [AppPage] {
        didSet {
            save()
        }
    }

    init(defaults: UserDefaults = .standard, storageKey: String = "magpie_custom_tabs_v2") {
        self.defaults = defaults
        self.storageKey = storageKey
        if let raw = defaults.string(forKey: storageKey) {
            let keys = raw.split(separator: ",").map { String($0) }
            var seen: Set<AppPage> = []
            var loaded: [AppPage] = []
            for key in keys {
                if let page = AppPage(rawValue: key), page != .more, seen.insert(page).inserted {
                    loaded.append(page)
                }
            }
            if loaded.count >= Self.minPinned {
                let clamped = Array(loaded.prefix(Self.maxPinned))
                self.pinnedTabs = clamped
                if clamped.count != loaded.count {
                    save()
                }
                return
            }
        }
        self.pinnedTabs = Self.defaultPinned
    }

    var unpinnedTabs: [AppPage] {
        AppPage.allCases.filter { $0 != .more && !pinnedTabs.contains($0) }
    }

    func pinTab(_ page: AppPage) {
        guard page != .more else { return }
        guard !pinnedTabs.contains(page) else { return }
        guard pinnedTabs.count < Self.maxPinned else { return }
        pinnedTabs.append(page)
    }

    func unpinTab(_ page: AppPage) {
        guard pinnedTabs.count > Self.minPinned else { return }
        pinnedTabs.removeAll { $0 == page }
    }

    func moveTab(fromOffsets: IndexSet, toOffset: Int) {
        pinnedTabs.move(fromOffsets: fromOffsets, toOffset: toOffset)
    }

    func resetToDefault() {
        pinnedTabs = Self.defaultPinned
    }

    private func save() {
        let raw = pinnedTabs.map(\.rawValue).joined(separator: ",")
        defaults.set(raw, forKey: storageKey)
    }
}

// MARK: - 主界面 TabView
/// 与官方 Web UI 结构对齐，全面采用 iOS 26/27 Apple 原生 Liquid Glass 语言：
/// - iPhone（含展开屏）与窄窗口：底部 Liquid Glass 浮动栏可固定 2–4 个常用标签。
///   「更多」从底栏按钮向上展开，未固定页面点击后以面板打开。
/// - 常规宽度 iPad：`.sidebarAdaptable` 展开为结构化分组侧边栏。
struct MainTabView: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tabStore = TabStore.shared
    @State private var compactSelection: AppPage = MainTabView.initialPage
    @State private var regularSelection: AppPage = MainTabView.initialPage
    @State private var isMoreBubblePresented = false
    @State private var floatingBarHeight: CGFloat = 60
    @State private var activePresentedPage: AppPage?
    @State private var showingCustomizationSheet = false

    /// DEBUG 联调：`MAGPIE_DEV_TAB=providers` 等直接打开某页用于截图核对。
    private static var initialPage: AppPage {
        #if DEBUG || targetEnvironment(simulator)
        if let raw = ProcessInfo.processInfo.environment["MAGPIE_DEV_TAB"],
           let page = AppPage(rawValue: raw),
           page != .more {
            return page
        }
        #endif
        return .agents
    }

    private var usesPhoneNavigation: Bool {
        UIDevice.current.userInterfaceIdiom == .phone || horizontalSizeClass == .compact
    }

    private var moreAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.16) : .spring(response: 0.38, dampingFraction: 0.96)
    }

    var body: some View {
        Group {
            if usesPhoneNavigation {
                compactTabs
            } else {
                MainRegularTabs(regularSelection: $regularSelection)
            }
        }
        .sheet(item: $activePresentedPage) { page in
            NavigationStack {
                page.destination
                    .environment(\.magpieEmbeddedNavigation, true)
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingCustomizationSheet) {
            TabBarCustomizationSheet()
        }
        .onAppear {
            #if DEBUG || targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["MAGPIE_DEV_TAB"] == "more" {
                compactSelection = tabStore.pinnedTabs.first ?? .agents
                isMoreBubblePresented = true
            } else if let raw = ProcessInfo.processInfo.environment["MAGPIE_DEV_TAB"],
                      let page = AppPage(rawValue: raw),
                      page != .more,
                      !tabStore.pinnedTabs.contains(page) {
                // 未固定在底栏的页面（如用量）按「更多」里的方式以 sheet 打开
                activePresentedPage = page
            }
            #endif
        }
    }

    /// 自定义底栏的选中状态：切换页面时顺便关闭「更多」气泡。
    private var barSelection: Binding<AppPage> {
        Binding(
            get: { compactSelection },
            set: { newValue in
                compactSelection = newValue
                isMoreBubblePresented = false
            }
        )
    }

    // MARK: - iPhone（自定义 Liquid Glass 底栏 + 气泡 More）

    /// 某一侧有一列宽安全区时（iPhone Duo 展开横屏、合上用外屏时，状态栏竖着放在侧边那一列，
    /// 哪一侧取决于手机的拿法），导航栏改为竖排放进那一列。
    /// 普通 iPhone 竖屏左右没有安全区、横屏左右对称，仍用底栏。
    static func railEdge(size: CGSize, insets: EdgeInsets) -> HorizontalEdge? {
        guard size.height >= 320 else { return nil }
        let rail = MagpieLiquidTabBar.railWidth
        if insets.trailing >= rail, insets.trailing - insets.leading >= 24 { return .trailing }
        if insets.leading >= rail, insets.leading - insets.trailing >= 24 { return .leading }
        return nil
    }

    /// More 扇形的起点：竖排栏时放在栏的内侧，不压住栏里的其他按钮。
    static func fanOrigin(trigger: CGRect, rail: HorizontalEdge?) -> CGPoint {
        switch rail {
        case .trailing: CGPoint(x: trigger.minX - 36, y: trigger.maxY + 8)
        case .leading: CGPoint(x: trigger.maxX + 36, y: trigger.maxY + 8)
        case nil: CGPoint(x: trigger.midX, y: trigger.midY)
        }
    }

    private var compactTabs: some View {
        GeometryReader { proxy in
            let edge = Self.railEdge(size: proxy.size, insets: proxy.safeAreaInsets)
            compactTabs(
                rail: edge,
                railInset: edge == .leading ? proxy.safeAreaInsets.leading : proxy.safeAreaInsets.trailing
            )
        }
    }

    private func compactTabs(rail: HorizontalEdge?, railInset: CGFloat) -> some View {
        let barAlignment: Alignment = switch rail {
        case .trailing: .bottomTrailing
        case .leading: .bottomLeading
        case nil: .bottom
        }
        // 竖排时放进状态栏那一列，与时间、状态图标对齐（系统这一列的中线比安全区中线略偏向内容）
        let railPadding = max(0, (railInset - MagpieLiquidTabBar.railWidth) / 2 + MagpieLiquidTabBar.railStatusColumnNudge)
        return ZStack(alignment: barAlignment) {
            TabView(selection: $compactSelection) {
                ForEach(tabStore.pinnedTabs) { page in
                    Tab(page.shortTitle, systemImage: page.icon, value: page) {
                        page.destination
                            .toolbar(.hidden, for: .tabBar)
                    }
                }
            }
            .tabViewStyle(.tabBarOnly)
            .toolbar(.hidden, for: .tabBar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if rail == nil {
                    Color.clear.frame(height: floatingBarHeight + 8).allowsHitTesting(false)
                }
            }
            .onChange(of: tabStore.pinnedTabs, initial: true) { _, newPinned in
                if !newPinned.contains(compactSelection) {
                    compactSelection = newPinned.first ?? .agents
                }
            }
            .allowsHitTesting(!isMoreBubblePresented)
            .accessibilityHidden(isMoreBubblePresented)

            Color.black.opacity(isMoreBubblePresented ? (colorScheme == .dark ? 0.42 : 0.16) : 0)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    isMoreBubblePresented = false
                }
                .allowsHitTesting(isMoreBubblePresented)
                .accessibilityElement()
                .accessibilityLabel(Text("关闭"))
                .accessibilityAddTraits(.isButton)
                .accessibilityHidden(!isMoreBubblePresented)
                .accessibilitySortPriority(-1)
                .animation(.easeOut(duration: 0.16), value: isMoreBubblePresented)

            MagpieLiquidTabBar(
                pinnedTabs: tabStore.pinnedTabs,
                selectedTab: barSelection,
                isMoreOpen: isMoreBubblePresented,
                axis: rail != nil ? .vertical : .horizontal,
                onToggleMore: {
                    MagpieHaptics.light()
                    isMoreBubblePresented.toggle()
                }
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                rail == nil ? proxy.size.height : 0
            } action: { height in
                if height > 0 { floatingBarHeight = height }
            }
            .padding(.trailing, rail == .trailing ? railPadding : 0)
            .padding(.leading, rail == .leading ? railPadding : 0)
            .padding(.bottom, rail != nil ? 6 : 8)
            .ignoresSafeArea(.container, edges: rail == .trailing ? .trailing : rail == .leading ? .leading : [])
        }
        .overlayPreferenceValue(MoreFanAnchorKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let trigger = proxy[anchor]
                    MoreFanMenu(
                        pages: tabStore.unpinnedTabs,
                        // 竖排导航栏时扇形从栏的内侧升起，不压住栏里的其他按钮
                        origin: Self.fanOrigin(trigger: trigger, rail: rail),
                        size: proxy.size,
                        progress: isMoreBubblePresented ? 1 : 0,
                        onSelect: { page in
                            isMoreBubblePresented = false
                            activePresentedPage = page
                        },
                        onCustomize: {
                            isMoreBubblePresented = false
                            showingCustomizationSheet = true
                        },
                        onDismiss: { isMoreBubblePresented = false },
                        labelsOnRight: rail == .leading
                    )
                    .allowsHitTesting(isMoreBubblePresented)
                    .accessibilityHidden(!isMoreBubblePresented)
                    .animation(moreAnimation, value: isMoreBubblePresented)
                }
            }
        }
    }
}

// MARK: - iPad / 大屏
/// 独立成视图，不把整棵标签树的值类型内联进 `MainTabView.body`：
/// 视图值体积过大会在真机 1MB 主线程栈上溢出，测试对各页面 Body 设了 8,300 B 的上限。
private struct MainRegularTabs: View {
    @Binding var regularSelection: AppPage

    var body: some View {
        TabView(selection: $regularSelection) {
            TabSection(String(localized: "工作台")) {
                Tab(value: AppPage.agents) {
                    AgentsView()
                } label: {
                    Label(String(localized: "Agents"), systemImage: "terminal")
                }

                Tab(value: AppPage.sessions) {
                    SessionsView()
                } label: {
                    Label(String(localized: "会话"), systemImage: "bubble.left.and.bubble.right")
                }

                Tab(value: AppPage.library) {
                    LibraryView()
                } label: {
                    Label(String(localized: "知识库"), systemImage: "books.vertical")
                }
            }

            TabSection(String(localized: "模型与路由")) {
                Tab(value: AppPage.providers) {
                    ProvidersView()
                } label: {
                    Label(String(localized: "模型"), systemImage: "key.radiowaves.forward")
                }

                Tab(value: AppPage.routing) {
                    RoutingView()
                } label: {
                    Label(String(localized: "路由"), systemImage: "arrow.triangle.branch")
                }

                Tab(value: AppPage.groups) {
                    GroupsView()
                } label: {
                    Label(String(localized: "路由组"), systemImage: "square.3.layers.3d")
                }

                Tab(value: AppPage.gateway) {
                    GatewayView()
                } label: {
                    Label(String(localized: "网关"), systemImage: "server.rack")
                }
            }

            TabSection(String(localized: "洞察与安全")) {
                Tab(value: AppPage.usage) {
                    UsageView()
                } label: {
                    Label(String(localized: "用量"), systemImage: "chart.bar.xaxis")
                }

                Tab(value: AppPage.masking) {
                    MaskingView()
                } label: {
                    Label(String(localized: "脱敏"), systemImage: "shield.lefthalf.filled")
                }
            }

            TabSection(String(localized: "扩展")) {
                Tab(value: AppPage.plugins) {
                    PluginsView()
                } label: {
                    Label(String(localized: "插件"), systemImage: "puzzlepiece.extension")
                }
            }

            Tab(value: AppPage.settings) {
                SettingsView()
            } label: {
                Label(String(localized: "设置"), systemImage: "gearshape")
            }

            Tab(value: AppPage.about) {
                AboutView()
            } label: {
                Label(String(localized: "关于"), systemImage: "info.circle")
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(MagpieTheme.accent)
        .tabBarMinimizeBehavior(.onScrollDown)
    }
}

// MARK: - 浮动 Liquid Glass 底部 TabBar（iOS 26/27 现代风格）
struct MagpieLiquidTabBar: View {
    static let maximumWidth: CGFloat = 460
    /// 竖排（横屏侧栏）时整条栏的宽度。
    static let railWidth: CGFloat = 66
    /// iPhone Duo 状态栏那一列的中线比安全区中线偏向内容约 6pt（实测）。
    static let railStatusColumnNudge: CGFloat = 6

    let pinnedTabs: [AppPage]
    @Binding var selectedTab: AppPage
    let isMoreOpen: Bool
    var axis: Axis = .horizontal
    let onToggleMore: () -> Void

    private var isVertical: Bool { axis == .vertical }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            ForEach(pinnedTabs) { tab in
                tabButton(tab)
            }

            // More (更多) 导航按钮
            moreButton
        }
        .padding(.horizontal, isVertical ? 4 : 10)
        .padding(.vertical, isVertical ? 8 : 6)
        .background(
            Capsule()
                .fill(MagpieTheme.card.opacity(colorScheme == .dark ? 0.78 : 0.88))
        )
        .magpieLiquidSurface(cornerRadius: 999, interactive: true)
        .overlay(
            Capsule()
                .stroke(MagpieTheme.borderSubtle, lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08), radius: 16, x: 0, y: 6)
        .padding(.horizontal, isVertical ? 0 : 16)
        .frame(maxWidth: isVertical ? Self.railWidth : Self.maximumWidth)
    }

    private func tabButton(_ tab: AppPage) -> some View {
        let isSelected = !isMoreOpen && selectedTab == tab

        return Button {
            if selectedTab != tab || isMoreOpen {
                UISelectionFeedbackGenerator().selectionChanged()
                withAnimation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.78)) {
                    selectedTab = tab
                }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.icon)
                    .font(.system(size: 17, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? tab.primaryColor : MagpieTheme.textSecondary)
                    .accessibilityHidden(true)

                Text(tab.shortTitle)
                    .font(.caption.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? tab.primaryColor : MagpieTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 3)
            .modifier(TabItemFrame(isVertical: isVertical, width: Self.railWidth - 8))
            .contentShape(Rectangle())
            .background {
                if isSelected {
                    Capsule()
                        .fill(tab.primaryColor.opacity(colorScheme == .dark ? 0.20 : 0.14))
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .buttonStyle(TabBarPressStyle())
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var moreButton: some View {
        return Button(action: onToggleMore) {
            VStack(spacing: 3) {
                Image(systemName: isMoreOpen ? "chevron.down" : "ellipsis.circle")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(isMoreOpen ? MagpieTheme.accent : MagpieTheme.textSecondary)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .accessibilityHidden(true)

                Text(String(localized: "更多"))
                    .font(.caption.weight(isMoreOpen ? .semibold : .medium))
                    .foregroundStyle(isMoreOpen ? MagpieTheme.accent : MagpieTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 3)
            .modifier(TabItemFrame(isVertical: isVertical, width: Self.railWidth - 8))
            .contentShape(Rectangle())
            .background {
                if isMoreOpen {
                    Capsule()
                        .fill(MagpieTheme.accent.opacity(colorScheme == .dark ? 0.22 : 0.16))
                }
            }
        }
        .buttonStyle(TabBarPressStyle())
        .anchorPreference(key: MoreFanAnchorKey.self, value: .bounds) { $0 }
        .accessibilityValue(isMoreOpen ? String(localized: "已展开") : String(localized: "已收起"))
        .accessibilityHint(isMoreOpen ? String(localized: "轻点关闭更多菜单") : String(localized: "轻点展开更多页面"))
        .accessibilityAddTraits(isMoreOpen ? .isSelected : [])
    }
}

/// 单个导航按钮的尺寸：横排均分宽度，竖排固定宽高。
private struct TabItemFrame: ViewModifier {
    let isVertical: Bool
    let width: CGFloat

    func body(content: Content) -> some View {
        if isVertical {
            content.frame(width: width, height: 50)
        } else {
            content.frame(minWidth: 44, maxWidth: .infinity, minHeight: 48)
        }
    }
}

private struct TabBarPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

// MARK: - 底部栏自定义配置 Sheet
struct TabBarCustomizationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = TabStore.shared

    var body: some View {
        NavigationStack {
            List {
                // 实时预览卡片
                Section {
                    VStack(spacing: 12) {
                        Text(String(localized: "实时效果预览"))
                            .font(.caption)
                            .foregroundStyle(MagpieTheme.textMuted)

                        miniPreviewBar
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

                // 已固定的标签
                Section {
                    ForEach(store.pinnedTabs) { page in
                        HStack(spacing: 12) {
                            pageIcon(page)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(page.title)
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(MagpieTheme.textPrimary)
                                Text(page.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(MagpieTheme.textMuted)
                            }

                            Spacer()

                            if store.pinnedTabs.count > TabStore.minPinned {
                                Button {
                                    MagpieHaptics.light()
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                        store.unpinTab(page)
                                    }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(MagpieTheme.red)
                                        .font(.title3)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .onMove { from, to in
                        store.moveTab(fromOffsets: from, toOffset: to)
                    }
                } header: {
                    Text(String(localized: "显示在底部栏（\(store.pinnedTabs.count)/4，可拖动排序）"))
                } footer: {
                    Text(String(localized: "底部栏至少保留 2 个，最多 4 个标签，第 5 个固定为「更多」气泡。"))
                }

                // 菜单中的其他标签
                if !store.unpinnedTabs.isEmpty {
                    Section {
                        ForEach(store.unpinnedTabs) { page in
                            HStack(spacing: 12) {
                                pageIcon(page)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(page.title)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(MagpieTheme.textPrimary)
                                    Text(page.subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(MagpieTheme.textMuted)
                                }

                                Spacer()

                                if store.pinnedTabs.count < TabStore.maxPinned {
                                    Button {
                                        MagpieHaptics.light()
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                            store.pinTab(page)
                                        }
                                    } label: {
                                        Image(systemName: "plus.circle.fill")
                                            .foregroundStyle(MagpieTheme.green)
                                            .font(.title3)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    } header: {
                        Text(String(localized: "在「更多」菜单中显示"))
                    } footer: {
                        if store.pinnedTabs.count >= TabStore.maxPinned {
                            Text(String(localized: "底部栏已满（4/4），移除现有标签后可添加新标签。"))
                        }
                    }
                }

                // 恢复默认操作
                Section {
                    Button(role: .destructive) {
                        MagpieHaptics.medium()
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            store.resetToDefault()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text(String(localized: "恢复默认底部栏"))
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                    }
                }
            }
            .navigationTitle(String(localized: "自定义底部栏"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "完成")) {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    EditButton()
                }
            }
        }
    }

    private func pageIcon(_ page: AppPage) -> some View {
        ZStack {
            Circle()
                .fill(page.primaryColor.opacity(0.18))
                .frame(width: 32, height: 32)

            Circle()
                .stroke(page.primaryColor.opacity(0.25), lineWidth: 0.8)
                .frame(width: 32, height: 32)

            Image(systemName: page.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(page.primaryColor)
        }
    }

    private var miniPreviewBar: some View {
        HStack(spacing: 6) {
            ForEach(store.pinnedTabs) { tab in
                VStack(spacing: 2) {
                    Image(systemName: tab.icon)
                        .font(.system(size: 12))
                    Text(tab.shortTitle)
                        .font(.system(size: 8))
                        .lineLimit(1)
                }
                .foregroundStyle(tab == store.pinnedTabs.first ? MagpieTheme.accent : MagpieTheme.textMuted)
                .frame(maxWidth: .infinity)
            }

            VStack(spacing: 2) {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 12))
                Text(String(localized: "更多"))
                    .font(.system(size: 8))
            }
            .foregroundStyle(MagpieTheme.textMuted)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.8))
        .frame(maxWidth: 320)
    }
}

