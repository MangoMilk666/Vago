import CoreLocation
import MapKit
import SwiftUI

/// 地图画布只负责渲染个人空间数据；定位和网络请求仍由上层现有能力处理。
struct TravelMapCanvas: View {
    @Environment(\.appTheme) private var theme
    // 统一足迹流同时包含自动轨迹与手动打卡；当前定位不必已经保存成足迹。
    let locations: [FootprintDisplayPoint]
    let transportLegs: [TransportLeg]
    let currentLocation: CurrentLocationFix?
    let locateRequestID: Int
    // 采样点只是轨迹的辅助视觉层，可按用户偏好隐藏，但不改变路线与打卡标注。
    let areFootprintSamplesVisible: Bool
    // Map 只负责将点击事件上抛，详情 sheet 与编辑网络请求仍由记录页协调。
    let onSelectCheckin: (FootprintDisplayPoint) -> Void
    // MapCameraPosition 是 SwiftUI Map 的可写镜头状态，允许跟随与用户自由浏览共存。
    @State private var cameraPosition: MapCameraPosition = .automatic
    @State private var cameraMode: CameraMode = .automatic
    @State private var hasInitializedCamera = false
    @State private var routeSegments: [FootprintSegment] = []
    // 平滑后的路线只随足迹变化；画线内容还会随缩放级别和着色方式变化。
    @State private var tracks: [FootprintTrack] = []
    @State private var drawing = FootprintTrackDrawing()
    @State private var transportRoutes: [TransportRoute] = []
    @State private var transportStops: [TransportStop] = []
    @State private var visitMarkers: [FootprintVisitMarker] = []
    @State private var selectedVisitMarker: FootprintVisitMarker?
    @State private var selectedStayID: String?
    // 以 2 的幂表示每个屏幕点对应多少米；同一级内的小幅缩放不必重新抽稀。
    @State private var zoomLevel = 2
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(FootprintLayerMenu.coloringStorageKey) private var coloring = FootprintLineColoring.time
    @State private var visibleSampleKeys = Set<String>()
    @State private var visibleWidthMeters: CLLocationDistance = .infinity
    // 自动采样点是路线的辅助信息，固定的小圆点避免盖住主线与打卡标记。
    private let footprintPointDiameter: CGFloat = 7

    private enum CameraMode {
        case automatic
        case following
        case freeBrowsing
    }

    var body: some View {
        MapReader { proxy in
            GeometryReader { geometry in
            // Map 的闭包是 MapContentBuilder，内部声明的 Marker、Annotation、Polyline 会成为地图叠加物。
            Map(position: $cameraPosition) {
                transportContent
                routeContent
                stayContent
                visitContent
                // 原始采样点使用未平滑的坐标，便于和路线对照；它的显示筛选不改变路线。
                ForEach(routeSegments) { segment in
                    if areFootprintSamplesVisible {
                        // MapProxy 投影后的屏幕坐标用于稀疏圆点；线路与用户手动打卡图标保持独立。
                        ForEach(segment.locations.filter { $0.kind == .automaticGPS && visibleSampleKeys.contains($0.stableKey) }) { location in
                            // 自动 GPS 采样点仅显示圆点，不在地图上重复绘制文字标签。
                            Annotation("", coordinate: coordinate(for: location)) {
                                Circle()
                                    .fill(theme.route.opacity(0.72))
                                    .frame(width: footprintPointDiameter, height: footprintPointDiameter)
                                    .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 0.75))
                                    .accessibilityLabel("自动 GPS 采样点")
                            }
                        }
                    }
                }
                // 手动打卡来自同一足迹流，但始终使用独立 Annotation，不受自动采样点显示开关影响。
                ForEach(locations.filter { $0.kind == .manualCheckin }) { checkin in
                    Annotation(checkin.locationName ?? "打卡", coordinate: coordinate(for: checkin)) {
                        Button {
                            onSelectCheckin(checkin)
                        } label: {
                            Image(systemName: "mappin.circle.fill")
                                .font(.title2)
                                // 打卡与轨迹保持不同颜色，主题切换时仍能区分两类位置。
                                .foregroundStyle(theme.checkin)
                                .shadow(radius: 2)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看打卡：\(checkin.locationName ?? "未命名地点")")
                    }
                }
                if let currentLocation {
                    Annotation("当前位置", coordinate: currentLocation.coordinate) {
                        Image(systemName: "location.north.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(theme.accent)
                            .rotationEffect(.degrees(currentLocation.headingDegrees ?? 0))
                            .padding(5)
                            .background(.white.opacity(0.92), in: Circle())
                            .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                    }
                }
            }
            // 降低底图饱和度并隐藏商户图标，让足迹成为画面主体。
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            // 镜头停稳后再按投影距离筛点，避免每帧地图手势都扫描大量历史点。
            .onMapCameraChange(frequency: .onEnd) { context in
                visibleWidthMeters = context.rect.size.width
                    * MKMetersPerMapPointAtLatitude(context.region.center.latitude)
                updateZoomLevel(mapWidth: geometry.size.width)
                refreshVisibleSampleKeys(using: proxy, mapSize: geometry.size)
            }
            .sheet(item: $selectedVisitMarker) { FootprintVisitSheet(marker: $0) }
            .onChange(of: coloring) { _, _ in redrawRoutes() }
            .onAppear {
                rebuildRoutes()
                refreshVisibleSampleKeys(using: proxy, mapSize: geometry.size)
                if locateRequestID > 0 {
                    cameraMode = .following
                    moveCameraToCurrentLocation()
                }
                initializeCameraIfNeeded()
            }
            .onChange(of: contentSignature) { _, _ in
                rebuildRoutes()
                refreshVisibleSampleKeys(using: proxy, mapSize: geometry.size)
                initializeCameraIfNeeded()
            }
            .onChange(of: areFootprintSamplesVisible) { _, _ in
                refreshVisibleSampleKeys(using: proxy, mapSize: geometry.size)
            }
            .onChange(of: locateRequestID) { _, _ in
                cameraMode = .following
                moveCameraToCurrentLocation()
            }
            .onChange(of: currentLocation?.recordedAt) { _, _ in
                if cameraMode == .following {
                    moveCameraToCurrentLocation()
                }
            }
            .onChange(of: cameraPosition) { _, newPosition in
                if newPosition.positionedByUser {
                    cameraMode = .freeBrowsing
                }
            }
            }
        }
    }

    private func coordinate(for location: FootprintDisplayPoint) -> CLLocationCoordinate2D {
        // MapKit 使用 CLLocationCoordinate2D；领域模型保留 Double 便于 JSON 解码与服务端契约对齐。
        CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude)
    }

    private var contentSignature: Int {
        // 同一事件从本地交给服务端后，若权威坐标或段标识变化，也要重建显示路线。
        var hasher = Hasher()
        for location in locations {
            hasher.combine(location.stableKey)
            hasher.combine(location.latitude)
            hasher.combine(location.longitude)
            hasher.combine(location.recordedAt)
            hasher.combine(location.trackingSegmentUuid)
            hasher.combine(location.accuracyM)
            hasher.combine(location.speedMps)
            hasher.combine(location.endedAt)
        }
        for leg in transportLegs {
            hasher.combine(leg.uuid)
            hasher.combine(leg.mode)
            hasher.combine(leg.departurePlace)
            hasher.combine(leg.departureLatitude)
            hasher.combine(leg.departureLongitude)
            hasher.combine(leg.departureAt)
            hasher.combine(leg.arrivalPlace)
            hasher.combine(leg.arrivalLatitude)
            hasher.combine(leg.arrivalLongitude)
            hasher.combine(leg.arrivalAt)
        }
        return hasher.finalize()
    }

    private func rebuildRoutes() {
        // 将纯计算结果缓存为 State，Map camera 的细小变化不会重复处理整段轨迹。
        let visits = locations.filter { $0.kind == .visit }
        let transport = TransportRouteBuilder.build(locations: locations, legs: transportLegs)
        transportRoutes = transport.routes
        transportStops = TransportRouteBuilder.stops(for: transportLegs)
        visitMarkers = FootprintVisitMarker.markers(for: visits)
        routeSegments = FootprintRouteBuilder.segments(from: transport.routeLocations)
            .filter { !FootprintRouteBuilder.isSingleFastPoint($0) }
        tracks = routeSegments.map { segment in
            var track = FootprintTrackBuilder.track(from: segment)
            track.stays.removeAll { stay in visits.contains { FootprintVisitMarker.isSameStay(stay, $0) } }
            return track
        }
        redrawRoutes()
    }

    private func redrawRoutes() {
        drawing = FootprintTrackDrawing(tracks: tracks, metersPerPoint: pow(2, Double(zoomLevel)), coloring: coloring)
    }

    private func updateZoomLevel(mapWidth: CGFloat) {
        // 如果地图尚未完成布局，宽度为 0，此时无法计算缩放级别。
        guard mapWidth > 0, visibleWidthMeters.isFinite, visibleWidthMeters > 0 else { return }
        let level = Int(log2(visibleWidthMeters / mapWidth).rounded())
        guard level != zoomLevel else { return }
        zoomLevel = level
        redrawRoutes()
    }

    // MARK: - 路线与停留

    private enum ZoomTier {
        case street
        case city
        case overview
    }

    private var zoomTier: ZoomTier {
        switch visibleWidthMeters {
        case ...2_500: .street
        case ...25_000: .city
        default: .overview
        }
    }

    private var lineWidth: CGFloat {
        switch zoomTier {
        case .street: 4
        case .city: 3
        case .overview: 2
        }
    }

    private var lineStyle: StrokeStyle {
        // 远景线条半透明，圆头会在分色处重叠出深色点，因此改用平头。
        StrokeStyle(lineWidth: lineWidth, lineCap: zoomTier == .overview ? .butt : .round, lineJoin: .round)
    }

    private func color(for line: FootprintColoredLine) -> Color {
        switch line.color {
        case .time(let step):
            theme.routeColor(step: step, of: FootprintTrackDrawing.timeColorCount, for: colorScheme)
        case .speed(let level):
            level.color
        }
    }

    /// 停留点、虚线等没有先后含义的元素使用最醒目的一档颜色。
    private var emphasizedRouteColor: Color {
        theme.routeColor(step: 1, of: 2, for: colorScheme)
    }

    @MapContentBuilder
    private var routeContent: some MapContent {
        // 先画完全部描边再画主线，避免后一段的描边盖住前一段的路线。
        if zoomTier != .overview {
            ForEach(drawing.outlines) { line in
                MapPolyline(coordinates: line.coordinates)
                    .stroke(
                        theme.routeOutline(for: colorScheme),
                        style: StrokeStyle(lineWidth: lineWidth + 2.5, lineCap: .round, lineJoin: .round)
                    )
            }
        }
        // 虚线表示中间没有定位记录，直线只是推断的连接。
        ForEach(drawing.inferredLines) { line in
            MapPolyline(coordinates: line.coordinates)
                .stroke(
                    emphasizedRouteColor.opacity(0.6),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 6])
                )
        }
        ForEach(drawing.lines) { line in
            MapPolyline(coordinates: line.coordinates)
                .stroke(color(for: line).opacity(zoomTier == .overview ? 0.7 : 1), style: lineStyle)
        }
    }

    @MapContentBuilder
    private var stayContent: some MapContent {
        ForEach(drawing.isolatedPoints) { point in
            Annotation("", coordinate: point.coordinates[0]) {
                Circle()
                    .fill(emphasizedRouteColor)
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("单个足迹点")
            }
        }
        ForEach(drawing.stayMarkers) { marker in
            Annotation("", coordinate: marker.coordinate) {
                FootprintStayDot(
                    marker: marker,
                    color: emphasizedRouteColor,
                    outline: theme.routeOutline(for: colorScheme),
                    isSelected: selectedStayID == marker.id
                ) {
                    selectedStayID = selectedStayID == marker.id ? nil : marker.id
                }
            }
        }
    }

    @MapContentBuilder
    private var transportContent: some MapContent {
        ForEach(transportRoutes) { route in
            // 飞行按地球表面最短路线画成弧线。
            ForEach(route.inferredLines) { line in
                MapPolyline(coordinates: line.coordinates, contourStyle: route.mode == .flight ? .geodesic : .straight)
                    .stroke(
                        emphasizedRouteColor.opacity(0.55),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [8, 6])
                    )
            }
            ForEach(route.measuredLines) { line in
                MapPolyline(coordinates: line.coordinates)
                    .stroke(emphasizedRouteColor.opacity(0.7), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
            }
        }
        ForEach(transportStops) { stop in
            Annotation(stop.name, coordinate: stop.coordinate) {
                Image(systemName: stop.mode.symbol)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(emphasizedRouteColor, in: Circle())
                    .accessibilityLabel("\(stop.mode.title)：\(stop.name)")
            }
        }
    }

    @MapContentBuilder
    private var visitContent: some MapContent {
        ForEach(visitMarkers) { marker in
            Annotation(marker.name, coordinate: marker.coordinate) {
                Button { selectedVisitMarker = marker } label: {
                    Image(systemName: "building.2.crop.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white, emphasizedRouteColor)
                        .shadow(radius: 1)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看到访：\(marker.name)")
            }
        }
    }

    private func refreshVisibleSampleKeys(using proxy: MapProxy, mapSize: CGSize) {
        guard areFootprintSamplesVisible else {
            visibleSampleKeys = []
            return
        }
        visibleSampleKeys = FootprintPointSelector.visibleAutomaticKeys(
            in: routeSegments,
            manualCheckins: locations.filter { $0.kind != .automaticGPS },
            visibleWidthMeters: visibleWidthMeters,
            project: { proxy.convert($0, to: .local) },
            visibleRect: CGRect(origin: .zero, size: mapSize).insetBy(dx: -20, dy: -20)
        )
    }

    private func initializeCameraIfNeeded() {
        guard !hasInitializedCamera else { return }
        // 分支条件：尚无任何远端资料时保持自动区域，待第一批数据回来再适配真实范围。
        guard !viewportLocations.isEmpty || currentLocation != nil else { return }
        hasInitializedCamera = true
        cameraPosition = .region(fittedRegion)
    }

    private func moveCameraToCurrentLocation() {
        guard let currentLocation else { return }
        cameraPosition = .region(
            MKCoordinateRegion(center: currentLocation.coordinate, latitudinalMeters: 900, longitudinalMeters: 900)
        )
    }

    private var fittedRegion: MKCoordinateRegion {
        var coordinates = viewportLocations.map(coordinate(for:))
        if let currentLocation { coordinates.append(currentLocation.coordinate) }
        guard let first = coordinates.first else {
            return MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 1.3521, longitude: 103.8198),
                latitudinalMeters: 1_000,
                longitudinalMeters: 1_000
            )
        }
        let latitudes = coordinates.map(\.latitude)
        let longitudes = coordinates.map(\.longitude)
        let latitudeDelta = max((latitudes.max() ?? first.latitude) - (latitudes.min() ?? first.latitude), 0.008)
        let longitudeDelta = max((longitudes.max() ?? first.longitude) - (longitudes.min() ?? first.longitude), 0.008)
        // 对真实范围增加留白，单点至少展示约 900 米区域，避免首屏缩放过近。
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(
                latitude: ((latitudes.max() ?? first.latitude) + (latitudes.min() ?? first.latitude)) / 2,
                longitude: ((longitudes.max() ?? first.longitude) + (longitudes.min() ?? first.longitude)) / 2
            ),
            span: MKCoordinateSpan(latitudeDelta: latitudeDelta * 1.35, longitudeDelta: longitudeDelta * 1.35)
        )
    }

    private var viewportLocations: [FootprintDisplayPoint] {
        FootprintRouteBuilder.viewportLocations(
            from: routeSegments,
            // 取景包含打卡和到访，不包含飞行和火车，否则国际航班会把城市地图缩得过小。
            manualCheckins: locations.filter { $0.kind != .automaticGPS }
        )
    }
}

/// 停留圆点：停得越久圆点越大，点击后显示到达和离开时间。
private struct FootprintStayDot: View {
    let marker: FootprintStayMarker
    let color: Color
    let outline: Color
    let isSelected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Circle()
                .fill(color)
                .overlay(Circle().stroke(outline, lineWidth: 2))
                .frame(width: diameter, height: diameter)
                // 圆点很小，扩大可点击范围。
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        // 说明文字放在 overlay 中，展开时不会推动圆点偏离停留位置。
        .overlay(alignment: .bottom) {
            if isSelected {
                Text(description)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .offset(y: -30)
            }
        }
        .accessibilityLabel("停留：\(description)")
    }

    private var diameter: CGFloat {
        // 4 分钟为 8 pt，停留时长每翻一倍增加 1.2 pt，最大 16 pt。
        let doublings = log2(max(1, marker.totalDuration / FootprintTrackBuilder.minimumStayDuration))
        return min(16, 8 + 1.2 * doublings)
    }

    private var description: String {
        let duration = Duration.seconds(marker.totalDuration)
            .formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))
        guard marker.stays.count == 1, let stay = marker.stays.first else {
            return "停留 \(marker.stays.count) 次，共 \(duration)"
        }
        let interval = (stay.arrivedAt..<stay.departedAt).formatted(date: .abbreviated, time: .shortened)
        return "\(interval)\n停留 \(duration)"
    }
}

/// 保持地图画布干净的浮层入口；复杂操作改由 sheet 承接。
struct TravelMapControls: View {
    // 控制层只接收值和闭包，不直接持有 APIClient 或 Store，保持 UI 可复用、容易预览与测试。
    let trip: Trip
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

            // 放在第二行，避免挤压左侧的行程名称。
            Button("交通路线", systemImage: "airplane", action: onShowTransport)
                .labelStyle(.iconOnly)
                .mapOverlaySurface()
                .accessibilityHint("在地球上查看全部飞行记录")
                .frame(maxWidth: .infinity, alignment: .trailing)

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
                .frame(maxWidth: .infinity, alignment: .trailing)
            }

            Spacer()

            VStack(spacing: 8) {
                // 非空消息只承载短暂操作反馈，例如打卡成功。
                if !message.isEmpty {
                    Text(message).mapStatusPill(tint: .secondary)
                }
                // 定位失败独立于网络同步失败，用户能直接判断下一步应检查权限还是网络。
                if let locationError {
                    Text(locationError).mapStatusPill(tint: .red)
                }
                HStack(spacing: 10) {
                    Button(action: onLocate) {
                        Image(systemName: "location.circle")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("回到当前位置")

                    switch recordingMode {
                    case .continuous:
                        // 持续记录由系统权限和开关控制，这里只留下打卡作为主按钮。
                        checkinButton.buttonStyle(.borderedProminent)
                    case .manual:
                        if isTracking {
                            Button(action: onStopRecording) {
                                Label("停止记录", systemImage: "stop.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        } else {
                            // 先打开面板说明定位权限，再由用户确认开始。
                            Button(action: onShowTrackingControls) {
                                Label("开始记录", systemImage: "record.circle")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        checkinButton.buttonStyle(.bordered)
                    }
                }
                .mapOverlaySurface()
            }
        }
    }

    private var checkinButton: some View {
        Button(action: onCheckIn) {
            if isPreparingCheckin {
                ProgressView()
            } else {
                Label("打卡", systemImage: "mappin.and.ellipse")
            }
        }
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
