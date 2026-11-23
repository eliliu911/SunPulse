import SwiftUI
import SunPulseClient

enum NavSection: String, CaseIterable, Identifiable, Hashable {
    case overview, panels, history, alerts, gateway, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: L("nav.overview")
        case .panels: L("nav.panels")
        case .history: L("nav.history")
        case .alerts: L("nav.alerts")
        case .gateway: L("nav.gateway")
        case .settings: L("nav.settings")
        }
    }

    var icon: String {
        switch self {
        case .overview: "bolt.circle"
        case .panels: "square.grid.3x3"
        case .history: "chart.bar"
        case .alerts: "exclamationmark.triangle"
        case .gateway: "server.rack"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var section: NavSection? = .overview

    var body: some View {
        NavigationSplitView {
            List(NavSection.allCases, selection: $section) { s in
                Label(s.title, systemImage: s.icon)
                    .badge(s == .alerts ? model.unresolvedAlerts : 0)
                    .tag(s)
            }
            .safeAreaInset(edge: .bottom) {
                Text(verbatim: "SunPulse \(AppVersion.display)")
                    .font(.caption2).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            VStack(spacing: 0) {
                ConnectionBanner()
                Group {
                    switch section ?? .overview {
                    case .overview: OverviewView()
                    case .panels: PanelsView()
                    case .history: HistoryView()
                    case .alerts: AlertsView()
                    case .gateway: GatewayView()
                    case .settings: SettingsView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle((section ?? .overview).title)
        }
    }
}

/// Shown whenever data is not live: daemon stopped, no token, or gateway unreachable.
struct ConnectionBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let (title, detail, color) = content {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button(L("action.retry")) { Task { await model.refreshFast(); await model.refreshSlow() } }
            }
            .padding(12)
            .background(color.opacity(0.12))
        }
    }

    var content: (String, String, Color)? {
        switch model.connection {
        case .online, .connecting: nil
        case .daemonStopped: (L("conn.daemonStopped.title"), L("conn.daemonStopped.detail"), .red)
        case .noToken: (L("conn.noToken.title"), L("conn.noToken.detail"), .orange)
        case .unauthorized: (L("conn.unauthorized.title"), L("conn.unauthorized.detail"), .orange)
        case .gatewayOffline: (L("conn.gatewayOffline.title"), model.status?.live.lastError ?? "", .orange)
        }
    }
}

/// A rounded card used across the dashboard.
struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title).font(.headline).foregroundStyle(.secondary) }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }
}

enum Palette {
    static let solar = Color(red: 0.98, green: 0.74, blue: 0.18)
    static let home = Color(red: 0.36, green: 0.62, blue: 0.98)
    static let grid = Color(red: 0.62, green: 0.64, blue: 0.70)
    static let export = Color(red: 0.30, green: 0.80, blue: 0.55)
}
