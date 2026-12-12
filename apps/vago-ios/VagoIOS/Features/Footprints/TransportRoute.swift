import CoreLocation
import Foundation

/// 一段飞行或火车在地图上的线：实线是有 GPS 记录的部分，虚线是推断的连接。
struct TransportRoute: Identifiable {
    let id: String
    let mode: TransportMode
    let measuredLines: [FootprintLine]
    let inferredLines: [FootprintLine]
}

/// 机场或车站标记。
struct TransportStop: Identifiable {
    let id: String
    let name: String
    let mode: TransportMode
    let coordinate: CLLocationCoordinate2D
}

enum TransportRouteBuilder {
    private static let maximumMeasuredDistance: CLLocationDistance = 5_000
    // 飞机和高铁上的定位误差较大，但这里的线跨越几十到几千公里，误差 1 公里以内仍可使用。
    private static let maximumAccuracy: CLLocationAccuracy = 1_000

    /// 生成交通线，并返回应当按普通足迹画线的点：不含到访，也不含乘坐飞机、火车期间的 GPS 点。
    static func build(
        locations: [FootprintDisplayPoint], legs: [TransportLeg]
    ) -> (routes: [TransportRoute], routeLocations: [FootprintDisplayPoint]) {
        var pointsByLeg: [String: [FootprintDisplayPoint]] = [:]
        var routeLocations: [FootprintDisplayPoint] = []
        for location in locations where location.kind != .visit {
            // 打卡是用户确认的位置，始终留在普通路线中。
            let leg = location.kind == .automaticGPS
                ? legs.first { $0.departureAt <= location.recordedAt && location.recordedAt <= $0.arrivalAt } : nil
            if let leg {
                pointsByLeg[leg.uuid, default: []].append(location)
            } else {
                routeLocations.append(location)
            }
        }
        return (legs.map { route(for: $0, locations: pointsByLeg[$0.uuid] ?? []) }, routeLocations)
    }

    private static func route(for leg: TransportLeg, locations: [FootprintDisplayPoint]) -> TransportRoute {
        let points = locations
            .filter { ($0.accuracyM ?? 0) <= maximumAccuracy }
            .sorted { $0.recordedAt < $1.recordedAt }
            .map(\.coordinate)
        var measured: [[CLLocationCoordinate2D]] = []
        var inferred: [[CLLocationCoordinate2D]] = []
        var current: [CLLocationCoordinate2D] = []
        for point in points {
            if let last = current.last, distance(last, point) > maximumMeasuredDistance {
                inferred.append([last, point])
                measured.append(current)
                current = []
            }
            current.append(point)
        }
        measured.append(current)

        // 机场和车站坐标不是 GPS 记录，只用虚线连接；如果 GPS 已经到达附近，不再多画一小段。
        if let first = points.first, let last = points.last {
            if let departure = leg.departureCoordinate, distance(departure, first) > maximumMeasuredDistance {
                inferred.append([departure, first])
            }
            if let arrival = leg.arrivalCoordinate, distance(last, arrival) > maximumMeasuredDistance {
                inferred.append([last, arrival])
            }
        } else if let departure = leg.departureCoordinate, let arrival = leg.arrivalCoordinate {
            inferred.append([departure, arrival])
        }
        func lines(_ items: [[CLLocationCoordinate2D]], _ kind: String) -> [FootprintLine] {
            items.enumerated().map { FootprintLine(id: "\(leg.uuid)-\(kind)-\($0.offset)", coordinates: $0.element) }
        }
        return TransportRoute(
            id: leg.uuid, mode: leg.mode,
            measuredLines: lines(measured.filter { $0.count > 1 }, "measured"),
            inferredLines: lines(inferred, "inferred")
        )
    }

    /// 同一机场或车站只显示一个标记。
    static func stops(for legs: [TransportLeg]) -> [TransportStop] {
        var stops: [String: TransportStop] = [:]
        for leg in legs {
            for (name, coordinate) in [
                (leg.departurePlace, leg.departureCoordinate), (leg.arrivalPlace, leg.arrivalCoordinate),
            ] {
                guard let coordinate else { continue }
                let id = "\(leg.mode.rawValue)|\(name)"
                stops[id] = TransportStop(id: id, name: name, mode: leg.mode, coordinate: coordinate)
            }
        }
        return stops.values.sorted { $0.id < $1.id }
    }

    private static func distance(_ lhs: CLLocationCoordinate2D, _ rhs: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: lhs.latitude, longitude: lhs.longitude)
            .distance(from: CLLocation(latitude: rhs.latitude, longitude: rhs.longitude))
    }
}
