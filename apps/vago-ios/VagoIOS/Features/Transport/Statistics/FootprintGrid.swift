import CoreLocation
import Foundation

/// 把地球表面划分成边长接近 size 米的方格。每一行的高度相同，列数按所在纬度决定，各行方格的面积接近。
struct FootprintGrid: Sendable {
    static let earthRadius = 6_371_000.0

    // 计算探索面积，每格 0.01 平方公里。
    static let block = FootprintGrid(size: 100)
    // 地球上的位置。
    static let place = FootprintGrid(size: 1_000)
    // 等级中的“新区域”。
    static let area = FootprintGrid(size: 10_000)

    let size: Double

    /// 坐标所在方格的编号，高 32 位是行，低 32 位是列。坐标必须有效。
    func cell(latitude: Double, longitude: Double) -> Int64 {
        let row = ((latitude + 90) * .pi / 180 * Self.earthRadius / size).rounded(.down)
        let middleLatitude = (row + 0.5) * size / Self.earthRadius - .pi / 2
        let columns = max((2 * .pi * Self.earthRadius * cos(middleLatitude) / size).rounded(), 1)
        // 180 度和 -180 度是同一条经线，取小数部分后属于同一列。
        let turn = (longitude + 180) / 360
        let column = min(((turn - turn.rounded(.down)) * columns).rounded(.down), columns - 1)
        return Int64(row) << 32 | Int64(column)
    }

    func cell(_ coordinate: CLLocationCoordinate2D) -> Int64 {
        cell(latitude: coordinate.latitude, longitude: coordinate.longitude)
    }

    /// 两个坐标沿地球表面的最短距离，单位米。
    static func meters(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) -> Double {
        let radians = Double.pi / 180
        let latitude = sin((end.latitude - start.latitude) * radians / 2)
        let longitude = sin((end.longitude - start.longitude) * radians / 2)
        let h = latitude * latitude
            + cos(start.latitude * radians) * cos(end.latitude * radians) * longitude * longitude
        return 2 * earthRadius * asin(min(h.squareRoot(), 1))
    }

    static func meters(along coordinates: [CLLocationCoordinate2D]) -> Double {
        zip(coordinates, coordinates.dropFirst()).reduce(0) { $0 + meters(from: $1.0, to: $1.1) }
    }
}
