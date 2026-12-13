import Foundation
import SwiftData

/// 在后台线程读取地图需要的足迹，并算好要显示的内容。
@ModelActor
actor FootprintMapWorker {
    func overview(
        userUuid: String, tripUuid: String, legs: [TransportLeg], timeZone: TimeZone
    ) throws -> FootprintOverview {
        var overview = FootprintOverview(legs: legs, timeZone: timeZone)
        let user = userUuid
        let trip = tripUuid
        let gps = TravelFootprintType.automaticGPS.rawValue
        var positions = FetchDescriptor<LocalFootprintRecord>(
            predicate: #Predicate { $0.userUuid == user && $0.tripUuid == trip && $0.footprintType == gps },
            sortBy: [SortDescriptor(\.occurredAt)]
        )
        // GPS 点数量最多，只读取画位置需要的字段。
        positions.propertiesToFetch = [\.occurredAt, \.latitude, \.longitude, \.accuracyM, \.speedMps]
        overview.addPositions(try modelContext.fetch(positions).map {
            FootprintPosition(
                recordedAt: $0.occurredAt, latitude: $0.latitude, longitude: $0.longitude,
                accuracyM: $0.accuracyM, speedMps: $0.speedMps
            )
        })
        overview.addMarkers(try points(#Predicate {
            $0.userUuid == user && $0.tripUuid == trip && $0.footprintType != gps
        }))
        overview.finishDays()
        return overview
    }

    func dayMap(
        _ day: Date, userUuid: String, tripUuid: String, legs: [TransportLeg], timeZone: TimeZone
    ) throws -> FootprintDayMap {
        let user = userUuid
        let trip = tripUuid
        let visit = TravelFootprintType.visit.rawValue
        let interval = CalendarDay.interval(of: day, in: timeZone)
        let start = interval.lowerBound
        let end = interval.upperBound
        let points = try points(#Predicate {
            $0.userUuid == user && $0.tripUuid == trip && $0.occurredAt >= start && $0.occurredAt < end
        })
        // 前几天到达、这一天才离开的到访。
        let earlierVisits = try self.points(#Predicate {
            $0.userUuid == user && $0.tripUuid == trip && $0.footprintType == visit && $0.occurredAt < start
        }).filter { ($0.endedAt ?? $0.recordedAt) > start }
        return FootprintDayMap(
            day: day, points: earlierVisits + points,
            legs: legs.filter { $0.departureAt < end && $0.arrivalAt > start }
        )
    }

    private func points(_ predicate: Predicate<LocalFootprintRecord>) throws -> [FootprintDisplayPoint] {
        try modelContext.fetch(FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.occurredAt)]))
            .map(FootprintDisplayPoint.init(record:))
    }
}
