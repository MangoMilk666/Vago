import Foundation
import MapKit

/// 地图显示的范围：整份行程，或其中一天。日期的表示方式与行程日期相同，见 CalendarDay。
enum FootprintSelection: Hashable, Sendable {
    case all
    case day(Date)
}

/// 交给地图绘制的内容。id 不变表示内容没有变化，地图不需要重新绘制。
struct FootprintMapContent: Equatable {
    enum Body {
        case all(FootprintAllMap)
        case day(FootprintDayMap)
    }

    let id: String
    let selection: FootprintSelection
    let body: Body

    init(_ map: FootprintDayMap) {
        id = map.id.uuidString
        selection = .day(map.day)
        body = .day(map)
    }

    init(_ map: FootprintAllMap) {
        id = map.id.uuidString
        selection = .all
        body = .all(map)
    }

    static func == (lhs: FootprintMapContent, rhs: FootprintMapContent) -> Bool { lhs.id == rhs.id }
}

/// “全部”显示的内容：定位点只画位置，另有打卡和到访图标。
struct FootprintAllMap: Sendable {
    let id = UUID()
    let dots: FootprintDotIndex
    let checkins: [FootprintDisplayPoint]
    let visits: [FootprintDisplayPoint]

    /// 打开地图时使用的取景范围；没有任何位置时为空。
    var bounds: MKMapRect? {
        FootprintMapBounds.rect(around: dots.allPoints + (checkins + visits).map { MKMapPoint($0.coordinate) })
    }
}

/// 某一天显示的内容：可信的足迹段、整理后的路线，以及当天的打卡、到访和交通行程。
struct FootprintDayMap: Sendable {
    let id = UUID()
    let day: Date
    let checkins: [FootprintDisplayPoint]
    let visits: [FootprintDisplayPoint]
    let segments: [FootprintSegment]
    let tracks: [FootprintTrack]
    let transportRoutes: [TransportRoute]
    let transportStops: [TransportStop]
    // 没有任何位置时为空。
    let bounds: MKMapRect?

    /// points 是当天的足迹和经过当天的到访，legs 是经过当天的飞行和火车。
    init(day: Date, points: [FootprintDisplayPoint], legs: [TransportLeg]) {
        self.day = day
        checkins = points.filter { $0.kind == .manualCheckin }
        let visits = points.filter { $0.kind == .visit }
        self.visits = visits
        let transport = TransportRouteBuilder.build(locations: points, legs: legs)
        transportRoutes = transport.routes
        transportStops = TransportRouteBuilder.stops(for: legs)
        segments = FootprintRouteBuilder.segments(from: transport.routeLocations)
            .filter { !FootprintRouteBuilder.isSingleFastPoint($0) }
        tracks = segments.map { segment in
            var track = FootprintTrackBuilder.track(from: segment)
            track.stays.removeAll { stay in visits.contains { FootprintVisitMarker.isSameStay(stay, $0) } }
            return track
        }
        // 取景包含打卡和到访，不包含飞行和火车，否则国际航班会把城市地图缩得过小。
        let locations = FootprintRouteBuilder.viewportLocations(from: segments, manualCheckins: checkins + visits)
        // 如果当天只有飞行或火车，改为显示机场或车站。
        bounds = FootprintMapBounds.rect(around: locations.map { MKMapPoint($0.coordinate) })
            ?? FootprintMapBounds.rect(around: transportStops.map { MKMapPoint($0.coordinate) })
    }

    /// 判断当天是否没有任何可以显示的内容。
    var isEmpty: Bool { bounds == nil }
}

enum FootprintMapBounds {
    static func rect(around points: [MKMapPoint]) -> MKMapRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        return MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// 一份行程的概况：有内容的日期、全部位置、打卡和到访。
struct FootprintOverview: Sendable {
    private(set) var days: [Date] = []
    let dots = FootprintDotIndex()
    private(set) var checkins: [FootprintDisplayPoint] = []
    private(set) var visits: [FootprintDisplayPoint] = []

    private let timeZone: TimeZone
    // 飞行和火车期间的 GPS 点不在“全部”中显示。
    private let legIntervals: [ClosedRange<Date>]
    private var daySet = Set<Date>()
    // 相邻的足迹大多在同一天，记住上一次的日期可以省去重复的日期计算。
    private var lastInterval: Range<Date>?

    init(legs: [TransportLeg], timeZone: TimeZone) {
        self.timeZone = timeZone
        let validLegs = legs.filter { $0.departureAt <= $0.arrivalAt }
        legIntervals = validLegs.map { $0.departureAt...$0.arrivalAt }
        // 如果两端都没有坐标，地图上画不出这段行程，不单独占一天。
        for leg in validLegs where leg.departureCoordinate != nil || leg.arrivalCoordinate != nil {
            addDays(from: leg.departureAt, to: leg.arrivalAt)
        }
    }

    /// 加入一批 GPS 点的时间和位置。
    mutating func addPositions(_ positions: [FootprintPosition]) {
        var points: [MKMapPoint] = []
        points.reserveCapacity(positions.count)
        for position in positions {
            addDays(from: position.recordedAt, to: position.recordedAt)
            if position.isTrusted, !legIntervals.contains(where: { $0.contains(position.recordedAt) }) {
                points.append(MKMapPoint(position.coordinate))
            }
        }
        dots.append(points)
    }

    /// 加入打卡和到访，保持按发生时间排列。
    mutating func addMarkers(_ points: [FootprintDisplayPoint]) {
        for point in points {
            addDays(from: point.recordedAt, to: point.endedAt ?? point.recordedAt)
        }
        checkins = (checkins + points.filter { $0.kind == .manualCheckin }).sorted { $0.recordedAt < $1.recordedAt }
        visits = (visits + points.filter { $0.kind == .visit }).sorted { $0.recordedAt < $1.recordedAt }
    }

    /// 加入完日期后统一排序。
    mutating func finishDays() {
        days = daySet.sorted()
    }

    private mutating func addDays(from start: Date, to end: Date) {
        if let lastInterval, lastInterval.contains(start), end < lastInterval.upperBound { return }
        for day in Self.days(from: start, to: end, in: timeZone) { daySet.insert(day) }
        lastInterval = CalendarDay.interval(of: CalendarDay.day(containing: start, in: timeZone), in: timeZone)
    }

    /// 一段时间经过的全部日期。正好在 0 点结束时，不算进入后一天。
    static func days(from start: Date, to end: Date, in timeZone: TimeZone) -> [Date] {
        let first = CalendarDay.day(containing: start, in: timeZone)
        guard end > start else { return [first] }
        var last = CalendarDay.day(containing: end, in: timeZone)
        if last > first, CalendarDay.interval(of: last, in: timeZone).lowerBound == end {
            last = CalendarDay.previous(last)
        }
        return CalendarDay.days(from: first, through: last)
    }
}

/// 只包含时间和位置的 GPS 点。“全部”不需要其他内容，读取更少的字段可以更快。
struct FootprintPosition: Sendable {
    let recordedAt: Date
    let latitude: Double
    let longitude: Double
    let accuracyM: Double?
    let speedMps: Double?

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// 判断这个点是否可以单独代表一个到过的位置，标准与路线断线一致。
    var isTrusted: Bool {
        FootprintRouteBuilder.isValidCoordinate(latitude: latitude, longitude: longitude)
            && FootprintRouteBuilder.isUsableMotion(accuracyM: accuracyM, speedMps: speedMps)
            && (speedMps ?? 0) <= FootprintRouteBuilder.maximumLikelyContinuousSpeedMetersPerSecond
    }
}
