import CoreLocation
import Foundation

/// 供地图渲染的一段连续足迹；它是原始 GPS 样本的派生视图，不会改写服务端事实数据。
struct FootprintSegment: Identifiable {
    // 同一段的首尾稳定合并键能在 SwiftUI 刷新时提供稳定标识。
    let id: String
    let locations: [FootprintDisplayPoint]

    var coordinates: [CLLocationCoordinate2D] {
        locations.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }
}

/// 将服务端返回的离散 GPS 采样切成可信的连续段；画线形状由 FootprintTrackBuilder 处理。
enum FootprintRouteBuilder {
    // 两端使用相同阈值，避免弱信号长缺口、停止重启或城市跳跃被误画成连续路线。
    private static let maximumSparseGap: TimeInterval = 20 * 60
    private static let maximumDistanceAcrossSparseGapMeters: CLLocationDistance = 1_000
    private static let maximumHardGap: TimeInterval = 2 * 60 * 60
    private static let maximumContinuousDistanceMeters: CLLocationDistance = 5_000
    private static let maximumTrustedAccuracyMeters: CLLocationAccuracy = 100
    static let maximumLikelyContinuousSpeedMetersPerSecond: CLLocationSpeed = 55

    static func segments(from locations: [FootprintDisplayPoint]) -> [FootprintSegment] {
        // 保留质量差或坐标无效的时间位置作为断线信号，不能先过滤后把它两侧的样本直接连上。
        let sortedLocations = locations.sorted(by: isEarlierInRoute)
        guard !sortedLocations.isEmpty else { return [] }

        var results: [FootprintSegment] = []
        var currentSegment: [FootprintDisplayPoint] = []

        for location in sortedLocations {
            // 分支条件：无效坐标、低质量自动定位或损坏速度值构成断点，点本身不参与路线几何。
            guard isValidCoordinate(location), isUsableMotion(location) else {
                appendIfRenderable(currentSegment, to: &results)
                currentSegment = []
                continue
            }

            guard let previous = currentSegment.last else {
                currentSegment = [location]
                continue
            }

            let timeGap = location.recordedAt.timeIntervalSince(previous.recordedAt)
            let distance = distance(from: previous, to: location)
            let hasSparseGapWithLargeMove = timeGap > maximumSparseGap && distance > maximumDistanceAcrossSparseGapMeters

            // 分支条件：显式段切换、时间倒退、长时间停顿、稀疏大位移或不可信连接时关闭当前段。
            if hasExplicitSegmentBoundary(previous, location)
                || timeGap <= 0
                || timeGap > maximumHardGap
                || hasSparseGapWithLargeMove
                || isUntrustworthyConnection(distance: distance, timeGap: timeGap, previous: previous, next: location) {
                appendIfRenderable(currentSegment, to: &results)
                currentSegment = [location]
            } else {
                // 连续段保存每一个可信足迹点位，后续的显示筛选不能改变断线判断。
                currentSegment.append(location)
            }
        }
        appendIfRenderable(currentSegment, to: &results)
        return results
    }

    /// 自动取景围住可信路线点与有效手动打卡；低质量 GPS 仍用于分段，但不拉远镜头。
    static func viewportLocations(
        from segments: [FootprintSegment],
        manualCheckins: [FootprintDisplayPoint]
    ) -> [FootprintDisplayPoint] {
        var locationsByKey: [String: FootprintDisplayPoint] = [:]
        for location in segments.flatMap(\.locations) + manualCheckins where isValidCoordinate(location) {
            locationsByKey[location.stableKey] = location
        }
        return locationsByKey.values.sorted { $0.stableKey < $1.stableKey }
    }

    /// 判断一段是否只有一个速度超过约 198 km/h 的自动点；它来自没有登记的飞行或高铁，单独显示没有意义。
    static func isSingleFastPoint(_ segment: FootprintSegment) -> Bool {
        segment.locations.count == 1 && segment.locations[0].kind == .automaticGPS
            && (segment.locations[0].speedMps ?? 0) > maximumLikelyContinuousSpeedMetersPerSecond
    }

    private static func makeSegment(_ locations: [FootprintDisplayPoint]) -> FootprintSegment {
        let firstID = locations.first?.stableKey ?? "empty"
        let lastID = locations.last?.stableKey ?? firstID
        return FootprintSegment(id: "\(firstID)-\(lastID)", locations: locations)
    }

    private static func appendIfRenderable(
        _ locations: [FootprintDisplayPoint],
        to results: inout [FootprintSegment]
    ) {
        guard !locations.isEmpty else { return }
        results.append(makeSegment(locations))
    }

    /// 过滤有效的坐标
    private static func isValidCoordinate(_ location: FootprintDisplayPoint) -> Bool {
        isValidCoordinate(latitude: location.latitude, longitude: location.longitude)
    }

    /// 判断经纬度是否是地球上的有效坐标。
    static func isValidCoordinate(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite
            && (-90...90).contains(latitude)
            && (-180...180).contains(longitude)
    }

    private static func isUsableMotion(_ location: FootprintDisplayPoint) -> Bool {
        guard location.kind == .automaticGPS else { return true }
        return isUsableMotion(accuracyM: location.accuracyM, speedMps: location.speedMps)
    }

    /// 判断自动 GPS 点的精度和速度是否可信。
    static func isUsableMotion(accuracyM: Double?, speedMps: Double?) -> Bool {
        // 分支条件：无精度的旧点可兼容；负值、非有限值和超过 100 米的低质量自动点成为断点。
        if let accuracy = accuracyM,
           (!accuracy.isFinite || accuracy < 0 || accuracy > maximumTrustedAccuracyMeters) {
            return false
        }
        // 分支条件：速度缺失的旧点可兼容；负值或非有限速度字段不用于可信轨迹。
        if let speed = speedMps, (!speed.isFinite || speed < 0) {
            return false
        }
        return true
    }

    private static func isEarlierInRoute(_ lhs: FootprintDisplayPoint, _ rhs: FootprintDisplayPoint) -> Bool {
        // 分支条件：时间相同时按 stableKey 排序，保证远端与本地合并后仍有确定的路线连接顺序。
        lhs.recordedAt == rhs.recordedAt ? lhs.stableKey < rhs.stableKey : lhs.recordedAt < rhs.recordedAt
    }
    
    private static func distance(from lhs: FootprintDisplayPoint, to rhs: FootprintDisplayPoint) -> CLLocationDistance {
        CLLocation(latitude: lhs.latitude, longitude: lhs.longitude)
            .distance(from: CLLocation(latitude: rhs.latitude, longitude: rhs.longitude))
    }

    private static func hasExplicitSegmentBoundary(_ previous: FootprintDisplayPoint, _ next: FootprintDisplayPoint) -> Bool {
        // 分支条件：两个历史点都没有段标识时继续使用旧的时间/距离推断；只要一侧有标识且不同就保守断开。
        previous.trackingSegmentUuid != nil || next.trackingSegmentUuid != nil
            ? previous.trackingSegmentUuid != next.trackingSegmentUuid
            : false
    }

    private static func isUntrustworthyConnection(
        distance: CLLocationDistance,
        timeGap: TimeInterval,
        previous: FootprintDisplayPoint,
        next: FootprintDisplayPoint
    ) -> Bool {
        guard timeGap > 0 else { return true }
        // 超过 5 公里的点仍保留为新段端点；这里只拒绝“把两点连线”的解释，不删除旅行事实。
        if distance > maximumContinuousDistanceMeters { return true }
        let impliedSpeed = distance / timeGap
        let hasReportedImpossibleSpeed = max(previous.speedMps ?? 0, next.speedMps ?? 0) > maximumLikelyContinuousSpeedMetersPerSecond
        // 分支条件：推算或设备上报速度超过约 198 km/h 时，不将其解释为可信步行/旅行轨迹。
        return impliedSpeed > maximumLikelyContinuousSpeedMetersPerSecond || hasReportedImpossibleSpeed
    }
}

/// 仅筛选地图上的自动采样圆点；底层路线和打卡 Annotation 使用完整数据，不受缩放影响。
enum FootprintPointSelector {
    // 地图可见宽度超过街道级范围时只画路线；此值只影响自动点的显示。
    static let maximumVisibleWidthMeters: CLLocationDistance = 2_500

    private struct Candidate {
        let key: String
        let point: CGPoint
        let priority: Int
        let order: Int
    }

    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }

    static func visibleAutomaticKeys(
        in segments: [FootprintSegment],
        manualCheckins: [FootprintDisplayPoint] = [],
        visibleWidthMeters: CLLocationDistance,
        project: (CLLocationCoordinate2D) -> CGPoint?,
        visibleRect: CGRect? = nil,
        minimumSpacing: CGFloat = 30,
        turnThresholdDegrees: CGFloat = 35
    ) -> Set<String> {
        guard visibleWidthMeters <= maximumVisibleWidthMeters else { return [] }
        var candidates: [Candidate] = []
        var order = 0
        for segment in segments {
            let automaticIndexes = segment.locations.indices.filter { segment.locations[$0].kind == .automaticGPS }
            for (automaticOrder, index) in automaticIndexes.enumerated() {
                let location = segment.locations[index]
                guard let point = project(coordinate(for: location)), point.x.isFinite, point.y.isFinite,
                      visibleRect?.contains(point) ?? true else { continue }
                let isEndpoint = automaticOrder == 0 || automaticOrder == automaticIndexes.count - 1
                let hasNeighbors = index > 0 && index < segment.locations.count - 1
                let isTurn = hasNeighbors && turnAngle(
                    project(coordinate(for: segment.locations[index - 1])),
                    point,
                    project(coordinate(for: segment.locations[index + 1]))
                ) >= turnThresholdDegrees
                candidates.append(Candidate(
                    key: location.stableKey,
                    point: point,
                    priority: isEndpoint ? 2 : (isTurn ? 1 : 0),
                    order: order
                ))
                order += 1
            }
        }

        // 优先挑选段首尾和转角，但所有候选最终都须避开已经显示的圆点。
        candidates.sort { $0.priority == $1.priority ? $0.order < $1.order : $0.priority > $1.priority }
        var occupied: [Cell: [CGPoint]] = [:]
        for checkin in manualCheckins {
            if let point = project(coordinate(for: checkin)), point.x.isFinite, point.y.isFinite {
                occupied[cell(for: point, spacing: minimumSpacing), default: []].append(point)
            }
        }
        var visibleKeys = Set<String>()
        for candidate in candidates {
            let cell = cell(for: candidate.point, spacing: minimumSpacing)
            var overlaps = false
            for x in (cell.x - 1)...(cell.x + 1) {
                for y in (cell.y - 1)...(cell.y + 1) {
                    if occupied[Cell(x: x, y: y), default: []].contains(where: {
                        hypot(candidate.point.x - $0.x, candidate.point.y - $0.y) < minimumSpacing
                    }) {
                        overlaps = true
                        break
                    }
                }
                if overlaps { break }
            }
            if overlaps { continue }
            visibleKeys.insert(candidate.key)
            occupied[cell, default: []].append(candidate.point)
        }
        return visibleKeys
    }

    private static func cell(for point: CGPoint, spacing: CGFloat) -> Cell {
        Cell(x: Int(floor(point.x / spacing)), y: Int(floor(point.y / spacing)))
    }

    private static func coordinate(for point: FootprintDisplayPoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }

    private static func turnAngle(_ previous: CGPoint?, _ vertex: CGPoint?, _ next: CGPoint?) -> CGFloat {
        guard let previous, let vertex, let next else { return 0 }
        let incoming = CGPoint(x: vertex.x - previous.x, y: vertex.y - previous.y)
        let outgoing = CGPoint(x: next.x - vertex.x, y: next.y - vertex.y)
        let incomingLength = hypot(incoming.x, incoming.y)
        let outgoingLength = hypot(outgoing.x, outgoing.y)
        guard incomingLength > 0, outgoingLength > 0 else { return 0 }
        let cosine = min(1, max(-1, (incoming.x * outgoing.x + incoming.y * outgoing.y) / (incomingLength * outgoingLength)))
        return acos(cosine) * 180 / .pi
    }
}
