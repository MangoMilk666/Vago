import CoreLocation
import Foundation

/// 一天的足迹汇总。整月、整年、等级和热力图都由它合并得到。
struct FootprintDaySummary: Codable, Equatable, Sendable {
    /// 1 公里方格内实际足迹的平均位置。
    struct Place: Codable, Equatable, Sendable {
        let cell: Int64
        var latitude: Double
        var longitude: Double
        var count: Int

        /// 加入同一方格内的其他位置，按数量计算平均值。
        mutating func add(_ other: Place) {
            let total = Double(count + other.count)
            latitude += (other.latitude - latitude) * Double(other.count) / total
            longitude += (other.longitude - longitude) * Double(other.count) / total
            count += other.count
        }
    }

    // 停留识别允许的精度范围比面积宽，计算面积时再筛选一次。
    private static let maximumBlockAccuracy = 50.0

    let day: Date
    // GPS 点和打卡的数量，包含精度差和乘坐飞机、火车期间的点。
    private(set) var dotCount = 0
    private(set) var hasFootprint = false
    // 不含飞行和火车。
    private(set) var footprintMeters = 0.0
    // 到过的 100 米方格，从小到大排列。
    private(set) var blocks: [Int64] = []
    // 停留过的 10 公里方格，只是路过的不包含在内。
    private(set) var stayedAreas: [Int64] = []
    private(set) var places: [Place] = []

    /// 跨夜到访经过的日期，只计入天数。
    init(visitedDay day: Date) {
        self.day = day
        hasFootprint = true
    }

    /// points 是发生在这一天的全部足迹，legs 是全部飞行和火车。
    init(day: Date, points: [FootprintDisplayPoint], legs: [TransportLeg]) {
        self.day = day
        hasFootprint = !points.isEmpty
        dotCount = points.count { $0.kind != .visit }

        var blockSet = Set<Int64>()
        var areaSet = Set<Int64>()
        var placesByCell: [Int64: Place] = [:]
        func addPlace(_ coordinate: CLLocationCoordinate2D) {
            let cell = FootprintGrid.place.cell(coordinate)
            let place = Place(cell: cell, latitude: coordinate.latitude, longitude: coordinate.longitude, count: 1)
            if placesByCell[cell]?.add(place) == nil { placesByCell[cell] = place }
        }
        func addStay(_ coordinate: CLLocationCoordinate2D) {
            blockSet.insert(FootprintGrid.block.cell(coordinate))
            areaSet.insert(FootprintGrid.area.cell(coordinate))
            addPlace(coordinate)
        }

        for visit in points where visit.kind == .visit && Self.isValid(visit) { addStay(visit.coordinate) }
        for group in Self.routeGroups(points, legs: legs) {
            let segments = Self.trustedSegments(from: group)
            for segment in segments {
                let track = FootprintTrackBuilder.track(from: segment)
                for line in track.paths.map(\.points) + track.inferredEdges {
                    footprintMeters += FootprintGrid.meters(along: line.map(track.plane.coordinate(for:)))
                }
                // 停留期间的定位漂移不增加面积，只计入停留中心。
                for stay in track.stays { addStay(stay.coordinate) }
                for position in track.movingPositions {
                    let coordinate = track.plane.coordinate(for: position.point)
                    addPlace(coordinate)
                    if position.accuracy <= Self.maximumBlockAccuracy {
                        blockSet.insert(FootprintGrid.block.cell(coordinate))
                    }
                }
                // 打卡可能没有停够 4 分钟，也算停留过这个区域。
                for checkin in segment.locations where checkin.kind == .manualCheckin { addStay(checkin.coordinate) }
            }
            // 如果在一个地方停留较久，中间没有定位点，轨迹会断成两段，停留识别看不到，在这里补上。
            for (previous, next) in zip(segments, segments.dropFirst())
            where Self.isStay(from: previous.locations.last!, to: next.locations.first!) {
                areaSet.insert(FootprintGrid.area.cell(previous.locations.last!.coordinate))
            }
        }
        blocks = blockSet.sorted()
        stayedAreas = areaSet.sorted()
        places = placesByCell.values.sorted { $0.cell < $1.cell }
    }

    /// 可以连成足迹路线的点：去掉到访和飞行、火车期间的点，并按行程以及飞行、火车的前后分组。
    private static func routeGroups(
        _ points: [FootprintDisplayPoint], legs: [TransportLeg]
    ) -> [[FootprintDisplayPoint]] {
        struct Key: Hashable {
            let tripUuid: String
            // 在这个点之前出发的飞行和火车数量；乘坐前后的数量不同，所以不会连成一条线。
            let departedCount: Int
        }
        guard let start = points.map(\.recordedAt).min(), let end = points.map(\.recordedAt).max() else { return [] }
        let dayLegs = legs.filter { $0.departureAt <= $0.arrivalAt && $0.departureAt <= end && $0.arrivalAt >= start }
        let ridingTimes = dayLegs.map { $0.departureAt...$0.arrivalAt }
        let routePoints = points.filter { point in
            point.kind != .visit && !ridingTimes.contains { $0.contains(point.recordedAt) }
        }
        let groups = Dictionary(grouping: routePoints) { point in
            Key(tripUuid: point.tripUuid, departedCount: dayLegs.count { $0.departureAt < point.recordedAt })
        }
        // 固定计算顺序，相同的足迹每次得到完全相同的结果。
        return groups.sorted { ($0.key.departedCount, $0.key.tripUuid) < ($1.key.departedCount, $1.key.tripUuid) }
            .map(\.value)
    }

    /// 可信的连续轨迹。跳得特别快的飞点会先把轨迹断开，后面的飞点识别看不到它，所以在这里去掉后重新分段。
    private static func trustedSegments(from points: [FootprintDisplayPoint]) -> [FootprintSegment] {
        var segments = FootprintRouteBuilder.segments(from: points)
        let jumps = segments.indices.filter { index in
            let locations = segments[index].locations
            return index > 0 && index + 1 < segments.count
                && locations.count <= FootprintTrackBuilder.maximumSpikeLength
                && locations.allSatisfy { $0.kind == .automaticGPS }
                && isTooFast(from: segments[index - 1].locations.last!, to: locations.first!)
                && isTooFast(from: locations.last!, to: segments[index + 1].locations.first!)
        }
        if !jumps.isEmpty {
            let keys = Set(jumps.flatMap { segments[$0].locations.map(\.stableKey) })
            segments = FootprintRouteBuilder.segments(from: points.filter { !keys.contains($0.stableKey) })
        }
        return segments.filter { !FootprintRouteBuilder.isSingleFastPoint($0) }
    }

    /// 判断从一个点到下一个点是否需要超过约 198 km/h 的速度。
    private static func isTooFast(from start: FootprintDisplayPoint, to end: FootprintDisplayPoint) -> Bool {
        let seconds = max(end.recordedAt.timeIntervalSince(start.recordedAt), 1)
        return FootprintGrid.meters(from: start.coordinate, to: end.coordinate) / seconds
            > FootprintRouteBuilder.maximumLikelyContinuousSpeedMetersPerSecond
    }

    private static func isValid(_ point: FootprintDisplayPoint) -> Bool {
        FootprintRouteBuilder.isValidCoordinate(latitude: point.latitude, longitude: point.longitude)
    }

    /// 判断相邻两段轨迹之间是否一直停在同一个地方，标准与停留识别一致。
    private static func isStay(from previous: FootprintDisplayPoint, to next: FootprintDisplayPoint) -> Bool {
        let radius = max(
            FootprintTrackBuilder.stayRadiusMeters, 1.5 * max(previous.accuracyM ?? 0, next.accuracyM ?? 0)
        )
        return next.recordedAt.timeIntervalSince(previous.recordedAt) >= FootprintTrackBuilder.minimumStayDuration
            && FootprintGrid.meters(from: previous.coordinate, to: next.coordinate) <= radius
    }
}

/// 一段飞行或火车的估算距离。
struct TransportDistance: Codable, Equatable, Sendable {
    let mode: TransportMode
    let departureAt: Date
    // 出发地当地日期，与“飞行”页面的年份筛选一致。
    let day: Date
    // 缺少坐标、无法计算时为空。
    let kilometers: Double?

    /// points 是乘坐期间的 GPS 点，只有火车使用。
    init(leg: TransportLeg, points: [FootprintDisplayPoint]) {
        mode = leg.mode
        departureAt = leg.departureAt
        day = leg.departureDay
        let route = leg.mode == .train && !points.isEmpty
            ? TransportRouteBuilder.build(locations: points, legs: [leg]).routes[0] : nil
        let meters = (route.map { $0.measuredLines + $0.inferredLines } ?? [])
            .reduce(0) { $0 + FootprintGrid.meters(along: $1.coordinates) }
        // 如果 GPS 点太少，画不出线，改为计算两端的直线距离。
        kilometers = meters > 0 ? meters / 1_000 : leg.shortestKilometers
    }
}

/// 统计范围。月和年用当月或当年的第一天表示，日期的表示方式见 CalendarDay。
enum StatisticsRange: Hashable, Sendable {
    case all
    case month(Date)
    case year(Date)

    var start: Date {
        switch self {
        case .all: .distantPast
        case let .month(start), let .year(start): start
        }
    }

    /// 判断某一天是否在范围内。
    func contains(_ day: Date) -> Bool {
        switch self {
        case .all: true
        case let .month(start): CalendarDay.monthStart(of: day) == start
        case let .year(start): CalendarDay.yearStart(of: day) == start
        }
    }

    /// 范围内的每一天，只用于月和年；“全部”的热力图按年份分别生成。
    var days: [Date] {
        let end = switch self {
        case .all: preconditionFailure("“全部”没有固定的起止日期")
        case let .month(start): CalendarDay.nextMonth(start)
        case let .year(start): CalendarDay.nextYear(start)
        }
        return CalendarDay.days(from: start, through: CalendarDay.previous(end))
    }

    /// 例如“2026年12月”或“2026年”。
    var title: String {
        let parts = CalendarDay.string(from: start).split(separator: "-")
        return switch self {
        case .all: "全部"
        case .month: "\(parts[0])年\(Int(parts[1])!)月"
        case .year: "\(parts[0])年"
        }
    }
}

/// 某段时间走过的距离，单位公里。
struct FootprintDistance: Equatable, Sendable {
    var footprint = 0.0
    var flight = 0.0
    var train = 0.0

    var total: Double { footprint + flight + train }

    mutating func add(_ transport: TransportDistance) {
        switch transport.mode {
        case .flight: flight += transport.kilometers ?? 0
        case .train: train += transport.kilometers ?? 0
        }
    }
}

/// 全部足迹的统计结果，可以取出全部、一年或一个月。
struct FootprintStatisticsReport: Sendable {
    // 有足迹的日期，从早到晚排列。
    let days: [FootprintDaySummary]
    // 已经出发的飞行和火车。
    let transports: [TransportDistance]
    // 有足迹、飞行或火车的月份和年份，从早到晚排列。
    let months: [StatisticsRange]
    let years: [StatisticsRange]
    let level: TravelerLevel

    init(days: [FootprintDaySummary], transports: [TransportDistance], now: Date) {
        self.days = days.filter(\.hasFootprint).sorted { $0.day < $1.day }
        self.transports = transports.filter { $0.departureAt <= now }
        let activeDays = self.days.map(\.day) + self.transports.map(\.day)
        months = Set(activeDays.map(CalendarDay.monthStart(of:))).sorted().map { .month($0) }
        years = Set(activeDays.map(CalendarDay.yearStart(of:))).sorted().map { .year($0) }
        level = TravelerLevel(days: self.days)
    }

    var isEmpty: Bool { months.isEmpty }

    /// 首次打开时显示的月份：本月，或之前最近有内容的月份，再没有时取最早的月份。
    func defaultMonth(today: Date) -> StatisticsRange? {
        months.last { $0.start <= today } ?? months.first
    }
}

/// 一个月、一年或全部足迹的统计。
struct FootprintStatistics: Sendable {
    private static let blockSquareKilometers = 0.01

    let range: StatisticsRange
    private(set) var distance = FootprintDistance()
    // 缺少坐标、没有计入距离的飞行和火车数量。
    private(set) var missingDistanceCount = 0
    private(set) var dotCount = 0
    private(set) var dayCount = 0
    let squareKilometers: Double
    let places: GlobePlaces
    // 月和年只有一张；“全部”每年一张，从早到晚排列。
    let heatmaps: [FootprintHeatmap]

    init(report: FootprintStatisticsReport, range: StatisticsRange) {
        self.range = range
        var blocks = Set<Int64>()
        var placesByCell: [Int64: FootprintDaySummary.Place] = [:]
        for day in report.days where range.contains(day.day) {
            distance.footprint += day.footprintMeters / 1_000
            dotCount += day.dotCount
            dayCount += 1
            blocks.formUnion(day.blocks)
            for place in day.places where placesByCell[place.cell]?.add(place) == nil {
                placesByCell[place.cell] = place
            }
        }
        for transport in report.transports where range.contains(transport.day) {
            distance.add(transport)
            if transport.kilometers == nil { missingDistanceCount += 1 }
        }
        squareKilometers = Double(blocks.count) * Self.blockSquareKilometers
        places = GlobePlaces(Array(placesByCell.values))
        heatmaps = (range == .all ? report.years : [range]).map { FootprintHeatmap(report: report, range: $0) }
    }
}

/// 热力图中每一天的内容。
struct FootprintHeatmap: Sendable {
    struct Day: Equatable, Sendable {
        let day: Date
        var dotCount = 0
        var distance = FootprintDistance()
        // 0 表示没有足迹，1 到 4 颜色依次加深。
        var level = 0
    }

    let range: StatisticsRange
    // 范围内的每一天，包括没有足迹的日期和未来的日期。
    let days: [Day]

    init(report: FootprintStatisticsReport, range: StatisticsRange) {
        self.range = range
        // 整月也使用全年的分档，同一天在两种范围中颜色相同。
        let year = StatisticsRange.year(CalendarDay.yearStart(of: range.start))
        let yearDays = report.days.filter { year.contains($0.day) }
        let thresholds = Self.thresholds(yearDays.map(\.dotCount).filter { $0 > 0 })
        let summaries = Dictionary(uniqueKeysWithValues: yearDays.map { ($0.day, $0) })
        let transports = Dictionary(grouping: report.transports, by: \.day)
        days = range.days.map { day in
            var result = Day(day: day)
            if let summary = summaries[day] {
                result.dotCount = summary.dotCount
                result.distance.footprint = summary.footprintMeters / 1_000
                // 如果当天只有到访，点数为 0，使用最浅的颜色。
                result.level = Self.level(summary.dotCount, thresholds: thresholds)
            }
            for transport in transports[day] ?? [] { result.distance.add(transport) }
            return result
        }
    }

    /// 把有足迹的日期按点数分成四档，返回第 1、2、3 档的最大点数。
    static func thresholds(_ counts: [Int]) -> [Int] {
        guard !counts.isEmpty else { return [] }
        let sorted = counts.sorted()
        return (1...3).map { sorted[(sorted.count * $0 + 3) / 4 - 1] }
    }

    /// 点数相同的日期总是得到相同的档位，跨越多档时取最浅的一档。
    static func level(_ count: Int, thresholds: [Int]) -> Int { 1 + thresholds.count { count > $0 } }

    /// 某一天在一周中排第几，从 0 开始；firstWeekday 与 Calendar 相同，1 表示周日。
    static func weekdayIndex(of day: Date, firstWeekday: Int) -> Int {
        (CalendarDay.weekday(of: day) - firstWeekday + 7) % 7
    }
}
