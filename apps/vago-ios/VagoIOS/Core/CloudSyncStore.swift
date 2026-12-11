import Combine
import Foundation
import Network

/// 负责手机与服务端之间的数据往来：
/// 行程和日程默认双向同步；足迹只有用户打开“上传足迹到云端”后才上传，从服务端读取时只补充本机缺少的内容。
@MainActor
final class CloudSyncStore: ObservableObject {
    // 默认关闭，由用户在“我的 > 足迹”中打开。
    @Published private(set) var isFootprintUploadEnabled = false
    @Published private(set) var isNetworkAvailable = false
    @Published private(set) var isSyncing = false
    @Published private(set) var tripError: String?
    @Published private(set) var footprintError: String?
    @Published private var hasNetworkPathResult = false
    @Published private var serverStatus: MapConnectionStatus = .connecting

    private enum Work {
        case trips, footprintUpload, footprintDownload
    }

    private struct Account {
        let userUuid: String
        let session: SessionStore
        let tripContext: TripContextStore
    }

    private let client = APIClient()
    private let trips: LocalTripStore
    private let footprints: LocalFootprintStore
    private let defaults = UserDefaults.standard
    private let networkMonitor = NWPathMonitor()
    private var localEditSubscription: AnyCancellable?

    private var account: Account?
    // 同一时间只有一个同步任务；进行中又有新请求时，等当前一轮结束后继续处理。
    private var requestedWork: Set<Work> = []
    private var runningTask: Task<Void, Never>?
    private var uploadDelayTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var retryAttempt = 0

    init(trips: LocalTripStore = .shared, footprints: LocalFootprintStore = .shared) {
        self.trips = trips
        self.footprints = footprints
        localEditSubscription = footprints.localEdits.sink { [weak self] in
            self?.scheduleFootprintUpload()
        }
        networkMonitor.pathUpdateHandler = { [weak self] path in
            let isAvailable = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.handleNetworkAvailability(isAvailable)
            }
        }
        networkMonitor.start(queue: DispatchQueue(label: "com.vago.ios.network-monitor"))
    }

    var syncError: String? {
        let errors = [tripError, footprintError].compactMap { $0 }
        return errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    var connectionStatus: MapConnectionStatus {
        // 系统尚未给出网络路径结果时先显示“正在连接”，避免启动瞬间误报断网。
        guard hasNetworkPathResult else { return .connecting }
        return isNetworkAvailable ? serverStatus : .networkDisconnected
    }

    // MARK: - 账号和开关

    func activate(userUuid: String, session: SessionStore, tripContext: TripContextStore) {
        deactivate()
        account = Account(userUuid: userUuid, session: session, tripContext: tripContext)
        isFootprintUploadEnabled = defaults.bool(forKey: Self.uploadKey(for: userUuid))
        tripContext.onLocalEdit = { [weak self] in
            Task { await self?.run([.trips]) }
        }
    }

    func deactivate() {
        account?.tripContext.onLocalEdit = nil
        account = nil
        requestedWork = []
        runningTask?.cancel()
        runningTask = nil
        uploadDelayTask?.cancel()
        uploadDelayTask = nil
        retryTask?.cancel()
        retryTask = nil
        retryAttempt = 0
        isSyncing = false
        isFootprintUploadEnabled = false
        tripError = nil
        footprintError = nil
    }

    func setFootprintUploadEnabled(_ isEnabled: Bool) {
        guard let account else { return }
        defaults.set(isEnabled, forKey: Self.uploadKey(for: account.userUuid))
        isFootprintUploadEnabled = isEnabled
        if isEnabled {
            Task { await run([.trips, .footprintUpload]) }
        } else {
            uploadDelayTask?.cancel()
            uploadDelayTask = nil
            footprintError = nil
        }
    }

    private static func uploadKey(for userUuid: String) -> String {
        "vago.footprint.cloud-upload.\(userUuid)"
    }

    // MARK: - 触发同步

    /// 同步行程、日程和当前记录行程的足迹；启动、回到前台、恢复网络和手动刷新时调用。
    func sync() async {
        await run([.trips, .footprintUpload, .footprintDownload])
    }

    /// 读取某份行程在服务端的足迹，补充到本机。
    func downloadFootprints(tripUuid: String) async throws {
        guard let account else { return }
        // 如果行程还没有上传，服务端不会有它的足迹。
        guard let record = try trips.trip(userUuid: account.userUuid, tripUuid: tripUuid),
              record.isOnServer, !record.isRemovedOnServer else { return }
        let remote: [TravelFootprint] = try await get("footprints/trips/\(tripUuid)/footprints", account: account)
        footprints.mergeRemote(remote, userUuid: account.userUuid, tripUuid: tripUuid)
    }

    private func run(_ work: Set<Work>) async {
        guard account != nil else { return }
        requestedWork.formUnion(work)
        if let runningTask {
            await runningTask.value
            return
        }
        let task = Task { [weak self] in
            while let self, !Task.isCancelled, !self.requestedWork.isEmpty, let account = self.account {
                let current = self.requestedWork
                self.requestedWork = []
                await self.perform(current, account: account)
            }
            // 如果任务已被取消，runningTask 可能已经属于新登录的账号，不能清空。
            if !Task.isCancelled {
                self?.runningTask = nil
            }
        }
        runningTask = task
        await task.value
    }

    private func perform(_ work: Set<Work>, account: Account) async {
        guard case .signedIn = account.session.state else { return }
        isSyncing = true
        var errors: [Error] = []
        do {
            if work.contains(.trips) {
                let tripErrors = try await syncTrips(account)
                tripError = Self.message(for: tripErrors)
                errors += tripErrors
            }
            if work.contains(.footprintUpload), isFootprintUploadEnabled {
                let uploadErrors = try await uploadFootprints(account)
                footprintError = Self.message(for: uploadErrors)
                errors += uploadErrors
            }
            if work.contains(.footprintDownload), let trip = account.tripContext.recordingTrip {
                try await downloadFootprints(tripUuid: trip.uuid)
            }
        } catch {
            // 如果账号已退出或切换，这一轮的结果与当前账号无关。
            guard !Task.isCancelled, self.account?.userUuid == account.userUuid else { return }
            tripError = error.localizedDescription
            errors.append(error)
        }
        guard !Task.isCancelled else { return }
        isSyncing = false
        serverStatus = errors.contains(where: { $0 is URLError }) ? .serverUnavailable : .online
        if errors.contains(where: Self.isTemporary) {
            scheduleRetry()
        } else {
            retryAttempt = 0
        }
    }

    // MARK: - 行程和日程

    /// 先拉取再上传：服务端较新的内容先写入本机，剩下的本机修改才上传，避免覆盖网页端刚做的修改。
    /// 单份行程上传失败不影响其他行程，失败原因通过返回值带回；网络不通时直接抛出。
    private func syncTrips(_ account: Account) async throws -> [Error] {
        let userUuid = account.userUuid
        var errors: [Error] = []
        var remoteTrips: [Trip] = try await get("travel/trips", account: account)
        try trips.mergeRemote(remoteTrips, userUuid: userUuid) { tripUuid in
            footprints.hasFootprints(userUuid: userUuid, tripUuid: tripUuid)
        }
        try account.tripContext.reload()

        for record in try trips.tripsToUpload(userUuid: userUuid) where !record.isOnServer {
            do {
                let created: Trip = try await send("travel/trips", "POST", TripCreateRequest(trip: record.trip), account: account)
                try trips.markOnServer(record)
                remoteTrips.append(created)
            } catch let APIError.server(_, statusCode) where statusCode == 409 {
                // 如果编号对应的行程已在网页端删除，只保留本机的这一份。
                try trips.markRemovedOnServer(record)
            } catch {
                try Self.rethrowIfOffline(error)
                errors.append(error)
            }
        }

        let remoteDays: [TripDays] = try await get("travel/trip-days", account: account)
        for item in remoteDays {
            try trips.mergeRemote(item.days, userUuid: userUuid, tripUuid: item.tripUuid)
        }

        let remoteByUuid = Dictionary(remoteTrips.map { ($0.uuid, $0) }, uniquingKeysWith: { _, newer in newer })
        for record in try trips.tripsToUpload(userUuid: userUuid) where record.isOnServer {
            guard let remote = remoteByUuid[record.uuid] else { continue }
            do {
                try await upload(record, remote: remote, account: account)
            } catch {
                try Self.rethrowIfOffline(error)
                errors.append(error)
            }
        }
        try account.tripContext.reload()
        return errors
    }

    /// 上传一份行程的资料、日程和状态。服务端不允许修改已结束的行程，所以需要时先重新打开，最后再设置状态。
    private func upload(_ record: LocalTripRecord, remote: Trip, account: Account) async throws {
        let edited = record.trip
        let version = record.updatedAt
        let path = "travel/trips/\(edited.uuid)"
        let days = try trips.daysToUpload(userUuid: account.userUuid, trip: edited)
        let isDetailsChanged = record.isPendingUpload && !edited.hasSameDetails(as: remote)
        let finalStatus = record.isPendingUpload ? edited.status : remote.status
        var current = remote

        if current.status == TripStatus.ended.rawValue, isDetailsChanged || !days.isEmpty {
            current = try await send(
                path, "PUT", TripStatusUpdateRequest(status: TripStatus.inProgress.rawValue), account: account
            )
        }
        if isDetailsChanged {
            current = try await send(path, "PUT", TripUpdateRequest(trip: edited), account: account)
        }
        for day in days {
            let saved: ItineraryDay = try await send(
                "\(path)/days/\(day.dayIndex)", "PUT", ItineraryDayUpdateRequest(day: day), account: account
            )
            try trips.confirmUpload(of: day, remote: saved, userUuid: account.userUuid, tripUuid: edited.uuid)
        }
        if current.status != finalStatus {
            current = try await send(path, "PUT", TripStatusUpdateRequest(status: finalStatus), account: account)
        }
        if record.isPendingUpload {
            try trips.confirmUpload(record, remote: current, uploadedVersion: version)
        }
    }

    // MARK: - 足迹

    /// 上传还没有上传过的 GPS 点和打卡。上传后本机记录继续保留；还没有上传的行程，其足迹等行程上传后再传。
    private func uploadFootprints(_ account: Account) async throws -> [Error] {
        let userUuid = account.userUuid
        let uploadableTrips = Set(try trips.trips(userUuid: userUuid)
            .filter { $0.isOnServer && !$0.isRemovedOnServer }
            .map(\.uuid))
        let pending = footprints.pendingUploads(userUuid: userUuid).filter { uploadableTrips.contains($0.tripUuid) }
        var errors: [Error] = []
        for (tripUuid, records) in Dictionary(grouping: pending, by: \.tripUuid) {
            let checkinType = TravelFootprintType.manualCheckin.rawValue
            do {
                for batch in records.filter({ $0.footprintType != checkinType }).chunked(into: 100) {
                    // 如果用户在上传过程中关闭了开关，剩下的不再上传。
                    guard isFootprintUploadEnabled else { return errors }
                    // 离打卡太近的点服务端会跳过，重传也不会保存，所以同样视为已处理。
                    let _: LocationSyncResult = try await send(
                        "footprints/location-samples/sync", "POST",
                        LocationSyncPayload(
                            tripUuid: tripUuid, samples: batch.map { LocationSampleUpload(footprint: $0.footprint) }
                        ),
                        account: account
                    )
                    footprints.markUploaded(batch)
                }
            } catch {
                try Self.rethrowIfOffline(error)
                errors.append(error)
            }
            for record in records where record.footprintType == checkinType {
                guard isFootprintUploadEnabled else { return errors }
                do {
                    let saved = try await uploadCheckin(record, account: account)
                    footprints.mergeRemote([saved], userUuid: userUuid, tripUuid: tripUuid)
                } catch {
                    try Self.rethrowIfOffline(error)
                    errors.append(error)
                }
            }
        }
        return errors
    }

    private func uploadCheckin(_ record: LocalFootprintRecord, account: Account) async throws -> TravelFootprint {
        // 如果服务端已有这次打卡，只更新名称和备注。
        if let serverUuid = record.serverUuid {
            return try await send(
                "footprints/checkins/footprint/\(serverUuid)", "PATCH",
                CheckinUpdateRequest(locationName: record.locationName ?? "未命名地点", note: record.note ?? ""),
                account: account
            )
        }
        guard let clientEventUuid = UUID(uuidString: record.clientEventUuid) else {
            preconditionFailure("手机生成的打卡编号必须是 UUID")
        }
        return try await send(
            "footprints/checkins/footprint", "POST",
            CheckinRequest(
                tripUuid: record.tripUuid,
                clientEventUuid: clientEventUuid,
                locationName: record.locationName ?? "未命名地点",
                latitude: record.latitude,
                longitude: record.longitude,
                note: record.note,
                trackingSegmentUuid: record.trackingSegmentUuid,
                checkedAt: record.occurredAt
            ),
            account: account
        )
    }

    /// 积累到 20 条立即上传，否则约 30 秒后合并上传，减少请求次数。
    private func scheduleFootprintUpload() {
        // 如果正在等待重试，由重试任务一并上传。
        guard let account, isFootprintUploadEnabled, isNetworkAvailable, retryTask == nil else { return }
        if footprints.pendingCount(userUuid: account.userUuid) >= 20, runningTask == nil {
            uploadDelayTask?.cancel()
            uploadDelayTask = nil
            Task { await run([.footprintUpload]) }
        } else if uploadDelayTask == nil {
            uploadDelayTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                self?.uploadDelayTask = nil
                await self?.run([.footprintUpload])
            }
        }
    }

    // MARK: - 网络

    private func handleNetworkAvailability(_ isAvailable: Bool) {
        let becameAvailable = isAvailable && !isNetworkAvailable
        hasNetworkPathResult = true
        isNetworkAvailable = isAvailable
        if becameAvailable {
            serverStatus = .connecting
            Task { await sync() }
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryAttempt = min(retryAttempt + 1, 4)
        let delay = min(30.0 * pow(2, Double(retryAttempt - 1)), 300.0)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.retryTask = nil
            await self?.sync()
        }
    }

    private func get<Value: Decodable>(_ path: String, account: Account) async throws -> Value {
        let value: Value = try await client.request(path: path, tokenProvider: account.session, timeoutInterval: 10)
        try ensureCurrent(account)
        return value
    }

    private func send<Value: Decodable, Body: Encodable>(
        _ path: String, _ method: String, _ body: Body, account: Account
    ) async throws -> Value {
        let value: Value = try await client.request(
            path: path, method: method, body: body, tokenProvider: account.session
        )
        try ensureCurrent(account)
        return value
    }

    /// 如果请求期间账号已退出或切换，停止处理，避免写入另一个账号。
    private func ensureCurrent(_ account: Account) throws {
        guard self.account?.userUuid == account.userUuid else { throw CancellationError() }
    }

    private static func rethrowIfOffline(_ error: Error) throws {
        if error is URLError || error is CancellationError { throw error }
    }

    /// 判断错误是否可能稍后自行恢复，例如断网、限流和服务端故障。
    private static func isTemporary(_ error: Error) -> Bool {
        if case let APIError.server(_, statusCode) = error {
            return statusCode == 429 || statusCode >= 500
        }
        return error is URLError
    }

    private static func message(for errors: [Error]) -> String? {
        errors.isEmpty ? nil : errors.map(\.localizedDescription).joined(separator: "\n")
    }
}

private struct LocationSyncPayload: Encodable {
    // 每个请求只属于一份行程，最多 100 个点。
    let tripUuid: String
    let samples: [LocationSampleUpload]
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
