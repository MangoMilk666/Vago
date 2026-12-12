import SwiftUI

struct ProfileView: View {
    // 个人页不保存用户副本，始终从共享 SessionStore 读取最新 profile。
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var tracking: LocationTrackingStore
    @EnvironmentObject private var sync: CloudSyncStore
    @Environment(\.openURL) private var openURL
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("vago.appearance.theme") private var selectedTheme: AppTheme = .indigo
    @AppStorage("vago.appearance.mode") private var selectedAppearance: AppAppearance = .system
    @State private var isLoggingOut = false
    @State private var isLogoutConfirmationPresented = false
    @State private var isUploadConfirmationPresented = false

    var body: some View {
        // List 采用系统分组列表样式，Section 用于形成账号信息与危险操作的视觉边界。
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: "person.crop.circle.fill").font(.system(size: 52)).foregroundStyle(theme.accent)
                        VStack(alignment: .leading) {
                            // ?? 是 nil 合并运算符：服务端资料尚未到达时使用本地兜底文案。
                            Text(session.profile?.nickname ?? "旅行者").font(.headline)
                            Text(session.profile?.phone ?? session.profile?.email ?? "Vago 用户").foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
                if let userUuid = session.profile?.uuid {
                    Section {
                        Toggle("持续记录足迹", isOn: Binding(
                            get: { tracking.isContinuousRecordingEnabled },
                            set: { tracking.setContinuousRecordingEnabled($0, userUuid: userUuid) }
                        ))
                        LabeledContent("当前模式", value: tracking.recordingMode.title)
                        LabeledContent("定位权限", value: permissionText)
                        Button("打开系统定位设置") {
                            openURL(URL(string: UIApplication.openSettingsURLString)!)
                        }
                    } header: {
                        Text("足迹")
                    } footer: {
                        Text(recordingModeDescription)
                    }
                    Section {
                        Toggle("上传足迹到云端", isOn: Binding(
                            get: { sync.isFootprintUploadEnabled },
                            set: { isEnabled in
                                if isEnabled {
                                    isUploadConfirmationPresented = true
                                } else {
                                    sync.setFootprintUploadEnabled(false)
                                }
                            }
                        ))
                    } footer: {
                        Text("关闭时，GPS 足迹和打卡只保存在本机，卸载 App 会一并删除，网页端、Agent 和旅行回忆也读取不到。关闭开关不会删除已经上传的足迹。")
                    }
                }
                if let userUuid = session.profile?.uuid {
                    Section("数据") {
                        NavigationLink("导入数据") { ImportView(userUuid: userUuid) }
                        NavigationLink("导出数据") { ExportView(userUuid: userUuid) }
                        NavigationLink("导入记录") { ImportHistoryView(userUuid: userUuid) }
                    }
                }
                Section("外观") {
                    Picker("外观模式", selection: $selectedAppearance) {
                        ForEach(AppAppearance.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .accessibilityHint("选择跟随系统、日间模式或夜间模式")
                    NavigationLink {
                        ThemeSelectionView(selection: $selectedTheme)
                    } label: {
                        HStack {
                            Text("主题配色")
                            Spacer()
                            Text(selectedTheme.title).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityHint("切换应用背景、按钮和地图轨迹颜色")
                }
                Section("账户") {
                    Button("退出登录", role: .destructive) { isLogoutConfirmationPresented = true }
                        .disabled(isLoggingOut)
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.background(for: colorScheme))
            .navigationTitle("我的")
        }
        .alert("上传足迹到云端？", isPresented: $isUploadConfirmationPresented) {
            Button("取消", role: .cancel) {}
            Button("上传") { sync.setFootprintUploadEnabled(true) }
        } message: {
            Text("本机所有行程中尚未上传的 GPS 足迹、打卡和导入的到访都会上传到 Vago 服务端，之后的新足迹也会自动上传。")
        }
        .alert("确认退出登录？", isPresented: $isLogoutConfirmationPresented) {
            Button("取消", role: .cancel) {}
            Button("退出登录", role: .destructive) { Task { await logout() } }
        } message: {
            Text("你的数据将会被保留，足迹会停止记录。退出后需重新登录 Vago。")
        }
    }

    private var recordingModeDescription: String {
        switch tracking.recordingMode {
        case .continuous:
            "选定记录行程后自动记录，切换应用或锁屏后也会继续，直到关闭此开关或修改系统定位权限。持续定位会增加耗电。"
        case .manual:
            // 如果开关已打开但权限不足，说明为什么仍是手动记录。
            tracking.isContinuousRecordingEnabled
                ? "定位权限还不是“始终”，目前需要在地图页手动开始和停止。将权限改为“始终”后，会自动改为持续记录。"
                : "在地图页手动开始和停止。打开此开关并将定位权限设为“始终”后，会改为持续记录。"
        }
    }

    private var permissionText: String {
        switch tracking.authorizationStatus {
        case .authorizedAlways: "始终"
        case .authorizedWhenInUse: "使用 App 期间"
        case .denied, .restricted: "未允许"
        case .notDetermined: "尚未选择"
        @unknown default: "未知"
        }
    }

    private func logout() async {
        // UI 只等待会话层完成清理；SessionStore 无论服务端注销结果如何都会移除本机 token。
        // 服务端注销失败也清理本机 Keychain，避免用户误以为仍处于退出状态。
        isLoggingOut = true
        await session.logout()
        isLoggingOut = false
    }
}

private struct ThemeSelectionView: View {
    @Binding var selection: AppTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        List {
            ForEach(AppTheme.allCases) { option in
                Button {
                    selection = option
                } label: {
                    HStack(spacing: 14) {
                        // 自行绘制预览，避免系统菜单将所有图标统一染成当前主题色。
                        ZStack {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(option.background(for: colorScheme))
                            Capsule()
                                .fill(option.route)
                                .frame(width: 38, height: 5)
                                .offset(y: 6)
                            Circle()
                                .fill(option.checkin)
                                .frame(width: 11, height: 11)
                                .offset(x: 15, y: -8)
                        }
                        .frame(width: 64, height: 42)
                        .overlay {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(.secondary.opacity(0.18), lineWidth: 1)
                        }
                        Text(option.title)
                        Spacer()
                        if selection == option {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(option.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityValue(selection == option ? "已选择" : "未选择")
            }
        }
        .themedScrollBackground()
        .navigationTitle("主题配色")
        .navigationBarTitleDisplayMode(.inline)
    }
}
