import CoreGraphics
import CoreLocation
import Foundation

/// 一次停留：由原始足迹推算，只用于显示，不写回服务端。
struct FootprintStay: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let arrivedAt: Date
    let departedAt: Date

    var duration: TimeInterval { departedAt.timeIntervalSince(arrivedAt) }
}

/// 把经纬度换算成以段首点为原点的平面坐标，单位米；距离、平滑和抽稀都在这个平面上计算。
struct FootprintPlane {
    private static let metersPerDegree = 111_320.0
    private let origin: CLLocationCoordinate2D
    private let longitudeScale: Double

    init(origin: CLLocationCoordinate2D) {
        self.origin = origin
        longitudeScale = Self.metersPerDegree * cos(origin.latitude * .pi / 180)
    }

    func point(for coordinate: CLLocationCoordinate2D) -> CGPoint {
        // 跨越 180° 经线时取较短的一侧，避免两个相邻点相差 360°。
        let longitudeDelta = (coordinate.longitude - origin.longitude).remainder(dividingBy: 360)
        return CGPoint(
            x: longitudeDelta * longitudeScale,
            y: (coordinate.latitude - origin.latitude) * Self.metersPerDegree
        )
    }

    func coordinate(for point: CGPoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: origin.latitude + point.y / Self.metersPerDegree,
            longitude: (origin.longitude + point.x / longitudeScale).remainder(dividingBy: 360)
        )
    }
}

/// 一段可信足迹整理后的画线数据；与地图缩放无关，缩放时只需重新抽稀和圆角。
struct FootprintTrack: Identifiable {
    /// 一条连续的实测路线；edgeSpeeds[i] 是 points[i] 到 points[i + 1] 的速度，单位米/秒。
    struct Path {
        let points: [CGPoint]
        let edgeSpeeds: [Double]
    }

    /// 停留以外的一个实际足迹点，坐标没有平滑；accuracy 是定位精度，单位米。
    struct Position {
        let point: CGPoint
        let accuracy: Double
    }

    let id: String
    let plane: FootprintPlane
    let paths: [Path]
    // 相距很远的两个相邻点只能推断为连续，画成虚线。
    let inferredEdges: [[CGPoint]]
    var stays: [FootprintStay]
    // 已经剔除飞点，用于统计到过的位置，不参与画线。
    let movingPositions: [Position]
    // 整段只剩一个自动点时没有线可画，单独显示成小圆点。
    let isolatedCoordinate: CLLocationCoordinate2D?
}

/// 从可信足迹段生成画线数据：剔除飞点、识别停留、平滑坐标、标记推断连接。
enum FootprintTrackBuilder {
    static let stayRadiusMeters = 35.0
    static let minimumStayDuration: TimeInterval = 4 * 60
    static let maximumMeasuredEdgeMeters = 150.0

    // 旧数据没有精度字段时使用的估计值。
    private static let assumedAccuracyMeters = 15.0
    static let maximumSpikeLength = 3
    private static let spikeNeighborCount = 10
    private static let minimumSpikeDistanceMeters = 100.0

    private struct Sample {
        let key: String
        let point: CGPoint
        let time: TimeInterval
        let accuracy: Double
        let isCheckin: Bool
    }

    /// 路线必须原样经过的位置：停留中心或手动打卡。
    private struct Anchor {
        let range: Range<Int>
        let point: CGPoint
        let arrival: TimeInterval
        let departure: TimeInterval
        let isStay: Bool
    }

    private struct Vertex {
        let point: CGPoint
        let arrival: TimeInterval
        let departure: TimeInterval
    }

    static func track(from segment: FootprintSegment) -> FootprintTrack {
        let plane = FootprintPlane(origin: segment.coordinates[0])
        let samples = removingSpikes(segment.locations.map { location in
            Sample(
                key: location.stableKey,
                point: plane.point(for: CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude)),
                time: location.recordedAt.timeIntervalSince1970,
                accuracy: max(1, location.accuracyM ?? assumedAccuracyMeters),
                isCheckin: location.kind == .manualCheckin
            )
        })
        let anchors = anchors(in: samples)

        var paths: [FootprintTrack.Path] = []
        var inferredEdges: [[CGPoint]] = []
        var head: Vertex?
        var cursor = 0
        // 停留和打卡把路线切成多个移动段；每段单独平滑，两端接到停留中心或打卡坐标。
        for index in 0...anchors.count {
            let anchor = index < anchors.count ? anchors[index] : nil
            let moving = Array(samples[cursor..<(anchor?.range.lowerBound ?? samples.count)])
            var vertices = zip(moving, smoothedPoints(moving)).map {
                Vertex(point: $1, arrival: $0.time, departure: $0.time)
            }
            if let head { vertices.insert(head, at: 0) }
            if let anchor {
                let vertex = Vertex(point: anchor.point, arrival: anchor.arrival, departure: anchor.departure)
                vertices.append(vertex)
                head = vertex
                cursor = anchor.range.upperBound
            }
            appendPaths(from: vertices, to: &paths, inferredEdges: &inferredEdges)
        }

        let stayIndexes = IndexSet(anchors.filter(\.isStay).flatMap(\.range))
        return FootprintTrack(
            id: segment.id,
            plane: plane,
            paths: paths,
            inferredEdges: inferredEdges,
            stays: anchors.filter(\.isStay).map { anchor in
                FootprintStay(
                    id: samples[anchor.range.lowerBound].key,
                    coordinate: plane.coordinate(for: anchor.point),
                    arrivedAt: Date(timeIntervalSince1970: anchor.arrival),
                    departedAt: Date(timeIntervalSince1970: anchor.departure)
                )
            },
            movingPositions: samples.indices.filter { !stayIndexes.contains($0) }.map {
                FootprintTrack.Position(point: samples[$0].point, accuracy: samples[$0].accuracy)
            },
            isolatedCoordinate: samples.count == 1 && anchors.isEmpty ? plane.coordinate(for: samples[0].point) : nil
        )
    }

    // MARK: - 剔除飞点

    /// 去掉突然飞到远处又飞回来的 1–3 个自动点；手动打卡是用户确认的位置，永远保留。
    private static func removingSpikes(_ samples: [Sample]) -> [Sample] {
        guard samples.count > 2 else { return samples }
        var result = [samples[0]]
        var index = 1
        while index < samples.count {
            let spikeLength = (1...maximumSpikeLength).first { isSpike(start: index, length: $0, in: samples) }
            if let spikeLength {
                index += spikeLength
            } else {
                result.append(samples[index])
                index += 1
            }
        }
        return result
    }

    /// 判断从 start 开始的 length 个点是否为飞点。
    private static func isSpike(start: Int, length: Int, in samples: [Sample]) -> Bool {
        let end = start + length
        guard end < samples.count else { return false }
        let run = samples[start..<end]
        guard !run.contains(where: \.isCheckin) else { return false }
        let before = samples[start - 1]
        let after = samples[end]

        // 先看距离：离前后两点都要足够远，且明显超出 GPS 误差和正常前进的距离。
        let reach = run.map { min(distance($0.point, before.point), distance($0.point, after.point)) }.min() ?? 0
        let noise = 3 * max(before.accuracy, after.accuracy, run.map(\.accuracy).max() ?? 0)
        guard reach > max(minimumSpikeDistanceMeters, noise),
              reach > 2 * distance(before.point, after.point) else { return false }

        // 再看速度：进入和离开都要远快于附近的移动速度，真实的快速往返不会被误删。
        let neighbors = max(0, start - spikeNeighborCount)..<min(samples.count - 1, start + spikeNeighborCount)
        let usualSpeed = median(neighbors.map { speed(from: samples[$0], to: samples[$0 + 1]) })
        return speed(from: before, to: samples[start]) > 4 * usualSpeed
            && speed(from: samples[end - 1], to: after) > 4 * usualSpeed
    }

    // MARK: - 识别停留

    /// 停留之外的手动打卡也要作为路线必经点，和停留一起按时间排列。
    private static func anchors(in samples: [Sample]) -> [Anchor] {
        let stays = mergedStays(stayRanges(in: samples), in: samples)
        let stayIndexes = IndexSet(stays.flatMap { $0 })
        let checkins = samples.indices.filter { samples[$0].isCheckin && !stayIndexes.contains($0) }
        return (stays.map { anchor(for: $0, in: samples, isStay: true) }
            + checkins.map { anchor(for: $0..<($0 + 1), in: samples, isStay: false) })
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func anchor(for range: Range<Int>, in samples: [Sample], isStay: Bool) -> Anchor {
        Anchor(
            range: range,
            point: stayCenter(samples[range]),
            arrival: samples[range.lowerBound].time,
            departure: samples[range.upperBound - 1].time,
            isStay: isStay
        )
    }

    private static func stayRanges(in samples: [Sample]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        while start < samples.count {
            var window = StayWindow(samples[start])
            var end = start + 1
            while end < samples.count, window.accepts(samples[end]) {
                window.add(samples[end])
                end += 1
            }
            if samples[end - 1].time - samples[start].time >= minimumStayDuration {
                ranges.append(start..<end)
                start = end
            } else {
                start += 1
            }
        }
        return ranges
    }

    /// 逐点扩大的停留窗口；累计加权和，避免每加一个点都重新遍历整个窗口。
    private struct StayWindow {
        private var weightedX = 0.0
        private var weightedY = 0.0
        private var totalWeight = 0.0
        private var sortedAccuracies: [Double] = []
        private var checkinPoint: CGPoint?

        init(_ sample: Sample) { add(sample) }

        func accepts(_ sample: Sample) -> Bool {
            // 一次停留最多包含一个手动打卡，否则路线会跳过用户确认过的位置。
            if sample.isCheckin, checkinPoint != nil { return false }
            let center = checkinPoint ?? CGPoint(x: weightedX / totalWeight, y: weightedY / totalWeight)
            let radius = max(stayRadiusMeters, 1.5 * sortedAccuracies[sortedAccuracies.count / 2])
            return distance(center, sample.point) <= radius
        }

        mutating func add(_ sample: Sample) {
            let weight = 1 / (sample.accuracy * sample.accuracy)
            weightedX += sample.point.x * weight
            weightedY += sample.point.y * weight
            totalWeight += weight
            let position = sortedAccuracies.firstIndex { $0 >= sample.accuracy } ?? sortedAccuracies.count
            sortedAccuracies.insert(sample.accuracy, at: position)
            if sample.isCheckin { checkinPoint = sample.point }
        }
    }

    /// 同一地点会被 GPS 漂移拆成几次停留；中心相近且中途没有走远时合并。
    private static func mergedStays(_ ranges: [Range<Int>], in samples: [Sample]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges {
            guard let last = result.last else {
                result.append(range)
                continue
            }
            let combined = last.lowerBound..<range.upperBound
            let center = stayCenter(samples[last])
            let isSamePlace = distance(center, stayCenter(samples[range])) <= stayRadiusMeters
            let stayedNearby = samples[last.upperBound..<range.lowerBound]
                .allSatisfy { distance($0.point, center) <= 2 * stayRadiusMeters }
            if isSamePlace, stayedNearby, samples[combined].count(where: \.isCheckin) <= 1 {
                result[result.count - 1] = combined
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// 停留中包含手动打卡时以打卡坐标为中心；否则精度越高的点权重越大。
    private static func stayCenter(_ samples: ArraySlice<Sample>) -> CGPoint {
        if let checkin = samples.first(where: \.isCheckin) { return checkin.point }
        var x = 0.0, y = 0.0, total = 0.0
        for sample in samples {
            let weight = 1 / (sample.accuracy * sample.accuracy)
            x += sample.point.x * weight
            y += sample.point.y * weight
            total += weight
        }
        return CGPoint(x: x / total, y: y / total)
    }

    // MARK: - 平滑坐标

    /// 东西和南北方向分别平滑；精度差的点会被拉向前后点的走势，精度好的点基本不动。
    private static func smoothedPoints(_ samples: [Sample]) -> [CGPoint] {
        guard samples.count > 2 else { return samples.map(\.point) }
        let times = samples.map(\.time)
        // horizontalAccuracy 是水平半径，除以 1.5 近似换算为单个方向的误差。
        let errors = samples.map { $0.accuracy / 1.5 }
        let speeds = zip(samples, samples.dropFirst()).map { speed(from: $0, to: $1) }
        // 允许的速度变化越小，线越平滑。按附近的速度逐段选择，先步行再上车时两部分各用各的强度。
        // 步行值经过真实轨迹试算，骑行和车行是待校准的初始值。
        let accelerations = speeds.indices.map { index in
            switch median(Array(speeds[max(0, index - 4)...min(speeds.count - 1, index + 4)])) {
            case ..<2: 0.1
            case ..<8: 0.5
            default: 1.0
            }
        }
        let x = smoothedAxis(samples.map { Double($0.point.x) }, errors: errors, times: times, accelerations: accelerations)
        let y = smoothedAxis(samples.map { Double($0.point.y) }, errors: errors, times: times, accelerations: accelerations)
        return zip(x, y).map { CGPoint(x: $0, y: $1) }
    }

    /*
     一个方向上的卡尔曼平滑：假设物体匀速前进，先从头到尾估计一遍位置和速度，
     再从尾到头修正一遍（Rauch–Tung–Striebel），让每个点同时参考它之前和之后的观测。
     协方差是对称 2×2 矩阵，只保存 pp（位置）、pv（位置与速度）、vv（速度）三个数。
     */
    private struct AxisState {
        var position: Double
        var velocity: Double
        var pp: Double
        var pv: Double
        var vv: Double
    }

    private static func smoothedAxis(
        _ values: [Double],
        errors: [Double],
        times: [TimeInterval],
        accelerations: [Double]
    ) -> [Double] {
        var predicted: [AxisState] = []
        var filtered: [AxisState] = []
        // 起点位置就是第一次观测；初始速度未知，给 30 m/s 的误差，让它很快由后续点决定。
        var state = AxisState(position: values[0], velocity: 0, pp: errors[0] * errors[0], pv: 0, vv: 900)
        predicted.append(state)
        filtered.append(state)
        for index in 1..<values.count {
            let dt = times[index] - times[index - 1]
            let noise = accelerations[index - 1] * accelerations[index - 1]
            state = AxisState(
                position: state.position + dt * state.velocity,
                velocity: state.velocity,
                pp: state.pp + 2 * dt * state.pv + dt * dt * state.vv + noise * dt * dt * dt / 3,
                pv: state.pv + dt * state.vv + noise * dt * dt / 2,
                vv: state.vv + noise * dt
            )
            predicted.append(state)
            let total = state.pp + errors[index] * errors[index]
            let positionGain = state.pp / total
            let velocityGain = state.pv / total
            let difference = values[index] - state.position
            state = AxisState(
                position: state.position + positionGain * difference,
                velocity: state.velocity + velocityGain * difference,
                pp: (1 - positionGain) * state.pp,
                pv: (1 - positionGain) * state.pv,
                vv: state.vv - velocityGain * state.pv
            )
            filtered.append(state)
        }

        var result = filtered.map(\.position)
        var next = (position: filtered[values.count - 1].position, velocity: filtered[values.count - 1].velocity)
        for index in stride(from: values.count - 2, through: 0, by: -1) {
            let dt = times[index + 1] - times[index]
            let current = filtered[index]
            let ahead = predicted[index + 1]
            let determinant = ahead.pp * ahead.vv - ahead.pv * ahead.pv
            let crossPP = current.pp + dt * current.pv
            let crossVP = current.pv + dt * current.vv
            let positionDifference = next.position - ahead.position
            let velocityDifference = next.velocity - ahead.velocity
            next = (
                position: current.position
                    + (crossPP * ahead.vv - current.pv * ahead.pv) / determinant * positionDifference
                    + (current.pv * ahead.pp - crossPP * ahead.pv) / determinant * velocityDifference,
                velocity: current.velocity
                    + (crossVP * ahead.vv - current.vv * ahead.pv) / determinant * positionDifference
                    + (current.vv * ahead.pp - crossVP * ahead.pv) / determinant * velocityDifference
            )
            result[index] = next.position
        }
        return result
    }

    // MARK: - 拆分实测与推断路线

    private static func appendPaths(
        from vertices: [Vertex],
        to paths: inout [FootprintTrack.Path],
        inferredEdges: inout [[CGPoint]]
    ) {
        var points: [CGPoint] = []
        var speeds: [Double] = []
        func finishPath() {
            if points.count > 1 {
                paths.append(FootprintTrack.Path(points: points, edgeSpeeds: steadySpeeds(speeds)))
            }
            points = []
            speeds = []
        }
        for (index, vertex) in vertices.enumerated() {
            if index > 0 {
                let previous = vertices[index - 1]
                let length = distance(previous.point, vertex.point)
                if length > maximumMeasuredEdgeMeters {
                    finishPath()
                    inferredEdges.append([previous.point, vertex.point])
                } else {
                    speeds.append(length / max(1, vertex.arrival - previous.departure))
                }
            }
            points.append(vertex.point)
        }
        finishPath()
    }

    /// 取前后各两条边的中位数，避免单个点的速度波动让颜色来回跳。
    private static func steadySpeeds(_ speeds: [Double]) -> [Double] {
        speeds.indices.map { median(Array(speeds[max(0, $0 - 2)...min(speeds.count - 1, $0 + 2)])) }
    }

    private static func speed(from lhs: Sample, to rhs: Sample) -> Double {
        distance(lhs.point, rhs.point) / max(1, rhs.time - lhs.time)
    }

    private static func distance(_ lhs: CGPoint, _ rhs: CGPoint) -> Double {
        hypot(lhs.x - rhs.x, lhs.y - rhs.y)
    }

    private static func median(_ values: [Double]) -> Double {
        values.sorted()[values.count / 2]
    }
}
