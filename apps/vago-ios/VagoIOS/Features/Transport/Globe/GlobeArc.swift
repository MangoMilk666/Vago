import Foundation
import simd

/// 两地之间沿地球表面最短路线的线。航线从地面升起成弧线，火车路线贴着地面。
struct GlobeArc: Equatable {
    static let groundRadius = 1.0015

    let start: SIMD3<Double>
    let end: SIMD3<Double>
    // 两端与球心连线的夹角，单位为弧度。
    let angle: Double
    // 为 true 时整条线贴着地面，不升起。
    let isGrounded: Bool

    /// 两端相同或几乎在地球正对面时，路线方向不确定，返回 nil。
    init?(from start: SIMD3<Double>, to end: SIMD3<Double>, isGrounded: Bool = false) {
        let angle = GlobePosition.angle(start, end)
        guard angle > 0.0001, angle < 179.5 * .pi / 180 else { return nil }
        self.start = start
        self.end = end
        self.angle = angle
        self.isGrounded = isGrounded
    }

    /// 弧线最高点离地面的高度。放大后降低，保证相机始终在弧线上方。
    func peakHeight(cameraAltitude: Double) -> Double {
        isGrounded ? 0 : min(0.35 * angle, 0.45, 0.4 * cameraAltitude)
    }

    /// 定位到这条航线时需要看见的位置，按完整高度计算。
    var framingPoints: [SIMD3<Double>] { points(cameraAltitude: GlobeCamera.altitudeRange.upperBound) }

    /// progress 从 0 到 1，对应从出发地到目的地。
    func point(at progress: Double, cameraAltitude: Double) -> SIMD3<Double> {
        let direction = (sin((1 - progress) * angle) * start + sin(progress * angle) * end) / sin(angle)
        let radius = Self.groundRadius + peakHeight(cameraAltitude: cameraAltitude) * sin(.pi * progress)
        return simd_normalize(direction) * radius
    }

    func points(cameraAltitude: Double) -> [SIMD3<Double>] {
        let count = max(24, Int((angle * 180 / .pi / 1.5).rounded(.up)))
        return (0...count).map { point(at: Double($0) / Double(count), cameraAltitude: cameraAltitude) }
    }
}

/// 一组细管的三角形网格，多条航线可以放在同一个网格中一次画出。
struct GlobeTubeMesh {
    private static let sideCount = 8

    private(set) var positions: [SIMD3<Float>] = []
    private(set) var normals: [SIMD3<Float>] = []
    private(set) var triangles: [UInt32] = []

    mutating func addTube(along points: [SIMD3<Double>], radius: Double) {
        guard points.count > 1 else { return }
        let sides = Self.sideCount
        let base = UInt32(positions.count)
        // 整条弧线在同一个平面内，用这个平面的法线作为截面方向，管子不会扭转。
        let planeNormal = simd_normalize(simd_cross(points[0], points[points.count - 1]))
        for (index, point) in points.enumerated() {
            let tangent = simd_normalize(points[min(index + 1, points.count - 1)] - points[max(index - 1, 0)])
            let second = simd_cross(tangent, planeNormal)
            for side in 0..<sides {
                let angle = 2 * .pi * Double(side) / Double(sides)
                let normal = cos(angle) * planeNormal + sin(angle) * second
                positions.append(SIMD3<Float>(point + normal * radius))
                normals.append(SIMD3<Float>(normal))
            }
        }
        for ring in 0..<(points.count - 1) {
            for side in 0..<sides {
                let next = (side + 1) % sides
                let a = base + UInt32(ring * sides + side)
                let b = base + UInt32(ring * sides + next)
                let c = a + UInt32(sides)
                let d = b + UInt32(sides)
                // 从管子外面看为逆时针，正面朝外。
                triangles += [a, b, c, b, d, c]
            }
        }
    }
}
