import CoreLocation
import Foundation

/// 地图上显示的一个足迹点。
struct FootprintDisplayPoint: Identifiable {
    enum FootprintKind {
        case automaticGPS
        case manualCheckin
        // 从其他 App 导入的到访，只显示标记，不参与画线。
        case visit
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
    // 只有到访有离开时间和地址。
    var endedAt: Date? = nil
    var address: String? = nil

    var id: String { stableKey }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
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
            kind: Self.kind(of: TravelFootprintType(rawValue: record.footprintType) ?? .automaticGPS),
            locationName: record.locationName,
            note: record.note,
            endedAt: record.endedAt,
            address: record.address
        )
    }

    init(footprint: TravelFootprint) {
        self.init(
            stableKey: FootprintMergeKey.normalize(footprint.clientEventUuid),
            tripUuid: footprint.tripUuid,
            latitude: footprint.latitude,
            longitude: footprint.longitude,
            accuracyM: footprint.accuracyM,
            speedMps: footprint.speedMps,
            trackingSegmentUuid: footprint.trackingSegmentUuid,
            recordedAt: footprint.occurredAt,
            kind: Self.kind(of: footprint.footprintType),
            locationName: footprint.locationName,
            note: footprint.note,
            endedAt: footprint.endedAt,
            address: footprint.address
        )
    }

    private static func kind(of type: TravelFootprintType) -> FootprintKind {
        switch type {
        case .automaticGPS: .automaticGPS
        case .manualCheckin: .manualCheckin
        case .visit: .visit
        }
    }
}

/// 后端允许任意非空字符串作幂等键；只有可解析 UUID 才规范化大小写，其他值保持原文。
enum FootprintMergeKey {
    static func normalize(_ value: String) -> String {
        UUID(uuidString: value)?.uuidString.lowercased() ?? value
    }
}
