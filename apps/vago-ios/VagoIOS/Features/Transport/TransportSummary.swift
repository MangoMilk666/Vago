import CoreLocation
import Foundation
import simd

/// 地球上的一条路线，往返和多次乘坐合并为一条。飞行是航线，火车是两站之间的直线连接。
struct GlobeRoute: Identifiable, Equatable {
    // 两端名称按字母顺序排列，往返的编号相同。
    let id: String
    let arc: GlobeArc
    // 按出发时间从近到远排列，至少一段。
    let legs: [TransportLeg]
    // 如果全部行程都还没出发，路线画得更淡。
    let isUpcoming: Bool

    var stopNames: [String] { [legs[0].departureStopName, legs[0].arrivalStopName] }

    /// 屏幕上的线宽，单位为 pt。
    var lineWidth: Double {
        switch legs.count {
        case 1: 2
        case 2...4: 2.5
        default: 3
        }
    }

    static func id(for leg: TransportLeg) -> String {
        [leg.departureStopName, leg.arrivalStopName].sorted().joined(separator: "|")
    }
}

/// 地球上的机场或车站。
struct GlobeStop: Identifiable, Equatable {
    // 机场三字码或车站名称。
    let name: String
    // 地球上显示的文字，车站名称过长时截短。
    let label: String
    let direction: SIMD3<Double>
    // 出发和到达各算一次，文字重叠时优先显示次数多的。
    var visitCount: Int

    var id: String { name }

    /// 车站名称超过 6 个字时，显示前 6 个字和“…”。
    static func label(for name: String, mode: TransportMode) -> String {
        mode == .train && name.count > 6 ? String(name.prefix(6)) + "…" : name
    }
}

/// 只计算已经出发的行程。
struct TransportStatistics: Equatable {
    var count = 0
    // 火车的距离还在后台计算时为 nil。
    var distanceKilometers: Double? = 0
    // 缺少坐标、没有计入距离的行程数量。
    var missingDistanceCount = 0
    var duration: TimeInterval = 0
    // 不重复的机场或车站数量。
    var stopCount = 0
    var upcomingCount = 0
}

/// “飞行”或“火车”页面的全部内容：按年份筛选后的行程、路线、机场或车站和统计。
struct TransportSummary {
    let mode: TransportMode
    // 有行程的年份，从近到远。
    let years: [Int]
    // 筛选后的行程，最近的在前。
    let legs: [TransportLeg]
    let routes: [GlobeRoute]
    let stops: [GlobeStop]
    let statistics: TransportStatistics

    /// year 为 nil 时包含全部年份。
    /// trainDistances 是火车按 uuid 查找的距离，与“统计”子页面使用同一个计算方法；为 nil 表示还在计算。
    /// 飞行总是按两端最短距离计算，不使用它。
    init(
        legs: [TransportLeg], mode: TransportMode, year: Int?,
        trainDistances: [String: TransportDistance]? = nil, now: Date = Date()
    ) {
        self.mode = mode
        let all = legs.filter { $0.mode == mode }
        years = Set(all.map(\.departureYear)).sorted(by: >)
        self.legs = all
            .filter { year == nil || $0.departureYear == year }
            .sorted { $0.departureAt == $1.departureAt ? $0.uuid < $1.uuid : $0.departureAt > $1.departureAt }
        routes = Self.routes(for: self.legs, now: now)
        stops = Self.stops(for: self.legs, mode: mode)
        statistics = Self.statistics(for: self.legs, mode: mode, trainDistances: trainDistances, now: now)
    }

    /// 最近一段已经出发、能在地球上画出的行程所在的路线。
    func latestRoute(now: Date = Date()) -> GlobeRoute? {
        let routesByID = Dictionary(uniqueKeysWithValues: routes.map { ($0.id, $0) })
        return legs.lazy.filter { $0.departureAt <= now }.compactMap { routesByID[GlobeRoute.id(for: $0)] }.first
            ?? routes.first
    }

    private static func routes(for legs: [TransportLeg], now: Date) -> [GlobeRoute] {
        var order: [String] = []
        var groups: [String: [TransportLeg]] = [:]
        for leg in legs where leg.arc != nil {
            let id = GlobeRoute.id(for: leg)
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(leg)
        }
        return order.map { id in
            let group = groups[id]!
            return GlobeRoute(
                id: id, arc: group[0].arc!, legs: group, isUpcoming: group.allSatisfy { $0.departureAt > now }
            )
        }
    }

    private static func stops(for legs: [TransportLeg], mode: TransportMode) -> [GlobeStop] {
        var stops: [String: GlobeStop] = [:]
        // 行程从近到远排列，同一名称先遇到的是最近一次记录中的坐标。
        for leg in legs {
            for (name, direction) in [
                (leg.departureStopName, leg.departureDirection), (leg.arrivalStopName, leg.arrivalDirection),
            ] {
                guard let direction else { continue }
                stops[name, default: GlobeStop(
                    name: name, label: GlobeStop.label(for: name, mode: mode), direction: direction, visitCount: 0
                )].visitCount += 1
            }
        }
        return stops.values.sorted {
            $0.visitCount == $1.visitCount ? $0.name < $1.name : $0.visitCount > $1.visitCount
        }
    }

    private static func statistics(
        for legs: [TransportLeg], mode: TransportMode, trainDistances: [String: TransportDistance]?, now: Date
    ) -> TransportStatistics {
        var result = TransportStatistics()
        var names = Set<String>()
        var distance: Double? = 0
        for leg in legs {
            // 如果还没出发，只计入“未出发”的数量。
            guard leg.departureAt <= now else {
                result.upcomingCount += 1
                continue
            }
            result.count += 1
            result.duration += leg.arrivalAt.timeIntervalSince(leg.departureAt)
            names.formUnion([leg.departureStopName, leg.arrivalStopName])
            let kilometers: Double?
            if mode == .flight {
                kilometers = leg.shortestKilometers
            } else if let known = trainDistances?[leg.uuid] {
                kilometers = known.kilometers
            } else {
                // 刚保存的行程还没算出距离，整体显示“计算中”。
                distance = nil
                continue
            }
            if let kilometers {
                distance? += kilometers
            } else {
                result.missingDistanceCount += 1
            }
        }
        result.distanceKilometers = distance
        result.stopCount = names.count
        return result
    }
}

extension TransportLeg {
    /// 出发地当地日期。
    var departureDay: Date { CalendarDay.day(containing: departureAt, in: departureZone) }
    /// 目的地当地日期。
    var arrivalDay: Date { CalendarDay.day(containing: arrivalAt, in: arrivalZone) }

    var departureYear: Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = departureZone
        return calendar.component(.year, from: departureAt)
    }

    /// 到达日期与出发日期相差几天；向东跨越日期变更线时可能是 -1。
    var arrivalDayOffset: Int {
        Int((arrivalDay.timeIntervalSince(departureDay) / 86_400).rounded())
    }

    /// 合并路线和车站时使用的名称，去掉首尾空格。
    var departureStopName: String { departurePlace.trimmingCharacters(in: .whitespacesAndNewlines) }
    var arrivalStopName: String { arrivalPlace.trimmingCharacters(in: .whitespacesAndNewlines) }

    var departureDirection: SIMD3<Double>? { departureCoordinate.map(Self.direction) }
    var arrivalDirection: SIMD3<Double>? { arrivalCoordinate.map(Self.direction) }

    /// 两端沿地球表面的最短距离；缺少坐标时为 nil。
    var shortestKilometers: Double? {
        guard let departureDirection, let arrivalDirection else { return nil }
        return GlobePosition.angle(departureDirection, arrivalDirection) * FootprintGrid.earthRadius / 1_000
    }

    /// 地球上的路线：飞行是离开地面的弧线，火车贴着地面。缺少坐标或路线方向不确定时为 nil。
    var arc: GlobeArc? {
        guard let departureDirection, let arrivalDirection else { return nil }
        return GlobeArc(from: departureDirection, to: arrivalDirection, isGrounded: mode == .train)
    }

    private static func direction(_ coordinate: CLLocationCoordinate2D) -> SIMD3<Double> {
        GlobePosition.direction(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}
