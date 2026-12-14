import SwiftUI

/// 地图画布只负责渲染个人空间数据；定位和网络请求仍由上层现有能力处理。
struct TravelMapCanvas: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(FootprintLayerMenu.coloringStorageKey) private var coloring = FootprintLineColoring.time
    @State private var selectedVisitMarker: FootprintVisitMarker?
    // 某一天或“全部”的内容，由 FootprintRepository 在后台算好；第一次读取完成前为空。
    let content: FootprintMapContent?
    let currentLocation: CurrentLocationFix?
    let locateRequestID: Int
    // 采样点只是轨迹的辅助视觉层，可按用户偏好隐藏，但不改变路线与打卡标注。
    let areFootprintSamplesVisible: Bool
    // 浮层遮住的高度，地图取景时避开。
    let coveredInsets: UIEdgeInsets
    // Map 只负责将点击事件上抛，详情 sheet 与编辑网络请求仍由记录页协调。
    let onSelectCheckin: (FootprintDisplayPoint) -> Void

    var body: some View {
        FootprintMapView(
            content: content,
            currentLocation: currentLocation,
            locateRequestID: locateRequestID,
            areSamplesVisible: areFootprintSamplesVisible,
            coloring: coloring,
            style: FootprintMapStyle(theme: theme, colorScheme: colorScheme),
            coveredInsets: coveredInsets,
            onSelectCheckin: onSelectCheckin,
            onSelectVisits: { selectedVisitMarker = $0 }
        )
        .sheet(item: $selectedVisitMarker) { FootprintVisitSheet(marker: $0) }
    }
}

/// 保持地图画布干净的浮层入口；复杂操作改由 sheet 承接。
struct TravelMapControls: View {
    // 控制层只接收值和闭包，不直接持有 APIClient 或 Store，保持 UI 可复用、容易预览与测试。
    let trip: Trip
    // 日期控件需要读取和修改所选日期。
    let footprintRepository: FootprintRepository
    let recordingMode: FootprintRecordingMode
    let isTracking: Bool
    let isRefreshing: Bool
    let isPreparingCheckin: Bool
    let message: String
    // 足迹目前保存在哪里，例如只在本机或等待上传。
    let storageDescription: String
    let syncError: String?
    let locationError: String?
    let connectionStatus: MapConnectionStatus
    // () -> Void 表示无参数、无返回值的回调；父视图将具体状态变更作为闭包传进来。
    let onShowTrackingControls: () -> Void
    let onStopRecording: () -> Void
    let onRefresh: () -> Void
    let areFootprintSamplesVisible: Bool
    let onToggleFootprintSamples: () -> Void
    let onLocate: () -> Void
    let onCheckIn: () -> Void
    let onShowTransport: () -> Void
    @State private var isConnectionStatusExpanded = false

    var body: some View {
        // VStack + Spacer 将顶部信息和底部操作压到全屏地图的两端。
        VStack(spacing: 12) {
            HStack(alignment: .top) {
                // 两种模式都可以点开说明面板，查看当前模式和切换方法。
                Button(action: onShowTrackingControls) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(trip.title)
                            .font(.headline)
                            .foregroundStyle(Color.primary)
                        HStack(spacing: 4) {
                            Image(systemName: recordingStatusSymbol)
                            Text(recordingStatus)
                            Image(systemName: "chevron.right").imageScale(.small)
                        }
                        .font(.caption)
                        .foregroundStyle(isTracking ? Color.green : Color.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .mapOverlaySurface()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(trip.title)，\(recordingStatus)")
                .accessibilityHint("查看记录模式说明")
                .frame(maxWidth: .infinity, alignment: .leading)

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        isConnectionStatusExpanded.toggle()
                    } label: {
                        Image(systemName: connectionStatus.symbol)
                            .foregroundStyle(connectionStatus.tint)
                            .overlay(alignment: .topTrailing) {
                                if syncError != nil {
                                    Circle()
                                        .fill(.red)
                                        .frame(width: 6, height: 6)
                                        .offset(x: 4, y: -3)
                                }
                            }
                    }
                    .mapOverlaySurface()
                    .accessibilityLabel("联网状态：\(connectionStatus.title)")
                    .accessibilityHint("点击查看联网与本地资料状态")

                    FootprintLayerMenu(
                        areFootprintSamplesVisible: areFootprintSamplesVisible,
                        isShowingAll: footprintRepository.selection == .all,
                        onToggleFootprintSamples: onToggleFootprintSamples
                    )
                    .mapOverlaySurface()

                    Button(action: onRefresh) {
                        // iOS 17 使用 ProgressView 表达刷新中，避免依赖 iOS 18 的旋转符号效果。
                        if isRefreshing {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .mapOverlaySurface()
                    .disabled(isRefreshing)
                    .accessibilityLabel("刷新足迹数据")
                }
            }

            // 放在第二行，避免挤压左侧的行程名称；联网状态面板与飞机按钮同一行，紧接在网络图标下方。
            HStack(alignment: .top, spacing: 8) {
                if isConnectionStatusExpanded {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(connectionStatus.title, systemImage: connectionStatus.symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(connectionStatus.tint)
                        Text(connectionStatus.detail).font(.caption)
                        Text(storageDescription).font(.caption)
                        if let syncError {
                            Text("同步未完成：\(syncError)")
                                .font(.caption)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: 240, alignment: .leading)
                    .mapOverlaySurface()
                }
                Button("交通路线", systemImage: "airplane", action: onShowTransport)
                    .labelStyle(.iconOnly)
                    .mapOverlaySurface()
                    .accessibilityHint("在地球上查看全部飞行记录")
            }
            .frame(maxWidth: .infinity, alignment: .trailing)

            Spacer()

            VStack(spacing: 12) {
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(spacing: 8) {
                        // 非空消息只承载短暂操作反馈，例如打卡成功。
                        if !message.isEmpty {
                            Text(message).mapStatusPill(tint: .secondary)
                        }
                        // 定位失败独立于网络同步失败，用户能直接判断下一步应检查权限还是网络。
                        if let locationError {
                            Text(locationError).mapStatusPill(tint: .red)
                        }
                        FootprintDayStatus(repository: footprintRepository)
                    }
                    .frame(maxWidth: .infinity)
                    actionButtons
                }
                FootprintDateBar(repository: footprintRepository, showsToday: true)
            }
        }
    }

    /// 右侧竖向排列的操作按钮。
    private var actionButtons: some View {
        VStack(spacing: 4) {
            Button(action: onLocate) { MapActionLabel(title: "定位", symbol: "location.circle") }
                .accessibilityLabel("回到当前位置")

            switch recordingMode {
            case .continuous:
                // 持续记录由系统权限和开关控制，这里只留下打卡作为主按钮。
                checkinButton(isProminent: true)
            case .manual:
                if isTracking {
                    Button(action: onStopRecording) {
                        MapActionLabel(title: "停止", symbol: "stop.fill", isProminent: true)
                    }
                    .tint(.red)
                    .accessibilityLabel("停止记录")
                } else {
                    // 先打开面板说明定位权限，再由用户确认开始。
                    Button(action: onShowTrackingControls) {
                        MapActionLabel(title: "开始", symbol: "record.circle", isProminent: true)
                    }
                    .accessibilityLabel("开始记录")
                }
                checkinButton(isProminent: false)
            }
        }
        .buttonStyle(.plain)
        .padding(4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func checkinButton(isProminent: Bool) -> some View {
        Button(action: onCheckIn) {
            MapActionLabel(
                title: "打卡", symbol: "mappin.and.ellipse", isProminent: isProminent, isLoading: isPreparingCheckin
            )
        }
        .accessibilityLabel("打卡")
        // 仅在正在获取本次位置时避免重复请求；旧坐标过期不再让入口自动禁用。
        .disabled(isPreparingCheckin)
    }

    private var recordingStatus: String {
        switch recordingMode {
        case .continuous: "自动记录中"
        case .manual: isTracking ? "手动记录中" : "手动记录未开始"
        }
    }

    private var recordingStatusSymbol: String {
        switch recordingMode {
        case .continuous: "location.fill"
        case .manual: isTracking ? "record.circle.fill" : "record.circle"
        }
    }
}

/// 地图右侧按钮的外观：图标在上、文字在下，主按钮填充主题色。
private struct MapActionLabel: View {
    let title: String
    let symbol: String
    var isProminent = false
    var isLoading = false

    var body: some View {
        VStack(spacing: 3) {
            // 加载时保留图标的位置，按钮大小不变。
            Image(systemName: symbol)
                .font(.title3)
                .opacity(isLoading ? 0 : 1)
                .overlay {
                    if isLoading { ProgressView().tint(isProminent ? .white : nil) }
                }
            Text(title).font(.caption2.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(isProminent ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
        .padding(4)
        .frame(minWidth: 48, minHeight: 50)
        .background(isProminent ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
}

/// 日期控件上方的提示：读取失败，或所选日期没有足迹。
struct FootprintDayStatus: View {
    @ObservedObject var repository: FootprintRepository

    var body: some View {
        if let error = repository.errorMessage {
            Text(error).mapStatusPill(tint: .red)
        } else if let text = repository.emptyDescription {
            Text(text).mapStatusPill(tint: .secondary)
        }
    }
}

struct TrackingControlSheet: View {
    // @ObservedObject 表示 Store 由父视图所有；此 Sheet 只是观察其 @Published 更新。
    let trip: Trip
    @ObservedObject var tracking: LocationTrackingStore
    let storageDescription: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("\(tracking.recordingMode.title)模式").font(.title3.bold())
                Spacer()
                Button("完成") { dismiss() }
            }
            Text(modeDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(storageDescription, systemImage: "internaldrive")
                .font(.footnote)
                .foregroundStyle(.secondary)
            // 只有手动模式才有开始和停止按钮；如果定位权限被拒绝，只能先去系统设置修改。
            if tracking.recordingMode == .manual, !isPermissionDenied {
                if tracking.isTracking {
                    Button("停止记录") {
                        tracking.stopTracking()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(.red)
                } else {
                    Button("开始记录") {
                        tracking.startTracking()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
            if !tracking.isBackgroundLocationAuthorized {
                Button("打开系统定位设置") {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
        .padding(24)
    }

    /// 判断用户或系统限制是否禁止了定位。
    private var isPermissionDenied: Bool {
        tracking.authorizationStatus == .denied || tracking.authorizationStatus == .restricted
    }

    private var modeDescription: String {
        if tracking.recordingMode == .continuous {
            return "Vago 正在自动记录“\(trip.title)”，不需要手动开始或停止，切换应用或锁屏后也会继续。如需停止，请在“我的 > 足迹”中关闭“持续记录足迹”，之后改为手动记录。"
        }
        if isPermissionDenied {
            return "请在系统设置中允许 Vago 使用定位，才能记录足迹。"
        }
        let status = tracking.isTracking
            ? "正在记录“\(trip.title)”，点击“停止记录”后结束。"
            : "点击“开始记录”后才会记录“\(trip.title)”，并由你手动停止。"
        return status + switchingDescription
    }

    /// 说明怎样从手动记录改为持续记录。
    private var switchingDescription: String {
        switch (tracking.isContinuousRecordingEnabled, tracking.isBackgroundLocationAuthorized) {
        case (true, _):
            "将定位权限改为“始终”后，会自动改为持续记录。"
        case (false, true):
            "如需自动记录，请在“我的 > 足迹”中打开“持续记录足迹”。"
        case (false, false):
            "如需自动记录，请在“我的 > 足迹”中打开“持续记录足迹”，并将定位权限改为“始终”。"
        }
    }
}

private extension View {
    // extension 为现有协议添加项目内私有样式 helper，避免多个浮层复制 padding/background 修饰符。
    func mapOverlaySurface() -> some View {
        padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}

private extension Text {
    // Text 专用 helper 保持状态胶囊的字号、边距、材质背景一致。
    func mapStatusPill(tint: Color) -> some View {
        font(.footnote)
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
    }
}
