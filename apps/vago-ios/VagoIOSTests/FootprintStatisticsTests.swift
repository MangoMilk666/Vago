import CoreLocation
import RealityKit
import UIKit
import simd
import XCTest
@testable import VagoIOS

/// 测试：“统计”页面的方格、每日汇总、等级、热力图、地球位置和缓存。
@MainActor
final class FootprintStatisticsTests: XCTestCase {
    private let user = "user-a"
    private let trip = "trip-a"
    // 测试使用的起点，east 表示向东多少米。
    private let origin = CLLocationCoordinate2D(latitude: 1.3, longitude: 103.8)
    private var directory: URL!
    private var defaults: UserDefaults!
    private var defaultsName = ""

    override func setUp() async throws {
        defaultsName = "statistics-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)
        directory = URL.cachesDirectory.appending(path: defaultsName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: defaultsName)
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    // MARK: - 方格

    /// 测试：不同纬度的 100 米方格面积都接近 0.01 平方公里。
    func testGridAreaIsSimilarAtAllLatitudes() {
        let grid = FootprintGrid.block
        for latitude in [0.0, 31, 60, 80] {
            let rowHeight = 100 / FootprintGrid.earthRadius * 180 / .pi
            // 统计同一行 1 度经度内的方格数，反推宽度。
            let cells = Set((0..<200_000).map { grid.cell(latitude: latitude, longitude: 10 + Double($0) / 200_000) })
            let width = FootprintGrid.meters(
                from: CLLocationCoordinate2D(latitude: latitude, longitude: 10),
                to: CLLocationCoordinate2D(latitude: latitude, longitude: 11)
            ) / Double(cells.count)
            XCTAssertEqual(width, 100, accuracy: 1, "纬度 \(latitude)")
            XCTAssertNotEqual(
                grid.cell(latitude: latitude, longitude: 10), grid.cell(latitude: latitude + rowHeight, longitude: 10)
            )
        }
    }

    /// 测试：180 度和 -180 度属于同一方格，两极可以正常计算。
    func testGridAtDateLineAndPoles() {
        for grid in [FootprintGrid.block, .place, .area] {
            XCTAssertEqual(grid.cell(latitude: 10, longitude: 180), grid.cell(latitude: 10, longitude: -180))
            XCTAssertNotEqual(grid.cell(latitude: 10, longitude: 179.9), grid.cell(latitude: 10, longitude: -179.9))
            XCTAssertNotEqual(grid.cell(latitude: 90, longitude: 0), grid.cell(latitude: -90, longitude: 0))
        }
    }

    // MARK: - 每日汇总

    /// 测试：重复经过相同路线时距离增加，面积不增加。
    func testRepeatedRouteAddsDistanceButNotArea() {
        let start = time("2026-12-01", hour: 9)
        let once = walk(from: start, meters: 1_000)
        let twice = once + walk(from: start.addingTimeInterval(5 * 3600), meters: 1_000)
        let first = summary(once)
        let second = summary(twice)
        XCTAssertEqual(first.footprintMeters, 1_000, accuracy: 20)
        XCTAssertEqual(second.footprintMeters, 2_000, accuracy: 40)
        XCTAssertEqual(first.blocks, second.blocks)
        XCTAssertTrue((10...12).contains(first.blocks.count), "方格数 \(first.blocks.count)")
        XCTAssertEqual(second.dotCount, twice.count)
    }

    /// 测试：精度差、速度过快、飞点和无效坐标计入点数，不增加面积和地球位置。
    func testUnreliablePointsOnlyCountAsDots() {
        let start = time("2026-12-01", hour: 9)
        let reliable = walk(from: start, meters: 1_000)
        let expected = summary(reliable)
        // 路线中间突然跳到 3 公里外又回来。
        let spike = point(at: reliable[25].recordedAt.addingTimeInterval(5), east: 500, north: 3_000)
        let later = start.addingTimeInterval(6 * 3600)
        let unreliable = [
            spike,
            point(at: later, east: 20_000, accuracy: 400),
            point(at: later.addingTimeInterval(3600), east: 40_000, speed: 80),
            point(at: later.addingTimeInterval(7200), latitude: 200),
        ]
        let actual = summary(reliable + unreliable)
        XCTAssertEqual(actual.dotCount, reliable.count + 4)
        XCTAssertEqual(actual.blocks, expected.blocks)
        XCTAssertEqual(actual.places.map(\.cell), expected.places.map(\.cell))
        XCTAssertEqual(actual.footprintMeters, expected.footprintMeters, accuracy: 20)
    }

    /// 测试：精度在 50 到 100 米之间的移动点显示在地球上，但不增加面积。
    func testModerateAccuracyDoesNotAddArea() {
        let actual = summary(walk(from: time("2026-12-01", hour: 9), meters: 1_000, accuracy: 80))
        XCTAssertTrue(actual.blocks.isEmpty)
        XCTAssertFalse(actual.places.isEmpty)
    }

    /// 测试：停留期间的定位漂移只计入一个方格。
    func testStayDriftCountsOneBlock() {
        let start = time("2026-12-01", hour: 9)
        let offsets: [(Double, Double)] = [(0, 0), (20, 10), (-15, 20), (10, -20), (-20, -10)]
        let points = (0..<40).map { index in
            point(
                at: start.addingTimeInterval(Double(index) * 60),
                east: offsets[index % 5].0, north: offsets[index % 5].1
            )
        }
        let actual = summary(points)
        XCTAssertEqual(actual.blocks.count, 1)
        XCTAssertEqual(actual.stayedAreas.count, 1)
        XCTAssertEqual(actual.footprintMeters, 0, accuracy: 1)
    }

    /// 测试：只是路过的区域不算停留；停留、打卡、到访和长时间没有新定位点都算。
    func testStayedAreas() {
        let start = time("2026-12-01", hour: 9)
        let passing = walk(from: start, meters: 1_000)
        XCTAssertTrue(summary(passing).stayedAreas.isEmpty)
        let checkin = point(.manualCheckin, at: start.addingTimeInterval(700), east: 1_000)
        XCTAssertEqual(summary(passing + [checkin]).stayedAreas.count, 1)
        let visit = point(.visit, at: start.addingTimeInterval(700), east: 1_000)
        XCTAssertEqual(summary(passing + [visit]).stayedAreas.count, 1)
        // 停留 3 小时没有移动，App 不会记录新的点，轨迹断成两段。
        let resumed = walk(from: passing.last!.recordedAt.addingTimeInterval(3 * 3600), meters: 200, startEast: 1_000)
        XCTAssertEqual(summary(passing + resumed).stayedAreas.count, 1)
    }

    /// 测试：飞行和火车期间的点只计入点数，乘坐前后的足迹不互相连接。
    func testRidingPointsAreNotFootprints() throws {
        let start = time("2026-12-01", hour: 9)
        let before = walk(from: start, meters: 400)
        let departure = before.last!.recordedAt.addingTimeInterval(30)
        // 很短的火车，两端只相距 2 公里，前后的足迹原本会连成一条推断线。
        let leg = leg(.train, from: departure, minutes: 4, fromEast: 400, toEast: 2_400)
        let riding = [
            point(at: departure.addingTimeInterval(60), east: 900),
            point(at: departure.addingTimeInterval(120), east: 1_400),
            point(.manualCheckin, at: departure.addingTimeInterval(180), east: 1_900),
        ]
        let after = walk(from: leg.arrivalAt.addingTimeInterval(30), meters: 400, startEast: 2_400)
        let actual = FootprintDaySummary(day: day("2026-12-01"), points: before + riding + after, legs: [leg])
        XCTAssertEqual(actual.dotCount, before.count + 3 + after.count)
        XCTAssertEqual(actual.footprintMeters, 800, accuracy: 20)
        XCTAssertTrue(actual.stayedAreas.isEmpty)
        XCTAssertEqual(Set(actual.blocks), Set(summary(before).blocks + summary(after).blocks))
    }

    // MARK: - 飞行和火车的距离

    /// 测试：飞行距离与“飞行”页面相同，日期按出发地计算，未出发的不计入。
    func testFlightDistanceMatchesFlightsPage() throws {
        let now = time("2026-12-10", hour: 12)
        // 出发地是东八区的 2026 年 1 月 1 日，格林尼治时间还是 2025 年。
        let departure = try XCTUnwrap(ISO8601DateFormatter().date(from: "2025-12-31T17:00:00Z"))
        let flight = leg(.flight, from: departure, minutes: 300, fromEast: 0, toEast: 3_000_000)
        let upcoming = leg(.flight, from: now.addingTimeInterval(3600), minutes: 300, fromEast: 0, toEast: 3_000_000)
        let missing = TransportLeg(
            uuid: "missing", tripUuid: trip, mode: .flight, departurePlace: "AAA", departureAt: departure,
            departureUtcOffsetMinutes: 480, arrivalPlace: "BBB", arrivalAt: departure.addingTimeInterval(3600),
            arrivalUtcOffsetMinutes: 480
        )
        let legs = [flight, upcoming, missing]
        let report = FootprintStatisticsReport(
            days: [], transports: legs.map { TransportDistance(leg: $0, points: []) }, now: now
        )
        XCTAssertEqual(report.years, [.year(day("2026-01-01"))])
        XCTAssertEqual(report.months, [.month(day("2026-01-01"))])
        let statistics = FootprintStatistics(report: report, range: .year(day("2026-01-01")))
        let expected = TransportSummary(legs: legs, mode: .flight, year: 2026, now: now).statistics
        XCTAssertEqual(statistics.distance.flight, try XCTUnwrap(expected.distanceKilometers), accuracy: 1e-9)
        XCTAssertGreaterThan(statistics.distance.flight, 2_900)
        XCTAssertEqual(statistics.missingDistanceCount, expected.missingDistanceCount)
        XCTAssertEqual(statistics.dayCount, 0)
        XCTAssertEqual(statistics.heatmaps[0].days[0].level, 0)
        XCTAssertEqual(statistics.heatmaps[0].days[0].distance.flight, statistics.distance.flight, accuracy: 1e-9)
    }

    /// 测试：火车有 GPS 点时按走过的路线计算，没有时按两端的直线距离计算。
    func testTrainDistance() {
        let departure = time("2026-12-01", hour: 9)
        let train = leg(.train, from: departure, minutes: 60, fromEast: 0, toEast: 40_000)
        XCTAssertEqual(TransportDistance(leg: train, points: []).kilometers!, 40, accuracy: 0.2)
        // 先向北 30 公里，再向东 40 公里，最后向南 30 公里。
        let route: [(Double, Double)] = (0...10).map { (0, Double($0) * 3_000) }
            + (1...10).map { (Double($0) * 4_000, 30_000) } + (1...10).map { (40_000, 30_000 - Double($0) * 3_000) }
        let points = route.enumerated().map { index, offset in
            point(at: departure.addingTimeInterval(Double(index + 1) * 60), east: offset.0, north: offset.1)
        }
        XCTAssertEqual(TransportDistance(leg: train, points: points).kilometers!, 100, accuracy: 0.5)
        XCTAssertEqual(TransportDistance(leg: train, points: [points[0]]).kilometers!, 40, accuracy: 0.2)
    }

    // MARK: - 范围

    /// 测试：闰年、月份长度和标题。
    func testRangeDays() {
        XCTAssertEqual(StatisticsRange.year(day("2028-01-01")).days.count, 366)
        XCTAssertEqual(StatisticsRange.month(day("2028-02-01")).days.last, day("2028-02-29"))
        XCTAssertEqual(StatisticsRange.month(day("2026-12-01")).days.last, day("2026-12-31"))
        XCTAssertTrue(StatisticsRange.month(day("2026-12-01")).contains(day("2026-12-31")))
        XCTAssertFalse(StatisticsRange.month(day("2026-12-01")).contains(day("2027-01-01")))
        XCTAssertEqual(StatisticsRange.month(day("2026-12-01")).title, "2026年12月")
        XCTAssertEqual(StatisticsRange.year(day("2026-01-01")).title, "2026年")
    }

    /// 测试：整年先合并方格再计算面积，不是把各月面积相加。
    func testYearMergesBlocks() {
        let january = summary(walk(from: time("2026-01-05", hour: 9), meters: 1_000), on: "2026-01-05")
        let december = summary(walk(from: time("2026-12-05", hour: 9), meters: 1_500), on: "2026-12-05")
        let report = FootprintStatisticsReport(days: [december, january], transports: [], now: Date())
        let year = FootprintStatistics(report: report, range: .year(day("2026-01-01")))
        let months = report.months.map { FootprintStatistics(report: report, range: $0) }
        XCTAssertEqual(months.count, 2)
        XCTAssertEqual(year.squareKilometers, months[1].squareKilometers, accuracy: 1e-9)
        XCTAssertEqual(year.distance.footprint, months.map(\.distance.footprint).reduce(0, +), accuracy: 1e-9)
        XCTAssertEqual(year.dotCount, months.map(\.dotCount).reduce(0, +))
        XCTAssertEqual(year.dayCount, 2)
    }

    /// 测试：“全部”合并所有年份，重复去过的方格只算一次，热力图每个有记录的年份一张。
    func testAllMergesYears() throws {
        let first = summary(walk(from: time("2023-05-01", hour: 9), meters: 1_000), on: "2023-05-01")
        let last = summary(walk(from: time("2026-12-05", hour: 9), meters: 1_500), on: "2026-12-05")
        // 2025 年只有一段飞行，2024 年没有任何记录。
        let flight = leg(.flight, from: time("2025-06-01", hour: 12), minutes: 300, fromEast: 0, toEast: 3_000_000)
        let report = FootprintStatisticsReport(
            days: [last, first], transports: [TransportDistance(leg: flight, points: [])],
            now: time("2026-12-10", hour: 12)
        )
        let all = FootprintStatistics(report: report, range: .all)
        let years = report.years.map { FootprintStatistics(report: report, range: $0) }
        XCTAssertEqual(all.dayCount, 2)
        XCTAssertEqual(all.dotCount, first.dotCount + last.dotCount)
        XCTAssertEqual(all.squareKilometers, years[2].squareKilometers, accuracy: 1e-9)
        XCTAssertEqual(all.distance.total, years.map(\.distance.total).reduce(0, +), accuracy: 1e-6)
        XCTAssertGreaterThan(all.distance.flight, 2_900)
        XCTAssertEqual(
            all.heatmaps.map(\.range), [.year(day("2023-01-01")), .year(day("2025-01-01")), .year(day("2026-01-01"))]
        )
        XCTAssertEqual(all.heatmaps.map(\.days), years.map { $0.heatmaps[0].days })
    }

    // MARK: - 等级

    /// 测试：刚好达到所需经验时升级，称号在对应等级改变。
    func testLevelBoundaries() {
        XCTAssertEqual(TravelerLevel(days: []).level, 1)
        XCTAssertEqual(TravelerLevel.requiredExperience(for: 10), 4_500)
        // 只有到访、没有位置的日期，每天 10 经验。
        func level(days count: Int) -> TravelerLevel {
            let first = day("2020-01-01")
            return TravelerLevel(days: (0..<count).map {
                FootprintDaySummary(visitedDay: first.addingTimeInterval(Double($0) * 86_400))
            })
        }
        XCTAssertEqual(level(days: 9).level, 1)
        XCTAssertEqual(level(days: 9).remainingExperience, 10)
        XCTAssertEqual(level(days: 10).level, 2)
        XCTAssertEqual(level(days: 10).progress, 0)
        XCTAssertEqual(level(days: 449).title, "初行者")
        XCTAssertEqual(level(days: 450).level, 10)
        XCTAssertEqual(level(days: 450).title, "漫游者")
    }

    /// 测试：每天最多计入 100 个新方格，超过的部分以后再去也不补算。
    func testDailyBlockLimit() {
        let long = summary(walk(from: time("2026-12-01", hour: 0), meters: 15_000), on: "2026-12-01")
        XCTAssertGreaterThan(long.blocks.count, 140)
        let again = summary(walk(from: time("2026-12-02", hour: 0), meters: 15_000), on: "2026-12-02")
        let level = TravelerLevel(days: [long, again])
        XCTAssertEqual(level.blockExperience, 100)
        XCTAssertEqual(level.areaExperience, 0)
        XCTAssertEqual(level.dayExperience, 20)
    }

    // MARK: - 热力图

    /// 测试：按点数分成四档，点数相同时颜色相同；大多数日期点数相同时，不会都变成最深的颜色。
    func testHeatmapLevels() {
        func levels(_ counts: [Int]) -> [Int] {
            let thresholds = FootprintHeatmap.thresholds(counts)
            return counts.map { FootprintHeatmap.level($0, thresholds: thresholds) }
        }
        XCTAssertEqual(levels([40, 10, 30, 20]), [4, 1, 3, 2])
        XCTAssertEqual(levels([5, 5, 5, 5, 100]), [1, 1, 1, 1, 4])
        XCTAssertEqual(levels([7]), [1])
        XCTAssertEqual(FootprintHeatmap.level(0, thresholds: [1, 2, 3]), 1)
    }

    /// 测试：同一天在整月和整年中颜色一致，每周的起始日改变时位置随之改变。
    func testHeatmapDays() {
        let days = [("2026-03-01", 200), ("2026-03-02", 400), ("2026-12-05", 1_000)].map { name, meters in
            summary(walk(from: time(name, hour: 9), meters: Double(meters)), on: name)
        }
        let report = FootprintStatisticsReport(days: days, transports: [], now: Date())
        let year = FootprintHeatmap(report: report, range: .year(day("2026-01-01")))
        let month = FootprintHeatmap(report: report, range: .month(day("2026-03-01")))
        XCTAssertEqual(year.days.count, 365)
        XCTAssertEqual(year.days.filter { month.range.contains($0.day) }, month.days)
        XCTAssertEqual(year.days.count { $0.level > 0 }, 3)
        // 2026 年 3 月 1 日是周日。
        XCTAssertEqual(FootprintHeatmap.weekdayIndex(of: day("2026-03-01"), firstWeekday: 1), 0)
        XCTAssertEqual(FootprintHeatmap.weekdayIndex(of: day("2026-03-01"), firstWeekday: 2), 6)
    }

    // MARK: - 地球

    /// 测试：只去过两处时，最近一级只有这两处的圆点，圆点与真实足迹的距离在规定范围内。
    func testGlobePlacesStayNearFootprints() throws {
        let cities = [(1.29, 103.85), (1.36, 103.99), (31.2, 121.5)]
        let places = GlobePlaces(cities.map { latitude, longitude in
            FootprintDaySummary.Place(
                cell: FootprintGrid.place.cell(latitude: latitude, longitude: longitude),
                latitude: latitude, longitude: longitude, count: 1
            )
        })
        XCTAssertEqual(places.count, 3)
        XCTAssertEqual(places.levels[0].count, 3)
        XCTAssertEqual(places.levels[5].count, 2)
        for (level, directions) in places.levels.enumerated() {
            // 合并方格对角线的长度。
            let limit = 2_850 * pow(2, Double(level)) * 2.0.squareRoot() * 1.01
            for (latitude, longitude) in cities {
                let city = GlobePosition.direction(latitude: latitude, longitude: longitude)
                let nearest = try XCTUnwrap(directions.map { GlobePosition.angle($0, city) }.min())
                XCTAssertLessThan(nearest * FootprintGrid.earthRadius, limit)
            }
        }
        XCTAssertEqual(GlobePlaces.level(cameraAltitude: GlobeCamera.altitudeRange.lowerBound), 0)
        XCTAssertEqual(GlobePlaces.level(cameraAltitude: GlobeCamera.altitudeRange.upperBound), 5)
    }

    /// 测试：圆片大小正确、正面朝外，没有低于陆地表面的顶点，两极也可以生成。
    func testDiscsFaceOutward() {
        let directions = [(0.0, 0.0), (90, 0), (-90, 0), (45, 170)].map {
            GlobePosition.direction(latitude: $0.0, longitude: $0.1)
        }
        // 最大高度时 2 pt 对应的半径。
        let radius = 2 * GlobeCamera.altitudeRange.upperBound / 536
        let mesh = GlobeDiscMesh(directions: directions, radius: radius)
        XCTAssertEqual(mesh.positions.count, 32)
        for (index, position) in mesh.positions.enumerated() {
            let center = SIMD3<Float>(directions[index / 8] * GlobeArc.groundRadius)
            XCTAssertEqual(Double(simd_distance(position, center)), radius, accuracy: 1e-5)
            XCTAssertGreaterThan(simd_length(position), 1.001)
        }
        for start in stride(from: 0, to: mesh.triangles.count, by: 3) {
            let corners = mesh.triangles[start..<(start + 3)].map { mesh.positions[Int($0)] }
            let normal = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            XCTAssertGreaterThan(simd_dot(normal, corners[0]), 0)
        }
    }

    /// 测试：地球画面能显示大量位置，缩放后换成对应级别，旁白读出位置数量。
    func testGlobeSceneShowsPlaces() {
        let places = GlobePlaces((0..<5_000).map { index in
            let latitude = Double(index % 100) - 50
            let longitude = Double(index / 100) * 3 - 75
            return FootprintDaySummary.Place(cell: Int64(index), latitude: latitude, longitude: longitude, count: 1)
        })
        let view = GlobeSceneView()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        view.visibleSize = CGSize(width: 390, height: 300)
        view.layoutIfNeeded()
        let clock = ContinuousClock()
        print("耗时 第一次显示 5000 个位置：\(clock.measure { view.content.places = places })")
        XCTAssertEqual(view.accessibilityLabel, "地球，到过 5000 个位置")
        print("耗时 缩放后更换圆点：\(clock.measure { view.perform(GlobeCommand(id: 1, action: .zoom(8), isAnimated: false)) })")
        XCTAssertLessThan(view.camera.altitude, 1)
    }

    // MARK: - 读取和缓存

    /// 测试：跨月的到访计入经过的每一天，两个账号互不影响。
    func testStoreReadsAllDays() async throws {
        let footprints = LocalFootprintStore(inMemory: true)
        footprints.saveLocal([
            footprint(.visit, at: time("2026-11-30", hour: 22), endedAt: time("2026-12-01", hour: 8)),
            footprint(.manualCheckin, at: time("2025-03-02", hour: 10)),
        ], userUuid: user)
        footprints.saveLocal([footprint(.manualCheckin, at: time("2026-12-09", hour: 10))], userUuid: "user-b")
        let store = makeStore(footprints, now: { self.time("2026-12-10", hour: 12) })
        store.show(userUuid: user, legs: [])
        await store.waitUntilUpdated()

        XCTAssertNil(store.errorMessage)
        let report = try XCTUnwrap(store.report)
        XCTAssertEqual(report.days.map(\.day), [day("2025-03-02"), day("2026-11-30"), day("2026-12-01")])
        XCTAssertEqual(store.range, .month(day("2026-12-01")))
        XCTAssertEqual(store.statistics?.dayCount, 1)
        XCTAssertEqual(store.statistics?.dotCount, 0)

        // 箭头跳过没有足迹的月份；切到年再切回来时回到原来的月份。
        store.select(try XCTUnwrap(store.previousRange))
        store.select(try XCTUnwrap(store.previousRange))
        XCTAssertEqual(store.range, .month(day("2025-03-01")))
        XCTAssertNil(store.previousRange)
        store.showYear()
        XCTAssertEqual(store.range, .year(day("2025-01-01")))
        store.showMonth()
        XCTAssertEqual(store.range, .month(day("2025-03-01")))
        store.showYear()
        store.select(try XCTUnwrap(store.nextRange))
        store.showMonth()
        XCTAssertEqual(store.range, .month(day("2026-12-01")))

        store.show(userUuid: "user-b", legs: [])
        XCTAssertNil(store.report)
        await store.waitUntilUpdated()
        XCTAssertEqual(store.report?.days.map(\.day), [day("2026-12-09")])
    }

    /// 测试：“全部”没有左右箭头，刷新后仍是“全部”，切回年或月时回到上次查看的位置；足迹全部删除后不再有范围。
    func testStoreShowsAll() async throws {
        let footprints = LocalFootprintStore(inMemory: true)
        var items = [
            footprint(.manualCheckin, at: time("2025-03-02", hour: 10)),
            footprint(.manualCheckin, at: time("2026-12-01", hour: 10)),
        ]
        for index in items.indices { items[index].importBatchUuid = "batch" }
        footprints.saveLocal(items, userUuid: user)
        let store = makeStore(footprints, now: { self.time("2026-12-10", hour: 12) })
        store.show(userUuid: user, legs: [])
        await store.waitUntilUpdated()

        store.showAll()
        await store.waitUntilUpdated()
        XCTAssertEqual(store.statistics?.range, .all)
        XCTAssertEqual(store.statistics?.dayCount, 2)
        XCTAssertNil(store.previousRange)
        XCTAssertNil(store.nextRange)
        store.refresh()
        await store.waitUntilUpdated()
        XCTAssertEqual(store.range, .all)

        store.showYear()
        XCTAssertEqual(store.range, .year(day("2026-01-01")))
        store.select(try XCTUnwrap(store.previousRange))
        store.showAll()
        store.showYear()
        XCTAssertEqual(store.range, .year(day("2025-01-01")))
        store.showAll()
        store.showMonth()
        XCTAssertEqual(store.range, .month(day("2025-03-01")))

        store.showAll()
        try await footprints.deleteImportBatch("batch", userUuid: user)
        await store.waitUntilUpdated()
        XCTAssertNil(store.range)
        XCTAssertNil(store.statistics)
        store.showAll()
        XCTAssertNil(store.range)
    }

    /// 测试：30 分钟内不重新计算，到期后只更新有变化的日期，结果与全部重算相同。
    func testCacheLastsThirtyMinutes() async throws {
        let footprints = LocalFootprintStore(inMemory: true)
        footprints.saveLocal(walkFootprints("2026-12-01") + walkFootprints("2026-12-02"), userUuid: user)
        var now = time("2026-12-03", hour: 12)
        let store = makeStore(footprints, now: { now })
        store.show(userUuid: user, legs: [])
        await store.waitUntilUpdated()
        let firstUpdate = store.updatedAt
        XCTAssertEqual(store.report?.days.count, 2)
        store.hide()

        // 页面关闭期间记录了新的足迹。
        footprints.saveLocal([
            footprint(.manualCheckin, at: time("2026-12-02", hour: 20), east: 5_000),
            footprint(.manualCheckin, at: time("2026-12-03", hour: 11), east: 9_000),
        ], userUuid: user)
        now = now.addingTimeInterval(29 * 60)
        store.show(userUuid: user, legs: [])
        await store.waitUntilUpdated()
        XCTAssertEqual(store.updatedAt, firstUpdate)
        XCTAssertEqual(store.report?.days.count, 2)
        store.hide()

        // 重新打开 App 后使用保存的汇总，变化记录也没有丢失。
        now = now.addingTimeInterval(2 * 60)
        let reopened = makeStore(footprints, now: { now })
        reopened.show(userUuid: user, legs: [])
        await reopened.waitUntilUpdated()
        XCTAssertEqual(reopened.updatedAt, now)
        XCTAssertEqual(reopened.report?.days.count, 3)
        let all = try await footprints.statistics(userUuid: user, legs: [], timeZone: .current, days: nil)
        XCTAssertEqual(reopened.report?.days, all.days)
    }

    /// 测试：刷新、撤销导入、添加火车后立即更新，修改打卡文字不重新计算。
    func testUrgentChangesUpdateImmediately() async throws {
        let footprints = LocalFootprintStore(inMemory: true)
        footprints.saveLocal([footprint(.manualCheckin, at: time("2026-12-01", hour: 9))], userUuid: user)
        var imported = footprint(.manualCheckin, at: time("2026-12-02", hour: 9), east: 30_000)
        imported.importBatchUuid = "batch"
        footprints.saveLocal([imported], userUuid: user)
        var now = time("2026-12-03", hour: 12)
        let store = makeStore(footprints, now: { now })
        store.show(userUuid: user, legs: [])
        await store.waitUntilUpdated()
        let oldExperience = try XCTUnwrap(store.report?.level.experience)

        now = now.addingTimeInterval(60)
        footprints.updateCheckin(key: imported.clientEventUuid, userUuid: user, locationName: "公园", note: nil)
        await store.waitUntilUpdated()
        XCTAssertEqual(store.updatedAt, now.addingTimeInterval(-60))

        try await footprints.deleteImportBatch("batch", userUuid: user)
        await store.waitUntilUpdated()
        XCTAssertEqual(store.updatedAt, now)
        XCTAssertEqual(store.report?.days.count, 1)
        XCTAssertLessThan(try XCTUnwrap(store.report?.level.experience), oldExperience)

        let train = leg(.train, from: time("2026-12-02", hour: 10), minutes: 30, fromEast: 0, toEast: 20_000)
        store.show(userUuid: user, legs: [train])
        await store.waitUntilUpdated()
        XCTAssertEqual(try XCTUnwrap(store.statistics?.distance.train), 20, accuracy: 0.1)

        footprints.saveLocal([footprint(.manualCheckin, at: time("2026-12-03", hour: 9))], userUuid: user)
        await store.waitUntilUpdated()
        XCTAssertEqual(store.report?.days.count, 1)
        store.refresh()
        await store.waitUntilUpdated()
        XCTAssertEqual(store.report?.days.count, 2)
    }

    /// 测试：删除打卡后不等 30 分钟，立即重算当天，结果与全部重算一致。
    func testDeletedCheckinUpdatesImmediately() async throws {
        let footprints = LocalFootprintStore(inMemory: true)
        let deleted = footprint(.manualCheckin, at: time("2026-12-02", hour: 9), east: 30_000)
        footprints.saveLocal(
            [footprint(.manualCheckin, at: time("2026-12-01", hour: 9)), deleted], userUuid: user
        )
        var now = time("2026-12-03", hour: 12)
        let store = makeStore(footprints, now: { now })
        store.show(userUuid: user, legs: [])
        await store.waitUntilUpdated()
        XCTAssertEqual(store.report?.days.count, 2)

        now = now.addingTimeInterval(60)
        try footprints.deleteCheckin(key: deleted.clientEventUuid, userUuid: user)
        await store.waitUntilUpdated()
        XCTAssertEqual(store.updatedAt, now)
        let all = try await footprints.statistics(userUuid: user, legs: [], timeZone: .current, days: nil)
        XCTAssertEqual(store.report?.days, all.days)
        XCTAssertEqual(store.report?.days.count, 1)
    }

    /// 测试：云端合并下来的新足迹立即计入，只补上服务端编号时不重新计算。
    func testRemoteMerge() async throws {
        let footprints = LocalFootprintStore(inMemory: true)
        let local = footprint(.automaticGPS, at: time("2026-12-01", hour: 9))
        footprints.saveLocal([local], userUuid: user)
        var now = time("2026-12-03", hour: 12)
        let store = makeStore(footprints, now: { now })
        store.show(userUuid: user, legs: [])
        await store.waitUntilUpdated()
        let firstUpdate = now

        now = now.addingTimeInterval(60)
        footprints.mergeRemote([remote(local, uuid: "server-1")], userUuid: user, tripUuid: trip)
        await store.waitUntilUpdated()
        XCTAssertEqual(store.updatedAt, firstUpdate)

        let new = footprint(.automaticGPS, at: time("2026-12-02", hour: 9), east: 500)
        footprints.mergeRemote([remote(new, uuid: "server-2")], userUuid: user, tripUuid: trip)
        await store.waitUntilUpdated()
        XCTAssertEqual(store.updatedAt, now)
        XCTAssertEqual(store.report?.days.count, 2)
    }

    /// 测试：缓存文件损坏时由足迹重新计算。
    func testDamagedCacheIsRebuilt() async throws {
        let footprints = LocalFootprintStore(inMemory: true)
        footprints.saveLocal([footprint(.manualCheckin, at: time("2026-12-01", hour: 9))], userUuid: user)
        let store = makeStore(footprints, now: Date.init)
        store.show(userUuid: user, legs: [])
        await store.waitUntilUpdated()
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        try Data("damaged".utf8).write(to: files[0])

        let reopened = makeStore(footprints, now: Date.init)
        reopened.show(userUuid: user, legs: [])
        await reopened.waitUntilUpdated()
        XCTAssertNil(reopened.errorMessage)
        XCTAssertEqual(reopened.report?.days.count, 1)
    }

    /// 测试：十万个点分布在两年中时，读取、计算和切换范围的耗时。
    func testLargeHistoryTiming() async throws {
        let footprints = LocalFootprintStore(inMemory: true)
        let first = time("2025-01-01", hour: 8)
        var additions: [TravelFootprint] = []
        for dayIndex in 0..<700 {
            // 每天从不同位置出发，步行约 2.9 公里。
            let start = first.addingTimeInterval(Double(dayIndex) * 86_400)
            additions += (0..<143).map { index in
                footprint(
                    .automaticGPS, at: start.addingTimeInterval(Double(index) * 15),
                    east: Double(dayIndex % 100) * 700 + Double(index) * 20, north: Double(dayIndex / 100) * 900
                )
            }
        }
        var changes = FootprintImportChanges()
        changes.additions = additions
        try await footprints.applyImport(changes, userUuid: user)

        let clock = ContinuousClock()
        let store = makeStore(footprints, now: Date.init)
        print("耗时 第一次计算 \(additions.count) 个点：", await clock.measure {
            store.show(userUuid: user, legs: [])
            await store.waitUntilUpdated()
        })
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(store.report?.days.reduce(0) { $0 + $1.dotCount }, additions.count)
        print("耗时 切换到整年：", await clock.measure {
            store.showYear()
            await store.waitUntilUpdated()
        })
        print("耗时 切换到全部：", await clock.measure {
            store.showAll()
            await store.waitUntilUpdated()
        })
        let reopened = makeStore(footprints, now: Date.init)
        print("耗时 使用缓存打开：", await clock.measure {
            reopened.show(userUuid: user, legs: [])
            await reopened.waitUntilUpdated()
        })
        XCTAssertEqual(reopened.updatedAt, store.updatedAt)
        let file = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])[0]
        print("耗时 缓存文件大小：\(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize!) 字节")
    }

    // MARK: - 辅助

    private func makeStore(
        _ footprints: LocalFootprintStore, now: @escaping () -> Date
    ) -> FootprintStatisticsStore {
        FootprintStatisticsStore(store: footprints, directory: directory, defaults: defaults, now: now)
    }

    private func day(_ text: String) -> Date { CalendarDay.day(from: text)! }

    /// 手机当前时区某一天的整点。
    private func time(_ text: String, hour: Int) -> Date {
        CalendarDay.interval(of: day(text), in: .current).lowerBound.addingTimeInterval(Double(hour) * 3600)
    }

    private func summary(_ points: [FootprintDisplayPoint], on name: String = "2026-12-01") -> FootprintDaySummary {
        FootprintDaySummary(day: day(name), points: points, legs: [])
    }

    /// 以每秒 1.3 米向东步行，每 20 米一个点。
    private func walk(
        from start: Date, meters: Double, startEast: Double = 0, accuracy: Double = 8
    ) -> [FootprintDisplayPoint] {
        stride(from: 0, through: meters, by: 20).map {
            point(at: start.addingTimeInterval($0 / 1.3), east: startEast + $0, accuracy: accuracy)
        }
    }

    private func walkFootprints(_ name: String) -> [TravelFootprint] {
        (0..<50).map {
            footprint(.automaticGPS, at: time(name, hour: 9).addingTimeInterval(Double($0) * 15), east: Double($0) * 20)
        }
    }

    private func longitude(east: Double) -> Double {
        origin.longitude + east / (111_194.93 * cos(origin.latitude * .pi / 180))
    }

    private func point(
        _ kind: FootprintDisplayPoint.FootprintKind = .automaticGPS, at time: Date, east: Double = 0,
        north: Double = 0, accuracy: Double = 8, speed: Double? = nil, latitude: Double? = nil
    ) -> FootprintDisplayPoint {
        FootprintDisplayPoint(
            stableKey: UUID().uuidString.lowercased(), tripUuid: trip,
            latitude: latitude ?? origin.latitude + north / 111_194.93, longitude: longitude(east: east),
            accuracyM: kind == .automaticGPS ? accuracy : nil, speedMps: speed, trackingSegmentUuid: nil,
            recordedAt: time, kind: kind, locationName: nil, note: nil
        )
    }

    private func footprint(
        _ kind: TravelFootprintType, at time: Date, east: Double = 0, north: Double = 0, endedAt: Date? = nil
    ) -> TravelFootprint {
        var footprint = TravelFootprint.local(
            tripUuid: trip, kind: kind, latitude: origin.latitude + north / 111_194.93,
            longitude: longitude(east: east), accuracyM: kind == .automaticGPS ? 8 : nil,
            trackingSegmentUuid: nil, occurredAt: time
        )
        footprint.endedAt = endedAt
        return footprint
    }

    private func remote(_ item: TravelFootprint, uuid: String) -> TravelFootprint {
        TravelFootprint(
            uuid: uuid, clientEventUuid: item.clientEventUuid, tripUuid: item.tripUuid,
            footprintType: item.footprintType, latitude: item.latitude, longitude: item.longitude,
            accuracyM: item.accuracyM, speedMps: item.speedMps, trackingSegmentUuid: item.trackingSegmentUuid,
            locationName: item.locationName, note: item.note, occurredAt: item.occurredAt
        )
    }

    private func leg(
        _ mode: TransportMode, from departure: Date, minutes: Double, fromEast: Double, toEast: Double
    ) -> TransportLeg {
        TransportLeg(
            uuid: UUID().uuidString, tripUuid: trip, mode: mode, departurePlace: "AAA",
            departureLatitude: origin.latitude, departureLongitude: longitude(east: fromEast), departureAt: departure,
            departureUtcOffsetMinutes: 480, arrivalPlace: "BBB", arrivalLatitude: origin.latitude,
            arrivalLongitude: longitude(east: toEast), arrivalAt: departure.addingTimeInterval(minutes * 60),
            arrivalUtcOffsetMinutes: 480
        )
    }
}
