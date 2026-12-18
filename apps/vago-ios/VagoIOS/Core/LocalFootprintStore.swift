import Foundation
import Combine
import SwiftData

/// 手机上的一条足迹（GPS 点或手动打卡）。足迹以本机记录为准，服务端只保存用户选择上传的副本。
/// isPendingUpload 表示“尚未上传，或上传后又在本机改过”；serverUuid 为空表示还不知道服务端编号。
@Model
final class LocalFootprintRecord {
    @Attribute(.unique) var storageKey: String
    var userUuid: String
    var tripUuid: String
    var serverUuid: String?
    var clientEventUuid: String
    var footprintType: String
    var latitude: Double
    var longitude: Double
    var accuracyM: Double?
    var speedMps: Double?
    var trackingSegmentUuid: String?
    var locationName: String?
    var note: String?
    var occurredAt: Date
    var isPendingUpload: Bool
    // 以下字段用于导入的足迹。在声明处写默认值，已有数据库可以自动升级。
    var endedAt: Date? = nil
    var address: String? = nil
    var dataSource: String = "VAGO"
    var importBatchUuid: String? = nil

    init(userUuid: String, footprint: TravelFootprint, isPendingUpload: Bool) {
        storageKey = Self.key(userUuid: userUuid, clientEventUuid: footprint.clientEventUuid)
        self.userUuid = userUuid
        tripUuid = footprint.tripUuid
        serverUuid = isPendingUpload ? nil : footprint.uuid
        clientEventUuid = footprint.clientEventUuid
        footprintType = footprint.footprintType.rawValue
        latitude = footprint.latitude
        longitude = footprint.longitude
        accuracyM = footprint.accuracyM
        speedMps = footprint.speedMps
        trackingSegmentUuid = footprint.trackingSegmentUuid
        locationName = footprint.locationName
        note = footprint.note
        occurredAt = footprint.occurredAt
        self.isPendingUpload = isPendingUpload
        endedAt = footprint.endedAt
        address = footprint.address
        dataSource = footprint.source
        importBatchUuid = footprint.importBatchUuid
    }

    static func key(userUuid: String, clientEventUuid: String) -> String {
        "\(userUuid)|\(FootprintMergeKey.normalize(clientEventUuid))"
    }

    var footprint: TravelFootprint {
        TravelFootprint(
            uuid: serverUuid ?? clientEventUuid,
            clientEventUuid: clientEventUuid,
            tripUuid: tripUuid,
            footprintType: TravelFootprintType(rawValue: footprintType) ?? .automaticGPS,
            latitude: latitude,
            longitude: longitude,
            accuracyM: accuracyM,
            speedMps: speedMps,
            trackingSegmentUuid: trackingSegmentUuid,
            locationName: locationName,
            note: note,
            occurredAt: occurredAt,
            endedAt: endedAt,
            address: address,
            dataSource: dataSource,
            importBatchUuid: importBatchUuid
        )
    }

    /// 发生时间；到访从到达到离开，其他足迹的首尾相同。
    fileprivate var timeRange: ClosedRange<Date> { occurredAt...max(occurredAt, endedAt ?? occurredAt) }

    /// 判断本机的地点名称和备注是否与服务端一致；空备注和没有备注视为相同。
    fileprivate func hasSameText(as footprint: TravelFootprint) -> Bool {
        locationName == footprint.locationName && (note ?? "") == (footprint.note ?? "")
    }

    /// 全量替换时用文件内容改写编号相同的记录；服务端副本已经清除，按新记录等待上传。
    func replaceContent(with footprint: TravelFootprint) {
        copyContent(from: footprint)
        clientEventUuid = footprint.clientEventUuid
        endedAt = footprint.endedAt
        address = footprint.address
        dataSource = footprint.source
        importBatchUuid = footprint.importBatchUuid
        serverUuid = nil
        isPendingUpload = true
    }

    fileprivate func copyContent(from footprint: TravelFootprint) {
        tripUuid = footprint.tripUuid
        footprintType = footprint.footprintType.rawValue
        latitude = footprint.latitude
        longitude = footprint.longitude
        accuracyM = footprint.accuracyM
        speedMps = footprint.speedMps
        trackingSegmentUuid = footprint.trackingSegmentUuid
        locationName = footprint.locationName
        note = footprint.note
        occurredAt = footprint.occurredAt
    }
}

/// 用户已删除、还没有通知服务端的打卡。只保存编号，名称、备注和坐标已随打卡一起删除。
@Model
final class LocalCheckinDeletion {
    @Attribute(.unique) var storageKey: String
    var userUuid: String
    // 原样保存打卡编号，请求服务端删除时使用。
    var clientEventUuid: String
    var deletedAt: Date

    init(userUuid: String, clientEventUuid: String, deletedAt: Date) {
        storageKey = LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: clientEventUuid)
        self.userUuid = userUuid
        self.clientEventUuid = clientEventUuid
        self.deletedAt = deletedAt
    }
}

/// 某个账号的足迹发生了哪些变化，地图据此决定要更新多少内容。
struct FootprintChange {
    enum Kind {
        // 只新增了这些足迹，原有足迹没有变化。
        case added([TravelFootprint])
        // 某份行程的足迹有其他变化；tripUuid 为空表示可能涉及全部行程。
        // times 是位置或时间有变化的足迹所在的时间，只修改文字时是空数组；为 nil 表示不知道有哪些。
        case modified(tripUuid: String?, times: [ClosedRange<Date>]?)
        // 用户删除了这次打卡。
        case removed(TravelFootprint)
    }

    let userUuid: String
    let kind: Kind
}

/// 本机足迹数据库，按账号隔离。服务端返回的内容只能补充或更新这里的记录，不能删除它们。
@MainActor
final class LocalFootprintStore: ObservableObject {
    static let shared = LocalFootprintStore()

    @Published private(set) var persistenceError: String? = nil
    // 每次成功写入都会增加，待上传数量等文字据此更新。
    @Published private(set) var revision = 0
    // 地图内容有变化时发出，上传标记的变化不包含在内。
    let changes = PassthroughSubject<FootprintChange, Never>()
    // 本机新增或修改足迹后发出通知，上传服务据此安排上传。
    let localEdits = PassthroughSubject<Void, Never>()
    // 用户删除打卡后发出通知，同步服务据此请求服务端删除。
    let checkinDeletions = PassthroughSubject<Void, Never>()
    // App 启动后删除过的打卡。服务端删除成功后仍保留在内存中，避免更早开始的下载把它们写回来。
    private var deletedCheckinKeys: Set<String> = []
    private let container: ModelContainer?

    init(inMemory: Bool = false, storeURL: URL? = nil) {
        do {
            let configuration = storeURL.map { ModelConfiguration(url: $0) }
                ?? ModelConfiguration(isStoredInMemoryOnly: inMemory)
            container = try ModelContainer(
                for: LocalFootprintRecord.self, LocalCheckinDeletion.self,
                configurations: configuration
            )
        } catch {
            container = nil
            persistenceError = "本地足迹数据库无法打开：\(error.localizedDescription)"
        }
    }

    // MARK: - 读取

    func footprints(userUuid: String, tripUuid: String) -> [LocalFootprintRecord] {
        let user = userUuid
        let trip = tripUuid
        return fetch(#Predicate { $0.userUuid == user && $0.tripUuid == trip })
    }

    func manualCheckins(userUuid: String, tripUuid: String) -> [LocalFootprintRecord] {
        let user = userUuid
        let trip = tripUuid
        let kind = TravelFootprintType.manualCheckin.rawValue
        return fetch(#Predicate { $0.userUuid == user && $0.tripUuid == trip && $0.footprintType == kind })
    }

    /// 判断某份行程在本机是否有足迹。
    func hasFootprints(userUuid: String, tripUuid: String) -> Bool {
        guard let context = container?.mainContext else { return false }
        let user = userUuid
        let trip = tripUuid
        var descriptor = FetchDescriptor<LocalFootprintRecord>(
            predicate: #Predicate { $0.userUuid == user && $0.tripUuid == trip }
        )
        descriptor.fetchLimit = 1
        do {
            return try !context.fetch(descriptor).isEmpty
        } catch {
            persistenceError = "本地足迹读取失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 尚未上传或上传后又改过的足迹，按发生时间排列。
    func pendingUploads(userUuid: String) -> [LocalFootprintRecord] {
        let user = userUuid
        return fetch(#Predicate { $0.userUuid == user && $0.isPendingUpload })
    }

    func pendingCount(userUuid: String) -> Int {
        guard let context = container?.mainContext else { return 0 }
        let user = userUuid
        let descriptor = FetchDescriptor<LocalFootprintRecord>(
            predicate: #Predicate { $0.userUuid == user && $0.isPendingUpload }
        )
        do {
            return try context.fetchCount(descriptor)
        } catch {
            persistenceError = "本地足迹读取失败：\(error.localizedDescription)"
            return 0
        }
    }

    // MARK: - 写入

    /// 保存在本机产生或修改的足迹，并标记为待上传；已知的服务端编号会保留，之后按修改上传。
    func saveLocal(_ items: [TravelFootprint], userUuid: String) {
        guard let context = container?.mainContext else { return }
        var hasUpdatedRecords = false
        var times: [ClosedRange<Date>] = []
        for item in items {
            if let record = record(userUuid: userUuid, clientEventUuid: item.clientEventUuid) {
                times.append(record.timeRange)
                record.copyContent(from: item)
                record.isPendingUpload = true
                hasUpdatedRecords = true
                times.append(record.timeRange)
            } else {
                times.append(item.occurredAt...max(item.occurredAt, item.endedAt ?? item.occurredAt))
                context.insert(LocalFootprintRecord(userUuid: userUuid, footprint: item, isPendingUpload: true))
            }
        }
        if save(context) {
            // 如果改写了已有足迹，它原来所在的日期也可能变化，地图需要重新读取。
            changes.send(FootprintChange(
                userUuid: userUuid, kind: hasUpdatedRecords ? .modified(tripUuid: nil, times: times) : .added(items)
            ))
        }
        localEdits.send()
    }

    /// 修改打卡的名称和备注，不改变坐标、时间和已知的服务端编号。
    func updateCheckin(key: String, userUuid: String, locationName: String, note: String?) {
        guard let context = container?.mainContext,
              let record = record(userUuid: userUuid, clientEventUuid: key) else { return }
        record.locationName = locationName
        record.note = note
        record.isPendingUpload = true
        if save(context) {
            changes.send(FootprintChange(userUuid: userUuid, kind: .modified(tripUuid: record.tripUuid, times: [])))
        }
        localEdits.send()
    }

    /// 删除一次手动打卡，并在同一次保存中记下它的编号，等待服务端删除。保存失败时两项都撤回。
    func deleteCheckin(key: String, userUuid: String, now: Date = Date()) throws {
        guard let context = container?.mainContext else { throw FootprintStorageError.unavailable }
        let storageKey = LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: key)
        let kind = TravelFootprintType.manualCheckin.rawValue
        // 如果打卡已经不存在，例如刚被全量替换，没有需要删除的内容。
        guard let record = try context.fetch(FetchDescriptor<LocalFootprintRecord>(
            predicate: #Predicate { $0.storageKey == storageKey && $0.footprintType == kind }
        )).first else { return }
        let footprint = record.footprint
        context.delete(record)
        context.insert(LocalCheckinDeletion(
            userUuid: userUuid, clientEventUuid: footprint.clientEventUuid, deletedAt: now
        ))
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        deletedCheckinKeys.insert(storageKey)
        revision += 1
        changes.send(FootprintChange(userUuid: userUuid, kind: .removed(footprint)))
        checkinDeletions.send()
    }

    /// 等待服务端删除的打卡编号，按删除时间排列。
    func pendingCheckinDeletions(userUuid: String) throws -> [String] {
        guard let context = container?.mainContext else { throw FootprintStorageError.unavailable }
        let user = userUuid
        return try context.fetch(FetchDescriptor<LocalCheckinDeletion>(
            predicate: #Predicate { $0.userUuid == user }, sortBy: [SortDescriptor(\.deletedAt)]
        )).map(\.clientEventUuid)
    }

    /// 服务端删除成功后，不再需要保留这条打卡的编号。
    func confirmCheckinDeletion(clientEventUuid: String, userUuid: String) throws {
        guard let context = container?.mainContext else { throw FootprintStorageError.unavailable }
        let key = LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: clientEventUuid)
        for deletion in try context.fetch(FetchDescriptor<LocalCheckinDeletion>(
            predicate: #Predicate { $0.storageKey == key }
        )) {
            context.delete(deletion)
        }
        try context.save()
    }

    /// 读取一次等待上传的打卡；如果它已被删除或已经上传，返回空。
    func pendingCheckin(clientEventUuid: String, userUuid: String) -> LocalFootprintRecord? {
        guard let record = record(userUuid: userUuid, clientEventUuid: clientEventUuid), record.isPendingUpload else {
            return nil
        }
        return record
    }

    /// 把旧版本存在 UserDefaults 里的待传 GPS 点移入本机数据库，保存成功后才清除原数据。
    func importLegacySamples(userUuid: String, defaults: UserDefaults = .standard) {
        let key = "vago.location.pending.\(userUuid)"
        guard let data = defaults.data(forKey: key) else { return }
        do {
            let samples = try JSONDecoder().decode([PendingLocationSample].self, from: data)
            saveLocal(samples.map(\.footprint), userUuid: userUuid)
            guard persistenceError == nil else { return }
            defaults.removeObject(forKey: key)
        } catch {
            persistenceError = "旧版本的待传足迹无法读取：\(error.localizedDescription)"
        }
    }

    /// 把服务端副本合并到本机。服务端没有返回的记录原样保留；本机改过但还没上传的文字也不会被覆盖。
    func mergeRemote(_ items: [TravelFootprint], userUuid: String, tripUuid: String) {
        // 如果服务端没有这份行程的足迹，不必读出本机的全部记录。
        guard !items.isEmpty, let context = container?.mainContext else { return }
        // 用户删除过的打卡不再写回；如果读不出删除记录，先不合并，避免它们重新出现。
        var deletedKeys = deletedCheckinKeys
        do {
            deletedKeys.formUnion(try pendingCheckinDeletions(userUuid: userUuid).map {
                LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: $0)
            })
        } catch {
            persistenceError = "本地足迹读取失败：\(error.localizedDescription)"
            return
        }
        // 一次读出整份行程再比对，避免每条足迹都查一次数据库。
        let records = Dictionary(
            uniqueKeysWithValues: footprints(userUuid: userUuid, tripUuid: tripUuid).map { ($0.storageKey, $0) }
        )
        var times: [ClosedRange<Date>] = []
        for item in items where item.tripUuid == tripUuid {
            let key = LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: item.clientEventUuid)
            guard !deletedKeys.contains(key) else { continue }
            guard let record = records[key] else {
                times.append(item.occurredAt...max(item.occurredAt, item.endedAt ?? item.occurredAt))
                context.insert(LocalFootprintRecord(userUuid: userUuid, footprint: item, isPendingUpload: false))
                continue
            }
            if record.serverUuid != item.uuid {
                record.serverUuid = item.uuid
            }
            // 如果导入到访时用户还没离开，服务端后来有了离开时间，在本机补上。
            if record.endedAt == nil, let endedAt = item.endedAt {
                record.endedAt = endedAt
                times.append(record.timeRange)
            }
            if record.isPendingUpload {
                // 如果文字不同，或服务端还缺少离开时间，说明本机修改还没上传，继续等待上传。
                guard record.hasSameText(as: item), record.endedAt == nil || item.endedAt != nil else { continue }
                record.isPendingUpload = false
            } else if !record.hasSameText(as: item) {
                record.locationName = item.locationName
                record.note = item.note
            }
            // 如果本机保存的是旧版服务端丢失精度的坐标，用恢复后的坐标更新。
            if record.latitude != item.latitude || record.longitude != item.longitude {
                record.latitude = item.latitude
                record.longitude = item.longitude
                times.append(record.timeRange)
            }
        }
        let hasChanges = context.hasChanges
        if save(context), hasChanges {
            changes.send(FootprintChange(userUuid: userUuid, kind: .modified(tripUuid: tripUuid, times: times)))
        }
    }

    /// GPS 批次上传成功后取消待上传标记，记录本身继续留在手机上。
    func markUploaded(_ records: [LocalFootprintRecord]) {
        guard let context = container?.mainContext else { return }
        for record in records {
            record.isPendingUpload = false
        }
        save(context)
    }

    // MARK: - 导出和导入

    /// 在后台读取指定行程的全部足迹，供导出使用。
    func exportFootprints(userUuid: String, tripUuids: Set<String>) async throws -> [TravelFootprint] {
        try await importWorker().footprints(userUuid: userUuid, tripUuids: tripUuids)
    }

    /// 在后台读取当前账号已有的足迹，供导入时查找重复记录。
    func importSnapshot(userUuid: String) async throws -> [ExistingFootprint] {
        try await importWorker().existingFootprints(userUuid: userUuid)
    }

    /// 在后台一次写入全部导入内容，任何一步失败都不会留下部分数据。
    func applyImport(_ changes: FootprintImportChanges, userUuid: String) async throws {
        try await importWorker().apply(changes, userUuid: userUuid)
        // 重新导入的打卡已恢复，之后要能正常与服务端合并。
        if changes.replacedKinds.contains(.checkins) {
            deletedCheckinKeys = deletedCheckinKeys.filter { !$0.hasPrefix("\(userUuid)|") }
        } else {
            deletedCheckinKeys.subtract(changes.additions.map {
                LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: $0.clientEventUuid)
            })
        }
        revision += 1
        self.changes.send(FootprintChange(userUuid: userUuid, kind: .modified(tripUuid: nil, times: nil)))
        localEdits.send()
    }

    /// 在后台读取一份行程有足迹的日期、全部位置、打卡和到访。
    func mapOverview(
        userUuid: String, tripUuid: String, legs: [TransportLeg], timeZone: TimeZone
    ) async throws -> FootprintOverview {
        try await mapWorker().overview(userUuid: userUuid, tripUuid: tripUuid, legs: legs, timeZone: timeZone)
    }

    /// 在后台读取某一天的足迹，并生成当天的地图内容。
    func mapDay(
        _ day: Date, userUuid: String, tripUuid: String, legs: [TransportLeg], timeZone: TimeZone
    ) async throws -> FootprintDayMap {
        try await mapWorker().dayMap(day, userUuid: userUuid, tripUuid: tripUuid, legs: legs, timeZone: timeZone)
    }

    private func mapWorker() async throws -> FootprintMapWorker {
        guard let container else { throw FootprintStorageError.unavailable }
        // 每次都新建，避免读到以前缓存在 ModelContext 中的旧内容；创建要离开主线程，理由与导入相同。
        return await Task.detached { FootprintMapWorker(modelContainer: container) }.value
    }

    /// 在后台计算每日汇总，以及飞行和火车的距离。days 为 nil 时计算全部日期。
    func statistics(
        userUuid: String, legs: [TransportLeg], timeZone: TimeZone, days: Set<Date>?
    ) async throws -> (days: [FootprintDaySummary], transports: [TransportDistance]) {
        guard let container else { throw FootprintStorageError.unavailable }
        // 每次都新建，并且离开主线程创建，理由与地图读取相同。
        let worker = await Task.detached { FootprintStatisticsWorker(modelContainer: container) }.value
        let summaries = try await worker.daySummaries(userUuid: userUuid, legs: legs, timeZone: timeZone, days: days)
        return (summaries, try await worker.transportDistances(userUuid: userUuid, legs: legs))
    }

    /// 计算飞行和火车的距离，与“统计”页面使用同一个方法：火车优先使用乘坐期间的 GPS 点。
    func transportDistances(userUuid: String, legs: [TransportLeg]) async throws -> [TransportDistance] {
        guard let container else { throw FootprintStorageError.unavailable }
        let worker = await Task.detached { FootprintStatisticsWorker(modelContainer: container) }.value
        return try await worker.transportDistances(userUuid: userUuid, legs: legs)
    }

    /// 判断某次导入的足迹是否可能已有服务端副本。
    func hasUploadedFootprints(userUuid: String, batchUuid: String) -> Bool {
        let user = userUuid
        let batch: String? = batchUuid
        return fetch(#Predicate {
            $0.userUuid == user && $0.importBatchUuid == batch && (!$0.isPendingUpload || $0.serverUuid != nil)
        }).isEmpty == false
    }

    /// 撤销导入时删除该批次新增的足迹。
    func deleteImportBatch(_ batchUuid: String, userUuid: String) async throws {
        try await importWorker().delete(batchUuid: batchUuid, userUuid: userUuid)
        revision += 1
        changes.send(FootprintChange(userUuid: userUuid, kind: .modified(tripUuid: nil, times: nil)))
    }

    private func importWorker() async throws -> FootprintImportWorker {
        guard let container else { throw FootprintStorageError.unavailable }
        // ModelActor 使用创建它的线程，所以要离开主线程创建，否则写入时界面会停住。
        return await Task.detached { FootprintImportWorker(modelContainer: container) }.value
    }

    // MARK: - 内部方法

    private func record(userUuid: String, clientEventUuid: String) -> LocalFootprintRecord? {
        let key = LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: clientEventUuid)
        return fetch(#Predicate { $0.storageKey == key }).first
    }

    private func fetch(_ predicate: Predicate<LocalFootprintRecord>) -> [LocalFootprintRecord] {
        guard let context = container?.mainContext else { return [] }
        do {
            return try context.fetch(FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.occurredAt)]))
        } catch {
            persistenceError = "本地足迹读取失败：\(error.localizedDescription)"
            return []
        }
    }

    /// 判断本次修改是否保存成功，失败原因写入 persistenceError。
    @discardableResult
    private func save(_ context: ModelContext) -> Bool {
        do {
            try context.save()
            persistenceError = nil
            revision += 1
            return true
        } catch {
            persistenceError = "本地足迹保存失败：\(error.localizedDescription)"
            return false
        }
    }
}
