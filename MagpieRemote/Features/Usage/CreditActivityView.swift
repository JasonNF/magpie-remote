import SwiftUI

/// 复用额度响应中的服务端日期和实际记录。没有记录的日期不补零。
struct CreditActivityView: View {
    let quota: QuotaItemDTO

    private var checkinLabel: String? {
        switch quota.checkin?.outcome {
        case "claimed", "done": String(localized: "已签到")
        case "failed": String(localized: "签到失败")
        case "inactive": String(localized: "暂无签到活动")
        default: nil
        }
    }

    var body: some View {
        let days = quota.creditHistory
        let models = quota.windows?.filter { !($0.forModels ?? []).isEmpty && $0.isCreditCount } ?? []
        if checkinLabel != nil || quota.lastServedAt != nil || !days.isEmpty || !models.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    if let state = checkinLabel {
                        LabeledContent(state, value: quota.checkin?.day ?? "—")
                    }
                    if let last = quota.lastServedAt, !last.isEmpty {
                        LabeledContent("最近调用", value: QuotaFormat.shortDate(last))
                    }
                    if let peak = days.map(\.used).max() {
                        Text("按日消耗（积分）").fontWeight(.medium)
                        ForEach(Array(days.enumerated()), id: \.offset) { _, sample in
                            HStack(spacing: 8) {
                                Text(verbatim: sample.day)
                                ProgressView(value: max(0, sample.used), total: max(peak, 0.01))
                                    .accessibilityHidden(true)
                                Text(QuotaFormat.amount(sample.used)).fontWeight(.medium)
                            }
                            .monospacedDigit()
                            .accessibilityElement(children: .combine)
                        }
                    }
                    ForEach(Array(models.enumerated()), id: \.offset) { _, window in
                        Text(window.displayName).fontWeight(.medium)
                        Text(verbatim: (window.forModels ?? []).joined(separator: " · "))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(MagpieTheme.textSecondary)
                .padding(.vertical, 4)
            } label: {
                Label("积分明细", systemImage: "chart.bar")
            }
            .font(.caption)
            .tint(MagpieTheme.accent)
        }
    }
}
