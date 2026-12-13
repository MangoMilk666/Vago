import MapKit
import UIKit

/// 行程中全部 GPS 点的位置。地图在后台线程分块绘制，主线程又会加入新点，因此读写都要加锁。
final class FootprintDotIndex: @unchecked Sendable {
    /// 合并后的一个圆点：所在方格中最早的点的位置，以及方格内点的数量。
    struct Dot {
        let point: MKMapPoint
        var count: Int
    }

    // 落在同一个 1.5 pt 方格内的点画在一起也分不开，合并成一个。
    private static let cellSizePoints = 1.5
    // 每块包含 128 × 128 个方格，绘制时只查看与画面重叠的块。
    private static let cellsPerBlock = 128.0

    private struct Cell: Hashable {
        let x: Int
        let y: Int
    }

    /// 某个缩放级别下的合并结果，先按块再按方格查找。
    private struct Level {
        let cellSize: Double
        var blocks: [Cell: [Cell: Dot]] = [:]

        mutating func add(_ point: MKMapPoint) {
            let blockSize = cellSize * cellsPerBlock
            let block = Cell(x: Int(floor(point.x / blockSize)), y: Int(floor(point.y / blockSize)))
            let cell = Cell(x: Int(floor(point.x / cellSize)), y: Int(floor(point.y / cellSize)))
            blocks[block, default: [:]][cell, default: Dot(point: point, count: 0)].count += 1
        }
    }

    private let lock = NSLock()
    private var points: [MKMapPoint] = []
    private var levels: [Int: Level] = [:]

    var allPoints: [MKMapPoint] { lock.withLock { points } }
    var count: Int { lock.withLock { points.count } }

    func append(_ newPoints: [MKMapPoint]) {
        lock.withLock {
            points += newPoints
            // 先取出全部级别再修改，否则循环期间每次修改都会复制整个字典。
            for zoom in Array(levels.keys) {
                for point in newPoints { levels[zoom]!.add(point) }
            }
        }
    }

    /// 从第 index 个点开始，后来加入的点所在的范围；没有新点时为空。
    func bounds(from index: Int) -> MKMapRect? {
        FootprintMapBounds.rect(around: lock.withLock { Array(points.dropFirst(index)) })
    }

    /// 指定范围内的圆点。zoom 是每个地图单位对应多少屏幕点，以 2 为底的对数。
    func dots(in rect: MKMapRect, zoom: Int) -> [Dot] {
        lock.withLock {
            let level = level(for: zoom)
            let blockSize = level.cellSize * Self.cellsPerBlock
            let columns = Int(floor(rect.minX / blockSize))...Int(floor(rect.maxX / blockSize))
            let rows = Int(floor(rect.minY / blockSize))...Int(floor(rect.maxY / blockSize))
            var result: [Dot] = []
            // 如果范围内的块比有点的块还多，直接检查有点的块，避免逐个查看大量空白块。
            if columns.count * rows.count > level.blocks.count {
                for (block, dots) in level.blocks where columns.contains(block.x) && rows.contains(block.y) {
                    result += dots.values.filter { rect.contains($0.point) }
                }
            } else {
                for x in columns {
                    for y in rows {
                        guard let dots = level.blocks[Cell(x: x, y: y)] else { continue }
                        result += dots.values.filter { rect.contains($0.point) }
                    }
                }
            }
            return result
        }
    }

    private func level(for zoom: Int) -> Level {
        if let level = levels[zoom] { return level }
        var level = Level(cellSize: Self.cellSizePoints / pow(2, Double(zoom)))
        for point in points { level.add(point) }
        levels[zoom] = level
        return level
    }
}

/// 把全部位置合成一个地图图层，避免为每个点各建一个地图元素。
final class FootprintDotOverlay: NSObject, MKOverlay {
    let dots: FootprintDotIndex
    let color: UIColor
    // 新点可能出现在任何地方，因此范围固定为整张地图。
    let boundingMapRect = MKMapRect.world
    let coordinate = CLLocationCoordinate2D(latitude: 0, longitude: 0)

    init(dots: FootprintDotIndex, color: UIColor) {
        self.dots = dots
        self.color = color
    }
}

final class FootprintDotRenderer: MKOverlayRenderer {
    static let diameterPoints = 3.0

    private let dots: FootprintDotIndex
    private let color: CGColor

    init(_ overlay: FootprintDotOverlay) {
        dots = overlay.dots
        color = overlay.color.cgColor
        super.init(overlay: overlay)
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        // zoomScale 只取 2 的幂，是实际比例的 1–2 倍。除以 √2 取中间值，圆点在屏幕上为 2.1–4.2 pt。
        let pointScale = Double(zoomScale) / 2.0.squareRoot()
        let diameter = Self.diameterPoints / pointScale
        // 多取半个圆点的宽度，圆点跨过分块边界时两边都画。
        let visible = dots.dots(
            in: mapRect.insetBy(dx: -diameter / 2, dy: -diameter / 2), zoom: Int(log2(Double(zoomScale)).rounded())
        )
        // 颜色深浅相同的圆点一次填完，它们互相重叠时不会再加深。
        for (level, dots) in Dictionary(grouping: visible, by: { Self.opacityLevel(count: $0.count) })
            .sorted(by: { $0.key < $1.key }) {
            for dot in dots {
                let center = point(for: dot.point)
                context.addEllipse(in: CGRect(
                    x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter
                ))
            }
            context.setFillColor(color.copy(alpha: 0.35 + 0.15 * Double(level))!)
            context.fillPath()
        }
    }

    /// 同一位置的点每多一倍，颜色加深一档，共 5 档。
    static func opacityLevel(count: Int) -> Int {
        min(4, Int(log2(Double(max(1, count)))))
    }
}
