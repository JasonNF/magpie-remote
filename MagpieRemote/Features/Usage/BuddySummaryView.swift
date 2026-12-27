import SwiftUI

struct BuddySummaryView: View {
    let pool: BuddyPool
    let historical: Bool
    let models: [String: [ProviderModelDTO]]
    @Binding var order: BuddyPool.Order

    private func amount(_ number: Double?) -> String {
        number.map(QuotaFormat.amount) ?? "—"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(verbatim: pool.id.rawValue).font(.headline)
                Spacer()
                Menu {
                    Picker("账号顺序", selection: $order) {
                        Text("默认顺序").tag(BuddyPool.Order.original)
                        Text("余额从高到低").tag(BuddyPool.Order.balance)
                        Text("最早到期优先").tag(BuddyPool.Order.expiry)
                        Text("异常优先").tag(BuddyPool.Order.issue)
                    }
                } label: {
                    Label("账号排序", systemImage: "arrow.up.arrow.down").frame(minHeight: 44)
                }
            }
            LabeledContent {
                Text(amount(pool.balance)).font(.title2.bold()).contentTransition(.numericText())
            } label: {
                if historical { Text("历史积分") } else { Text("已启用 · 已知可用积分") }
            }
            Text("计入 \(pool.validCount)/\(pool.activeCount) 个启用账号 · 今日已签到 \(pool.claimed) 个")
                .foregroundStyle(.secondary)
            Divider()
            HStack {
                metric("今日已知", pool.days.last?.used)
                metric("7 日已知", pool.subtotal)
                metric("日均", pool.average)
                metric("预计天数", historical ? nil : pool.daysLeft)
            }
            Text("今日覆盖 \(pool.days.last?.records ?? 0)/\(pool.activeCount) 个账号 · 7 日覆盖 \(pool.records)/\(pool.activeCount * 7) 个账号日")
                .foregroundStyle(.secondary)
            trend
            Text("按 \(pool.zone) 含今天的 7 个自然日统计。每日仅加总已知消耗，— 表示无记录。仅在余额和消耗齐全、日均大于零时估算，假设用量不变，不计到期和补充。")
                .foregroundStyle(.secondary)
            Divider()
            Text("已知最早到期积分 · 每账号仅一批，非全量").fontWeight(.semibold)
            HStack {
                metric("24 小时内", pool.expiring(hours: 24))
                metric("3 天内", pool.expiring(hours: 72))
                metric("7 天内", pool.expiring(hours: 168))
            }
            Text("各时段累计，不能相加。\(pool.active.filter { $0.quantity != nil }.count) 个账号有明确到期量。")
                .foregroundStyle(.secondary)
            discounts
        }
        .font(.caption)
        .monospacedDigit()
        .padding(14)
        .magpieCard()
    }

    private func metric(_ title: LocalizedStringKey, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(amount(value)).font(.subheadline.bold()).minimumScaleFactor(0.65).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var trend: some View {
        let maximum = max(1, pool.days.compactMap(\.used).max() ?? 0)
        return HStack(alignment: .bottom, spacing: 5) {
            ForEach(pool.days) { day in
                VStack(spacing: 4) {
                    Text(amount(day.used)).minimumScaleFactor(0.6).lineLimit(1)
                    Capsule().fill(MagpieTheme.accent)
                        .frame(height: day.used.map { max(2, 32 * ($0 / maximum)) } ?? 0)
                    Text(verbatim: String(day.id.suffix(5))).foregroundStyle(.secondary)
                    Text("\(day.records)/\(pool.activeCount)").foregroundStyle(.secondary)
                }
                .font(.caption2)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var discounts: some View {
        let entries = Set(pool.active.map { $0.quota.provider }).flatMap { models[$0] ?? [] }
        let transitions = Set(entries.flatMap { $0.peakHours?.creditTransitions ?? [] }).sorted()
        return DisclosureGroup("模型积分峰谷") {
            TimelineView(.explicit([Date.distantPast] + transitions)) { _ in
                let groups = Dictionary(grouping: entries, by: \.id)
                let now = Date()
                let known = groups.compactMapValues { list -> Bool? in
                    let states = Set(list.compactMap { $0.peakHours?.creditPeak(at: now) })
                    return states.count == 1 ? states.first : nil
                }
                if known.isEmpty {
                    Text("暂无模型积分时段数据").foregroundStyle(.secondary)
                } else {
                    ForEach(known.keys.sorted(), id: \.self) { model in
                        LabeledContent {
                            if known[model] == true { Text("高峰原价") } else { Text("积分五折") }
                        } label: { Text(verbatim: model) }
                    }
                }
            }
        }
    }
}

extension BuddyPool.Account {
    var status: String {
        switch health {
        case .disabled: String(localized: "已停用")
        case .login: String(localized: "待登录 · 未计入")
        case .resting: String(localized: "冷却中 · 未计入")
        case .queued: String(localized: "排队中 · 未计入")
        case .error: String(localized: "服务端报错 · 未计入")
        case .missing: String(localized: "合计数据不足 · 未计入")
        case .expired: String(localized: "已过有效期 · 请刷新")
        case .empty: String(localized: "积分已用完")
        case .available: String(localized: "有余额")
        }
    }

    var checkinText: String {
        switch checkin {
        case "claimed", "done": String(localized: "今日已签到")
        case "failed": String(localized: "今日签到失败")
        case "inactive": String(localized: "暂无签到活动")
        default: String(localized: "今日签到未知")
        }
    }
}
