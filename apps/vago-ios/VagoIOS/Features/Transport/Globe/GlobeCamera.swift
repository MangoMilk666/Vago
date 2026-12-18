import CoreGraphics
import Foundation
import simd

/// 经纬度与球面方向的换算。地球半径为 1，y 轴指向北极，经度 0 度在 +z，东经 90 度在 +x，
/// 与 Tools/build_land_mesh.py 生成的陆地网格一致。
enum GlobePosition {
    static func direction(latitude: Double, longitude: Double) -> SIMD3<Double> {
        let lat = latitude * .pi / 180
        let lon = longitude * .pi / 180
        return SIMD3(cos(lat) * sin(lon), sin(lat), cos(lat) * cos(lon))
    }

    static func latitude(of direction: SIMD3<Double>) -> Double {
        asin(min(max(simd_normalize(direction).y, -1), 1)) * 180 / .pi
    }

    static func longitude(of direction: SIMD3<Double>) -> Double {
        atan2(direction.x, direction.z) * 180 / .pi
    }

    /// 两个方向的夹角，单位为弧度。用 atan2 计算，很近和接近正对面的两点也准确。
    static func angle(_ lhs: SIMD3<Double>, _ rhs: SIMD3<Double>) -> Double {
        atan2(simd_length(simd_cross(lhs, rhs)), simd_dot(lhs, rhs))
    }
}

/// 地球画面的尺寸。size 是整个画布，visibleSize 是没有被面板遮住的部分，地球始终以它的中心为中心。
struct GlobeViewport: Equatable {
    static let fieldOfView = 40.0 * Double.pi / 180

    var size: CGSize
    var visibleSize: CGSize

    /// 可见部分较短的一边。视角按这条边计算，所以面板升高时地球会随之缩小。
    var reference: Double { max(min(visibleSize.width, visibleSize.height), 1) }
    /// 离相机 1 个单位处，1 个单位的长度在屏幕上占多少 pt。
    var focalLength: Double { reference / 2 / tan(Self.fieldOfView / 2) }
    /// 整个画布高度对应的视角，供 RealityKit 相机使用。
    var verticalFieldOfView: Double { 2 * atan(Double(max(size.height, 1)) / 2 / focalLength) }
}

/// 一个页面允许放大到什么程度。高度以地球半径为 1。
struct GlobeZoom: Equatable {
    // 相机最低离地多高。
    let minimumAltitude: Double
    // 转到某条路线或某组位置时最低降到多高，保留周围的海岸线作为参照。
    let minimumFitAltitude: Double

    /// “飞行”和“统计”页面：最低约 510 km。
    static let standard = GlobeZoom(minimumAltitude: 0.08, minimumFitAltitude: 0.25)
    /// “火车”页面：最低约 130 km，画面较短一边约覆盖 90 km，能看清城市之间的路线。
    static let ground = GlobeZoom(minimumAltitude: 0.02, minimumFitAltitude: 0.06)
}

/// 地球的视角：相机始终朝向球心，北方朝上。
struct GlobeCamera: Equatable {
    // “飞行”和“统计”页面的高度范围；“火车”页面的最低高度见 GlobeZoom.ground。
    static let altitudeRange = GlobeZoom.standard.minimumAltitude...3.5
    static let latitudeRange = -85.0...85.0

    var latitude: Double
    var longitude: Double
    // 相机离地面的高度，以地球半径为 1。
    var altitude: Double
    let zoom: GlobeZoom

    init(latitude: Double, longitude: Double, altitude: Double = 2.6, zoom: GlobeZoom = .standard) {
        self.zoom = zoom
        self.latitude = Self.clamp(latitude, Self.latitudeRange)
        self.longitude = Self.wrap(longitude)
        self.altitude = Self.clamp(altitude, zoom.minimumAltitude...Self.altitudeRange.upperBound)
    }

    var distance: Double { 1 + altitude }
    var direction: SIMD3<Double> { GlobePosition.direction(latitude: latitude, longitude: longitude) }
    var position: SIMD3<Double> { direction * distance }

    // 相机的右方和上方。纬度不会到 90 度，所以右方始终有定义。
    var right: SIMD3<Double> {
        let lon = longitude * .pi / 180
        return SIMD3(cos(lon), 0, -sin(lon))
    }
    var up: SIMD3<Double> { simd_cross(direction, right) }

    /// 画面中心的地面上，1 pt 对应的长度。
    func lengthPerPoint(in viewport: GlobeViewport) -> Double { altitude / viewport.focalLength }

    // MARK: - 操作

    /// 按手指移动的距离旋转，画面中心的地面跟随手指。
    func rotated(by translation: CGSize, in viewport: GlobeViewport) -> GlobeCamera {
        let scale = lengthPerPoint(in: viewport) * 180 / .pi
        // 高纬度的经线更密，需要转过更多经度；限制倍数，避免两极附近转得过快。
        let longitudeScale = scale / max(cos(latitude * .pi / 180), 0.2)
        return GlobeCamera(
            latitude: latitude + translation.height * scale,
            longitude: longitude - translation.width * longitudeScale,
            altitude: altitude, zoom: zoom
        )
    }

    /// scale 大于 1 时放大。
    func zoomed(by scale: Double) -> GlobeCamera {
        GlobeCamera(latitude: latitude, longitude: longitude, altitude: altitude / max(scale, 0.01), zoom: zoom)
    }

    /// 转到能看见全部位置的视角；没有位置时返回 nil。
    static func fitting(_ points: [SIMD3<Double>], zoom: GlobeZoom = .standard) -> GlobeCamera? {
        let directions = points.map { simd_normalize($0) }
        guard let first = directions.first else { return nil }
        let sum = directions.reduce(SIMD3<Double>(), +)
        // 如果位置分散在地球两侧，平均方向没有意义，改为对准第一个位置。
        let center = simd_length(sum) > 0.1 ? simd_normalize(sum) : first
        let spread = directions.map { GlobePosition.angle(center, $0) }.max()! * 180 / .pi
        // 从正上方看，弧线几乎是直的，所以从偏南的方向看，让弧线向上拱起。
        // 范围越大偏得越少，超过 75 度时不偏，避免把边缘的位置转到背面。
        let tilt = min(1.2 * spread, 25, max(75 - spread, 0))
        let camera = GlobeCamera(
            latitude: GlobePosition.latitude(of: center) - tilt, longitude: GlobePosition.longitude(of: center)
        )
        // 内容最多占可见范围的 75%，四周留出机场文字的位置。
        let halfView = tan(GlobeViewport.fieldOfView / 2) * 0.75
        let distance = points.map { point in
            let height = simd_dot(point, camera.direction)
            // 背面的位置怎样拉远都看不到，按球体边缘计算。
            return max(height, 0) + simd_length(point - height * camera.direction) / halfView
        }.max()!
        return GlobeCamera(
            latitude: camera.latitude, longitude: camera.longitude,
            // 单个位置或很短的路线不放到最大，保留周围的海岸线作为参照。
            altitude: max(distance - 1, zoom.minimumFitAltitude), zoom: zoom
        )
    }

    /// 从当前视角过渡到另一个视角，progress 从 0 到 1。经度走较短的一侧。
    func interpolated(to target: GlobeCamera, progress: Double) -> GlobeCamera {
        GlobeCamera(
            latitude: latitude + (target.latitude - latitude) * progress,
            longitude: longitude + Self.wrap(target.longitude - longitude) * progress,
            altitude: altitude * pow(target.altitude / altitude, progress), zoom: target.zoom
        )
    }

    // MARK: - 投影

    /// 空间中的点在画布上的位置；被地球挡住或在相机后方时返回 nil。
    func project(_ point: SIMD3<Double>, in viewport: GlobeViewport) -> CGPoint? {
        guard isVisible(point) else { return nil }
        let offset = point - position
        let depth = -simd_dot(offset, direction)
        guard depth > 0 else { return nil }
        let scale = viewport.focalLength / depth
        return CGPoint(
            x: viewport.size.width / 2 + simd_dot(offset, right) * scale,
            y: viewport.size.height / 2 - simd_dot(offset, up) * scale
        )
    }

    /// 判断相机与这个点之间是否没有被地球挡住。
    func isVisible(_ point: SIMD3<Double>) -> Bool {
        let ray = point - position
        // 视线上离球心最近的位置。
        let t = min(max(-simd_dot(position, ray) / simd_length_squared(ray), 0), 1)
        // 稍小于 1，避免贴近地面的机场被判断为遮挡。
        return t == 1 || simd_length(position + ray * t) > 0.9995
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// 把经度换到 -180 到 180 度之间。
    private static func wrap(_ longitude: Double) -> Double {
        longitude - 360 * ((longitude + 180) / 360).rounded(.down)
    }
}
