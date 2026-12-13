import Foundation
import simd

/// 地球上到过的位置。按缩放级别提前合并好，地球视图只需选择其中一级。
struct GlobePlaces: Equatable, Sendable {
    static let levelCount = 6
    // 放到最大时合并方格的边长，约为屏幕上的 3 pt；每缩小一级加倍。
    private static let smallestCellMeters = 2_850.0

    // 内容不变时编号不变，地球不需要重新绘制。
    private let id = UUID()
    // 合并前的 1 公里位置数量。
    let count: Int
    // 第 0 级用于放到最大时，每一项是从球心指向该位置的方向。
    let levels: [[SIMD3<Double>]]

    init(_ places: [FootprintDaySummary.Place]) {
        count = places.count
        levels = (0..<Self.levelCount).map { level in
            let grid = FootprintGrid(size: Self.smallestCellMeters * pow(2, Double(level)))
            var merged: [Int64: FootprintDaySummary.Place] = [:]
            for place in places {
                let cell = grid.cell(latitude: place.latitude, longitude: place.longitude)
                if merged[cell]?.add(place) == nil { merged[cell] = place }
            }
            return merged.sorted { $0.key < $1.key }.map {
                GlobePosition.direction(latitude: $0.value.latitude, longitude: $0.value.longitude)
            }
        }
    }

    static func == (lhs: GlobePlaces, rhs: GlobePlaces) -> Bool { lhs.id == rhs.id }

    /// 相机高度对应的级别，高度每增加一倍进入下一级。
    static func level(cameraAltitude: Double) -> Int {
        let level = log2(cameraAltitude / GlobeCamera.altitudeRange.lowerBound).rounded(.down)
        return min(max(Int(level), 0), levelCount - 1)
    }

    /// 转到能看见全部位置时使用的点，中间一级已经足够准确。
    var framingPoints: [SIMD3<Double>] { levels[2].map { $0 * GlobeArc.groundRadius } }
}

/// 许多贴近地面的小圆片组成的网格，一次画出。
struct GlobeDiscMesh {
    private static let sideCount = 8

    private(set) var positions: [SIMD3<Float>] = []
    private(set) var normals: [SIMD3<Float>] = []
    private(set) var triangles: [UInt32] = []

    /// radius 以地球半径为 1。
    init(directions: [SIMD3<Double>], radius: Double) {
        let sides = Self.sideCount
        positions.reserveCapacity(directions.count * sides)
        normals.reserveCapacity(directions.count * sides)
        for direction in directions {
            let base = UInt32(positions.count)
            // 两极附近换一个参考方向，避免与圆片的朝向平行。
            let reference: SIMD3<Double> = abs(direction.y) < 0.9 ? [0, 1, 0] : [1, 0, 0]
            let right = simd_normalize(simd_cross(reference, direction))
            let up = simd_cross(direction, right)
            for side in 0..<sides {
                let angle = 2 * .pi * Double(side) / Double(sides)
                let edge = direction * GlobeArc.groundRadius + (cos(angle) * right + sin(angle) * up) * radius
                positions.append(SIMD3<Float>(edge))
                normals.append(SIMD3<Float>(direction))
            }
            // 从地球外面看为逆时针，正面朝外。
            for side in 1..<(sides - 1) { triangles += [base, base + UInt32(side), base + UInt32(side + 1)] }
        }
    }
}
