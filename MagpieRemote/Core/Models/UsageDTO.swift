import Foundation

/// 整体用量统计摘要
struct UsageDTO: Codable, Sendable {
    var period: String?
    var since: String?
    var calls: Int?
    var errors: Int?
    var retried: Int?
    var canceled: Int?
    var input: Int?
    var output: Int?
    var cache_read: Int?
    var cache_write: Int?
    var reasoning: Int?
    var cost: Double?
    var unpriced: Int?
    var agents: [UsageGroupDTO]?
    var models: [UsageGroupDTO]?
    var accounts: [UsageGroupDTO]?
    var callerKeys: [UsageGroupDTO]?
    var path: String?

    var totalTokens: Int {
        (input ?? 0) + (output ?? 0) + (cache_read ?? 0)
    }

    func formattedCost(in currency: MagpieCurrency) -> String {
        currency.formatSummary(cost)
    }

    var formattedCost: String {
        formattedCost(in: .usd)
    }

    var formattedCalls: String {
        guard let calls else { return "0" }
        return NumberFormatter.localizedString(from: NSNumber(value: calls), number: .decimal)
    }

    static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000_000 {
            return String(format: "%.2f B", Double(count) / 1_000_000_000.0)
        } else if count >= 1_000_000 {
            return String(format: "%.2f M", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.1f K", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}

/// `GET /api/usage/traffic`：网关累计收发字节与进行中的请求数。
struct UsageTrafficDTO: Codable, Sendable {
    var up: Int64?
    var down: Int64?
    var requests: Int?
}

/// `POST /api/usage/requests/export` 的返回：服务器 Downloads 里的 CSV 路径。
struct UsageExportResultDTO: Codable, Sendable {
    var path: String?
    var rows: Int?
}

/// `POST /api/usage/plugin-action` 的返回。
struct UsagePluginActionResponseDTO: Codable, Sendable {
    var message: String?
    var url: String?
}

/// 配额项详情（`GET /api/usage/quotas`）。
///
/// 字段语义以 Mac 端 magpie 的插件约定为准：
/// - `windows[].used` 是 0–100 的百分比；缺省表示插件没给，不是 0%。
/// - `amount` / `limit` / `unit` 是窗口自身的计数（如 WorkBuddy 的 credits）。
/// - `runsOutAt` / `runsOut`：最早一批剩余额度（如 WorkBuddy 积分包）何时失效、失效多少。
/// 每个字段都容错解码：任一账号多出或改了类型的字段不会拖垮整张列表。
struct QuotaItemDTO: Codable, Sendable, Identifiable, Hashable {
    var provider: String
    var name: String
    var user: String?
    var icon: String?
    var plan: String?
    var balance: String?
    var error: String?
    var readAt: String?
    var readError: String?
    var windows: [QuotaWindowDTO]?
    var actions: [QuotaActionDTO]?
    var off: Bool?
    // 仅接受账号级显式布尔状态。缺省、提醒、模型级状态和估算原因都不能推断账号受限。
    var signedIn: Bool?
    var rest: Bool?
    var queued: Bool?
    var lastServedAt: String?
    var checkin: Checkin?
    var daily: Daily?
    var moreDaily: [Daily]?

    struct Checkin: Codable, Sendable, Hashable {
        var day: String?
        var outcome: String?
        var credit: Double?
    }

    struct Daily: Codable, Sendable, Hashable {
        struct Sample: Codable, Sendable, Hashable {
            var day: String
            var used: Double
        }
        var window: String?
        var days: [Sample]?
    }

    /// 只取合计窗口，月度积分和额外积分已包含在合计中。
    var creditHistory: [Daily.Sample] {
        guard let name = creditSummaryWindow?.name else { return [] }
        let series = [daily].compactMap { $0 } + (moreDaily ?? [])
        let days = series.first { $0.window == name }?.days ?? []
        return Array(days.sorted { $0.day > $1.day }.prefix(7))
    }

    /// 同一 Provider 可能有多个账号，账号名必须参与标识，否则 ForEach 会收到重复 ID。
    var id: String { "\(provider)-\(name)-\(user ?? "")" }

    enum CodingKeys: String, CodingKey {
        case provider, name, user, icon, plan, balance, error, readAt, readError, windows, actions
        case off, signedIn, rest, queued, lastServedAt, checkin, daily, moreDaily
    }

    init(
        provider: String,
        name: String,
        user: String? = nil,
        icon: String? = nil,
        plan: String? = nil,
        balance: String? = nil,
        error: String? = nil,
        readAt: String? = nil,
        readError: String? = nil,
        windows: [QuotaWindowDTO]? = nil
    ) {
        self.provider = provider
        self.name = name
        self.user = user
        self.icon = icon
        self.plan = plan
        self.balance = balance
        self.error = error
        self.readAt = readAt
        self.readError = readError
        self.windows = windows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = (try? c.decode(String.self, forKey: .provider)) ?? ""
        name = (try? c.decode(String.self, forKey: .name)) ?? provider
        user = QuotaDecoding.string(c, .user)
        icon = QuotaDecoding.string(c, .icon)
        plan = QuotaDecoding.string(c, .plan)
        balance = QuotaDecoding.string(c, .balance)
        error = QuotaDecoding.string(c, .error)
        readAt = QuotaDecoding.time(c, .readAt)
        readError = QuotaDecoding.string(c, .readError)
        off = try? c.decodeIfPresent(Bool.self, forKey: .off)
        signedIn = try? c.decodeIfPresent(Bool.self, forKey: .signedIn)
        rest = try? c.decodeIfPresent(Bool.self, forKey: .rest)
        queued = try? c.decodeIfPresent(Bool.self, forKey: .queued)
        lastServedAt = QuotaDecoding.time(c, .lastServedAt)
        checkin = try? c.decodeIfPresent(Checkin.self, forKey: .checkin)
        daily = try? c.decodeIfPresent(Daily.self, forKey: .daily)
        moreDaily = (try? c.decode([QuotaDecoding.Lossy<Daily>].self, forKey: .moreDaily))?.compactMap(\.value)
        actions = try? c.decodeIfPresent([QuotaActionDTO].self, forKey: .actions)
        if let raw = try? c.decodeIfPresent([QuotaDecoding.Lossy<QuotaWindowDTO>].self, forKey: .windows) {
            windows = raw.compactMap(\.value)
        } else {
            windows = nil
        }
    }

    /// 卡片头部的积分摘要：优先「Total credits」，否则唯一的积分窗口。
    var creditSummaryWindow: QuotaWindowDTO? {
        let credits = (windows ?? []).filter(\.isCreditCount)
        if let total = credits.first(where: { $0.name.lowercased().contains("total") }) { return total }
        return credits.count == 1 ? credits.first : nil
    }

    /// 没有任何可展示的额度数据（读取失败或尚未读到）。
    var hasNoData: Bool {
        (windows ?? []).isEmpty && (balance ?? "").isEmpty
    }

    struct QuotaActionDTO: Codable, Sendable, Identifiable, Hashable {
        var id: String
        var label: String
        var confirm: String?
    }

    struct QuotaWindowDTO: Codable, Sendable, Identifiable, Hashable {
        var name: String
        /// 0–100 的百分比；nil 表示未知。
        var used: Double?
        var remaining: Double?
        var resetsAt: String?
        var startsAt: String?
        /// 窗口周期（秒）。
        var period: Int64?
        var display: String?
        /// 已用数量（单位见 `unit`）。
        var amount: Double?
        var limit: Double?
        var unit: String?
        /// 无总量的预付余额（单位见 `unit`）。
        var balance: Double?
        /// 最早一批剩余额度失效的时间与数量。
        var runsOutAt: String?
        var runsOut: Double?
        /// 用完也不会停用账号。
        var aside: Bool?

        var text: Bool?
        var balanceText: String?
        var marker: Double?
        var credits: Bool?
        var forModels: [String]?

        /// 钱包/积分型余额窗口（`Balance` 或 `BalanceText` 有值时直接显示余额而非 0% 进度条，c0c382e1）。
        var isWalletWindow: Bool {
            balance != nil || !(balanceText ?? "").isEmpty
        }

        var formattedWalletBalance: String? {
            if let balanceText, !balanceText.isEmpty { return balanceText }
            guard let balance else { return nil }
            let nf = NumberFormatter()
            nf.numberStyle = .decimal
            nf.maximumFractionDigits = abs(balance.rounded() - balance) < 0.005 ? 0 : 2
            let numStr = nf.string(from: NSNumber(value: balance)) ?? String(format: "%.2f", balance)
            if let unit, !unit.isEmpty {
                if unit == "$" || unit == "¥" || unit == "€" {
                    return "\(unit)\(numStr)"
                }
                return "\(numStr) \(unit)"
            }
            return numStr
        }

        var id: String { name }

        enum CodingKeys: String, CodingKey {
            case name, used, remaining, resetsAt, startsAt, period, display, amount, limit, unit
            case balance, runsOutAt, runsOut, aside, text, balanceText, marker, credits, forModels
        }

        init(
            name: String,
            used: Double? = nil,
            remaining: Double? = nil,
            resetsAt: String? = nil,
            startsAt: String? = nil,
            period: Int64? = nil,
            display: String? = nil,
            amount: Double? = nil,
            limit: Double? = nil,
            unit: String? = nil,
            balance: Double? = nil,
            runsOutAt: String? = nil,
            runsOut: Double? = nil,
            aside: Bool? = nil
        ) {
            self.name = name
            self.used = used
            self.remaining = remaining
            self.resetsAt = resetsAt
            self.startsAt = startsAt
            self.period = period
            self.display = display
            self.amount = amount
            self.limit = limit
            self.unit = unit
            self.balance = balance
            self.runsOutAt = runsOutAt
            self.runsOut = runsOut
            self.aside = aside
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // 没有名字的窗口无法展示，交给 Lossy 丢弃
            name = try c.decode(String.self, forKey: .name)
            used = QuotaDecoding.number(c, .used)
            remaining = QuotaDecoding.number(c, .remaining)
            period = QuotaDecoding.number(c, .period).flatMap { Int64(exactly: $0.rounded()) }
            resetsAt = QuotaDecoding.time(c, .resetsAt)
            startsAt = QuotaDecoding.time(c, .startsAt)
            display = QuotaDecoding.string(c, .display)
            amount = QuotaDecoding.number(c, .amount)
            limit = QuotaDecoding.number(c, .limit)
            unit = QuotaDecoding.string(c, .unit)
            balance = QuotaDecoding.number(c, .balance)
            runsOutAt = QuotaDecoding.time(c, .runsOutAt)
            runsOut = QuotaDecoding.number(c, .runsOut)
            text = try? c.decodeIfPresent(Bool.self, forKey: .text)
            balanceText = QuotaDecoding.string(c, .balanceText)
            marker = QuotaDecoding.number(c, .marker)
            credits = try? c.decodeIfPresent(Bool.self, forKey: .credits)
            forModels = try? c.decodeIfPresent([String].self, forKey: .forModels)
            aside = try? c.decodeIfPresent(Bool.self, forKey: .aside)
        }

        /// 周期的短标签，如「5h」「7d」。
        /// 服务端的周期可能差一秒不到整数（WorkBuddy 的 30 天是 2591999 秒），按 1% 容差归到整单位。
        var periodLabel: String? {
            guard let period, period > 0 else { return nil }
            let seconds = Double(period)
            for (unit, suffix) in [(86400.0, "d"), (3600.0, "h"), (60.0, "m")] {
                let count = (seconds / unit).rounded()
                if count >= 1, abs(seconds - count * unit) <= unit * 0.01 {
                    return "\(Int(count))\(suffix)"
                }
            }
            return period >= 60 ? "\(period / 60)m" : "\(period)s"
        }

        // MARK: 百分比

        /// 是否给出了占比（`used` 缺省表示未知）。
        var hasPercent: Bool { used != nil }

        /// 已用百分比，0–100。服务端约定 `used` 本身就是百分比，不能按小数放大。
        var percentUsed: Double {
            guard let used, used.isFinite else { return 0 }
            return min(max(used, 0), 100)
        }

        /// 极小占比也要可读：0.09% 不能显示成 0%，更不能显示成 9%。
        var percentText: String { percentText(showLeft: false) }

        func percentText(showLeft: Bool) -> String {
            guard hasPercent else { return "—" }
            let p = showLeft ? 100 - percentUsed : percentUsed
            if p == 0 { return "0%" }
            if p < 0.1 { return "<0.1%" }
            if p < 10 { return String(format: "%.1f%%", p) }
            return String(format: "%.0f%%", p)
        }

        // MARK: 计数（积分）

        /// 按数量计的窗口（有总量），如 WorkBuddy credits。
        var isCreditCount: Bool {
            guard let limit, limit > 0 else { return false }
            return credits == true || (unit ?? "").lowercased() == "credits"
        }

        /// 已用数量：优先服务端给的 `amount`，否则用百分比折算。
        var usedAmount: Double? {
            if let amount { return amount }
            guard let limit, limit > 0, let used else { return nil }
            return limit * min(max(used, 0), 100) / 100
        }

        /// 剩余数量。
        var leftAmount: Double? {
            guard let limit, limit > 0, let usedAmount else { return nil }
            return max(limit - usedAmount, 0)
        }

        /// 本地化的单位名。
        var unitLabel: String {
            switch (unit ?? "").lowercased() {
            case "credits", "credit": return String(localized: "积分")
            case "tokens", "token": return "Token"
            case "": return ""
            default: return unit ?? ""
            }
        }

        /// 「已用 / 总量」，如「6.04 / 6,835」。没有总量时退回服务端的 `display`。
        var countText: String? {
            if let limit, limit > 0, let usedAmount, isCreditCount {
                return "\(QuotaFormat.amount(usedAmount)) / \(QuotaFormat.amount(limit))"
            }
            if let formattedWalletBalance { return formattedWalletBalance }
            if let display, !display.isEmpty, display.lowercased() != "unknown" { return display }
            return nil
        }

        /// 窗口名中文化（WorkBuddy 的几种积分窗口）；其他窗口保持原名。
        var displayName: String {
            switch name.lowercased() {
            case "credits": return String(localized: "月度积分")
            case "extra credits": return String(localized: "额外积分")
            case "total credits": return String(localized: "积分合计")
            default:
                if name.hasSuffix(" tokens (est.)") {
                    let model = name.dropLast(" tokens (est.)".count)
                    return String(localized: "\(String(model)) Token（估算）")
                }
                return name
            }
        }

        /// 将要失效的额度（积分包到期），过期时间已过则忽略。
        var expiringSoon: (amount: Double, date: Date)? {
            guard let runsOut, runsOut > 0, let date = QuotaFormat.date(runsOutAt), date > Date() else { return nil }
            return (runsOut, date)
        }
    }
}

/// 配额字段的容错解码。
enum QuotaDecoding {
    struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    static func string<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> String? {
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return s }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return QuotaFormat.amount(d) }
        return nil
    }

    static func number<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return d }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Double(s) }
        return nil
    }

    /// 时间可能是 ISO 字符串，也可能是毫秒时间戳；统一转成 ISO 字符串。
    static func time<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> String? {
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return s }
        if let ms = try? c.decodeIfPresent(Double.self, forKey: key) {
            return SharedFormatters.isoBasic.string(from: Date(timeIntervalSince1970: ms / 1000))
        }
        return nil
    }
}

/// 配额数字与时间的展示格式。
enum QuotaFormat {
    /// 整数不带小数，小数最多两位，带千分位：6835 → "6,835"，6828.96 → "6,828.96"。
    /// 不对大数取整：剩余积分四舍五入会多报额度。
    static func amount(_ value: Double) -> String {
        SharedFormatters.decimal2.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    static func date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let d = SharedFormatters.parseISO(raw) { return d }
        if let ms = Double(raw) { return Date(timeIntervalSince1970: ms / 1000) }
        return nil
    }

    /// 本地时间的短格式：同年省略年份，如「11/30 23:59」。
    static func shortDate(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        let sameYear = cal.component(.year, from: date) == cal.component(.year, from: now)
        return (sameYear ? SharedFormatters.localShort : SharedFormatters.localShortWithYear).string(from: date)
    }

    /// 原始时间字符串转短格式，解析失败时原样返回。
    static func shortDate(_ raw: String) -> String {
        guard let d = date(raw) else { return raw }
        return shortDate(d)
    }
}

// MARK: - Overview 分组
/// `/api/usage` 的 agents / models / accounts / callerKeys 行。
/// upstream `usage.Rates`：2% 步长对数直方图，用于计算中位输出速度（`Totals.Speed`）。
struct UsageRatesDTO: Codable, Sendable, Hashable {
    var s: [String: Int]?
    var f: [String: Int]?

    /// 对齐 upstream `speedHist.median()`（`histStep = 1.02`, `histZero = 400`）。
    static func median(of hist: [String: Int]?) -> Double? {
        guard let hist, !hist.isEmpty else { return nil }
        let bins = hist.compactMap { (k, v) -> (bin: Int, count: Int)? in
            guard let b = Int(k), v > 0 else { return nil }
            return (b, v)
        }.sorted { $0.bin < $1.bin }
        let total = bins.reduce(0) { $0 + $1.count }
        guard total > 0 else { return nil }
        let lo = (total - 1) / 2
        let hi = total / 2
        let histLog = log(1.02)
        var seen = 0
        var sum = 0.0
        var got = 0
        for item in bins {
            let next = seen + item.count
            let val = exp((Double(item.bin) - 400.0 + 0.5) * histLog)
            if lo >= seen && lo < next {
                sum += val
                got += 1
            }
            if hi >= seen && hi < next {
                sum += val
                got += 1
            }
            seen = next
        }
        return got > 0 ? sum / Double(got) : nil
    }
}

struct UsageGroupDTO: Codable, Sendable, Identifiable {
    var rawID: String?
    var name: String?
    var sub: String?
    var icon: String?
    var model: String?
    var provider: String?
    var account: String?
    var callerKeyId: String?
    var calls: Int?
    var input: Int?
    var output: Int?
    var cacheRead: Int?
    var cacheWrite: Int?
    var cost: Double?
    var unpriced: Int?
    var tokens: Int?
    var tps: Double?
    var decodeMs: Int64?
    var decodeOut: Int?
    var decodeN: Int?
    var rates: UsageRatesDTO?
    var last: String?

    var id: String {
        [rawID, name, model, account, callerKeyId, provider]
            .compactMap { $0 }
            .joined(separator: "|")
    }

    var totalTokens: Int {
        tokens ?? ((input ?? 0) + (output ?? 0) + (cacheRead ?? 0) + (cacheWrite ?? 0))
    }

    /// 缓存命中率（`cache_read / (cache_read + input)`）；上游在调用 ≥ 5 次且命中率 < 50% 时标红（dc1b73a9）。
    var cacheHitRate: Double? {
        let read = cacheRead ?? 0
        let inp = input ?? 0
        let sum = read + inp
        guard sum > 0 else { return nil }
        return Double(read) / Double(sum)
    }

    var isLowCacheHit: Bool {
        guard (calls ?? 0) >= 5, let rate = cacheHitRate else { return false }
        return rate < 0.5
    }

    /// 对齐 upstream `usage.Totals.Speed()`：优先使用单条精确值或 2% 直方图中位速度。
    var effectiveTPS: Double? {
        if let tps, tps > 0 { return tps }
        if decodeN == 1, let ms = decodeMs, ms > 0, let out = decodeOut, out > 0 {
            return Double(out) / (Double(ms) / 1000.0)
        }
        if let med = UsageRatesDTO.median(of: rates?.s), med > 0 {
            return med
        }
        if let ms = decodeMs, ms > 0, let out = decodeOut, out > 0 {
            return Double(out) / (Double(ms) / 1000.0)
        }
        return nil
    }

    var displayName: String {
        if let name, !name.isEmpty { return name }
        if let model, !model.isEmpty { return model }
        if let account, !account.isEmpty { return account }
        return rawID ?? "—"
    }

    func formattedCost(in currency: MagpieCurrency) -> String {
        currency.formatDetail(cost)
    }

    var formattedCost: String {
        formattedCost(in: .usd)
    }

    enum CodingKeys: String, CodingKey {
        case rawID = "id"
        case name, sub, icon, model, provider, account, callerKeyId
        case calls, input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case cost, unpriced, tokens, tps, rates, last
        case decodeMs = "decode_ms"
        case decodeOut = "decode_out"
        case decodeN = "decode_n"
    }
}

// MARK: - Requests 账本
struct UsageModelSpeedDTO: Codable, Sendable, Identifiable, Hashable {
    var model: String
    var name: String?
    var requests: Int?
    var tps: Double?
    var tpsN: Int?
    var ttftMs: Int64?

    var id: String { model }
    var displayName: String { (name?.isEmpty == false) ? name! : model }

    enum CodingKeys: String, CodingKey {
        case model, name, requests, tps
        case tpsN = "tps_n"
        case ttftMs = "ttft_ms"
    }
}

struct UsageProviderSpeedDTO: Codable, Sendable, Identifiable, Hashable {
    var model: String
    var name: String?
    var provider: String
    var providerName: String?
    var icon: String?
    var requests: Int?
    var tps: Double?
    var tpsN: Int?
    var ttftMs: Int64?
    var tries: Int?
    var failed: Int?
    var swapped: Int?

    var id: String { "\(model)|\(provider)" }
    var displayName: String { (name?.isEmpty == false) ? name! : model }
    var displayProvider: String { (providerName?.isEmpty == false) ? providerName! : provider }

    enum CodingKeys: String, CodingKey {
        case model, name, provider
        case providerName = "provider_name"
        case icon, requests, tps
        case tpsN = "tps_n"
        case ttftMs = "ttft_ms"
        case tries, failed, swapped
    }
}

struct UsageToolCallsDTO: Codable, Sendable, Identifiable, Hashable {
    var server: String
    var tool: String
    var calls: Int
    var failed: Int?
    var last: String?
    var perDay: Double?

    var id: String { "\(server)|\(tool)" }

    enum CodingKeys: String, CodingKey {
        case server, tool, calls, failed, last
        case perDay = "per_day"
    }
}

struct UsageLedgerDTO: Codable, Sendable {
    var rows: [UsageLedgerRowDTO]?
    var total: Int?
    var offset: Int?
    var bucket: String?
    var day: String?
    var period: String?
    var calls: Int?
    var input: Int?
    var output: Int?
    var cacheRead: Int?
    var cacheWrite: Int?
    var cost: Double?
    var unpriced: Int?
    var agents: [UsageNamedDTO]?
    var providers: [UsageNamedDTO]?
    var accounts: [UsageAccountDTO]?
    var callerKeys: [UsageGroupDTO]?
    var speeds: [UsageModelSpeedDTO]?
    var providerSpeeds: [UsageProviderSpeedDTO]?
    var tools: [UsageToolCallsDTO]?
    /// 远端 magpie 计算机状态（`#6211`）与会话标签汇总。
    var remotes: [UsageRemoteStateDTO]?
    var labels: [SessionLabelCountDTO]?

    enum CodingKeys: String, CodingKey {
        case rows, total, offset, bucket, day, period
        case calls, input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case cost, unpriced, agents, providers, accounts, callerKeys
        case speeds
        case providerSpeeds = "provider_speeds"
        case tools, remotes, labels
    }
}

struct UsageRemoteStateDTO: Codable, Sendable, Identifiable, Hashable {
    var provider: String
    var name: String
    var key: String?
    var computer: String?
    var state: String
    var at: String?
    var reading: Bool?

    var id: String { provider }
}

struct UsageLedgerRowDTO: Codable, Sendable, Identifiable {
    var routeId: Int64?
    var time: String?
    var agent: String?
    var agentName: String?
    var icon: String?
    var provider: String?
    var providerName: String?
    var model: String?
    var requested: String?
    /// 实际发往上游厂商的模型 ID（upstream `usage.Record.Wire`）。
    var wire: String?
    var session: String?
    var input: Int?
    var output: Int?
    var cacheRead: Int?
    var cacheWrite: Int?
    var cost: Double?
    var priced: Bool?
    var status: Int?
    var upstreamStatus: Int?
    var usageUnknown: Bool?
    var askedEffort: String?
    var requestType: String?
    var tierSent: String?
    var tierServed: String?
    var error: String?
    var millis: Int64?
    var ttft: Int64?
    var source: String?
    var callerKeyId: String?
    var callerKeyLabel: String?
    var access: String?
    var canceled: Bool?
    var labels: [String]?
    var title: String?

    var id: String {
        "\(routeId ?? 0)-\(time ?? "")-\(model ?? "")-\(input ?? 0)"
    }

    var isError: Bool {
        (!(error ?? "").isEmpty && canceled != true)
            || ((status ?? 0) >= 400 && canceled != true)
    }

    var totalTokens: Int {
        (input ?? 0) + (output ?? 0) + (cacheRead ?? 0) + (cacheWrite ?? 0)
    }

    /// 闪电标数量：1 = Fast / Priority，2 = Ultrafast，0 = 非加速或仅请求未实际发送。
    var fastBoltCount: Int {
        let sent = (tierSent ?? "").lowercased()
        let served = (tierServed ?? "").lowercased()
        if sent == "ultrafast" || served == "ultrafast" { return 2 }
        if sent == "priority" || sent == "fast" || served == "priority" || served == "fast" { return 1 }
        return 0
    }

    var displayAgent: String { agentName ?? agent ?? "—" }

    var displayProvider: String { providerName ?? provider ?? "—" }

    func formattedCost(in currency: MagpieCurrency) -> String {
        currency.formatDetail(cost)
    }

    var formattedCost: String {
        formattedCost(in: .usd)
    }

    enum CodingKeys: String, CodingKey {
        case routeId = "route_id"
        case time = "t"
        case agent, agentName, icon, provider, providerName, model
        case requested = "req"
        case wire
        case session
        case input = "in"
        case output = "out"
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case cost, priced, status
        case upstreamStatus = "upstream_status"
        case usageUnknown = "usage_unknown"
        case askedEffort = "asked_effort"
        case requestType = "request_type"
        case tierSent = "tier_sent"
        case tierServed = "tier_served"
        case error = "err"
        case millis = "ms"
        case ttft = "ttft_ms"
        case source
        case callerKeyId, callerKeyLabel, access, canceled
        case labels, title
    }
}

/// `GET /api/usage/recap?year=` 年度回顾报告（`usageapi.Recap`）。
struct UsageRecapDTO: Codable, Sendable, Hashable {
    var year: Int?
    var from: String?
    var to: String?
    var years: [Int]?
    var calls: Int?
    var input: Int?
    var output: Int?
    var cacheRead: Int?
    var cacheWrite: Int?
    var reasoning: Int?
    var cost: Double?
    var days: Int?
    var busiest: UsageRecapDayDTO?
    var models: [UsageRecapShareDTO]?
    var agents: [UsageRecapShareDTO]?
    var providers: [UsageRecapShareDTO]?

    var totalTokens: Int {
        (input ?? 0) + (output ?? 0) + (cacheRead ?? 0) + (cacheWrite ?? 0)
    }

    enum CodingKeys: String, CodingKey {
        case year, from, to, years, calls, input, output
        case cacheRead = "cache_read"
        case cacheWrite = "cache_write"
        case reasoning, cost, days, busiest, models, agents, providers
    }
}

struct UsageRecapDayDTO: Codable, Sendable, Hashable {
    var day: String?
    var date: String?
    var calls: Int?
    var tokens: Int?
    var cost: Double?

    var displayDate: String { day ?? date ?? "—" }
}

struct UsageRecapShareDTO: Codable, Sendable, Identifiable, Hashable {
    var id: String?
    var name: String?
    var icon: String?
    var calls: Int?
    var tokens: Int?
    var cost: Double?
    var share: Double?

    var stableID: String { id ?? name ?? UUID().uuidString }
    var displayName: String { (name?.isEmpty == false ? name! : (id ?? "—")) }
}

/// `GET /api/usage/spendcaps` API Key 花费上限与提供商预算卡片（`spendCap`）。
struct SpendCapCardDTO: Codable, Sendable, Identifiable, Hashable {
    var id: String
    var provider: String
    var name: String
    var icon: String?
    var key: String?
    var period: String?
    var amount: Double?
    var currency: String?
    var spent: Double?
    var used: Int64?
    var reset: String?
    var held: Bool?
    var unknown: Bool?

    var ratio: Double {
        guard let amount, amount > 0, let spent else { return 0 }
        return min(max(spent / amount, 0), 1.5)
    }
}

/// `POST /api/warm-all` 的返回：每个账号的一键预热结果。
struct WarmAllResponseDTO: Codable, Sendable {
    var results: [WarmAllResultDTO]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.results = (try? c.decode([WarmAllResultDTO].self, forKey: .results)) ?? []
    }

    enum CodingKeys: String, CodingKey { case results }
}

struct WarmAllResultDTO: Codable, Sendable, Identifiable, Hashable {
    var user: String
    var skip: String?
    var error: String?

    var id: String { user }

    var isWarmed: Bool { (skip ?? "").isEmpty && (error ?? "").isEmpty }
}

struct UsageNamedDTO: Codable, Sendable, Identifiable {
    var id: String
    var name: String?
    var icon: String?

    var displayName: String { (name?.isEmpty == false ? name! : id) }
}

struct UsageAccountDTO: Codable, Sendable, Identifiable {
    var id: String
    var name: String?
    var providers: [String]?

    var displayName: String { (name?.isEmpty == false ? name! : id) }
}

/// `GET /api/usage/quotas/history` 单账号配额历史（upstream `provider.QuotaHistory`）。
struct QuotaHistoryDTO: Codable, Sendable, Identifiable, Hashable {
    var provider: String
    var user: String?
    var lines: [QuotaHistoryLineDTO]?

    var id: String { "\(provider)-\(user ?? "")" }
}

struct QuotaHistoryLineDTO: Codable, Sendable, Identifiable, Hashable {
    var name: String
    var points: [QuotaHistoryPointDTO]?

    var id: String { name }
}

struct QuotaHistoryPointDTO: Codable, Sendable, Hashable {
    var at: String?
    var left: Double?

    /// 上游 `QuotaPoint.Left` 已是 0–100 剩余百分比，直接裁剪，不做 0–1 缩放。
    var percentLeft: Double? {
        left.map { min(max($0, 0.0), 100.0) }
    }
}

// MARK: - Heatmap
struct UsageHeatmapDTO: Codable, Sendable {
    var from: String?
    var to: String?
    var days: [UsageHeatDayDTO]?

    enum CodingKeys: String, CodingKey { case from, to, days }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.from = try? c.decodeIfPresent(String.self, forKey: .from)
        self.to = try? c.decodeIfPresent(String.self, forKey: .to)
        self.days = (try? c.decode([UsageHeatDayDTO].self, forKey: .days)) ?? []
    }
}

struct UsageHeatDayDTO: Codable, Sendable, Identifiable {
    var date: String
    var calls: Int?
    var tokens: Int?
    var cost: Double?
    var unpriced: Int?

    var id: String { date }
}

// MARK: - Context
struct UsageContextDTO: Codable, Sendable {
    var days: Int?
    var agents: [UsageContextAgentDTO]?

    enum CodingKeys: String, CodingKey { case days, agents }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.days = try? c.decodeIfPresent(Int.self, forKey: .days)
        self.agents = (try? c.decode([UsageContextAgentDTO].self, forKey: .agents)) ?? []
    }
}

struct UsageContextAgentDTO: Codable, Sendable, Identifiable {
    var agent: String
    var requests: Int?
    var sessions: Int?
    var errors: Int?
    var calls: Int?
    var median: Int?
    var p90: Int?
    var baseline: Int?
    var window: Int?
    var cache: Double?
    var growth: Int?
    var peakFill: Double?
    var compacts: Int?
    var score: Int?
    var models: [String]?
    var tags: [UsageContextTagDTO]?
    var latestId: Int64?

    var id: String { agent }

    enum CodingKeys: String, CodingKey {
        case agent, requests, sessions, errors, calls, median, p90, baseline, window
        case cache, growth, peakFill, compacts, score, models, tags, latestId
    }
}

struct UsageContextTagDTO: Codable, Sendable, Identifiable, Hashable {
    var key: String
    var tone: String?
    var value: Double?

    var id: String { key + (tone ?? "") }
}


