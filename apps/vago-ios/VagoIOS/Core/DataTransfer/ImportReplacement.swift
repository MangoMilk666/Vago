import Foundation

enum ImportMode: Hashable, Sendable {
    // 保留已有数据，只增加文件中的新记录。
    case append
    // 先删除旧数据，再写入文件内容。
    case replace
}

/// 可以被整类替换的数据，取值与服务端一致。
enum ImportKind: String, CaseIterable, Encodable, Sendable {
    // 全部行程和日程；足迹和交通行程都属于某份行程，会一起替换。
    case trips = "TRIP"
    case points = "AUTO_GPS"
    case checkins = "MANUAL_CHECKIN"
    case visits = "VISIT"
    case flights = "FLIGHT"
    case trains = "TRAIN"

    init(_ type: TravelFootprintType) {
        switch type {
        case .automaticGPS: self = .points
        case .manualCheckin: self = .checkins
        case .visit: self = .visits
        }
    }

    init(_ mode: TransportMode) {
        switch mode {
        case .flight: self = .flights
        case .train: self = .trains
        }
    }
}

/// 全量替换时要删除的内容，用于预览和确认。
struct ImportReplacement: Sendable {
    let kinds: Set<ImportKind>
    let tripCount: Int
    let counts: ImportCounts

    init(bundle: ImportBundle, context: ImportContext) {
        kinds = bundle.replacedKinds
        tripCount = kinds.contains(.trips) ? context.trips.count : 0
        var counts = ImportCounts()
        for footprint in context.footprints where kinds.contains(ImportKind(footprint.kind)) {
            switch footprint.kind {
            case .automaticGPS: counts.points += 1
            case .manualCheckin: counts.checkins += 1
            case .visit: counts.visits += 1
            }
        }
        counts.legs = context.legs.count { [kinds] in kinds.contains(ImportKind($0.mode)) }
        self.counts = counts
    }
}

extension ImportBundle {
    /// 如果文件包含行程，它是一份完整的 Vago 导出，替换全部数据；否则只替换文件中有的类别，例如只有航班就只替换航班。
    var replacedKinds: Set<ImportKind> {
        if !trips.isEmpty { return Set(ImportKind.allCases) }
        var kinds = Set(legs.map { ImportKind($0.leg.mode) })
        if !points.isEmpty { kinds.insert(.points) }
        if !checkins.isEmpty { kinds.insert(.checkins) }
        if !visits.isEmpty { kinds.insert(.visits) }
        return kinds
    }
}

extension ImportContext {
    /// 去掉将被替换的内容，之后按“追加”的规则计算，就得到替换后的结果。
    func removing(_ kinds: Set<ImportKind>) -> ImportContext {
        let removesTrips = kinds.contains(.trips)
        return ImportContext(
            userUuid: userUuid,
            trips: removesTrips ? [] : trips,
            removedTripUuids: removesTrips ? [] : removedTripUuids,
            days: removesTrips ? [:] : days,
            legs: legs.filter { !kinds.contains(ImportKind($0.mode)) },
            footprints: footprints.filter { !kinds.contains(ImportKind($0.kind)) }
        )
    }
}
