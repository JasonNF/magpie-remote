import SwiftUI

extension GatewayRouteDTO {
    /// 同一账号可能同时候选多个模型，供应商名称也可能被多个账号共用。
    func seatIndex(for attempt: GatewayTryDTO) -> Int? {
        guard let id = attempt.id, !id.isEmpty, let order else { return nil }
        let matches = order.indices.filter { order[$0].id == id }
        if let model = attempt.model, !model.isEmpty {
            let exact = matches.filter { order[$0].model == model }
            if exact.count == 1 { return exact.first }
            if matches.count == 1, let i = matches.first, order[i].model?.isEmpty == false { return nil }
        }
        return matches.count == 1 ? matches.first : nil
    }

    var winningSeatIndex: Int? {
        guard isSuccess, let winner = tries?.last(where: \.isSuccessful) else { return nil }
        return seatIndex(for: winner)
    }
}

enum RouteFailure: Equatable {
    case authentication, forbidden, balance, queue, rateLimit, plugin, timeout, upstream, other

    static func classify(status: Int?, fail: String?, message: String?) -> Self? {
        let code = fail?.lowercased() ?? ""
        let detail = message?.lowercased() ?? ""
        if code == "plugin_runtime" { return .plugin }
        if status == 401 { return .authentication }
        if status == 403 { return .forbidden }
        if status == 402 || ["insufficient_quota", "insufficient_balance", "no_credits"].contains(code) || detail.contains("insufficient balance") || detail.contains("余额不足") { return .balance }
        if status == 429 && detail.contains("queue.waiting.title") { return .queue }
        if status == 429 || code == "rate_limit" { return .rateLimit }
        if status == 408 || status == 504 || code.contains("timeout") || detail.contains("timed out") || detail.contains("deadline exceeded") { return .timeout }
        if (status ?? 0) >= 500 { return .upstream }
        if (status ?? 0) >= 400 || !code.isEmpty || !detail.isEmpty { return .other }
        return nil
    }

    var label: String {
        switch self {
        case .authentication: String(localized: "身份验证失败")
        case .forbidden: String(localized: "访问被拒绝")
        case .balance: String(localized: "余额或额度不足")
        case .queue: String(localized: "模型排队中")
        case .rateLimit: String(localized: "请求受限")
        case .plugin: String(localized: "插件运行环境未就绪")
        case .timeout: String(localized: "请求超时")
        case .upstream: String(localized: "上游服务异常")
        case .other: String(localized: "请求失败")
        }
    }
}

extension GatewayTryDTO {
    var diagnosis: RouteFailure? { RouteFailure.classify(status: status, fail: fail, message: error) }
}

struct RouteAttemptsCard: View {
    let route: GatewayRouteDTO
    let masked: Bool

    var body: some View {
        let attempts = route.tries ?? []
        VStack(alignment: .leading, spacing: 10) {
            MagpieSectionLabel(title: String(localized: "实际尝试顺序"), detail: "\(attempts.count)")
            if let policy = route.group?.routing, !policy.isEmpty {
                Text(GroupRouting.displayName(policy)).font(.caption.weight(.medium))
            }
            if attempts.isEmpty {
                Text(RouteFailure.classify(status: route.status, fail: nil, message: route.error)?.label ?? String(localized: "暂无尝试记录"))
                    .font(.caption).foregroundStyle(MagpieTheme.textSecondary)
            }
            ForEach(Array(attempts.enumerated()), id: \.offset) { index, attempt in
                let seat = route.seatIndex(for: attempt).flatMap { route.order?[$0] }
                let name = seat?.displayLabel ?? attempt.provider ?? "—"
                let outcome = attempt.diagnosis?.label ?? (attempt.isSuccessful ? String(localized: "成功") : (attempt.done == false ? String(localized: "进行中") : "—"))
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)").font(.caption.bold()).monospacedDigit()
                        .frame(width: 24, height: 24).background(MagpieTheme.pill, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(MagpiePrivacyMask.maskAccount(name, isMasked: masked))
                            .font(.subheadline.weight(.medium)).lineLimit(2)
                        if let model = attempt.model ?? seat?.model {
                            Text(verbatim: model).font(.caption.monospaced()).foregroundStyle(MagpieTheme.textSecondary).lineLimit(2)
                        }
                        Text([attempt.status.map { "HTTP \($0)" }, attempt.millis.map { RoutingFormat.latency($0) }, attempt.ttft.map { "TTFT \(RoutingFormat.latency($0))" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2.monospacedDigit()).foregroundStyle(MagpieTheme.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Text(outcome).font(.caption.weight(.medium))
                        .foregroundStyle(attempt.diagnosis != nil ? MagpieTheme.amber : (attempt.isSuccessful ? MagpieTheme.green : MagpieTheme.textMuted))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                if index + 1 < attempts.count { Divider() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .magpieCard()
    }
}

struct RouteCooldownLabel: View {
    let until: Date
    let historical: Bool
    var body: some View {
        if !historical && until > Date() {
            Text(timerInterval: Date.distantPast...until, countsDown: true)
                .monospacedDigit().frame(maxWidth: 90, alignment: .leading)
        } else {
            Text(RoutingFormat.dateShort(until))
        }
    }
}
