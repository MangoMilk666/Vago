import Foundation
import SwiftData

enum FootprintStorageError: LocalizedError {
    case unavailable

    var errorDescription: String? { "本地足迹数据库无法打开，请重启 App 后再试。" }
}

/// 已有足迹中与查重有关的内容，可以在线程之间传递。
struct ExistingFootprint: Sendable {
    let key: String
    let tripUuid: String
    let kind: TravelFootprintType
    let dataSource: String
    let latitude: Double
    let longitude: Double
    let occurredAt: Date
    let endedAt: Date?
    let locationName: String?
    let note: String?
}

/// 一次导入对足迹数据库的全部修改。key 是规范化后的足迹编号。
struct FootprintImportChanges: Sendable {
    struct CheckinText: Sendable {
        let locationName: String
        let note: String?
    }

    // 写入前要删除旧内容的类别；为空时只追加。
    var replacedKinds: Set<ImportKind> = []
    var additions: [TravelFootprint] = []
    // 原来没有离开时间的到访。
    var departures: [String: Date] = [:]
    // 用户选择用文件内容覆盖的打卡文字。
    var checkinTexts: [String: CheckinText] = [:]

    var isEmpty: Bool { additions.isEmpty && departures.isEmpty && checkinTexts.isEmpty }
}

/// 在后台线程批量读写足迹，不占用主线程。
@ModelActor
actor FootprintImportWorker {
    func existingFootprints(userUuid: String) throws -> [ExistingFootprint] {
        let user = userUuid
        return try modelContext.fetch(
            FetchDescriptor<LocalFootprintRecord>(predicate: #Predicate { $0.userUuid == user })
        ).map { record in
            let footprint = record.footprint
            return ExistingFootprint(
                key: FootprintMergeKey.normalize(record.clientEventUuid),
                tripUuid: record.tripUuid,
                kind: footprint.footprintType,
                dataSource: record.dataSource,
                latitude: record.latitude,
                longitude: record.longitude,
                occurredAt: record.occurredAt,
                endedAt: record.endedAt,
                locationName: record.locationName,
                note: record.note
            )
        }
    }

    /// 读取指定行程的全部足迹，按发生时间排列，供导出使用。
    func footprints(userUuid: String, tripUuids: Set<String>) throws -> [TravelFootprint] {
        let user = userUuid
        return try modelContext.fetch(FetchDescriptor<LocalFootprintRecord>(
            predicate: #Predicate { $0.userUuid == user }, sortBy: [SortDescriptor(\.occurredAt)]
        )).filter { tripUuids.contains($0.tripUuid) }.map(\.footprint)
    }

    func apply(_ changes: FootprintImportChanges, userUuid: String) throws {
        try replaceRecords(by: changes, userUuid: userUuid)
        try removeDeletions(restoredBy: changes, userUuid: userUuid)
        // 如果预览之后又同步下载了相同的足迹，这里再查一次，避免把已上传的记录改回待上传。
        let existing = Set(try existingFootprints(userUuid: userUuid).map(\.key))
        for footprint in changes.additions
        where !existing.contains(FootprintMergeKey.normalize(footprint.clientEventUuid)) {
            modelContext.insert(LocalFootprintRecord(userUuid: userUuid, footprint: footprint, isPendingUpload: true))
        }
        for (key, endedAt) in changes.departures {
            guard let record = try record(key: key, userUuid: userUuid), record.endedAt == nil else { continue }
            record.endedAt = endedAt
            record.isPendingUpload = true
        }
        for (key, text) in changes.checkinTexts {
            guard let record = try record(key: key, userUuid: userUuid) else { continue }
            record.locationName = text.locationName
            record.note = text.note
            record.isPendingUpload = true
        }
        try modelContext.save()
    }

    /// 全量替换：删除文件中没有的旧足迹，编号相同的改写成文件内容，其余由调用方新增。
    private func replaceRecords(by changes: FootprintImportChanges, userUuid: String) throws {
        guard !changes.replacedKinds.isEmpty else { return }
        let additions = Dictionary(
            changes.additions.map { (FootprintMergeKey.normalize($0.clientEventUuid), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let user = userUuid
        for record in try modelContext.fetch(
            FetchDescriptor<LocalFootprintRecord>(predicate: #Predicate { $0.userUuid == user })
        ) where changes.replacedKinds.contains(ImportKind(record.footprint.footprintType)) {
            if let footprint = additions[FootprintMergeKey.normalize(record.clientEventUuid)] {
                record.replaceContent(with: footprint)
            } else {
                modelContext.delete(record)
            }
        }
    }

    /// 重新导入已删除的打卡，表示用户要恢复它，不能再请求服务端删除。
    private func removeDeletions(restoredBy changes: FootprintImportChanges, userUuid: String) throws {
        let restored = Set(changes.additions.map {
            LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: $0.clientEventUuid)
        })
        let user = userUuid
        // 如果全量替换包含打卡，服务端的打卡已经全部清除，不需要再逐条删除。
        for deletion in try modelContext.fetch(
            FetchDescriptor<LocalCheckinDeletion>(predicate: #Predicate { $0.userUuid == user })
        ) where changes.replacedKinds.contains(.checkins) || restored.contains(deletion.storageKey) {
            modelContext.delete(deletion)
        }
    }

    func delete(batchUuid: String, userUuid: String) throws {
        let user = userUuid
        let batch: String? = batchUuid
        for record in try modelContext.fetch(FetchDescriptor<LocalFootprintRecord>(
            predicate: #Predicate { $0.userUuid == user && $0.importBatchUuid == batch }
        )) {
            modelContext.delete(record)
        }
        try modelContext.save()
    }

    private func record(key: String, userUuid: String) throws -> LocalFootprintRecord? {
        let storageKey = LocalFootprintRecord.key(userUuid: userUuid, clientEventUuid: key)
        return try modelContext.fetch(
            FetchDescriptor<LocalFootprintRecord>(predicate: #Predicate { $0.storageKey == storageKey })
        ).first
    }
}
