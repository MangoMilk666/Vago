import CoreLocation
import Foundation
import SwiftUI

/// 足迹的两种记录模式，同一时间只使用一种。
enum FootprintRecordingMode {
    // 定位权限为“始终”且持续记录开关打开：选定记录行程后自动记录，不需要手动开始或停止。
    case continuous
    // 其他情况：由用户在地图页开始和停止。
    case manual

    var title: String {
        switch self {
        case .continuous: "持续（自动）记录"
        case .manual: "手动记录"
        }
    }
}

/// 管理定位权限和足迹记录。采到的点直接写入本机足迹数据库，是否上传由 CloudSyncStore 决定。
@MainActor
final class LocationTrackingStore: NSObject, ObservableObject, CLLocationManagerDelegate {
    // 系统在后台重新启动 App 时不一定创建界面，所以由 AppDelegate 和界面共用这一个对象。
    static let shared = LocationTrackingStore()

    // 这些 @Published 值驱动界面；private(set) 防止 View 直接篡改定位状态。
    @Published private(set) var authorizationStatus: CLAuthorizationStatus
    @Published private(set) var currentLocation: CurrentLocationFix?
    @Published private(set) var isTracking = false
    @Published private(set) var locationError: String?
    // App 内的“持续记录足迹”开关，默认打开；只在定位权限为“始终”时生效。
    @Published private(set) var isContinuousRecordingEnabled = true

    // 只负责足迹记录，移动约 20 米才会收到新位置。
    private let manager = CLLocationManager()
    // 只负责打卡和“回到当前位置”。同一个 CLLocationManager 在持续定位时不能再做单次定位，所以单独使用一个。
    private let currentLocationManager = CLLocationManager()
    private let defaults = UserDefaults.standard
    // 足迹写入哪个账号的哪份行程；没有目标时不记录。
    private var target: RecordingTarget?
    // 正在等待当前位置的调用方。打卡时如果地图正在定位，两者一起等待同一次结果。
    private var locationWaiters: [CheckedContinuation<CurrentLocationFix, Error>] = []
    // 本次等待期间误差最小的位置。
    private var bestWaitingFix: CurrentLocationFix?
    private var locationDeadlineTask: Task<Void, Never>?
    private var lastSavedLocation: CLLocation?

    // 以下阈值只拦截确定不可用的实时定位，不用来删除真实但跨度较大的旅行移动。
    private let maximumAcceptedAccuracyMeters: CLLocationAccuracy = 100
    // 单次定位误差不超过 30 米时立即使用；室内通常达不到，等待 4 秒后改用已有的最好结果，最多等 10 秒。
    private let preciseAccuracyMeters: CLLocationAccuracy = 30
    private let secondsBeforeAcceptingBestFix = 4
    private let maximumWaitingSeconds = 10
    private let maximumPastSampleAge: TimeInterval = 120
    private let maximumFutureSampleOffset: TimeInterval = 60
    private let minimumAutomaticSampleDistanceToCheckinMeters: CLLocationDistance = 15
    // 指南针方向是 GPS course 不可用（例如刚开始移动、低速行走）时的显示兜底，并不进入足迹数据。
    private var latestHeadingDegrees: CLLocationDirection?
    // 移动中的 GPS course 优先级高于手机朝向，避免用户手持角度改变时箭头偏离实际行进方向。
    private var latestCourseHeadingDegrees: CLLocationDirection?

    private override init() {
        authorizationStatus = CLLocationManager().authorizationStatus
        super.init()
        manager.delegate = self
        // 以约 20 米间隔采样。
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = 20
        manager.activityType = .fitness
        manager.pausesLocationUpdatesAutomatically = false
        // 约 5 度才回调一次，避免用户轻微晃动手机时地图上的方向箭头持续抖动。
        manager.headingFilter = 5
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        currentLocationManager.delegate = self
        currentLocationManager.desiredAccuracy = kCLLocationAccuracyBest
        currentLocationManager.distanceFilter = kCLDistanceFilterNone
        // 先恢复上次的记录目标，不等待登录和网络，后台重启后也能立刻继续记录。
        target = loadTarget()
        if let target {
            isContinuousRecordingEnabled = loadContinuousSetting(for: target.userUuid)
        }
        updateRecording()
    }

    var isBackgroundLocationAuthorized: Bool { authorizationStatus == .authorizedAlways }

    /// 当前使用哪种记录模式。只看定位权限和持续记录开关，与是否已选定记录行程、是否正在记录无关。
    var recordingMode: FootprintRecordingMode {
        isBackgroundLocationAuthorized && isContinuousRecordingEnabled ? .continuous : .manual
    }

    /// 仅在记录中提供当前段编号；没有记录时的打卡不应加入上一段路线。
    var activeTrackingSegmentUuid: String? { isTracking ? target?.segmentUuid : nil }

    // MARK: - 记录控制

    /// 设置足迹写入哪份行程；换行程时从新的一段开始，避免两份行程的路线连在一起。
    func setRecordingTrip(_ tripUuid: String?, userUuid: String) {
        isContinuousRecordingEnabled = loadContinuousSetting(for: userUuid)
        LocalFootprintStore.shared.importLegacySamples(userUuid: userUuid)
        guard let tripUuid else {
            replaceTarget(with: nil)
            return
        }
        guard target?.userUuid != userUuid || target?.tripUuid != tripUuid else {
            updateRecording()
            return
        }
        let wasStartedManually = target?.userUuid == userUuid && target?.isStartedManually == true
        replaceTarget(with: RecordingTarget(
            userUuid: userUuid, tripUuid: tripUuid,
            segmentUuid: UUID().uuidString.lowercased(), isStartedManually: wasStartedManually
        ))
    }

    /// 用户手动开始记录，并申请“始终”权限；获得后改为持续记录。
    func startTracking() {
        guard var target else { return }
        target.isStartedManually = true
        if !isTracking {
            target.segmentUuid = UUID().uuidString.lowercased()
        }
        locationError = nil
        replaceTarget(with: target)
        if authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if authorizationStatus == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
    }

    /// 停止手动开始的记录；持续记录要关闭 App 内开关，或在系统设置中取消“始终”权限。
    func stopTracking() {
        guard var target else { return }
        target.isStartedManually = false
        replaceTarget(with: target)
    }

    func setContinuousRecordingEnabled(_ isEnabled: Bool, userUuid: String) {
        defaults.set(isEnabled, forKey: Self.continuousKey(for: userUuid))
        isContinuousRecordingEnabled = isEnabled
        // 打开时由持续记录接管，关闭时一并停止手动开始的记录，避免关闭后仍在记录。
        if !isEnabled || isBackgroundLocationAuthorized {
            stopTracking()
        }
        updateRecording()
    }

    /// 根据权限、开关和记录目标决定开始还是停止定位。
    private func updateRecording() {
        let shouldRecord = isAuthorized && target != nil
            && (recordingMode == .continuous || target?.isStartedManually == true)
        guard shouldRecord else {
            if isTracking {
                manager.stopUpdatingLocation()
                manager.stopUpdatingHeading()
            }
            manager.stopMonitoringSignificantLocationChanges()
            isTracking = false
            return
        }
        startHeadingUpdatesIfAvailable()
        manager.startUpdatingLocation()
        // 系统结束 App 后，较大的位置变化会让系统在后台重新启动 App，从而继续记录。
        if isBackgroundLocationAuthorized, CLLocationManager.significantLocationChangeMonitoringAvailable() {
            manager.startMonitoringSignificantLocationChanges()
        }
        isTracking = true
    }

    /// App 生命周期由应用根部转交，避免某个 Tab 或 sheet 的显示状态意外停止记录。
    func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            updateRecording()
        } else if phase == .background {
            // 方向只用于地图箭头，进入后台后停止读取指南针以减少耗电。
            manager.stopUpdatingHeading()
            if isTracking, !isBackgroundLocationAuthorized {
                locationError = "定位权限为“使用 App 期间”，离开 App 后手动记录可能中断。"
            }
        }
    }

    /// 退出登录时停止记录并清除记录目标；已经保存的足迹仍留在手机上。
    func reset() {
        finishLocationRequest(with: .failure(LocationRequestError.cancelled))
        replaceTarget(with: nil)
        currentLocation = nil
        lastSavedLocation = nil
        latestHeadingDegrees = nil
        latestCourseHeadingDegrees = nil
        locationError = nil
    }

    // MARK: - 单次定位

    /// 为地图定位触发一次异步请求；调用方不需要等待结果时使用这个便捷入口。
    func requestCurrentLocation() {
        Task { _ = try? await requestFreshLocation() }
    }

    /// 请求一条新的 GPS 坐标并等待结果；单次请求不会保存为足迹。
    func requestFreshLocation() async throws -> CurrentLocationFix {
        locationError = nil
        return try await withCheckedThrowingContinuation { continuation in
            locationWaiters.append(continuation)
            // 单次定位只需要使用期间权限，不借此请求后台位置权限。
            if authorizationStatus == .notDetermined {
                // 用户选择权限期间不计时，授权完成后再开始定位。
                manager.requestWhenInUseAuthorization()
            } else if isAuthorized {
                startWaitingForLocation()
            } else {
                finishLocationRequest(with: .failure(LocationRequestError.permissionDenied))
            }
        }
    }

    /// 开始单次定位并计时；如果已经在定位，后加入的调用方重新获得完整的等待时间。
    private func startWaitingForLocation() {
        startHeadingUpdatesIfAvailable()
        currentLocationManager.startUpdatingLocation()
        locationDeadlineTask?.cancel()
        locationDeadlineTask = Task { [weak self, secondsBeforeAcceptingBestFix, maximumWaitingSeconds] in
            for second in 1...maximumWaitingSeconds {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                if second >= secondsBeforeAcceptingBestFix, let bestWaitingFix {
                    finishLocationRequest(with: .success(bestWaitingFix))
                    return
                }
            }
            guard let self else { return }
            // 如果用户关闭了“精确位置”，系统只给出误差几公里的位置，重试也不会成功。
            let isPreciseLocationOff = currentLocationManager.accuracyAuthorization == .reducedAccuracy
            finishLocationRequest(with: .failure(
                isPreciseLocationOff ? LocationRequestError.preciseLocationOff : LocationRequestError.timedOut
            ))
        }
    }

    private func finishLocationRequest(with result: Result<CurrentLocationFix, Error>) {
        let waiters = locationWaiters
        locationWaiters = []
        bestWaitingFix = nil
        locationDeadlineTask?.cancel()
        locationDeadlineTask = nil
        currentLocationManager.stopUpdatingLocation()
        for waiter in waiters {
            waiter.resume(with: result)
        }
    }

    /// 用新位置回应正在等待的打卡或地图定位；误差较大时先保留，继续等待更准确的位置。
    private func offerToWaiters(_ fix: CurrentLocationFix) {
        // 系统开始定位时可能先返回很久以前的位置，不能用来打卡。
        guard !locationWaiters.isEmpty, fix.isFresh() else { return }
        if fix.accuracyM <= preciseAccuracyMeters {
            finishLocationRequest(with: .success(fix))
        } else if fix.accuracyM <= bestWaitingFix?.accuracyM ?? .infinity {
            bestWaitingFix = fix
        }
    }

    // MARK: - Core Location 回调

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        // Core Location 的 delegate 不保证运行于 MainActor，先桥接回 UI 状态所属的主 Actor。
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            self?.handleAuthorizationChange(status)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 分支条件：系统没有返回位置时无需创建异步任务；有效数组中的每个点都应按时间处理，不能只取最后一个。
        guard !locations.isEmpty else { return }
        let managerID = ObjectIdentifier(manager)
        Task { @MainActor [weak self] in
            guard let self else { return }
            handleLocationUpdates(locations, isFromRecording: managerID == ObjectIdentifier(self.manager))
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.handleLocationFailure(error)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        // 先在 delegate 线程提取 Sendable 的 Double，不能把非 Sendable 的 CLHeading 系统对象跨 Actor 传给主线程。
        let trueHeading = newHeading.trueHeading
        let magneticHeading = newHeading.magneticHeading
        Task { @MainActor [weak self] in
            self?.handleHeadingUpdate(trueHeading: trueHeading, magneticHeading: magneticHeading)
        }
    }

    private func handleAuthorizationChange(_ status: CLAuthorizationStatus) {
        authorizationStatus = status
        if isAuthorized {
            locationError = nil
            if status == .authorizedAlways, isContinuousRecordingEnabled, target?.isStartedManually == true {
                // 如果已经获得“始终”权限，改由持续记录接管；以后取消该权限就会停止记录。
                target?.isStartedManually = false
                saveTarget()
            } else if status == .authorizedWhenInUse, target?.isStartedManually == true {
                manager.requestAlwaysAuthorization()
            }
            if !locationWaiters.isEmpty, locationDeadlineTask == nil {
                startWaitingForLocation()
            }
        } else if status != .notDetermined {
            locationError = "未获得定位权限，请在系统设置中允许 Vago 使用定位。"
            finishLocationRequest(with: .failure(LocationRequestError.permissionDenied))
        }
        updateRecording()
    }

    /// 处理两个定位对象返回的位置；只有足迹记录返回的位置才保存为足迹。
    private func handleLocationUpdates(_ locations: [CLLocation], isFromRecording: Bool) {
        var didReceiveValidFix = false
        for location in locations.sorted(by: { $0.timestamp < $1.timestamp }) {
            // 分支条件：坐标、时间或精度明显无效时仅丢弃本点，不让一次漂移阻断后续正常样本。
            guard isUsableRealtimeLocation(location) else { continue }
            didReceiveValidFix = true
            updateCourseHeading(from: location)
            let fix = CurrentLocationFix(
                coordinate: location.coordinate,
                recordedAt: location.timestamp,
                accuracyM: location.horizontalAccuracy,
                headingDegrees: latestCourseHeadingDegrees ?? latestHeadingDegrees
            )
            // 每次有效回调都更新可展示的当前位置；只定位时不会保存足迹。
            currentLocation = fix
            locationError = nil
            offerToWaiters(fix)
            if isFromRecording {
                saveFootprintIfRecording(location)
            }
        }
        // 分支条件：本批 Core Location 回调没有任何可信点时才提示失败，避免有效点后被一个坏点覆盖状态。
        // 单次定位刚开始时误差大是正常的，最终失败由等待方提示。
        if !didReceiveValidFix, isFromRecording {
            locationError = "暂时无法取得有效定位，请稍后重试。"
        }
    }

    private func saveFootprintIfRecording(_ location: CLLocation) {
        guard isTracking, let target else { return }
        // 如果系统重复回调同一个点，不再保存。
        if let lastSavedLocation, lastSavedLocation.timestamp == location.timestamp,
           lastSavedLocation.distance(from: location) == 0 {
            return
        }
        // 如果离已有打卡很近，不再保存自动点，避免同一地点出现多余圆点。
        let isNearCheckin = LocalFootprintStore.shared
            .manualCheckins(userUuid: target.userUuid, tripUuid: target.tripUuid)
            .contains {
                location.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude))
                    < minimumAutomaticSampleDistanceToCheckinMeters
            }
        guard !isNearCheckin else { return }
        lastSavedLocation = location
        LocalFootprintStore.shared.saveLocal([.local(
            tripUuid: target.tripUuid,
            kind: .automaticGPS,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracyM: location.horizontalAccuracy,
            speedMps: location.speed >= 0 ? location.speed : nil,
            trackingSegmentUuid: target.segmentUuid,
            occurredAt: location.timestamp
        )], userUuid: target.userUuid)
        if let error = LocalFootprintStore.shared.persistenceError {
            locationError = error
        }
    }

    private func isUsableRealtimeLocation(_ location: CLLocation, now: Date = Date()) -> Bool {
        let coordinate = location.coordinate
        // isFinite 排除 NaN/Infinity；范围检查防止异常驱动把无效坐标带入数据库。
        guard coordinate.latitude.isFinite, coordinate.longitude.isFinite,
              (-90...90).contains(coordinate.latitude), (-180...180).contains(coordinate.longitude),
              location.horizontalAccuracy >= 0, location.horizontalAccuracy <= maximumAcceptedAccuracyMeters else {
            return false
        }
        let age = now.timeIntervalSince(location.timestamp)
        return age <= maximumPastSampleAge && age >= -maximumFutureSampleOffset
    }

    private func handleHeadingUpdate(trueHeading: CLLocationDirection, magneticHeading: CLLocationDirection) {
        // 分支条件：trueHeading 不可用时 Core Location 返回负数，此时采用磁北方向；两者都无效则保留旧值。
        let candidate = trueHeading >= 0 ? trueHeading : magneticHeading
        guard candidate.isFinite, candidate >= 0 else { return }
        latestHeadingDegrees = candidate
        // 指南针先到、GPS 点后到是正常时序；已有位置时仅更新箭头方向，不改变坐标或采样时间。
        if let currentLocation {
            self.currentLocation = CurrentLocationFix(
                coordinate: currentLocation.coordinate,
                recordedAt: currentLocation.recordedAt,
                accuracyM: currentLocation.accuracyM,
                headingDegrees: latestCourseHeadingDegrees ?? latestHeadingDegrees
            )
        }
    }

    private func updateCourseHeading(from location: CLLocation) {
        // 分支条件：设备有可靠移动速度和 GPS course 时优先使用真实行进方向，避免手机朝向与前进方向不同。
        if location.speed >= 0.5, location.course >= 0, location.course.isFinite {
            latestCourseHeadingDegrees = location.course
        } else {
            // 分支条件：当前 GPS 点无法证明设备仍在移动时释放旧 course，改由实时指南针方向驱动箭头。
            latestCourseHeadingDegrees = nil
        }
    }

    private func startHeadingUpdatesIfAvailable() {
        // 没有指南针的设备跳过；后台不需要方向。
        guard CLLocationManager.headingAvailable(), isAuthorized,
              UIApplication.shared.applicationState != .background else { return }
        manager.startUpdatingHeading()
    }

    private func handleLocationFailure(_ error: Error) {
        // 分支条件：locationUnknown 是系统可恢复的临时状态，继续等待本次十秒请求的后续回调。
        if let locationError = error as? CLError, locationError.code == .locationUnknown {
            return
        }
        // CLError 可识别用户关闭位置服务等常见情形，其余错误保留系统提供的本地化说明。
        if let locationError = error as? CLError, locationError.code == .denied {
            self.locationError = "定位服务已关闭，请在系统设置中开启后重试。"
        } else {
            locationError = "定位失败：\(error.localizedDescription)"
        }
        finishLocationRequest(with: .failure(error))
    }

    private var isAuthorized: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }

    // MARK: - 保存记录目标

    private struct RecordingTarget: Codable {
        let userUuid: String
        let tripUuid: String
        // 一段连续记录共用的编号，地图据此判断路线在哪里断开。
        var segmentUuid: String
        var isStartedManually: Bool
    }

    private static let targetKey = "vago.location.recording-target"

    private static func continuousKey(for userUuid: String) -> String {
        "vago.location.continuous.\(userUuid)"
    }

    private func loadContinuousSetting(for userUuid: String) -> Bool {
        defaults.object(forKey: Self.continuousKey(for: userUuid)) as? Bool ?? true
    }

    private func replaceTarget(with newTarget: RecordingTarget?) {
        target = newTarget
        saveTarget()
        updateRecording()
    }

    private func saveTarget() {
        guard let target else {
            defaults.removeObject(forKey: Self.targetKey)
            return
        }
        do {
            defaults.set(try JSONEncoder().encode(target), forKey: Self.targetKey)
        } catch {
            preconditionFailure("记录目标无法编码：\(error)")
        }
    }

    private func loadTarget() -> RecordingTarget? {
        guard let data = defaults.data(forKey: Self.targetKey) else { return nil }
        do {
            return try JSONDecoder().decode(RecordingTarget.self, from: data)
        } catch {
            locationError = "上次的记录行程无法读取，请重新选择记录行程。"
            return nil
        }
    }
}

/// 单次定位的可预期失败类型，View 可据此展示稳定文案而不依赖系统原始错误文本。
private enum LocationRequestError: LocalizedError {
    case permissionDenied
    case preciseLocationOff
    case timedOut
    case cancelled

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得定位权限，请在系统设置中允许 Vago 使用定位。"
        case .preciseLocationOff:
            return "定位误差过大，请在系统设置中为 Vago 打开“精确位置”后重试。"
        case .timedOut:
            return "暂时无法获取当前位置，请检查定位后重试。"
        case .cancelled:
            return "定位请求已取消。"
        }
    }
}
