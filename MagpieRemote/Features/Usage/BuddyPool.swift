import Foundation

enum BuddyKind: String, CaseIterable {
    case standard = "WorkBuddy"
    case ai = "WorkBuddy AI"

    static func identify(_ value: String) -> Self? {
        switch value.lowercased().filter({ !" -_".contains($0) }) {
        case "workbuddy": .standard
        case "workbuddyai": .ai
        default: nil
        }
    }
}

extension QuotaItemDTO {
    var buddyKind: BuddyKind? { BuddyKind.identify(provider) ?? BuddyKind.identify(name) }
}

struct BuddyPool: Identifiable {
    enum Order: CaseIterable { case original, balance, expiry, issue }
    enum Health { case disabled, login, resting, queued, error, missing, expired, empty, available }
    struct Day: Identifiable {
        let id: String
        let used: Double?
        let records: Int
    }
    struct Account {
        let quota: QuotaItemDTO
        let health: Health
        let balance: Double?
        let expiry: Date?
        let quantity: Double?
        let history: [String: Double]
        let checkin: String?

        init(_ quota: QuotaItemDTO, now: Date, today: String, conflict: Bool = false) {
            self.quota = quota
            checkin = !conflict && quota.checkin?.day == today ? quota.checkin?.outcome : nil
            let windows = (quota.windows ?? []).filter { $0.isCreditCount || $0.unit?.lowercased() == "credits" || $0.credits == true }
            let totals = windows.filter { Self.isTotal($0.name) }
            let total = totals.first
            let series = ([quota.daily].compactMap { $0 } + (quota.moreDaily ?? []))
                .filter { Self.isTotal($0.window ?? "") }.flatMap { $0.days ?? [] }
            history = Dictionary(grouping: conflict ? [] : series, by: \.day).compactMapValues { samples in
                guard let value = samples.first?.used, value.isFinite, value >= 0,
                      samples.allSatisfy({ $0.used == value }) else { return nil }
                return value
            }

            // 同一批在合计和子窗口重复上报。只接受最早一批，冲突数量不推算。
            let dated = windows.compactMap { window -> (Date, Double?)? in
                guard let date = QuotaFormat.date(window.runsOutAt), date.timeIntervalSince1970.isFinite,
                      window.runsOut != 0 else { return nil }
                return (date, window.runsOut)
            }
            let earliest = dated.map(\.0).min()
            let quantities = Set(dated.filter { $0.0 == earliest }.compactMap(\.1))
            let value = total.flatMap { window -> Double? in
                guard totals.allSatisfy({ $0.limit == window.limit && $0.amount == window.amount && $0.used == window.used }),
                      let limit = window.limit, limit.isFinite, limit > 0,
                      window.used.map({ (0...100).contains($0) }) ?? true,
                      window.used != 100 || window.amount == nil || window.amount == limit,
                      let used = window.amount ?? (window.used == 0 ? 0 : (window.used == 100 ? limit : nil)), used.isFinite, used >= 0, used <= limit else { return nil }
                return limit - used
            }
            if quota.off == true {
                health = .disabled
            } else if quota.signedIn == false || quota.error == "sign in again" {
                health = .login
            } else if !(quota.error ?? "").isEmpty || !(quota.readError ?? "").isEmpty {
                health = .error
            } else if quota.rest == true {
                health = .resting
            } else if quota.queued == true {
                health = .queued
            } else if conflict || value == nil || windows.contains(where: { ($0.runsOut ?? 0) > 0 && QuotaFormat.date($0.runsOutAt) == nil }) {
                health = .missing
            } else if earliest.map({ $0 <= now }) == true || QuotaFormat.date(total?.resetsAt).map({ $0 <= now }) == true {
                health = .expired
            } else {
                health = value == 0 ? .empty : .available
            }
            balance = health == .available || health == .empty ? value : nil
            expiry = balance == nil ? nil : earliest
            if quantities.count == 1, let count = quantities.first, count > 0, count <= (balance ?? 0) {
                quantity = count
            } else {
                quantity = nil
            }
        }

        private static func isTotal(_ name: String) -> Bool {
            name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "total credits"
        }
    }

    let id: BuddyKind
    let accounts: [Account]
    let days: [Day]
    let now: Date
    let zone: String
    var active: [Account] { accounts.filter { $0.health != .disabled } }
    var activeCount: Int { active.count }
    var validCount: Int { active.compactMap(\.balance).count }
    var claimed: Int { active.filter { $0.checkin == "claimed" || $0.checkin == "done" }.count }
    var balance: Double? { Self.sum(active.compactMap(\.balance)) }
    var records: Int { days.reduce(0) { $0 + $1.records } }
    var subtotal: Double? { Self.sum(days.compactMap(\.used)) }
    var week: Double? { records == activeCount * 7 ? subtotal : nil }
    var average: Double? { week.map { $0 / 7 } }
    var daysLeft: Double? {
        guard validCount == activeCount, let balance, let average, average > 0 else { return nil }
        let estimate = balance / average
        return estimate.isFinite ? estimate : nil
    }

    private static func sum(_ values: [Double]) -> Double? {
        let sum = values.reduce(0, +)
        return !values.isEmpty && sum.isFinite ? sum : nil
    }

    func expiring(hours: Int) -> Double? {
        let end = now.addingTimeInterval(Double(hours) * 3600)
        let known = active.filter { $0.quantity != nil }
        guard !known.isEmpty else { return nil }
        return Self.sum(known.map { ($0.expiry ?? .distantFuture) <= end ? ($0.quantity ?? 0) : 0 })
    }

    func sorted(_ order: Order) -> [Account] {
        accounts.sorted { a, b in
            if (a.health == .disabled) != (b.health == .disabled) { return b.health == .disabled }
            switch order {
            case .original: return false
            case .balance: return (a.balance ?? -1) > (b.balance ?? -1)
            case .expiry: return (a.expiry ?? .distantFuture) < (b.expiry ?? .distantFuture)
            case .issue:
                func rank(_ account: Account) -> Int {
                    switch account.health {
                    case .login, .error: 0
                    case .resting, .queued: 1
                    case .missing, .expired: 1
                    case .empty: 2
                    default: account.checkin == "failed" ? 3 : 4
                    }
                }
                return rank(a) < rank(b)
            }
        }
    }

    static func make(_ quotas: [QuotaItemDTO], now: Date, timeZone: String) -> [Self] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone) ?? .current
        let dates = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }.map { date in
            String(format: "%04d-%02d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date), calendar.component(.day, from: date))
        }
        return BuddyKind.allCases.compactMap { kind in
            let rows = quotas.filter { $0.buddyKind == kind }
            guard !rows.isEmpty, let today = dates.last else { return nil }
            struct Key: Hashable { let provider: String; let user: String }
            let groups = Dictionary(grouping: rows) { Key(provider: $0.provider, user: $0.user ?? "") }
            var seen = Set<Key>()
            let accounts = rows.compactMap { row -> Account? in
                let key = Key(provider: row.provider, user: row.user ?? "")
                guard seen.insert(key).inserted else { return nil }
                return Account(row, now: now, today: today, conflict: groups[key]?.contains(where: { $0 != row }) == true)
            }
            let enabled = accounts.filter { $0.health != .disabled }
            let days = dates.map { date in
                let amounts = enabled.compactMap { $0.history[date] }
                return Day(id: date, used: sum(amounts), records: amounts.count)
            }
            return Self(id: kind, accounts: accounts, days: days, now: now, zone: calendar.timeZone.identifier)
        }
    }
}
