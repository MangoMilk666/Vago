import Foundation

/// 地图上显示的一个足迹点。
struct FootprintDisplayPoint: Identifiable {
    enum FootprintKind {
        case automaticGPS
        case manualCheckin
    }

    // 手机生成的足迹编号，上传前后保持不变。
    let stableKey: String
    let tripUuid: String
    let latitude: Double
    let longitude: Double
    let accuracyM: Double?
    let speedMps: Double?
    // 显式记录段用于稳定断线；nil 表示历史样本尚未携带该信息。
    let trackingSegmentUuid: String?
    let recordedAt: Date
    // 打卡保留用户填写的地点语义，自动 GPS 则只作为路线采样事实。
    let kind: FootprintKind
    let locationName: String?
    let note: String?

    var id: String { stableKey }
}

extension FootprintDisplayPoint {
    init(record: LocalFootprintRecord) {
        self.init(
            stableKey: FootprintMergeKey.normalize(record.clientEventUuid),
            tripUuid: record.tripUuid,
            latitude: record.latitude,
            longitude: record.longitude,
            accuracyM: record.accuracyM,
            speedMps: record.speedMps,
            trackingSegmentUuid: record.trackingSegmentUuid,
            recordedAt: record.occurredAt,
            kind: record.footprintType == TravelFootprintType.manualCheckin.rawValue ? .manualCheckin : .automaticGPS,
            locationName: record.locationName,
            note: record.note
        )
    }
}

/// 后端允许任意非空字符串作幂等键；只有可解析 UUID 才规范化大小写，其他值保持原文。
enum FootprintMergeKey {
    static func normalize(_ value: String) -> String {
        UUID(uuidString: value)?.uuidString.lowercased() ?? value
    }
}
