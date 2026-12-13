import CoreLocation
import Foundation
import simd

/// 地球上的一条航线，往返和多次飞行合并为一条。
struct FlightRoute: Identifiable, Equatable {
    // 两端三字码按字母顺序排列，往返的编号相同。
    let id: String
    let arc: GlobeArc
    // 按出发时间从近到远排列，至少一段。
    let flights: [TransportLeg]
    // 如果全部航班都还没出发，航线画得更淡。
    let isUpcoming: Bool

    var codes: [String] { [flights[0].departurePlace, flights[0].arrivalPlace] }

    /// 屏幕上的线宽，单位为 pt。
    var lineWidth: Double {
        switch flights.count {
        case 1: 2
        case 2...4: 2.5
        default: 3
        }
    }

    static func id(for flight: TransportLeg) -> String {
        [flight.departurePlace, flight.arrivalPlace].sorted().joined(separator: "|")
    }
}

struct FlightAirport: Identifiable, Equatable {
    let code: String
    let direction: SIMD3<Double>
    // 起飞和降落各算一次，文字重叠时优先显示次数多的机场。
    var visitCount: Int

    var id: String { code }
}

/// 只计算已经出发的航班。
struct FlightStatistics: Equatable {
    var count = 0
    // 两端机场之间的最短距离之和，不是实际飞行里程。
    var distanceKilometers = 0.0
    // 缺少机场坐标、没有计入距离的航班数量。
    var missingDistanceCount = 0
    var duration: TimeInterval = 0
    var airportCount = 0
    var upcomingCount = 0
}

/// “飞行”页面的全部内容：按年份筛选后的航班、航线、机场和统计。
struct FlightSummary {
    // 有航班的年份，从近到远。
    let years: [Int]
    // 筛选后的航班，最近的在前。
    let flights: [TransportLeg]
    let routes: [FlightRoute]
    let airports: [FlightAirport]
    let statistics: FlightStatistics

    /// year 为 nil 时包含全部年份。
    init(legs: [TransportLeg], year: Int?, now: Date = Date()) {
        let all = legs.filter { $0.mode == .flight }
        years = Set(all.map(\.departureYear)).sorted(by: >)
        flights = all
            .filter { year == nil || $0.departureYear == year }
            .sorted { $0.departureAt == $1.departureAt ? $0.uuid < $1.uuid : $0.departureAt > $1.departureAt }
        routes = Self.routes(for: flights, now: now)
        airports = Self.airports(for: flights)
        statistics = Self.statistics(for: flights, now: now)
    }

    /// 最近一段已经出发、能在地球上画出的航班所在的航线。
    func latestRoute(now: Date = Date()) -> FlightRoute? {
        let routesByID = Dictionary(uniqueKeysWithValues: routes.map { ($0.id, $0) })
        return flights.lazy.filter { $0.departureAt <= now }.compactMap { routesByID[FlightRoute.id(for: $0)] }.first
            ?? routes.first
    }

    private static func routes(for flights: [TransportLeg], now: Date) -> [FlightRoute] {
        var order: [String] = []
        var groups: [String: [TransportLeg]] = [:]
        for flight in flights where flight.arc != nil {
            let id = FlightRoute.id(for: flight)
            if groups[id] == nil { order.append(id) }
            groups[id, default: []].append(flight)
        }
        return order.map { id in
            let group = groups[id]!
            return FlightRoute(
                id: id, arc: group[0].arc!, flights: group, isUpcoming: group.allSatisfy { $0.departureAt > now }
            )
        }
    }

    private static func airports(for flights: [TransportLeg]) -> [FlightAirport] {
        var airports: [String: FlightAirport] = [:]
        for flight in flights {
            for (code, direction) in [
                (flight.departurePlace, flight.departureDirection), (flight.arrivalPlace, flight.arrivalDirection),
            ] {
                guard let direction else { continue }
                airports[code, default: FlightAirport(code: code, direction: direction, visitCount: 0)].visitCount += 1
            }
        }
        return airports.values.sorted {
            $0.visitCount == $1.visitCount ? $0.code < $1.code : $0.visitCount > $1.visitCount
        }
    }

    private static func statistics(for flights: [TransportLeg], now: Date) -> FlightStatistics {
        var result = FlightStatistics()
        var codes = Set<String>()
        for flight in flights {
            // 如果航班还没出发，只计入“未出发”的数量。
            guard flight.departureAt <= now else {
                result.upcomingCount += 1
                continue
            }
            result.count += 1
            result.duration += flight.arrivalAt.timeIntervalSince(flight.departureAt)
            codes.formUnion([flight.departurePlace, flight.arrivalPlace])
            if let kilometers = flight.shortestKilometers {
                result.distanceKilometers += kilometers
            } else {
                result.missingDistanceCount += 1
            }
        }
        result.airportCount = codes.count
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

    var departureDirection: SIMD3<Double>? { departureCoordinate.map(Self.direction) }
    var arrivalDirection: SIMD3<Double>? { arrivalCoordinate.map(Self.direction) }

    /// 两端沿地球表面的最短距离；缺少坐标时为 nil。
    var shortestKilometers: Double? {
        guard let departureDirection, let arrivalDirection else { return nil }
        return GlobePosition.angle(departureDirection, arrivalDirection) * FootprintGrid.earthRadius / 1_000
    }

    /// 地球上的弧线；缺少坐标或路线方向不确定时为 nil。
    var arc: GlobeArc? {
        guard let departureDirection, let arrivalDirection else { return nil }
        return GlobeArc(from: departureDirection, to: arrivalDirection)
    }

    private static func direction(_ coordinate: CLLocationCoordinate2D) -> SIMD3<Double> {
        GlobePosition.direction(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}
