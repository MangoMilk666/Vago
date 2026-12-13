import MapKit
import SwiftUI
import XCTest
@testable import VagoIOS

/// 测试：足迹地图按天查看和“全部”的数据划分、日期选择和绘制内容。
@MainActor
final class FootprintDayViewTests: XCTestCase {
    private let user = "user-a"
    private let trip = "trip-a"
    private let singapore = TimeZone(identifier: "Asia/Singapore")!

    // MARK: - 日期划分

    /// 测试：同一时刻在不同时区属于不同日期。
    func testDayFollowsTimeZone() {
        let time = CalendarDay.interval(of: day("2026-12-01"), in: singapore).lowerBound
        XCTAssertEqual(FootprintOverview.days(from: time, to: time, in: singapore), [day("2026-12-01")])
        XCTAssertEqual(FootprintOverview.days(from: time, to: time, in: .gmt), [day("2026-11-30")])
    }

    /// 测试：夏令时开始的那一天只有 23 小时，仍从 0 点到次日 0 点。
    func testDayIntervalAcrossDaylightSaving() {
        let newYork = TimeZone(identifier: "America/New_York")!
        let interval = CalendarDay.interval(of: day("2026-03-08"), in: newYork)
        XCTAssertEqual(interval.upperBound.timeIntervalSince(interval.lowerBound), 23 * 3600)
    }

    /// 测试：跨夜的时间段包含两天，正好在 0 点结束时不进入后一天。
    func testDaysCoveredByInterval() {
        let start = time("2026-12-01", hour: 22)
        XCTAssertEqual(
            FootprintOverview.days(from: start, to: time("2026-12-02", hour: 8), in: .current),
            [day("2026-12-01"), day("2026-12-02")]
        )
        XCTAssertEqual(
            FootprintOverview.days(from: start, to: time("2026-12-02", hour: 0), in: .current), [day("2026-12-01")]
        )
    }

    /// 测试：默认显示今天；今天没有足迹时显示之前最近的一天，再没有时显示之后最早的一天。
    func testDefaultDay() {
        let days = [day("2026-12-01"), day("2026-12-05")]
        XCTAssertEqual(FootprintRepository.defaultDay(today: day("2026-12-05"), days: days), day("2026-12-05"))
        XCTAssertEqual(FootprintRepository.defaultDay(today: day("2026-12-04"), days: days), day("2026-12-01"))
        XCTAssertEqual(FootprintRepository.defaultDay(today: day("2026-11-01"), days: days), day("2026-12-01"))
        XCTAssertEqual(FootprintRepository.defaultDay(today: day("2026-11-01"), days: []), day("2026-11-01"))
    }

    /// 测试：日期文字包含星期，不是今年时包含年份。
    func testDateTitle() {
        XCTAssertEqual(FootprintDateBar.title(of: day("2026-12-01"), today: day("2026-12-12")), "12月1日 周二")
        XCTAssertEqual(FootprintDateBar.title(of: day("2025-12-01"), today: day("2026-12-12")), "2025年12月1日 周一")
    }

    // MARK: - 读取和切换日期

    /// 测试：跨过零点的连续轨迹分别属于前后两天，前后箭头跳过没有足迹的日期。
    func testTrackBreaksAtMidnightAndArrowsSkipEmptyDays() async throws {
        let store = LocalFootprintStore(inMemory: true)
        let midnight = time("2026-12-02", hour: 0)
        store.saveLocal(
            (-5..<5).map { point(at: midnight.addingTimeInterval(Double($0) * 20 + 5), east: Double($0 + 5) * 20) }
                + [point(at: time("2026-12-08", hour: 9), east: 0)],
            userUuid: user
        )
        let repository = await load(store)

        XCTAssertEqual(repository.days, [day("2026-12-01"), day("2026-12-02"), day("2026-12-08")])
        repository.select(.day(day("2026-12-01")))
        await repository.waitUntilLoaded()
        XCTAssertEqual(try dayMap(repository).segments.map(\.locations.count), [5])
        XCTAssertNil(repository.previousDay)
        repository.select(.day(try XCTUnwrap(repository.nextDay)))
        await repository.waitUntilLoaded()
        XCTAssertEqual(try dayMap(repository).segments.map(\.locations.count), [5])
        XCTAssertEqual(repository.nextDay, day("2026-12-08"))
    }

    /// 测试：跨夜的到访在前后两天都显示，相邻日期的打卡不会混入。
    func testOvernightVisitAppearsOnBothDays() async throws {
        let store = LocalFootprintStore(inMemory: true)
        store.saveLocal([
            footprint(.visit, at: time("2026-12-01", hour: 22), name: "酒店", endedAt: time("2026-12-02", hour: 8)),
            footprint(.manualCheckin, at: time("2026-12-02", hour: 10), name: "博物馆"),
        ], userUuid: user)
        let repository = await load(store)

        for (name, checkinCount) in [("2026-12-01", 0), ("2026-12-02", 1)] {
            repository.select(.day(day(name)))
            await repository.waitUntilLoaded()
            let map = try dayMap(repository)
            XCTAssertEqual(map.visits.map(\.locationName), ["酒店"])
            XCTAssertEqual(map.checkins.count, checkinCount)
            XCTAssertFalse(map.isEmpty)
        }
    }

    /// 测试：飞行当天没有 GPS 时也可以选择，“全部”不包含飞行期间、精度过差和速度过快的点。
    func testAllExcludesUnreliableAndTransportPoints() async throws {
        let store = LocalFootprintStore(inMemory: true)
        let departure = time("2026-12-03", hour: 9)
        store.saveLocal([
            point(at: time("2026-12-01", hour: 9), east: 0),
            point(at: time("2026-12-01", hour: 10), east: 100, accuracy: 400),
            point(at: time("2026-12-01", hour: 11), east: 200, speed: 80),
            point(at: departure.addingTimeInterval(600), east: 300),
        ], userUuid: user)
        let leg = TransportLeg(
            uuid: "leg", tripUuid: trip, mode: .flight, departurePlace: "SIN", departureLatitude: 1.36,
            departureLongitude: 103.99, departureAt: departure, departureUtcOffsetMinutes: 480,
            arrivalPlace: "PVG", arrivalLatitude: 31.14, arrivalLongitude: 121.8,
            arrivalAt: departure.addingTimeInterval(5 * 3600), arrivalUtcOffsetMinutes: 480
        )
        let repository = await load(store, legs: [leg])
        XCTAssertEqual(repository.days, [day("2026-12-01"), day("2026-12-03")])

        repository.select(.all)
        await repository.waitUntilLoaded()
        guard case .all(let map) = repository.content?.body else { return XCTFail("应显示全部") }
        XCTAssertEqual(map.dots.count, 1)
        // 显示“全部”时没有前一天和后一天，但保留上次查看的日期。
        XCTAssertNil(repository.nextDay)
        XCTAssertEqual(repository.lastDay, FootprintRepository.defaultDay(today: repository.today, days: repository.days))
    }

    /// 测试：新足迹只更新它所在的日期；用户选择了其他日期时，地图内容和所选日期都不变。
    func testNewFootprintKeepsManualSelection() async throws {
        let store = LocalFootprintStore(inMemory: true)
        store.saveLocal([point(at: time("2020-01-01", hour: 9), east: 0)], userUuid: user)
        let repository = await load(store)
        XCTAssertEqual(repository.selection, .day(day("2020-01-01")))

        // 用户没有选择日期时，今天的第一个足迹会让地图改为显示今天。
        store.saveLocal([point(at: Date(), east: 0)], userUuid: user)
        await repository.waitUntilLoaded()
        XCTAssertEqual(repository.selection, .day(repository.today))
        XCTAssertEqual(try dayMap(repository).segments.count, 1)

        repository.select(.day(day("2020-01-01")))
        await repository.waitUntilLoaded()
        let content = repository.content
        store.saveLocal([point(at: Date(), east: 20)], userUuid: user)
        await repository.waitUntilLoaded()
        XCTAssertEqual(repository.content, content)

        repository.select(.day(repository.today))
        await repository.waitUntilLoaded()
        XCTAssertEqual(try dayMap(repository).segments.flatMap(\.locations).count, 2)
    }

    /// 测试：页面不可见时不更新，重新显示后补上；其他账号和其他行程的足迹不影响当前地图。
    func testHiddenPageUpdatesWhenShownAgain() async throws {
        let store = LocalFootprintStore(inMemory: true)
        store.saveLocal([footprint(.manualCheckin, at: Date(), name: "先")], userUuid: user)
        let repository = await load(store)
        let content = repository.content
        repository.setVisible(false)
        store.saveLocal([footprint(.manualCheckin, at: Date(), name: "后")], userUuid: user)
        store.saveLocal([footprint(.manualCheckin, at: Date(), name: "其他账号")], userUuid: "user-b")
        store.saveLocal([footprint(.manualCheckin, at: Date(), name: "其他行程", trip: "trip-b")], userUuid: user)
        await repository.waitUntilLoaded()
        XCTAssertEqual(repository.content, content)

        repository.setVisible(true)
        await repository.waitUntilLoaded()
        XCTAssertEqual(try dayMap(repository).checkins.map(\.locationName), ["先", "后"])
    }

    /// 测试：修改打卡名称后，当天内容重新读取，不会显示旧名称。
    func testEditedCheckinReloads() async throws {
        let store = LocalFootprintStore(inMemory: true)
        let checkin = footprint(.manualCheckin, at: Date(), name: "旧名称")
        store.saveLocal([checkin], userUuid: user)
        let repository = await load(store)
        store.updateCheckin(key: checkin.clientEventUuid, userUuid: user, locationName: "新名称", note: nil)
        await repository.waitUntilLoaded()
        XCTAssertEqual(try dayMap(repository).checkins.map(\.locationName), ["新名称"])
    }

    /// 测试：删除当天唯一的足迹后停留在当天并去掉日历标记；有新足迹后恢复默认选择。
    func testDeletedCheckinKeepsCurrentDay() async throws {
        let store = LocalFootprintStore(inMemory: true)
        let checkin = footprint(.manualCheckin, at: time("2020-01-02", hour: 9), name: "要删除")
        store.saveLocal([footprint(.manualCheckin, at: time("2020-01-01", hour: 9), name: "前一天"), checkin], userUuid: user)
        let repository = await load(store)
        XCTAssertEqual(repository.selection, .day(day("2020-01-02")))

        try store.deleteCheckin(key: checkin.clientEventUuid, userUuid: user)
        await repository.waitUntilLoaded()
        XCTAssertEqual(repository.selection, .day(day("2020-01-02")))
        XCTAssertEqual(repository.days, [day("2020-01-01")])
        XCTAssertTrue(try dayMap(repository).isEmpty)
        XCTAssertEqual(repository.emptyDescription, "这一天没有可以显示的足迹")

        store.saveLocal([point(at: Date(), east: 0)], userUuid: user)
        await repository.waitUntilLoaded()
        XCTAssertEqual(repository.selection, .day(repository.today))
    }

    /// 测试：删除路线中间的打卡后，前后的 GPS 点按原有规则直接相连。
    func testDeletedCheckinLeavesRoute() async throws {
        let store = LocalFootprintStore(inMemory: true)
        let start = time("2020-01-01", hour: 9)
        let checkin = TravelFootprint.local(
            tripUuid: trip, kind: .manualCheckin, latitude: 1.3003, longitude: 103.8003,
            trackingSegmentUuid: "segment", locationName: "路口", occurredAt: start.addingTimeInterval(30)
        )
        store.saveLocal(
            [point(at: start, east: 0), checkin, point(at: start.addingTimeInterval(60), east: 60)], userUuid: user
        )
        let repository = await load(store)
        XCTAssertEqual(try dayMap(repository).segments.map(\.locations.count), [3])

        try store.deleteCheckin(key: checkin.clientEventUuid, userUuid: user)
        await repository.waitUntilLoaded()
        XCTAssertEqual(try dayMap(repository).segments.map(\.locations.count), [2])
        XCTAssertTrue(try dayMap(repository).checkins.isEmpty)
    }

    // MARK: - 位置圆点

    /// 测试：缩小地图后相近的点合并成一个并累计数量；合并后加入的新点也会计入。
    func testDotsMergeByZoom() {
        let index = FootprintDotIndex()
        index.append((0..<100).map { MKMapPoint(x: 1_000_000 + Double($0) * 10, y: 2_000_000) })
        XCTAssertEqual(index.dots(in: .world, zoom: 0).count, 100)
        let merged = index.dots(in: .world, zoom: -12)
        XCTAssertEqual(merged.map(\.count), [100])

        index.append([MKMapPoint(x: 1_000_005, y: 2_000_000)])
        XCTAssertEqual(index.dots(in: .world, zoom: -12).map(\.count), [101])
        XCTAssertEqual(index.bounds(from: 100)?.origin.x, 1_000_005)
        // 只返回指定范围内的圆点。
        XCTAssertEqual(index.dots(in: MKMapRect(x: 999_995, y: 1_999_995, width: 12, height: 10), zoom: 0).count, 2)
        XCTAssertEqual([1, 2, 4, 16, 500].map(FootprintDotRenderer.opacityLevel(count:)), [0, 1, 2, 4, 4])
    }

    /// 测试：相距 100 米的两个到访在街道级分开显示，缩小后合并，并列出地点数量。
    func testVisitsMergeWhenIconsOverlap() {
        let visits = [("甲", 0.0), ("乙", 100.0)].enumerated().map { offset, item in
            FootprintDisplayPoint(footprint: footprint(
                .visit, at: Date(timeIntervalSince1970: Double(offset) * 3600), name: item.0, east: item.1
            ))
        }
        XCTAssertEqual(FootprintVisitMarker.markers(for: visits, metersPerPoint: 2).count, 2)
        let merged = FootprintVisitMarker.markers(for: visits, metersPerPoint: 8)
        XCTAssertEqual(merged.map(\.name), ["甲等 2 个地点"])
    }

    // MARK: - 地图

    /// 测试：某一天用少量合并图层画线，“全部”只有一个图层；切换日期会移动地图，切换到“全部”保持不动。
    func testMapLayersAndCamera() async throws {
        let store = LocalFootprintStore(inMemory: true)
        func walk(_ name: String, north: Double) -> [TravelFootprint] {
            (0..<200).map {
                point(at: time(name, hour: 9).addingTimeInterval(Double($0) * 15), east: Double($0) * 20, north: north)
            }
        }
        store.saveLocal(walk("2026-12-01", north: 0) + walk("2026-12-02", north: 30_000), userUuid: user)
        let repository = await load(store)
        let host = try MapHost()
        defer { host.close() }

        repository.select(.day(day("2026-12-01")))
        await repository.waitUntilLoaded()
        host.show(repository.content)
        try await host.waitUntilStill()
        let first = try XCTUnwrap(dayMap(repository).bounds)
        XCTAssertTrue(host.visibleUncoveredRect.contains(first))
        XCTAssertLessThanOrEqual(host.mapView.overlays.count, 8)
        XCTAssertGreaterThan(host.mapView.overlays.count, 0)

        repository.select(.day(day("2026-12-02")))
        await repository.waitUntilLoaded()
        host.show(repository.content)
        try await host.waitUntilStill()
        let second = try XCTUnwrap(dayMap(repository).bounds)
        XCTAssertTrue(host.visibleUncoveredRect.contains(second))

        repository.select(.all)
        await repository.waitUntilLoaded()
        let visible = host.mapView.visibleMapRect
        host.show(repository.content)
        try await host.waitUntilStill()
        XCTAssertEqual(host.mapView.overlays.count, 1)
        XCTAssertEqual(host.mapView.visibleMapRect.midX, visible.midX, accuracy: visible.width * 0.001)
        XCTAssertEqual(host.mapView.visibleMapRect.width, visible.width, accuracy: visible.width * 0.001)
    }

    /// 测试：两万八千个点分布在 60 天时，读取、切换日期和绘制的耗时。
    func testLargeTripTiming() async throws {
        let store = LocalFootprintStore(inMemory: true)
        let start = time("2026-10-01", hour: 8)
        let points = (0..<28_000).map { index in
            let dayIndex = index / 467, step = index % 467
            return point(
                at: start.addingTimeInterval(Double(dayIndex) * 86_400 + Double(step) * 60),
                east: cos(Double(step) / 30) * 900 + Double(dayIndex) * 400,
                north: sin(Double(step) / 50) * 1_500 + Double(step % 7) * 12
            )
        }
        var changes = FootprintImportChanges()
        changes.additions = points
        try await store.applyImport(changes, userUuid: user)

        let clock = ContinuousClock()
        var repository: FootprintRepository!
        print("耗时 第一次打开地图：\(await clock.measure { repository = await load(store) })")
        XCTAssertEqual(repository.days.count, 60)
        let host = try MapHost()
        defer { host.close() }
        for index in [10, 11, 12] {
            let day = repository.days[index]
            print("耗时 读取并计算一天：\(await clock.measure { repository.select(.day(day)); await repository.waitUntilLoaded() })")
            print("耗时 主线程更新地图：\(clock.measure { host.show(repository.content) })")
            try await host.waitUntilStill()
        }
        print("耗时 再次查看同一天：\(await clock.measure { repository.select(.day(repository.days[10])); await repository.waitUntilLoaded() })")
        print("耗时 切换到全部：\(await clock.measure { repository.select(.all); await repository.waitUntilLoaded() })")
        print("耗时 主线程更新全部：\(clock.measure { host.show(repository.content) })")
        guard case .all(let map) = repository.content?.body else { return XCTFail("应显示全部") }
        XCTAssertEqual(map.dots.count, 28_000)
        for zoom in [-8, -5, -2] {
            print("耗时 第一次合并圆点（级别 \(zoom)）：\(clock.measure { _ = map.dots.dots(in: .world, zoom: zoom) })")
            print("耗时 再次读取圆点（级别 \(zoom)）：\(clock.measure { _ = map.dots.dots(in: .world, zoom: zoom) })")
        }
        print("耗时 新增一个点：\(clock.measure { store.saveLocal([point(at: Date(), east: 0)], userUuid: user) })")
    }

    // MARK: - 辅助方法

    /// 把地图放进真实窗口，才能得到布局和取景结果。
    @MainActor
    private final class MapHost {
        let window: UIWindow
        let mapView = FootprintMKMapView()
        private let coordinator = FootprintMapCoordinator()
        private let insets = UIEdgeInsets(top: 108, left: 0, bottom: 124, right: 0)

        init() throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            let controller = UIViewController()
            window.rootViewController = controller
            window.makeKeyAndVisible()
            coordinator.attach(to: mapView)
            mapView.frame = controller.view.bounds
            controller.view.addSubview(mapView)
            controller.view.layoutIfNeeded()
        }

        func show(_ content: FootprintMapContent?) {
            coordinator.update(with: FootprintMapView(
                content: content, currentLocation: nil, locateRequestID: 0, areSamplesVisible: false, coloring: .time,
                style: FootprintMapStyle(theme: .indigo, colorScheme: .light), coveredInsets: insets,
                onSelectCheckin: { _ in }, onSelectVisits: { _ in }
            ), on: mapView)
        }

        /// 没有被上下浮层遮住的地图范围。
        var visibleUncoveredRect: MKMapRect {
            let scale = mapView.visibleMapRect.width / mapView.bounds.width
            let visible = mapView.visibleMapRect
            return MKMapRect(
                x: visible.minX, y: visible.minY + insets.top * scale,
                width: visible.width, height: visible.height - (insets.top + insets.bottom) * scale
            )
        }

        /// 等待镜头动画结束。
        func waitUntilStill() async throws {
            var last = MKMapRect.null
            var stillCount = 0
            for _ in 0..<40 {
                try await Task.sleep(for: .milliseconds(150))
                let current = mapView.visibleMapRect
                let isStill = abs(current.midX - last.midX) < 1 && abs(current.midY - last.midY) < 1
                    && abs(current.width - last.width) < 1
                stillCount = isStill ? stillCount + 1 : 0
                // 动画可能晚一些才开始，连续多次不动才算停稳。
                if stillCount == 4 { return }
                last = current
            }
            XCTFail("地图没有停稳")
        }

        func close() { window.isHidden = true }
    }

    private func load(_ store: LocalFootprintStore, legs: [TransportLeg] = []) async -> FootprintRepository {
        let repository = FootprintRepository(store: store)
        repository.setVisible(true)
        repository.show(userUuid: user, tripUuid: trip, legs: legs)
        await repository.waitUntilLoaded()
        XCTAssertNil(repository.errorMessage)
        return repository
    }

    private func dayMap(_ repository: FootprintRepository) throws -> FootprintDayMap {
        let content = try XCTUnwrap(repository.content)
        XCTAssertEqual(content.selection, repository.selection)
        guard case .day(let map) = content.body else { throw XCTSkip("当前不是某一天") }
        return map
    }

    private func day(_ text: String) -> Date { CalendarDay.day(from: text)! }

    private func time(_ day: String, hour: Double) -> Date {
        CalendarDay.interval(of: self.day(day), in: .current).lowerBound.addingTimeInterval(hour * 3600)
    }

    private func point(
        at time: Date, east: Double, north: Double = 0, accuracy: Double = 8, speed: Double = 1.3
    ) -> TravelFootprint {
        let coordinate = FootprintPlane(origin: CLLocationCoordinate2D(latitude: 1.3, longitude: 103.8))
            .coordinate(for: CGPoint(x: east, y: north))
        return .local(
            tripUuid: trip, kind: .automaticGPS, latitude: coordinate.latitude, longitude: coordinate.longitude,
            accuracyM: accuracy, speedMps: speed, trackingSegmentUuid: "segment", occurredAt: time
        )
    }

    private func footprint(
        _ kind: TravelFootprintType, at time: Date, name: String, endedAt: Date? = nil, east: Double = 0,
        trip: String = "trip-a"
    ) -> TravelFootprint {
        let coordinate = FootprintPlane(origin: CLLocationCoordinate2D(latitude: 1.3, longitude: 103.8))
            .coordinate(for: CGPoint(x: east, y: 0))
        let uuid = UUID().uuidString.lowercased()
        return TravelFootprint(
            uuid: uuid, clientEventUuid: uuid, tripUuid: trip, footprintType: kind,
            latitude: coordinate.latitude, longitude: coordinate.longitude, accuracyM: nil, speedMps: nil,
            trackingSegmentUuid: nil, locationName: name, note: nil, occurredAt: time, endedAt: endedAt
        )
    }
}
