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
            occurredAt: occurredAt
        )
    }

    /// 判断本机的地点名称和备注是否与服务端一致；空备注和没有备注视为相同。
    fileprivate func hasSameText(as footprint: TravelFootprint) -> Bool {
        locationName == footprint.locationName && (note ?? "") == (footprint.note ?? "")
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

/// 本机足迹数据库，按账号隔离。服务端返回的内容只能补充或更新这里的记录，不能删除它们。
@MainActor
final class LocalFootprintStore: ObservableObject {
    static let shared = LocalFootprintStore()

    @Published private(set) var persistenceError: String? = nil
    // 每次成功写入都会增加，地图据此重新读取。
    @Published private(set) var revision = 0
    // 本机新增或修改足迹后发出通知，上传服务据此安排上传。
    let localEdits = PassthroughSubject<Void, Never>()
    private let container: ModelContainer?

    init(inMemory: Bool = false, storeURL: URL? = nil) {
        do {
            let configuration = storeURL.map { ModelConfiguration(url: $0) }
                ?? ModelConfiguration(isStoredInMemoryOnly: inMemory)
            container = try ModelContainer(
                for: LocalFootprintRecord.self,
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
        !footprints(userUuid: userUuid, tripUuid: tripUuid).isEmpty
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
        for item in items {
            if let record = record(userUuid: userUuid, clientEventUuid: item.clientEventUuid) {
                record.copyContent(from: item)
                record.isPendingUpload = true
            } else {
                context.insert(LocalFootprintRecord(userUuid: userUuid, footprint: item, isPendingUpload: true))
            }
        }
        save(context)
        localEdits.send()
    }

    /// 修改打卡的名称和备注，不改变坐标、时间和已知的服务端编号。
    func updateCheckin(key: String, userUuid: String, locationName: String, note: String?) {
        guard let context = container?.mainContext,
              let record = record(userUuid: userUuid, clientEventUuid: key) else { return }
        record.locationName = locationName
        record.note = note
        record.isPendingUpload = true
        save(context)
        localEdits.send()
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
        guard let context = container?.mainContext else { return }
        // 一次读出整份行程再比对，避免每条足迹都查一次数据库。
        let records = Dictionary(
            uniqueKeysWithValues: footprints(userUuid: userUuid, tripUuid: tripUuid).map { ($0.storageKey, $0) }
        )
        for item in items where item.tripUuid == tripUuid {
            let key = LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: item.clientEventUuid)
            guard let record = records[key] else {
                context.insert(LocalFootprintRecord(userUuid: userUuid, footprint: item, isPendingUpload: false))
                continue
            }
            if record.serverUuid != item.uuid {
                record.serverUuid = item.uuid
            }
            if record.isPendingUpload {
                // 如果文字不同，说明本机修改还没上传，继续等待上传。
                guard record.hasSameText(as: item) else { continue }
                record.isPendingUpload = false
            } else if !record.hasSameText(as: item) {
                record.locationName = item.locationName
                record.note = item.note
            }
            // 如果本机保存的是旧版服务端丢失精度的坐标，用恢复后的坐标更新。
            if record.latitude != item.latitude || record.longitude != item.longitude {
                record.latitude = item.latitude
                record.longitude = item.longitude
            }
        }
        save(context)
    }

    /// GPS 批次上传成功后取消待上传标记，记录本身继续留在手机上。
    func markUploaded(_ records: [LocalFootprintRecord]) {
        guard let context = container?.mainContext else { return }
        for record in records {
            record.isPendingUpload = false
        }
        save(context)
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

    private func save(_ context: ModelContext) {
        do {
            try context.save()
            persistenceError = nil
            revision += 1
        } catch {
            persistenceError = "本地足迹保存失败：\(error.localizedDescription)"
        }
    }
}
