import SwiftUI
import UIKit
import simd

/// 页面要求地球转到某处或缩放。每次要求使用新的 id，内容相同也会再次执行。
struct GlobeCommand: Equatable {
    enum Action: Equatable {
        // 转到能看见全部位置的视角。
        case fit([SIMD3<Double>])
        // 大于 1 为放大。
        case zoom(Double)
        // 对准指定经度的赤道，用于没有航班的时候。
        case longitude(Double)
    }

    let id: Int
    let action: Action
    var isAnimated = true
}

/// 可旋转、可缩放的地球。只接收要显示的内容，不读取数据库，也不访问网络。
struct GlobeView: UIViewRepresentable {
    let content: GlobeContent
    // 画布中没有被面板遮住的大小。
    let visibleSize: CGSize
    let command: GlobeCommand
    let isPaused: Bool
    let onTap: (GlobeHit?) -> Void

    func makeUIView(context: Context) -> GlobeSceneView { GlobeSceneView() }

    func updateUIView(_ view: GlobeSceneView, context: Context) {
        view.onTap = onTap
        view.visibleSize = visibleSize
        view.content = content
        view.isPaused = isPaused
        view.perform(command)
    }
}

struct GlobeContent: Equatable {
    var routes: [FlightRoute] = []
    var airports: [FlightAirport] = []
    // 选中的航线，或经过选中机场的全部航线；为空时没有选中。
    var highlightedRouteIDs: Set<String> = []
    var highlightedCodes: Set<String> = []
    // 选中航班的弧线，亮点沿它从出发地移动到目的地。
    var animatedArc: GlobeArc?
    var accent = Color.white
    // “统计”页面显示的到过的位置，为空时不显示；颜色同样使用 accent。
    var places: GlobePlaces?
    var palette = GlobePalette.night
}

enum GlobeHit: Equatable {
    case airport(String)
    case route(String)

    /// 手指附近的机场或航线。航线的两端总是机场，所以先判断机场。
    static func at(
        _ location: CGPoint, content: GlobeContent, camera: GlobeCamera, viewport: GlobeViewport
    ) -> GlobeHit? {
        let airports = content.airports.compactMap { airport in
            camera.project(airport.direction * GlobeArc.groundRadius, in: viewport).map {
                (code: airport.code, distance: hypot($0.x - location.x, $0.y - location.y))
            }
        }
        if let nearest = airports.min(by: { $0.distance < $1.distance }), nearest.distance <= 16 {
            return .airport(nearest.code)
        }
        let routes = content.routes.map { route in
            let points = route.arc.points(cameraAltitude: camera.altitude).map { camera.project($0, in: viewport) }
            // 只比较两端都能看见的小段。
            let distance = zip(points, points.dropFirst()).compactMap { start, end -> Double? in
                guard let start, let end else { return nil }
                return Self.distance(from: location, toSegment: start, end)
            }.min() ?? .infinity
            return (id: route.id, distance: distance)
        }
        guard let nearest = routes.min(by: { $0.distance < $1.distance }), nearest.distance <= 22 else { return nil }
        return .route(nearest.id)
    }

    private static func distance(from point: CGPoint, toSegment start: CGPoint, _ end: CGPoint) -> Double {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        let t = lengthSquared > 0
            ? min(max(((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSquared, 0), 1) : 0
        return hypot(start.x + t * dx - point.x, start.y + t * dy - point.y)
    }
}
