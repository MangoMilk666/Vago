import RealityKit
import SwiftData
import UIKit
import simd
import XCTest
@testable import VagoIOS

@MainActor
final class TransportTests: XCTestCase {
    private let user = "user-a"
    private let viewport = GlobeViewport(
        size: CGSize(width: 390, height: 600), visibleSize: CGSize(width: 390, height: 300)
    )

    // MARK: - 航线

    /// 测试：弧线两端落在机场上，中间平滑升起，放大后高度低于相机。
    func testArcShape() throws {
        let arc = try makeArc("PVG", "SIN")
        for altitude in [0.08, 0.5, 2.6] {
            let points = arc.points(cameraAltitude: altitude)
            XCTAssertEqual(simd_length(points.first! - arc.start * GlobeArc.groundRadius), 0, accuracy: 1e-9)
            XCTAssertEqual(simd_length(points.last! - arc.end * GlobeArc.groundRadius), 0, accuracy: 1e-9)
            let peak = points.map(simd_length).max()! - GlobeArc.groundRadius
            XCTAssertEqual(peak, arc.peakHeight(cameraAltitude: altitude), accuracy: 0.001)
            XCTAssertLessThan(peak, altitude / 2)
            // 相邻两段的方向变化很小，没有折角。
            for index in 1..<(points.count - 1) {
                let before = points[index] - points[index - 1]
                let after = points[index + 1] - points[index]
                XCTAssertLessThan(GlobePosition.angle(before, after), 0.15)
            }
        }
    }

    /// 测试：跨越 180 度经线的航线走较短的一侧，不绕地球一圈。
    func testArcAcrossDateLine() throws {
        let arc = try makeArc("NRT", "LAX")
        XCTAssertEqual(arc.angle * 6_371, 8_750, accuracy: 60)
        let middle = GlobePosition.longitude(of: arc.point(at: 0.5, cameraAltitude: 1))
        XCTAssertTrue(middle > 170 || middle < -140, "中点经度 \(middle)")
    }

    /// 测试：两端相同或在地球正对面时不生成航线。
    func testArcRequiresDefiniteDirection() {
        let point = GlobePosition.direction(latitude: 30, longitude: 120)
        XCTAssertNil(GlobeArc(from: point, to: point))
        XCTAssertNil(GlobeArc(from: point, to: -point))
    }

    /// 测试：细管网格的正面朝外，半径一致。
    func testTubeFacesOutward() throws {
        let points = try makeArc("PVG", "SIN").points(cameraAltitude: 1)
        var mesh = GlobeTubeMesh()
        mesh.addTube(along: points, radius: 0.01)
        XCTAssertEqual(mesh.positions.count, points.count * 8)
        for start in stride(from: 0, to: mesh.triangles.count, by: 3) {
            let indexes = mesh.triangles[start..<(start + 3)].map(Int.init)
            let corners = indexes.map { mesh.positions[$0] }
            let face = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            XCTAssertGreaterThan(simd_dot(face, mesh.normals[indexes[0]]), 0)
        }
    }

    // MARK: - 视角

    /// 测试：拖动后，画面中心的地面跟随手指移动相同距离。
    func testDragFollowsFinger() throws {
        for altitude in [0.08, 0.6, 2.6] {
            let camera = GlobeCamera(latitude: 30, longitude: 179, altitude: altitude)
            let ground = camera.direction
            let moved = camera.rotated(by: CGSize(width: 12, height: -9), in: viewport)
            let point = try XCTUnwrap(moved.project(ground, in: viewport))
            XCTAssertEqual(point.x, 195 + 12, accuracy: 0.5)
            XCTAssertEqual(point.y, 300 - 9, accuracy: 0.5)
        }
    }

    /// 测试：缩放和纬度不超过范围，经度保持在 -180 到 180 度。
    func testCameraLimits() {
        var camera = GlobeCamera(latitude: 0, longitude: 0)
        for _ in 0..<50 { camera = camera.zoomed(by: 2) }
        XCTAssertEqual(camera.altitude, GlobeCamera.altitudeRange.lowerBound)
        for _ in 0..<50 { camera = camera.zoomed(by: 0.5) }
        XCTAssertEqual(camera.altitude, GlobeCamera.altitudeRange.upperBound)
        for _ in 0..<50 { camera = camera.rotated(by: CGSize(width: -300, height: 300), in: viewport) }
        XCTAssertEqual(camera.latitude, GlobeCamera.latitudeRange.upperBound)
        XCTAssertTrue((-180...180).contains(camera.longitude))
    }

    /// 测试：定位到一条航线后，两端和弧线最高点都在可见范围内。
    func testFittingShowsWholeRoute() throws {
        for (from, to) in [("PVG", "SIN"), ("JFK", "LAX"), ("PVG", "NRT"), ("NRT", "LAX"), ("LHR", "JFK")] {
            let arc = try makeArc(from, to)
            let camera = try XCTUnwrap(GlobeCamera.fitting(arc.framingPoints))
            for point in arc.points(cameraAltitude: camera.altitude) {
                let position = try XCTUnwrap(camera.project(point, in: viewport), "\(from)-\(to)")
                XCTAssertTrue((0...390).contains(position.x), "\(from)-\(to) \(position)")
                XCTAssertTrue((150...450).contains(position.y), "\(from)-\(to) \(position)")
            }
        }
        XCTAssertNil(GlobeCamera.fitting([]))
    }

    /// 测试：转动动画走经度较短的一侧，终点与目标相同。
    func testInterpolationTakesShortWay() {
        let start = GlobeCamera(latitude: 10, longitude: 170, altitude: 2)
        let end = GlobeCamera(latitude: 30, longitude: -170, altitude: 0.5)
        let middle = start.interpolated(to: end, progress: 0.5)
        XCTAssertEqual(abs(middle.longitude), 180, accuracy: 1e-6)
        XCTAssertEqual(middle.altitude, 1, accuracy: 1e-6)
        XCTAssertEqual(start.interpolated(to: end, progress: 1).longitude, -170, accuracy: 1e-6)
    }

    /// 测试：地球背面的机场不可见，正面可见。
    func testBackSideIsHidden() {
        let camera = GlobeCamera(latitude: 0, longitude: 0)
        XCTAssertNotNil(camera.project(GlobePosition.direction(latitude: 10, longitude: 10) * 1.0015, in: viewport))
        XCTAssertNil(camera.project(GlobePosition.direction(latitude: 0, longitude: 100) * 1.0015, in: viewport))
        XCTAssertNil(camera.project(GlobePosition.direction(latitude: 0, longitude: 180) * 1.0015, in: viewport))
    }

    /// 测试：点在机场上选中机场，点在航线中部选中航线，点在空白处没有结果。
    func testHit() throws {
        let summary = TransportSummary(
            legs: [try flight("a", "PVG", "SIN", "2026-03-01T08:00:00+08:00", hours: 5)], mode: .flight, year: nil
        )
        let route = try XCTUnwrap(summary.routes.first)
        let content = GlobeContent(routes: summary.routes, stops: summary.stops)
        let camera = try XCTUnwrap(GlobeCamera.fitting([route.arc.start, route.arc.end]))
        func hit(_ point: SIMD3<Double>) throws -> GlobeHit? {
            let location = try XCTUnwrap(camera.project(point, in: viewport))
            return GlobeHit.at(location, content: content, camera: camera, viewport: viewport)
        }
        XCTAssertEqual(try hit(route.arc.start * GlobeArc.groundRadius), .stop("PVG"))
        XCTAssertEqual(try hit(route.arc.point(at: 0.5, cameraAltitude: camera.altitude)), .route("PVG|SIN"))
        XCTAssertNil(GlobeHit.at(CGPoint(x: 5, y: 155), content: content, camera: camera, viewport: viewport))
    }

    // MARK: - 统计

    /// 测试：年份按出发地当地日期计算，往返合并成一条航线，缺少坐标和未出发的航班单独计数。
    func testSummary() throws {
        let now = try date("2026-06-01T00:00:00Z")
        let legs = [
            // 当地时间是 2026 年 1 月 1 日，UTC 还在 2025 年。
            try flight("a", "PVG", "SIN", "2026-01-01T01:00:00+08:00", hours: 5),
            try flight("b", "SIN", "PVG", "2026-01-05T09:00:00+08:00", hours: 5),
            try flight("c", "NRT", "LAX", "2025-12-30T17:00:00+09:00", hours: 10),
            try flight("d", "ZZZZ", "SIN", "2026-02-01T09:00:00+08:00", hours: 1),
            try flight("e", "PVG", "NRT", "2026-08-01T09:00:00+08:00", hours: 3),
        ]
        let all = TransportSummary(legs: legs, mode: .flight, year: nil, now: now)
        XCTAssertEqual(all.years, [2026, 2025])
        XCTAssertEqual(all.legs.map(\.uuid), ["e", "d", "b", "a", "c"])
        XCTAssertEqual(all.routes.map(\.id), ["NRT|PVG", "PVG|SIN", "LAX|NRT"])
        XCTAssertEqual(all.routes.map(\.isUpcoming), [true, false, false])
        XCTAssertEqual(all.routes[1].legs.map(\.uuid), ["b", "a"])
        XCTAssertEqual(all.latestRoute(now: now)?.id, "PVG|SIN")
        XCTAssertTrue(all.routes.allSatisfy { !$0.arc.isGrounded })

        let year = TransportSummary(legs: legs, mode: .flight, year: 2026, now: now)
        XCTAssertEqual(year.statistics.count, 3)
        XCTAssertEqual(year.statistics.upcomingCount, 1)
        XCTAssertEqual(year.statistics.missingDistanceCount, 1)
        XCTAssertEqual(year.statistics.duration, 11 * 3600)
        XCTAssertEqual(year.statistics.stopCount, 3)
        // 浦东到樟宜的最短距离约 3,800 km，往返算两次。
        XCTAssertEqual(try XCTUnwrap(year.statistics.distanceKilometers), 2 * 3_800, accuracy: 80)
    }

    // MARK: - 火车

    /// 测试：只包含火车；车站名称前后有空格时视为同一车站，往返合并成一条贴地路线；
    /// 缺少坐标和两端相同的行程不画线；车站圆点使用最近一次记录中的坐标；过长的站名截短。
    func testTrainSummary() throws {
        let now = try date("2026-06-01T00:00:00Z")
        let hongqiao = (31.194, 121.320)
        let beijingSouth = (39.865, 116.379)
        let legs = [
            try train("a", "上海虹桥", hongqiao, "北京南", beijingSouth, "2026-03-01T08:00:00+08:00", hours: 4.5),
            // 坐标与上一段略有不同，名称前后有空格。
            try train("b", " 北京南 ", (39.866, 116.380), "上海虹桥", hongqiao, "2026-03-05T14:00:00+08:00", hours: 4.5),
            try train("c", "苏州", nil, "上海虹桥", hongqiao, "2026-03-07T09:00:00+08:00", hours: 0.5),
            try train("d", "上海虹桥", hongqiao, "上海虹桥", hongqiao, "2026-03-08T09:00:00+08:00", hours: 1),
            try train("e", "Frankfurt (Main) Hbf", (50.107, 8.663), "Köln Hbf", (50.943, 6.959),
                      "2026-04-01T10:00:00+02:00", hours: 1),
            try flight("f", "PVG", "SIN", "2026-03-02T08:00:00+08:00", hours: 5),
        ]
        let summary = TransportSummary(legs: legs, mode: .train, year: nil, now: now)
        XCTAssertEqual(summary.legs.map(\.uuid), ["e", "d", "c", "b", "a"])
        XCTAssertEqual(summary.routes.map(\.id), ["Frankfurt (Main) Hbf|Köln Hbf", "上海虹桥|北京南"])
        XCTAssertEqual(summary.routes[1].legs.map(\.uuid), ["b", "a"])
        XCTAssertTrue(summary.routes.allSatisfy(\.arc.isGrounded))

        let beijing = try XCTUnwrap(summary.stops.first { $0.name == "北京南" })
        let latest = GlobePosition.direction(latitude: 39.866, longitude: 116.380)
        XCTAssertEqual(simd_length(beijing.direction - latest), 0, accuracy: 1e-12)
        XCTAssertNil(summary.stops.first { $0.name == "苏州" })
        XCTAssertEqual(summary.stops.first { $0.name == "Frankfurt (Main) Hbf" }?.label, "Frankf…")
        XCTAssertEqual(beijing.label, "北京南")
        XCTAssertEqual(summary.statistics.stopCount, 5)
    }

    /// 测试：贴地路线的每个点都在地面高度，不随相机高度升起。
    func testGroundedRouteStaysOnGround() throws {
        let start = GlobePosition.direction(latitude: 31.194, longitude: 121.320)
        let end = GlobePosition.direction(latitude: 31.300, longitude: 120.600)
        let arc = try XCTUnwrap(GlobeArc(from: start, to: end, isGrounded: true))
        for altitude in [0.02, 0.5, 3.5] {
            for point in arc.points(cameraAltitude: altitude) {
                XCTAssertEqual(simd_length(point), GlobeArc.groundRadius, accuracy: 1e-12)
            }
        }
    }

    /// 测试：火车距离与“统计”子页面的 TransportDistance 相同；未出发的不计入，缺少坐标的单独计数，
    /// 还有行程没有算出距离时显示为计算中。
    func testTrainDistanceMatchesStatistics() throws {
        let now = try date("2026-06-01T00:00:00Z")
        let legs = [
            try train("a", "上海虹桥", (31.194, 121.320), "北京南", (39.865, 116.379), "2026-03-01T08:00:00+08:00", hours: 4.5),
            try train("b", "苏州", nil, "上海虹桥", (31.194, 121.320), "2026-03-07T09:00:00+08:00", hours: 0.5),
            try train("c", "上海虹桥", (31.194, 121.320), "杭州东", (30.291, 120.213), "2026-08-01T09:00:00+08:00", hours: 1),
        ]
        let distances = Dictionary(uniqueKeysWithValues: legs.map { ($0.uuid, TransportDistance(leg: $0, points: [])) })
        let statistics = TransportSummary(legs: legs, mode: .train, year: nil, trainDistances: distances, now: now)
            .statistics
        XCTAssertEqual(statistics.count, 2)
        XCTAssertEqual(statistics.upcomingCount, 1)
        XCTAssertEqual(statistics.missingDistanceCount, 1)
        XCTAssertEqual(statistics.duration, 5 * 3600)
        XCTAssertEqual(try XCTUnwrap(statistics.distanceKilometers), try XCTUnwrap(distances["a"]?.kilometers), accuracy: 1e-9)

        let report = FootprintStatisticsReport(days: [], transports: Array(distances.values), now: now)
        XCTAssertEqual(
            FootprintStatistics(report: report, range: .all).distance.train,
            try XCTUnwrap(statistics.distanceKilometers), accuracy: 1e-9
        )

        XCTAssertNil(TransportSummary(legs: legs, mode: .train, year: nil, now: now).statistics.distanceKilometers)
        var partial = distances
        partial["a"] = nil
        XCTAssertNil(
            TransportSummary(legs: legs, mode: .train, year: nil, trainDistances: partial, now: now)
                .statistics.distanceKilometers
        )
    }

    /// 测试：火车页面可以放大到 0.02，飞行页面仍限制在 0.08；定位到很短的路线时也不低于各自的下限。
    func testGroundZoom() throws {
        var flight = GlobeCamera(latitude: 30, longitude: 120)
        var train = GlobeCamera(latitude: 30, longitude: 120, zoom: .ground)
        for _ in 0..<50 {
            flight = flight.zoomed(by: 2)
            train = train.zoomed(by: 2)
        }
        XCTAssertEqual(flight.altitude, 0.08)
        XCTAssertEqual(train.altitude, 0.02)
        XCTAssertEqual(train.rotated(by: CGSize(width: 10, height: 10), in: viewport).zoom, .ground)

        let start = GlobePosition.direction(latitude: 31.194, longitude: 121.320)
        let end = GlobePosition.direction(latitude: 31.300, longitude: 121.100)
        let arc = try XCTUnwrap(GlobeArc(from: start, to: end, isGrounded: true))
        XCTAssertEqual(try XCTUnwrap(GlobeCamera.fitting(arc.framingPoints)).altitude, 0.25)
        let fitted = try XCTUnwrap(GlobeCamera.fitting(arc.framingPoints, zoom: .ground))
        XCTAssertEqual(fitted.altitude, 0.06)
        XCTAssertEqual(fitted.zoom, .ground)
    }

    /// 测试：车票上的跨零点到达标注。
    func testTrainDayOffset() throws {
        let night = try train("a", "北京西", nil, "广州南", nil, "2026-03-01T21:00:00+08:00", hours: 9)
        XCTAssertEqual(TransportText.dayOffset(night), "+1")
        XCTAssertEqual(TransportText.time(night.arrivalAt, night.arrivalZone), "06:00")
        XCTAssertEqual(night.departureYear, 2026)
    }

    /// 测试：从火车行程整理记录过的车站。出发站和到达站都算，首尾空格不同的合并，坐标取最近一次带坐标的记录，飞行不算。
    func testRecordedStations() throws {
        let legs = [
            try train("a", "上海虹桥", (31.19, 121.32), "北京南", (39.86, 116.37), "2026-03-01T08:00:00+08:00", hours: 5),
            try train("b", " 上海虹桥 ", nil, "杭州东", nil, "2026-04-01T08:00:00+08:00", hours: 1),
            try train("c", "杭州东", (30.29, 120.21), "上海虹桥", (31.0, 121.0), "2026-02-01T08:00:00+08:00", hours: 1),
            try flight("d", "PVG", "PEK", "2026-05-01T08:00:00+08:00", hours: 2),
        ]
        let stations = RecordedStation.list(from: legs)
        XCTAssertEqual(stations.map(\.name), ["上海虹桥", "杭州东", "北京南"])

        let hongqiao = stations[0]
        XCTAssertEqual(hongqiao.useCount, 3)
        XCTAssertEqual(hongqiao.latitude, 31.19)
        XCTAssertEqual(hongqiao.longitude, 121.32)
        XCTAssertEqual(hongqiao.offsetDate, try date("2026-03-01T08:00:00+08:00"))
        XCTAssertEqual(hongqiao.lastUsedAt, try date("2026-04-01T08:00:00+08:00"))
        XCTAssertEqual(hongqiao.utcOffsetMinutes, 480)

        let hangzhou = stations[1]
        XCTAssertEqual(hangzhou.useCount, 2)
        XCTAssertEqual(hangzhou.latitude, 30.29)
        XCTAssertEqual(hangzhou.offsetDate, try date("2026-02-01T08:00:00+08:00"))

        // 到达站的时差时刻用到达时间，最近使用时间仍是那次的出发时间。
        let beijing = stations[2]
        XCTAssertEqual(beijing.useCount, 1)
        XCTAssertEqual(beijing.offsetDate, try date("2026-03-01T13:00:00+08:00"))
        XCTAssertEqual(beijing.lastUsedAt, try date("2026-03-01T08:00:00+08:00"))

        // 所有记录都没有坐标时，坐标为空，时差取最近一次记录。
        let bare = RecordedStation.list(from: [
            try train("e", "Basel SBB", nil, "Zürich HB", nil, "2026-01-10T09:00:00+01:00", hours: 1),
        ])
        XCTAssertNil(bare[0].latitude)
        XCTAssertEqual(bare[0].utcOffsetMinutes, 60)
    }

    /// 测试：记录过的车站的匹配和排序。
    func testRecordedStationMatching() throws {
        let day = try date("2026-03-01T08:00:00+08:00")
        func station(_ name: String, _ count: Int, _ daysAgo: Double) -> RecordedStation {
            RecordedStation(
                name: name, latitude: nil, longitude: nil, utcOffsetMinutes: 480, offsetDate: day,
                useCount: count, lastUsedAt: day.addingTimeInterval(-daysAgo * 86400), lastUsedOffsetMinutes: 480
            )
        }

        // 不区分大小写和重音。
        let swiss = [station("Zürich HB", 1, 0), station("Basel SBB", 1, 0)]
        XCTAssertEqual(RecordedStation.matching("zurich", in: swiss).map(\.name), ["Zürich HB"])
        XCTAssertEqual(RecordedStation.matching("SBB", in: swiss).map(\.name), ["Basel SBB"])

        // 开头匹配的在前；都开头匹配时按次数，次数相同按最近使用时间。
        let shanghai = [
            station("新上海", 9, 0), station("上海南", 2, 5), station("上海站", 2, 1), station("上海虹桥", 4, 9),
        ]
        XCTAssertEqual(
            RecordedStation.matching(" 上海 ", in: shanghai).map(\.name), ["上海虹桥", "上海站", "上海南", "新上海"]
        )
        XCTAssertEqual(RecordedStation.matching("广州", in: shanghai), [])

        // 有文字时最多 5 个；搜索框为空时按最近使用时间最多 8 个。
        let many = (1...10).map { station("站\($0)", 1, Double($0)) }
        XCTAssertEqual(RecordedStation.matching("站", in: many).count, RecordedStation.matchLimit)
        XCTAssertEqual(RecordedStation.matching("", in: many).map(\.name), (1...8).map { "站\($0)" })
    }

    /// 测试：选中记录过的车站时的时区。时差与表单当前时区相同时沿用当前时区，不同时改为固定时差。
    func testRecordedStationZone() throws {
        func station(offset: Int, at text: String) throws -> RecordedStation {
            let at = try date(text)
            return RecordedStation(
                name: "站", latitude: nil, longitude: nil, utcOffsetMinutes: offset, offsetDate: at,
                useCount: 1, lastUsedAt: at, lastUsedOffsetMinutes: offset
            )
        }
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let berlin = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))

        XCTAssertEqual(try station(offset: 480, at: "2026-01-15T08:00:00+08:00").zone(keeping: shanghai), shanghai)
        // 柏林冬季 +1、夏季 +2，按记录时刻比较，两种都沿用地区时区。
        XCTAssertEqual(try station(offset: 60, at: "2026-01-15T08:00:00+01:00").zone(keeping: berlin), berlin)
        XCTAssertEqual(try station(offset: 120, at: "2026-07-15T08:00:00+02:00").zone(keeping: berlin), berlin)

        let fixed = try station(offset: 60, at: "2026-01-15T08:00:00+01:00").zone(keeping: shanghai)
        XCTAssertEqual(fixed.secondsFromGMT(for: try date("2026-07-15T08:00:00+02:00")), 3600)
    }

    /// 测试：向东跨越日期变更线时，到达日期比出发日期早一天；向西时晚一天。
    func testArrivalDayOffset() throws {
        XCTAssertEqual(try flight("a", "NRT", "LAX", "2026-03-02T00:30:00+09:00", hours: 10).arrivalDayOffset, -1)
        XCTAssertEqual(try flight("b", "LAX", "NRT", "2026-03-02T12:00:00-08:00", hours: 12).arrivalDayOffset, 1)
        XCTAssertEqual(try flight("c", "PVG", "SIN", "2026-03-02T08:00:00+08:00", hours: 5).arrivalDayOffset, 0)
    }

    /// 测试：时长的文字。
    func testDurationText() {
        XCTAssertEqual(TransportText.duration(38 * 3600), "1 天 14 小时")
        XCTAssertEqual(TransportText.duration(5.5 * 3600), "5 小时 30 分")
        XCTAssertEqual(TransportText.duration(0), "0 分")
    }

    /// 测试：三字码匹配排在名称匹配前面，不存在时返回空。
    func testAirportSearch() {
        XCTAssertEqual(AirportDirectory.search("sin").first?.code, "SIN")
        XCTAssertTrue(AirportDirectory.search("changi").contains { $0.code == "SIN" })
        XCTAssertTrue(AirportDirectory.search("  ").isEmpty)
        XCTAssertTrue(AirportDirectory.search("没有这个机场").isEmpty)
    }

    // MARK: - 所属行程和保存

    /// 测试：没有、只有一份和有多份行程包含出发日期时的推荐。
    func testTripSuggestion() {
        let first = makeTrip("first", "2026-03-01", "2026-03-10")
        let second = makeTrip("second", "2026-03-10", "2026-03-20")
        func suggestion(_ day: String) -> TransportTripChoice? {
            TransportTripChoice.suggestion(trips: [first, second], departureDay: CalendarDay.day(from: day)!)
        }
        XCTAssertEqual(suggestion("2026-02-28"), .new)
        XCTAssertEqual(suggestion("2026-03-01"), .existing("first"))
        XCTAssertNil(suggestion("2026-03-10"))
        XCTAssertEqual(suggestion("2026-03-20"), .existing("second"))
    }

    /// 测试：新行程和航班同时写入并等待上传；更换所属行程后仍是同一段航班。
    func testSaveFlightWithNewTrip() throws {
        let store = LocalTripStore(inMemory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TransportTests"))
        defaults.removePersistentDomain(forName: "TransportTests")
        let context = TripContextStore(store: store, defaults: defaults)
        context.load(for: user)
        var leg = try flight("a", "NRT", "LAX", "2026-03-02T00:30:00+09:00", hours: 10)
        let trip = TransportTripChoice.newTrip(
            uuid: leg.tripUuid, title: "NRT → LAX", departureDay: leg.departureDay, arrivalDay: leg.arrivalDay,
            today: CalendarDay.day(from: "2026-06-01")!
        )
        // 到达日期更早，行程从到达日期开始。
        XCTAssertEqual(CalendarDay.string(from: trip.startDate), "2026-03-01")
        XCTAssertEqual(CalendarDay.string(from: trip.endDate), "2026-03-02")
        XCTAssertEqual(trip.status, TripStatus.ended.rawValue)
        try context.saveLeg(leg, creating: trip)
        XCTAssertEqual(context.trips.map(\.title), ["NRT → LAX"])
        XCTAssertEqual(context.transportLegs.map(\.uuid), ["a"])
        XCTAssertTrue(try store.trips(userUuid: user)[0].isPendingUpload)

        let other = makeTrip("other", "2026-03-01", "2026-03-31")
        try context.save(other)
        leg.tripUuid = other.uuid
        try context.saveLeg(leg)
        XCTAssertEqual(context.transportLegs.map(\.tripUuid), ["other"])
        try context.deleteLeg(uuid: leg.uuid)
        XCTAssertTrue(context.transportLegs.isEmpty)
        XCTAssertEqual(context.trips.count, 2)
    }

    // MARK: - 地球画面

    /// 测试：打包的陆地网格在指定半径上，没有跨越整个地球的三角形。
    func testLandMesh() throws {
        let model = try XCTUnwrap(GlobeModels.land().model)
        var triangleCount = 0
        for part in model.mesh.contents.models.flatMap(\.parts) {
            let positions = part.positions.elements
            let triangles = try XCTUnwrap(part.triangleIndices).elements
            XCTAssertTrue(positions.allSatisfy { abs(simd_length($0) - 1.001) < 1e-5 })
            triangleCount += triangles.count / 3
            for start in stride(from: 0, to: triangles.count, by: 3) {
                let corners = triangles[start..<(start + 3)].map { positions[Int($0)] }
                // 1 度网格的对角线约为 0.025。
                XCTAssertLessThan(simd_distance(corners[0], corners[1]), 0.026)
                XCTAssertLessThan(simd_distance(corners[1], corners[2]), 0.026)
            }
        }
        XCTAssertGreaterThan(triangleCount, 100_000)
    }

    /// 测试：文字和点选使用的投影与 RealityKit 实际画面一致。
    func testProjectionMatchesRealityKit() async throws {
        let view = GlobeSceneView()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        view.visibleSize = CGSize(width: 390, height: 300)
        let window = UIWindow(windowScene: try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        ))
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        let arc = try makeArc("PVG", "SIN")
        view.perform(GlobeCommand(id: 1, action: .fit([arc.start, arc.end]), isAnimated: false))
        view.layoutIfNeeded()
        try await Task.sleep(for: .seconds(1))
        let arView = try XCTUnwrap(view.subviews.compactMap { $0 as? ARView }.first)
        for point in [arc.start, arc.end, arc.point(at: 0.5, cameraAltitude: 1)] {
            let expected = try XCTUnwrap(view.camera.project(point, in: viewport))
            let actual = try XCTUnwrap(arView.project(SIMD3<Float>(point)))
            XCTAssertEqual(expected.x, actual.x, accuracy: 0.5)
            XCTAssertEqual(expected.y, actual.y, accuracy: 0.5)
        }
    }

    /// 测试：日间和夜间来回切换后，球面颜色与一直使用该配色时相同，没有另一种配色的残留。
    func testPaletteSwitchLeavesNoResidue() async throws {
        let night = try await surfaceColors(applying: [.night])
        let day = try await surfaceColors(applying: [.day])
        XCTAssertGreaterThan(zip(night, day).map { abs($0 - $1) }.max()!, 50)
        for (palettes, expected) in [([GlobePalette.day, .night], night), ([.day, .night, .day], day)] {
            let actual = try await surfaceColors(applying: palettes)
            for (a, b) in zip(actual, expected) { XCTAssertEqual(a, b, accuracy: 3) }
        }
    }

    // MARK: - 辅助

    /// 依次使用各个配色，返回最后画面中海洋和陆地各一处的红绿蓝数值，范围是 0 到 255。
    private func surfaceColors(applying palettes: [GlobePalette]) async throws -> [Int] {
        let view = GlobeSceneView()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        view.visibleSize = CGSize(width: 390, height: 300)
        let window = UIWindow(windowScene: try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        ))
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        view.perform(GlobeCommand(id: 1, action: .longitude(20), isAnimated: false))
        view.layoutIfNeeded()
        let arView = try XCTUnwrap(view.subviews.compactMap { $0 as? ARView }.first)
        var image: UIImage?
        for palette in palettes {
            view.content.palette = palette
            // 每次切换后都等画面绘制出来，再进行下一次切换。
            try await Task.sleep(for: .seconds(1))
            image = await withCheckedContinuation { next in
                arView.snapshot(saveToHDR: false) { next.resume(returning: $0) }
            }
        }
        let cgImage = try XCTUnwrap(image?.cgImage)
        // 南大西洋和非洲中部。
        return try [(-15.0, -5.0), (5.0, 22.0)].flatMap { latitude, longitude in
            let direction = GlobePosition.direction(latitude: latitude, longitude: longitude)
            let point = try XCTUnwrap(view.camera.project(direction * 1.001, in: viewport))
            return try color(of: cgImage, x: point.x / 390, y: point.y / 600)
        }
    }

    private func color(of image: CGImage, x: Double, y: Double) throws -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // 移动图片，让要读取的位置落在唯一的像素上。CGContext 的 y 轴向上。
        let size = CGSize(width: image.width, height: image.height)
        context.draw(image, in: CGRect(
            x: -(x * size.width).rounded(.down), y: -((1 - y) * size.height).rounded(.down),
            width: size.width, height: size.height
        ))
        return pixel.prefix(3).map(Int.init)
    }

    private func makeArc(_ from: String, _ to: String) throws -> GlobeArc {
        func direction(_ code: String) throws -> SIMD3<Double> {
            let airport = try XCTUnwrap(AirportDirectory.airport(code))
            return GlobePosition.direction(latitude: airport.latitude, longitude: airport.longitude)
        }
        return try XCTUnwrap(GlobeArc(from: direction(from), to: direction(to)))
    }

    private func date(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

    private func flight(_ uuid: String, _ from: String, _ to: String, _ departure: String, hours: Double) throws -> TransportLeg {
        let start = AirportDirectory.airport(from)
        let end = AirportDirectory.airport(to)
        let departureAt = try date(departure)
        let arrivalAt = departureAt.addingTimeInterval(hours * 3600)
        return TransportLeg(
            uuid: uuid, tripUuid: "trip", mode: .flight, departurePlace: from,
            departureLatitude: start?.latitude, departureLongitude: start?.longitude, departureAt: departureAt,
            departureUtcOffsetMinutes: (start?.timeZone ?? .gmt).offsetMinutes(at: departureAt),
            arrivalPlace: to, arrivalLatitude: end?.latitude, arrivalLongitude: end?.longitude, arrivalAt: arrivalAt,
            arrivalUtcOffsetMinutes: (end?.timeZone ?? .gmt).offsetMinutes(at: arrivalAt)
        )
    }

    /// 中国标准时间的火车行程；坐标为 nil 时表示没有填写。
    private func train(
        _ uuid: String, _ from: String, _ fromCoordinate: (Double, Double)?, _ to: String,
        _ toCoordinate: (Double, Double)?, _ departure: String, hours: Double
    ) throws -> TransportLeg {
        let departureAt = try date(departure)
        let arrivalAt = departureAt.addingTimeInterval(hours * 3600)
        let offset = try XCTUnwrap(Int(departure.suffix(6).prefix(3))) * 60
        return TransportLeg(
            uuid: uuid, tripUuid: "trip", mode: .train, departurePlace: from,
            departureLatitude: fromCoordinate?.0, departureLongitude: fromCoordinate?.1, departureAt: departureAt,
            departureUtcOffsetMinutes: offset,
            arrivalPlace: to, arrivalLatitude: toCoordinate?.0, arrivalLongitude: toCoordinate?.1, arrivalAt: arrivalAt,
            arrivalUtcOffsetMinutes: offset
        )
    }

    private func makeTrip(_ uuid: String, _ start: String, _ end: String) -> Trip {
        Trip(
            uuid: uuid, title: uuid, destination: nil, startDate: CalendarDay.day(from: start)!,
            endDate: CalendarDay.day(from: end)!, status: TripStatus.inProgress.rawValue
        )
    }
}
