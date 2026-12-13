import Foundation
import SwiftData

/// 在后台线程读取足迹并算出每日汇总，不占用主线程。
@ModelActor
actor FootprintStatisticsWorker {
    /// 计算每日汇总。days 为 nil 时计算全部日期，否则只计算这些日期；没有足迹的日期不返回。
    func daySummaries(
        userUuid: String, legs: [TransportLeg], timeZone: TimeZone, days: Set<Date>?
    ) throws -> [FootprintDaySummary] {
        guard let days else { return try allDays(userUuid: userUuid, legs: legs, timeZone: timeZone) }
        let user = userUuid
        let visit = TravelFootprintType.visit.rawValue
        return try days.sorted().compactMap { day in
            try Task.checkCancellation()
            let interval = CalendarDay.interval(of: day, in: timeZone)
            let points = try points(in: interval, userUuid: userUuid)
            if !points.isEmpty { return FootprintDaySummary(day: day, points: points, legs: legs) }
            // 如果当天没有足迹，还要看是否处于前几天开始、这一天才结束的到访中。
            let start = interval.lowerBound
            let hasEarlierVisit = try modelContext.fetch(FetchDescriptor<LocalFootprintRecord>(
                predicate: #Predicate { $0.userUuid == user && $0.footprintType == visit && $0.occurredAt < start }
            )).contains { ($0.endedAt ?? $0.occurredAt) > start }
            return hasEarlierVisit ? FootprintDaySummary(visitedDay: day) : nil
        }
    }

    /// 计算全部飞行和火车的距离；火车优先使用乘坐期间的 GPS 点。
    func transportDistances(userUuid: String, legs: [TransportLeg]) throws -> [TransportDistance] {
        let user = userUuid
        let gps = TravelFootprintType.automaticGPS.rawValue
        return try legs.map { leg in
            guard leg.mode == .train else { return TransportDistance(leg: leg, points: []) }
            let start = leg.departureAt
            let end = leg.arrivalAt
            return TransportDistance(leg: leg, points: try displayPoints(modelContext, #Predicate {
                $0.userUuid == user && $0.footprintType == gps && $0.occurredAt >= start && $0.occurredAt <= end
            }))
        }
    }

    /// 按月读取，避免一次把多年的记录全部放入内存；中间没有足迹的月份直接跳过。
    private func allDays(
        userUuid: String, legs: [TransportLeg], timeZone: TimeZone
    ) throws -> [FootprintDaySummary] {
        var summaries: [Date: FootprintDaySummary] = [:]
        var visitedDays = Set<Date>()
        var next = try firstFootprintTime(from: .distantPast, userUuid: userUuid)
        while let time = next {
            try Task.checkCancellation()
            let month = CalendarDay.monthStart(of: CalendarDay.day(containing: time, in: timeZone))
            let start = CalendarDay.interval(of: month, in: timeZone).lowerBound
            let end = CalendarDay.interval(of: CalendarDay.nextMonth(month), in: timeZone).lowerBound
            let points = try points(in: start..<end, userUuid: userUuid)
            for (day, dayPoints) in Dictionary(grouping: points, by: {
                CalendarDay.day(containing: $0.recordedAt, in: timeZone)
            }) {
                summaries[day] = FootprintDaySummary(day: day, points: dayPoints, legs: legs)
            }
            for visit in points where visit.kind == .visit {
                visitedDays.formUnion(FootprintOverview.days(
                    from: visit.recordedAt, to: visit.endedAt ?? visit.recordedAt, in: timeZone
                ))
            }
            next = try firstFootprintTime(from: end, userUuid: userUuid)
        }
        for day in visitedDays where summaries[day] == nil { summaries[day] = FootprintDaySummary(visitedDay: day) }
        return summaries.values.sorted { $0.day < $1.day }
    }

    private func firstFootprintTime(from start: Date, userUuid: String) throws -> Date? {
        let user = userUuid
        var descriptor = FetchDescriptor<LocalFootprintRecord>(
            predicate: #Predicate { $0.userUuid == user && $0.occurredAt >= start },
            sortBy: [SortDescriptor(\.occurredAt)]
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.occurredAt
    }

    private func points(in interval: Range<Date>, userUuid: String) throws -> [FootprintDisplayPoint] {
        let user = userUuid
        let start = interval.lowerBound
        let end = interval.upperBound
        // 每次使用新的 ModelContext，上一批记录可以及时释放。
        return try displayPoints(ModelContext(modelContainer), #Predicate {
            $0.userUuid == user && $0.occurredAt >= start && $0.occurredAt < end
        })
    }

    private func displayPoints(
        _ context: ModelContext, _ predicate: Predicate<LocalFootprintRecord>
    ) throws -> [FootprintDisplayPoint] {
        try context.fetch(FetchDescriptor(predicate: predicate, sortBy: [SortDescriptor(\.occurredAt)]))
            .map(FootprintDisplayPoint.init(record:))
    }
}
