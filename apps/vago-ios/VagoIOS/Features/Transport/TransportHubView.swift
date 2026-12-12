import SwiftUI

/// 交通路线界面，从“记录”页全屏打开，显示全部行程的内容。
struct TransportHubView: View {
    private enum Tab: Hashable {
        case places
        case statistics
        case flights
        case trains
    }

    @State private var selectedTab = Tab.flights

    var body: some View {
        TabView(selection: $selectedTab) {
            UnavailableTransportPage(
                title: "地点", symbol: "mappin.and.ellipse", message: "以后可以在这里查看到访和打卡过的地点。"
            )
            .tabItem { Label("地点", systemImage: "mappin.and.ellipse") }
            .tag(Tab.places)
            UnavailableTransportPage(
                title: "统计", symbol: "chart.bar", message: "以后可以在这里查看每年的飞行统计。"
            )
            .tabItem { Label("统计", systemImage: "chart.bar") }
            .tag(Tab.statistics)
            // 切到其他子页面后停止绘制地球。
            FlightsView(isActive: selectedTab == .flights)
                .tabItem { Label("飞行", systemImage: "airplane") }
                .tag(Tab.flights)
            UnavailableTransportPage(
                title: "火车", symbol: "tram.fill", message: "火车记录目前可以在行程详情的“交通”中查看和编辑。"
            )
            .tabItem { Label("火车", systemImage: "tram.fill") }
            .tag(Tab.trains)
        }
        // 深色背景让地球边缘的光晕和航线更清楚。
        .preferredColorScheme(.dark)
    }
}

/// 所有子页面共用的关闭按钮。
struct TransportCloseButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button("关闭", systemImage: "xmark") { dismiss() }
    }
}

private struct UnavailableTransportPage: View {
    let title: String
    let symbol: String
    let message: String
    @Environment(\.appTheme) private var theme

    var body: some View {
        NavigationStack {
            ContentUnavailableView("尚未开放", systemImage: symbol, description: Text(message))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.background(for: .dark))
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { TransportCloseButton() } }
        }
    }
}
