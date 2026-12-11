import SwiftUI

struct RootView: View {
    // @EnvironmentObject 从根视图注入的共享状态中读取当前认证状态。
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var tracking: LocationTrackingStore
    @EnvironmentObject private var tripContext: TripContextStore
    @EnvironmentObject private var sync: CloudSyncStore
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            // SwiftUI 根据状态声明 UI；state 变化后 body 会自动重新计算，无需手动刷新页面。
            switch session.state {
            case .launching:
                ProgressView()
                    .controlSize(.large)
            case .signedOut:
                LoginView()
            case .signedIn:
                MainTabView()
            }
        }
        .tint(theme.accent)
        .background(theme.background(for: colorScheme).ignoresSafeArea())
        // 根容器始终占用 WindowGroup 提供的完整可用区域，避免首屏内容的固有尺寸压缩 TabView。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: session.profile?.uuid) { _, userUuid in
            // 如果退出登录，停止记录和同步；本机的行程和足迹仍按账号保留。
            guard let userUuid else {
                sync.deactivate()
                tracking.reset()
                tripContext.clear()
                return
            }
            // 先用本机数据恢复行程和记录目标，再联网同步。
            tripContext.load(for: userUuid)
            tracking.setRecordingTrip(tripContext.recordingTrip?.uuid, userUuid: userUuid)
            sync.activate(userUuid: userUuid, session: session, tripContext: tripContext)
            Task { await sync.sync() }
        }
        .onChange(of: tripContext.recordingTrip?.uuid) { _, tripUuid in
            guard let userUuid = session.profile?.uuid else { return }
            tracking.setRecordingTrip(tripUuid, userUuid: userUuid)
            // 读取新记录行程在服务端已有的足迹。
            Task { await sync.sync() }
        }
    }
}

private struct MainTabView: View {
    // 内部枚举避免用容易写错的字符串表示 Tab；Hashable 是 TabView(selection:) 的绑定值要求。
    private enum Tab: Hashable {
        case trip
        case footprint
        case agent
        case profile
    }

    // 显式保存选中标签，避免子视图加载状态变化时 TabView 恢复到默认页。
    @State private var selectedTab: Tab = .trip

    var body: some View {
        // $selectedTab 是 @State 的 Binding 投影值，TabView 可通过它读写当前选中项。
        TabView(selection: $selectedTab) {
            // TabView 是 iOS 原生底部标签导航，移动端只保留旅行中的高频入口。
            CurrentTripView()
                .tabItem { Label("行程", systemImage: "map") }
                .tag(Tab.trip)
            TrackingView()
                .tabItem { Label("记录", systemImage: "location") }
                .tag(Tab.footprint)
            AgentChatView()
                // robot 在部分 iOS 系统版本没有对应 glyph；使用稳定存在的 Agent / 智能助理图标避免 Tab 留白。
                .tabItem { Label("Agent", systemImage: "brain.head.profile") }
                .tag(Tab.agent)
            ProfileView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
                .tag(Tab.profile)
        }
        // TabView 显式扩展到安全区域内的最大尺寸，适配不同 iPhone 的屏幕高度。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
