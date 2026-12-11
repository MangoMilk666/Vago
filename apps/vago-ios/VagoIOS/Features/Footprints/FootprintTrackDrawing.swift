import CoreGraphics
import CoreLocation
import Foundation
import SwiftSimplify

/// 路线颜色表达的信息。
enum FootprintLineColoring: String, CaseIterable, Identifiable {
    case time
    case speed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .time: "按时间先后"
        case .speed: "按移动速度"
        }
    }
}

/// 按速度分档；档位是根据速度推断的，不代表已确认的交通方式。
enum FootprintSpeedLevel: CaseIterable {
    case walking
    case cycling
    case driving
    case express

    init(metersPerSecond: Double) {
        switch metersPerSecond {
        case ..<2: self = .walking
        case ..<8: self = .cycling
        case ..<30: self = .driving
        default: self = .express
        }
    }
}

/// 地图上的一条折线，颜色由所在图层统一决定。
struct FootprintLine: Identifiable {
    let id: String
    let coordinates: [CLLocationCoordinate2D]
}

/// 线条颜色的含义。切换着色方式时界面会先于线条刷新，因此每条线自带含义，不依赖当前的菜单选项。
enum FootprintLineColor: Equatable {
    case time(step: Int)
    case speed(FootprintSpeedLevel)
}

/// 按时间或速度分色后的一条折线。
struct FootprintColoredLine: Identifiable {
    let id: String
    let coordinates: [CLLocationCoordinate2D]
    let color: FootprintLineColor
}

/// 当前缩放下挨得太近的停留合并成一个圆点，避免互相遮挡。
struct FootprintStayMarker: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let stays: [FootprintStay]

    var totalDuration: TimeInterval { stays.reduce(0) { $0 + $1.duration } }
}

/// 某个缩放级别下最终画到地图上的全部内容。
struct FootprintTrackDrawing {
    static let timeColorCount = 6

    var outlines: [FootprintLine] = []
    var lines: [FootprintColoredLine] = []
    var inferredLines: [FootprintLine] = []
    var stayMarkers: [FootprintStayMarker] = []
    var isolatedPoints: [FootprintLine] = []

    // 抽稀允许的误差和圆角大小都按屏幕点计算，任何缩放级别下看起来一致。
    private static let simplifyTolerancePoints = 0.75
    private static let maximumCornerCutPoints = 12.0
    private static let cornerIterations = 3
    private static let sharpTurnDegrees = 150.0
    private static let minimumStaySpacingPoints = 18.0

    init() {}

    init(tracks: [FootprintTrack], metersPerPoint: Double, coloring: FootprintLineColoring) {
        let shapes = tracks.flatMap { track in
            track.paths.enumerated().map { index, path in
                (
                    id: "\(track.id)-\(index)",
                    track: track,
                    path: path,
                    points: Self.displayPoints(for: path.points, metersPerPoint: metersPerPoint)
                )
            }
        }
        let totalLength = shapes.reduce(0) { $0 + Self.length(of: $1.points) }
        var travelled = 0.0
        for shape in shapes {
            let plane = shape.track.plane
            let length = Self.length(of: shape.points)
            outlines.append(FootprintLine(id: shape.id, coordinates: shape.points.map(plane.coordinate(for:))))
            let runs = switch coloring {
            case .time: Self.timeRuns(travelled: travelled, totalLength: totalLength)
            case .speed: Self.speedRuns(length: length, path: shape.path)
            }
            for (index, piece) in Self.split(shape.points, runs: runs).enumerated() {
                lines.append(FootprintColoredLine(
                    id: "\(shape.id)-\(index)",
                    coordinates: piece.points.map(plane.coordinate(for:)),
                    color: piece.color
                ))
            }
            travelled += length
        }
        for track in tracks {
            for (index, edge) in track.inferredEdges.enumerated() {
                inferredLines.append(FootprintLine(
                    id: "\(track.id)-inferred-\(index)",
                    coordinates: edge.map(track.plane.coordinate(for:))
                ))
            }
            if let coordinate = track.isolatedCoordinate {
                isolatedPoints.append(FootprintLine(id: track.id, coordinates: [coordinate]))
            }
        }
        stayMarkers = Self.markers(for: tracks.flatMap(\.stays), metersPerPoint: metersPerPoint)
    }

    // MARK: - 线条形状

    static func displayPoints(for points: [CGPoint], metersPerPoint: Double) -> [CGPoint] {
        // SwiftSimplify 内部用 Float 计算，这里必须传以米为单位的小数值，不能直接传经纬度。
        let simplified = points.simplify(tolerance: Float(simplifyTolerancePoints * metersPerPoint))
        return roundedCorners(simplified, maximumCut: maximumCornerCutPoints * metersPerPoint)
    }

    /// Chaikin 切角：每次把一个拐角换成前后两条边上的两个点；掉头的尖角保留。
    private static func roundedCorners(_ points: [CGPoint], maximumCut: Double) -> [CGPoint] {
        var current = points
        for _ in 0..<cornerIterations {
            guard current.count > 2 else { return current }
            var next = [current[0]]
            for index in 1..<(current.count - 1) {
                let corner = current[index]
                // 如果接近掉头，说明用户走了回头路，切角会把折返的末端抹掉。
                if turnDegrees(current[index - 1], corner, current[index + 1]) > sharpTurnDegrees {
                    next.append(corner)
                    continue
                }
                next.append(cut(from: corner, toward: current[index - 1], maximumCut: maximumCut))
                next.append(cut(from: corner, toward: current[index + 1], maximumCut: maximumCut))
            }
            next.append(current[current.count - 1])
            current = next
        }
        return current
    }

    private static func cut(from corner: CGPoint, toward other: CGPoint, maximumCut: Double) -> CGPoint {
        let length = distance(corner, other)
        guard length > 0 else { return corner }
        let ratio = min(0.25, maximumCut / length)
        return CGPoint(x: corner.x + (other.x - corner.x) * ratio, y: corner.y + (other.y - corner.y) * ratio)
    }

    private static func turnDegrees(_ previous: CGPoint, _ corner: CGPoint, _ next: CGPoint) -> Double {
        let incoming = atan2(corner.y - previous.y, corner.x - previous.x)
        let outgoing = atan2(next.y - corner.y, next.x - corner.x)
        return abs((outgoing - incoming).remainder(dividingBy: 2 * .pi)) * 180 / .pi
    }

    // MARK: - 分色

    /// 一段连续相同的颜色；end 是从路线起点算起的距离，单位米。
    private struct ColorRun {
        var end: Double
        let color: FootprintLineColor
    }

    /// 整个行程按走过的距离平均分成几档颜色；travelled 是这条路线之前已经画过的距离。
    private static func timeRuns(travelled: Double, totalLength: Double) -> [ColorRun] {
        (0..<timeColorCount).map { step in
            ColorRun(end: totalLength * Double(step + 1) / Double(timeColorCount) - travelled, color: .time(step: step))
        }
        .filter { $0.end > 0 }
    }

    /// 抽稀和圆角会略微改变路线长度，因此把原路线的距离按比例换算到当前线条上。
    private static func speedRuns(length: Double, path: FootprintTrack.Path) -> [ColorRun] {
        let edges = zip(path.points, path.points.dropFirst()).map { distance($0, $1) }
        let originalLength = edges.reduce(0, +)
        let scale = originalLength > 0 ? length / originalLength : 0
        var runs: [ColorRun] = []
        var position = 0.0
        for (edge, speed) in zip(edges, path.edgeSpeeds) {
            position += edge * scale
            let color = FootprintLineColor.speed(FootprintSpeedLevel(metersPerSecond: speed))
            if runs.last?.color == color {
                runs[runs.count - 1].end = position
            } else {
                runs.append(ColorRun(end: position, color: color))
            }
        }
        return runs
    }

    /// 在颜色变化的准确位置切开线条。笔直路段抽稀后只剩一条长边，也能在边的中间换色。
    private static func split(
        _ points: [CGPoint],
        runs: [ColorRun]
    ) -> [(points: [CGPoint], color: FootprintLineColor)] {
        guard let firstRun = runs.first else { return [] }
        var result: [(points: [CGPoint], color: FootprintLineColor)] = [([points[0]], firstRun.color)]
        var runIndex = 0
        var position = 0.0
        for (start, end) in zip(points, points.dropFirst()) {
            let edge = distance(start, end)
            // 最后一段颜色画到终点为止，不再比较距离，避免累加误差多切出一小段。
            while runIndex < runs.count - 1, runs[runIndex].end < position + edge {
                let ratio = max(0, runs[runIndex].end - position) / edge
                let boundary = CGPoint(x: start.x + (end.x - start.x) * ratio, y: start.y + (end.y - start.y) * ratio)
                // 相邻两条线共用切点，中间不会断开。
                result[result.count - 1].points.append(boundary)
                runIndex += 1
                result.append(([boundary], runs[runIndex].color))
            }
            result[result.count - 1].points.append(end)
            position += edge
        }
        return result
    }

    // MARK: - 停留圆点

    private static func markers(for stays: [FootprintStay], metersPerPoint: Double) -> [FootprintStayMarker] {
        let spacing = minimumStaySpacingPoints * metersPerPoint
        var groups: [(center: CLLocation, stays: [FootprintStay])] = []
        // 停得最久的地点决定圆点位置，附近较短的停留并入它。
        for stay in stays.sorted(by: { $0.duration > $1.duration }) {
            let location = CLLocation(latitude: stay.coordinate.latitude, longitude: stay.coordinate.longitude)
            if let index = groups.firstIndex(where: { $0.center.distance(from: location) < spacing }) {
                groups[index].stays.append(stay)
            } else {
                groups.append((location, [stay]))
            }
        }
        return groups.map { group in
            FootprintStayMarker(
                id: group.stays[0].id,
                coordinate: group.center.coordinate,
                stays: group.stays.sorted { $0.arrivedAt < $1.arrivedAt }
            )
        }
    }

    private static func length(of points: [CGPoint]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
    }

    private static func distance(_ lhs: CGPoint, _ rhs: CGPoint) -> Double {
        hypot(lhs.x - rhs.x, lhs.y - rhs.y)
    }
}
