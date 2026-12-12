import Foundation

/// 各页面共用的行程数据，内容来自本机数据库。创建和编辑先保存在手机上，再由 CloudSyncStore 上传。
@MainActor
final class TripContextStore: ObservableObject {
    @Published private(set) var trips: [Trip] = []
    // 足迹写入的行程，与行程状态无关；多份行程可以同时处于进行中。
    @Published private(set) var recordingTrip: Trip?
    // 已在网页端删除、因为本机还有足迹而保留的行程。
    @Published private(set) var removedOnServerUuids: Set<String> = []
    // 当前账号全部行程的飞行和火车，按出发时间排列。
    @Published private(set) var transportLegs: [TransportLeg] = []
    // 日程内容变化后增加，详情页据此重新读取。
    @Published private(set) var daysRevision = 0
    @Published private(set) var storageError: String?
    // 本机创建或修改行程、日程后调用，由同步服务负责上传。
    var onLocalEdit: (() -> Void)?

    private let store: LocalTripStore
    private let defaults: UserDefaults
    private var userUuid: String?

    init(store: LocalTripStore = .shared, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
    }

    private static func selectionKey(for userUuid: String) -> String {
        "vago.trip.recording-selection.\(userUuid)"
    }

    // MARK: - 读取

    func load(for userUuid: String) {
        self.userUuid = userUuid
        do {
            try importLegacyTrips(for: userUuid)
            try reload()
        } catch {
            storageError = "本机行程读取失败：\(error.localizedDescription)"
        }
    }

    func reload() throws {
        guard let userUuid else { return }
        let records = try store.trips(userUuid: userUuid)
        trips = records.map(\.trip)
        removedOnServerUuids = Set(records.filter(\.isRemovedOnServer).map(\.uuid))
        transportLegs = try store.legs(userUuid: userUuid)
        daysRevision += 1
        storageError = nil
        updateRecordingTrip(for: userUuid)
    }

    func days(for trip: Trip) throws -> [ItineraryDay] {
        guard let userUuid else { throw TripStorageError.signedOut }
        return try store.days(userUuid: userUuid, trip: trip)
    }

    func clear() {
        userUuid = nil
        trips = []
        recordingTrip = nil
        removedOnServerUuids = []
        transportLegs = []
        storageError = nil
    }

    func transportLegs(tripUuid: String) -> [TransportLeg] {
        transportLegs.filter { $0.tripUuid == tripUuid }
    }

    // MARK: - 创建和编辑

    func createTrip(title: String, destination: String?, startDate: Date, endDate: Date) throws {
        // 服务端的行程编号是 32 位小写十六进制，手机生成同样格式的编号，上传后不需要更换。
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        try save(Trip(
            uuid: uuid, title: title, destination: destination, startDate: startDate, endDate: endDate,
            status: TripStatus.notStarted.rawValue
        ))
    }

    func save(_ trip: Trip) throws {
        guard let userUuid else { throw TripStorageError.signedOut }
        try store.saveLocal(trip, userUuid: userUuid)
        try reload()
        onLocalEdit?()
    }

    func saveDay(_ day: ItineraryDay, tripUuid: String) throws {
        guard let userUuid else { throw TripStorageError.signedOut }
        try store.saveLocal(day, userUuid: userUuid, tripUuid: tripUuid)
        daysRevision += 1
        onLocalEdit?()
    }

    /// 保存交通行程；newTrip 是为它新建的行程，两者同时保存。
    func saveLeg(_ leg: TransportLeg, creating newTrip: Trip? = nil) throws {
        guard let userUuid else { throw TripStorageError.signedOut }
        try store.saveLocal(leg, creating: newTrip, userUuid: userUuid)
        // 如果新建了行程，行程列表也要更新。
        if newTrip == nil {
            transportLegs = try store.legs(userUuid: userUuid)
        } else {
            try reload()
        }
        onLocalEdit?()
    }

    func deleteLeg(uuid: String) throws {
        guard let userUuid else { throw TripStorageError.signedOut }
        try store.removeLeg(uuid: uuid, userUuid: userUuid)
        transportLegs = try store.legs(userUuid: userUuid)
        onLocalEdit?()
    }

    // MARK: - 记录行程

    func selectRecordingTrip(_ trip: Trip) {
        guard let userUuid, trips.contains(where: { $0.uuid == trip.uuid }) else { return }
        defaults.set(trip.uuid, forKey: Self.selectionKey(for: userUuid))
        recordingTrip = trip
    }

    private func updateRecordingTrip(for userUuid: String) {
        let selectedUuid = defaults.string(forKey: Self.selectionKey(for: userUuid))
        if let selected = trips.first(where: { $0.uuid == selectedUuid }) {
            recordingTrip = selected
            return
        }
        // 如果用户没有选择，并且只有一份行程正在进行，默认记录到这份行程。
        let inProgress = trips.filter { $0.status == TripStatus.inProgress.rawValue }
        recordingTrip = inProgress.count == 1 ? inProgress[0] : nil
        if let recordingTrip {
            defaults.set(recordingTrip.uuid, forKey: Self.selectionKey(for: userUuid))
        }
    }

    /// 把旧版本缓存在 UserDefaults 里的行程列表移入本机数据库。
    private func importLegacyTrips(for userUuid: String) throws {
        let key = "vago.trip.cached-list.\(userUuid)"
        guard let data = defaults.data(forKey: key) else { return }
        try store.importCached(JSONDecoder().decode([Trip].self, from: data), userUuid: userUuid)
        defaults.removeObject(forKey: key)
    }
}

private enum TripStorageError: LocalizedError {
    case signedOut

    var errorDescription: String? { "登录资料暂不可用，请稍后重试。" }
}
