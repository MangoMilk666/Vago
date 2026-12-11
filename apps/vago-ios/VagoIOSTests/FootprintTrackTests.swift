import CoreLocation
import XCTest
@testable import VagoIOS

/// 测试：足迹段到地图线条的整理规则。坐标以米描述，起点位于新加坡，覆盖经度大于 100° 的情况。
final class FootprintTrackTests: XCTestCase {
    private let origin = CLLocationCoordinate2D(latitude: 1.3, longitude: 103.8)

    // MARK: - 停留

    /// 测试：停留期间的漂移点合并成一个圆点，路线从中心进出。
    func testStayCollapsesDriftIntoSingleDot() throws {
        let walkIn = (0..<6).map { sample(east: Double($0) * 20, north: 0, second: $0 * 15) }
        let drift: [(Double, Double)] = [(118, 12), (131, -14), (108, 9), (126, 16), (115, -11), (124, 3)]
        let stay = drift.enumerated().map { sample(east: $1.0, north: $1.1, second: 90 + $0 * 120, accuracy: 20) }
        let walkOut = (1..<7).map { sample(east: 120, north: Double($0) * 20 + 20, second: 705 + $0 * 15) }

        let track = try track(walkIn + stay + walkOut)

        XCTAssertEqual(track.stays.count, 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(track.stays.first).duration, 600)
        XCTAssertEqual(track.paths.count, 2)
        let center = track.plane.point(for: track.stays[0].coordinate)
        XCTAssertEqual(track.paths[0].points.last!.x, center.x, accuracy: 0.01)
        XCTAssertEqual(track.paths[1].points.first!.y, center.y, accuracy: 0.01)
    }

    /// 测试：停留中包含手动打卡时，圆点和路线都落在用户确认的打卡坐标上。
    func testStayUsesManualCheckinCoordinate() throws {
        let points = [
            sample(east: 0, north: 0, second: 0),
            sample(east: 18, north: 5, second: 150),
            sample(east: 10, north: 12, second: 200, kind: .manualCheckin),
            sample(east: 3, north: 8, second: 400),
        ]

        let track = try track(points)

        XCTAssertEqual(track.stays.count, 1)
        XCTAssertEqual(track.stays[0].coordinate.latitude, points[2].latitude, accuracy: 1e-9)
        XCTAssertEqual(track.stays[0].coordinate.longitude, points[2].longitude, accuracy: 1e-9)
    }

    // MARK: - 飞点

    /// 测试：步行途中跳到远处又跳回的点不参与连线。
    func testDriftSpikeIsNotDrawn() throws {
        var points = (0..<12).map { sample(east: Double($0) * 20, north: 0, second: $0 * 15) }
        points[6] = sample(east: 120, north: 380, second: 90, accuracy: 22)

        let track = try track(points)

        XCTAssertTrue(track.inferredEdges.isEmpty)
        XCTAssertLessThan(track.paths.flatMap(\.points).map { abs($0.y) }.max() ?? 0, 5)
    }

    /// 测试：附近移动速度本来就快时，真实的远距离往返不会被当作飞点。
    func testFastRoundTripIsKept() throws {
        let outbound = (0..<10).map { sample(east: 0, north: Double($0) * 100, second: $0 * 7, speed: 14) }
        let inbound = (1..<10).map { sample(east: 10, north: 900 - Double($0) * 100, second: 63 + $0 * 7, speed: 14) }

        let track = try track(outbound + inbound)

        XCTAssertGreaterThan(track.paths.flatMap(\.points).map(\.y).max() ?? 0, 850)
    }

    // MARK: - 平滑

    /// 测试：精度差的点被拉向前后走势，精度好的点基本不动。
    func testPoorAccuracyPointIsPulledTowardNeighbors() throws {
        func northAtMiddle(accuracy: Double) throws -> Double {
            var points = (0..<9).map { sample(east: Double($0) * 20, north: 0, second: $0 * 15, accuracy: 5) }
            points[4] = sample(east: 80, north: 40, second: 60, accuracy: accuracy)
            return try XCTUnwrap(track(points).paths.first).points[4].y
        }

        XCTAssertLessThan(try northAtMiddle(accuracy: 80), 5)
        XCTAssertGreaterThan(try northAtMiddle(accuracy: 5), try northAtMiddle(accuracy: 80))
    }

    /// 测试：一个直角路口会被画成圆角，其余路线不受影响。
    func testStreetCornerIsRounded() throws {
        let points = (0..<8).map { sample(east: Double($0) * 20, north: 0, second: $0 * 15) }
            + (1..<8).map { sample(east: 140, north: Double($0) * 20, second: 105 + $0 * 15) }

        let path = try XCTUnwrap(track(points).paths.first)
        let line = FootprintTrackDrawing.displayPoints(for: path.points, metersPerPoint: 2)

        XCTAssertLessThan(maximumTurnDegrees(line), 35)
        XCTAssertEqual(line.first, path.points.first)
        XCTAssertEqual(line.last, path.points.last)
    }

    /// 测试：掉头的尖角保留，不会把走到尽头的部分抹掉。
    func testTurnBackKeepsFarEnd() {
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 0, y: 6)]

        let line = FootprintTrackDrawing.displayPoints(for: points, metersPerPoint: 2)

        XCTAssertTrue(line.contains(CGPoint(x: 100, y: 0)))
    }

    // MARK: - 必经点与推断连接

    /// 测试：手动打卡坐标原样出现在路线中，不被平滑移动。
    func testManualCheckinStaysExactlyOnRoute() throws {
        var points = (0..<9).map { sample(east: Double($0) * 20, north: 0, second: $0 * 15) }
        points[4] = sample(east: 80, north: 18, second: 60, kind: .manualCheckin)

        let track = try track(points)
        let vertex = track.plane.point(for: CLLocationCoordinate2D(latitude: points[4].latitude, longitude: points[4].longitude))

        XCTAssertEqual(track.paths.count, 2)
        XCTAssertEqual(track.paths[0].points.last!.y, vertex.y, accuracy: 0.001)
        XCTAssertEqual(track.paths[1].points.first!.y, vertex.y, accuracy: 0.001)
    }

    /// 测试：信号缺失造成的长距离连接单独列为推断连接，不混入实测路线。
    func testLongGapBecomesInferredEdge() throws {
        let before = (0..<4).map { sample(east: Double($0) * 20, north: 0, second: $0 * 15) }
        let after = (0..<4).map { sample(east: 2_000 + Double($0) * 20, north: 0, second: 400 + $0 * 15) }

        let track = try track(before + after)

        XCTAssertEqual(track.inferredEdges.count, 1)
        XCTAssertEqual(track.paths.count, 2)
    }

    /// 测试：只有一个自动点的段没有线，但仍能在地图上看到。
    func testSinglePointRemainsVisible() throws {
        let track = try track([sample(east: 0, north: 0, second: 0)])

        XCTAssertTrue(track.paths.isEmpty)
        XCTAssertNotNil(track.isolatedCoordinate)
    }

    // MARK: - 不同缩放与着色

    /// 测试：缩小地图后顶点变少，同时分色后的线首尾相接。
    func testDrawingSimplifiesByZoomAndKeepsLinesConnected() throws {
        let points = (0..<80).map { index in
            sample(east: Double(index) * 20, north: 60 * sin(Double(index) / 6), second: index * 15)
        }
        let track = try track(points)

        let street = FootprintTrackDrawing(tracks: [track], metersPerPoint: 2, coloring: .time)
        let overview = FootprintTrackDrawing(tracks: [track], metersPerPoint: 256, coloring: .time)

        XCTAssertGreaterThan(street.outlines[0].coordinates.count, overview.outlines[0].coordinates.count)
        XCTAssertEqual(street.lines.map(\.colorIndex), Array(0..<FootprintTrackDrawing.timeColorCount))
        for (line, next) in zip(street.lines, street.lines.dropFirst()) {
            XCTAssertEqual(line.coordinates.last?.longitude, next.coordinates.first?.longitude)
        }
    }

    /// 测试：先步行后乘车的路线按速度分成两种颜色。
    func testSpeedColoringSeparatesWalkingAndDriving() throws {
        let walking = (0..<12).map { sample(east: Double($0) * 20, north: 0, second: $0 * 15) }
        let driving = (1..<12).map { sample(east: 220 + Double($0) * 60, north: 0, second: 165 + $0 * 4, speed: 15) }

        let drawing = FootprintTrackDrawing(tracks: [try track(walking + driving)], metersPerPoint: 2, coloring: .speed)

        XCTAssertEqual(drawing.lines.first?.colorIndex, FootprintSpeedLevel.walking.rawValue)
        XCTAssertEqual(drawing.lines.last?.colorIndex, FootprintSpeedLevel.driving.rawValue)
    }

    /// 测试：缩小地图后挨在一起的停留合并成一个圆点，停留次数不丢失。
    func testCloseStaysShareOneMarkerWhenZoomedOut() throws {
        let first = (0..<3).map { sample(east: Double($0), north: 0, second: $0 * 180) }
        let walk = (1..<10).map { sample(east: Double($0) * 20, north: 0, second: 360 + $0 * 15) }
        let second = (0..<3).map { sample(east: 200 + Double($0), north: 0, second: 510 + $0 * 180) }
        let track = try track(first + walk + second)

        XCTAssertEqual(FootprintTrackDrawing(tracks: [track], metersPerPoint: 2, coloring: .time).stayMarkers.count, 2)
        let overview = FootprintTrackDrawing(tracks: [track], metersPerPoint: 64, coloring: .time).stayMarkers
        XCTAssertEqual(overview.count, 1)
        XCTAssertEqual(overview.first?.stays.count, 2)
    }

    // MARK: - 辅助方法

    private func track(_ points: [FootprintDisplayPoint]) throws -> FootprintTrack {
        let segments = FootprintRouteBuilder.segments(from: points)
        XCTAssertEqual(segments.count, 1)
        return FootprintTrackBuilder.track(from: try XCTUnwrap(segments.first))
    }

    private func sample(
        east: Double,
        north: Double,
        second: Int,
        accuracy: Double = 8,
        speed: Double = 1.3,
        kind: FootprintDisplayPoint.FootprintKind = .automaticGPS
    ) -> FootprintDisplayPoint {
        let coordinate = FootprintPlane(origin: origin).coordinate(for: CGPoint(x: east, y: north))
        return FootprintDisplayPoint(
            stableKey: String(format: "point-%05d", second),
            serverUuid: nil,
            tripUuid: "trip",
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            accuracyM: kind == .manualCheckin ? nil : accuracy,
            speedMps: kind == .manualCheckin ? nil : speed,
            trackingSegmentUuid: "segment",
            recordedAt: Date(timeIntervalSince1970: TimeInterval(second)),
            source: .remote,
            kind: kind,
            locationName: nil,
            note: nil
        )
    }

    private func maximumTurnDegrees(_ points: [CGPoint]) -> Double {
        (1..<(points.count - 1)).map { index in
            let incoming = atan2(points[index].y - points[index - 1].y, points[index].x - points[index - 1].x)
            let outgoing = atan2(points[index + 1].y - points[index].y, points[index + 1].x - points[index].x)
            return abs((outgoing - incoming).remainder(dividingBy: 2 * .pi)) * 180 / .pi
        }.max() ?? 0
    }
}
