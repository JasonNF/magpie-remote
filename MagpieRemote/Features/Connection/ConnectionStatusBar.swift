import SwiftUI

extension AppModel.Connectivity {
    var title: String {
        switch self {
        case .online: String(localized: "在线")
        case .reconnecting: String(localized: "重连中")
        case .offline: String(localized: "离线")
        }
    }
}

struct ConnectionStatusBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            Label(app.connectivity.title, systemImage: icon)
                .fontWeight(.semibold)
                .foregroundStyle(app.isConnected ? MagpieTheme.green : MagpieTheme.amber)
                .fixedSize()
            if let date = app.lastSync {
                VStack(alignment: .leading, spacing: 2) {
                    let time = date.formatted(date: .abbreviated, time: .standard)
                    Text(String(localized: "上次同步 \(time)"))
                    if !app.isConnected { Text(String(localized: "仅可查看已加载的数据")) }
                }
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !app.isConnected {
                Button(String(localized: "重试")) { Task { await app.refresh() } }
                    .disabled(app.isRefreshing)
                    .frame(minHeight: 44)
            }
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(.regularMaterial)
    }

    private var icon: String {
        switch app.connectivity {
        case .online: "checkmark.circle.fill"
        case .reconnecting: "arrow.triangle.2.circlepath"
        case .offline: "wifi.slash"
        }
    }
}
