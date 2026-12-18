import RealityKit
import SwiftUI
import UIKit
import simd

/// 地球画面：RealityKit 绘制球体、路线和机场或车站，它们的文字是叠加在上面的普通标签。
/// 内容和视角都没有变化时，不做任何更新。
final class GlobeSceneView: UIView {
    var onTap: (GlobeHit?) -> Void = { _ in }

    var content = GlobeContent() {
        didSet {
            if content.palette != oldValue.palette { applyPalette() }
            if content.zoom != camera.zoom {
                // 换到不同缩放范围的页面时，按新范围限制当前高度。
                transition = nil
                camera = GlobeCamera(
                    latitude: camera.latitude, longitude: camera.longitude, altitude: camera.altitude, zoom: content.zoom
                )
            }
            if content != oldValue { contentChanged() }
        }
    }
    var visibleSize = CGSize.zero {
        didSet { if visibleSize != oldValue { viewportChanged() } }
    }
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            arView.isHidden = isPaused
            updateDisplayLink()
        }
    }

    private(set) var camera = GlobeCamera(latitude: 20, longitude: 0)
    private var viewport: GlobeViewport { GlobeViewport(size: bounds.size, visibleSize: visibleSize) }

    private let arView = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    private let cameraEntity = PerspectiveCamera()
    private let light = DirectionalLight()
    private let ocean = GlobeModels.ocean()
    private let land = GlobeModels.land()
    private let glow = GlobeModels.glow()
    private let routeRoot = Entity()
    private let stopRoot = Entity()
    private let placeRoot = Entity()
    // 已经生成过的圆点，再次缩放到同一级时直接使用。
    private var placeModels: [RouteLevel: ModelEntity] = [:]
    private let movingDot = GlobeModels.movingDot()
    private let labelLayer = UIView()
    private var labels: [String: UILabel] = [:]

    // 生成航线时的视角等级，缩放超过一级才重新生成。
    private var routeLevel: RouteLevel?
    private var lastCommandID: Int?

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    // 松手后的旋转速度，单位为 pt/秒。
    private var velocity = CGSize.zero
    private var transition: (from: GlobeCamera, to: GlobeCamera, elapsed: Double)?
    private var dotProgress = 0.0

    init() {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .image
        arView.environment.background = .color(.clear)
        arView.backgroundColor = .clear
        arView.isOpaque = false
        arView.renderOptions = [
            .disableMotionBlur, .disableDepthOfField, .disableHDR, .disableCameraGrain,
            .disableAREnvironmentLighting, .disableGroundingShadows, .disablePersonOcclusion, .disableFaceMesh,
        ]
        labelLayer.isUserInteractionEnabled = false
        addSubview(arView)
        addSubview(labelLayer)

        let anchor = AnchorEntity(world: .zero)
        movingDot.isEnabled = false
        for entity in [ocean, land, glow, light, cameraEntity, routeRoot, stopRoot, placeRoot, movingDot] {
            anchor.addChild(entity)
        }
        arView.scene.addAnchor(anchor)
        applyPalette()
        addGestures()
    }

    /// 日间和夜间模式切换时只更换颜色和光照，不重新生成网格。
    private func applyPalette() {
        let palette = content.palette
        ocean.model!.materials = [
            GlobeModels.surfaceMaterial(palette.ocean, brightness: palette.surfaceBrightness),
        ]
        land.model!.materials = [
            GlobeModels.surfaceMaterial(palette.land, brightness: palette.surfaceBrightness),
        ]
        glow.isEnabled = palette.glow != nil
        if let color = palette.glow { glow.model!.materials = [GlobeModels.glowMaterial(color)] }
        movingDot.model!.materials = [UnlitMaterial(color: palette.movingDot)]
        light.light.intensity = palette.lightIntensity
        arView.environment.lighting.intensityExponent = palette.ambientExponent
        for label in labels.values { applyPalette(to: label) }
    }

    private func applyPalette(to label: UILabel) {
        label.textColor = content.palette.label
        label.shadowColor = content.palette.labelShadow
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("地球只在代码中创建") }

    override func layoutSubviews() {
        super.layoutSubviews()
        arView.frame = bounds
        labelLayer.frame = bounds
        viewportChanged()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDisplayLink()
    }

    // MARK: - 视角

    func perform(_ command: GlobeCommand) {
        // SwiftUI 每次刷新都会传入最近一次的要求，已经执行过的不再执行。
        guard command.id != lastCommandID else { return }
        lastCommandID = command.id
        let target: GlobeCamera? = switch command.action {
        case let .fit(points): GlobeCamera.fitting(points, zoom: content.zoom)
        case let .zoom(scale): (transition?.to ?? camera).zoomed(by: scale)
        case let .longitude(longitude): GlobeCamera(latitude: 20, longitude: longitude, zoom: content.zoom)
        }
        if let target { move(to: target, isAnimated: command.isAnimated) }
    }

    private func move(to target: GlobeCamera, isAnimated: Bool) {
        velocity = .zero
        if isAnimated, !UIAccessibility.isReduceMotionEnabled, window != nil {
            transition = (camera, target, 0)
            updateDisplayLink()
        } else {
            transition = nil
            move(to: target)
        }
    }

    private func move(to camera: GlobeCamera) {
        self.camera = camera
        cameraChanged()
    }

    private func viewportChanged() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        cameraEntity.camera.fieldOfViewInDegrees = Float(viewport.verticalFieldOfView * 180 / .pi)
        cameraChanged()
    }

    private func cameraChanged() {
        guard bounds.width > 0, bounds.height > 0, visibleSize.width > 0 else { return }
        let position = SIMD3<Float>(camera.position)
        // 航线最高点离相机至少还有高度的 60%，近平面不会切到它。
        cameraEntity.camera.near = Float(camera.altitude * 0.2)
        cameraEntity.camera.far = Float(camera.distance + 2)
        cameraEntity.look(at: .zero, from: position, upVector: SIMD3<Float>(camera.up), relativeTo: nil)
        // 光线从相机左上方照来。
        let lightPosition = camera.direction + 0.7 * camera.up - 0.8 * camera.right
        light.look(at: .zero, from: SIMD3<Float>(lightPosition), upVector: SIMD3<Float>(camera.up), relativeTo: nil)
        // 光晕始终朝向相机，大小与看到的球体边缘一致。
        glow.orientation = cameraEntity.orientation
        glow.scale = SIMD3(repeating: Float(camera.distance / (camera.distance * camera.distance - 1).squareRoot()))

        let unit = camera.lengthPerPoint(in: viewport)
        for stop in stopRoot.children { stop.scale = SIMD3(repeating: Float(unit)) }
        movingDot.scale = SIMD3(repeating: Float(unit))
        if RouteLevel(camera: camera, unit: unit) != routeLevel { rebuildRoutes() }
        layoutLabels()
    }

    // MARK: - 路线和机场、车站

    /// 高度和线宽每变化 √2 倍才进入下一级，同一级内的小幅缩放不重新生成航线。
    private struct RouteLevel: Hashable {
        private let altitudeStep: Int
        private let unitStep: Int

        init(camera: GlobeCamera, unit: Double) {
            altitudeStep = Int((log2(camera.altitude) * 2).rounded(.down))
            unitStep = Int((log2(unit) * 2).rounded())
        }

        // 取这一级中最低的高度，保证相机始终在弧线上方。
        var altitude: Double { pow(2, Double(altitudeStep) / 2) }
        var unit: Double { pow(2, Double(unitStep) / 2) }
    }

    private func contentChanged() {
        rebuildStops()
        placeModels = [:]
        // 视角可能还没有确定，此时由 cameraChanged 生成。
        routeLevel = nil
        dotProgress = 0
        movingDot.isEnabled = false
        cameraChanged()
        updateDisplayLink()
        let (route, stop) = content.mode == .flight ? ("航线", "机场") : ("路线", "车站")
        accessibilityLabel = content.places.map { "地球，到过 \($0.count) 个位置" }
            ?? "地球，\(content.routes.count) 条\(route)，\(content.stops.count) 个\(stop)"
    }

    /// 显示当前缩放级别的圆点，直径在屏幕上约为 4 pt。
    private func showPlaces(at level: RouteLevel) {
        placeRoot.children.removeAll()
        guard let places = content.places, places.count > 0 else { return }
        if placeModels[level] == nil {
            let directions = places.levels[GlobePlaces.level(cameraAltitude: level.altitude)]
            placeModels[level] = GlobeModels.places(
                GlobeDiscMesh(directions: directions, radius: 2 * level.unit), color: UIColor(content.accent)
            )
        }
        placeRoot.addChild(placeModels[level]!)
    }

    private func rebuildRoutes() {
        let level = RouteLevel(camera: camera, unit: camera.lengthPerPoint(in: viewport))
        routeLevel = level
        showPlaces(at: level)
        routeRoot.children.removeAll()
        let hasHighlight = !content.highlightedRouteIDs.isEmpty
        // 透明度相同的航线合并成一个网格。
        var meshes: [Float: GlobeTubeMesh] = [:]
        for route in content.routes {
            let isHighlighted = content.highlightedRouteIDs.contains(route.id)
            let opacity: Float = isHighlighted ? 1 : hasHighlight ? 0.25 : route.isUpcoming ? 0.45 : 1
            let width = isHighlighted ? max(route.lineWidth, 3.5) : route.lineWidth
            meshes[opacity, default: GlobeTubeMesh()].addTube(
                along: route.arc.points(cameraAltitude: level.altitude), radius: width / 2 * level.unit
            )
        }
        for (opacity, mesh) in meshes {
            routeRoot.addChild(GlobeModels.routes(
                mesh, color: UIColor(content.accent), opacity: opacity, fadedBase: content.palette.fadedRouteBase
            ))
        }
        updateMovingDot()
    }

    private func rebuildStops() {
        stopRoot.children.removeAll()
        let names = Set(content.stops.map(\.name))
        for (name, label) in labels where !names.contains(name) {
            label.removeFromSuperview()
            labels[name] = nil
        }
        for stop in content.stops {
            stopRoot.addChild(GlobeModels.stop(direction: stop.direction, color: UIColor(content.accent)))
            if labels[stop.name] == nil { labels[stop.name] = makeLabel() }
            labels[stop.name]!.text = stop.label
        }
    }

    private func makeLabel() -> UILabel {
        let label = UILabel()
        label.font = UIFontMetrics(forTextStyle: .caption1)
            .scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .semibold), maximumPointSize: 24)
        label.adjustsFontForContentSizeCategory = true
        applyPalette(to: label)
        label.shadowOffset = CGSize(width: 0, height: 1)
        labelLayer.addSubview(label)
        return label
    }

    /// 文字放在机场或车站右侧，重叠时只保留更重要的：先是选中路线的两端，再是次数较多的。
    private func layoutLabels() {
        let selected = content.stops.filter { content.highlightedStopNames.contains($0.name) }
        let others = content.stops.filter { !content.highlightedStopNames.contains($0.name) }
        var occupied: [CGRect] = []
        for stop in selected + others {
            guard let label = labels[stop.name] else { continue }
            guard let point = camera.project(stop.direction * GlobeArc.groundRadius, in: viewport) else {
                label.isHidden = true
                continue
            }
            let size = label.intrinsicContentSize
            let frame = CGRect(x: point.x + 8, y: point.y - size.height / 2, width: size.width, height: size.height)
            label.isHidden = occupied.contains { $0.intersects(frame) }
            if !label.isHidden {
                label.frame = frame
                occupied.append(frame.insetBy(dx: -4, dy: -2))
            }
        }
    }

    private func updateMovingDot() {
        guard let arc = content.animatedArc, let routeLevel, !UIAccessibility.isReduceMotionEnabled else {
            movingDot.isEnabled = false
            return
        }
        movingDot.position = SIMD3<Float>(arc.point(at: dotProgress, cameraAltitude: routeLevel.altitude))
        movingDot.isEnabled = true
    }

    // MARK: - 动画

    /// 判断是否有需要逐帧更新的内容。
    private var needsFrames: Bool {
        velocity != .zero || transition != nil
            || (content.animatedArc != nil && !UIAccessibility.isReduceMotionEnabled)
    }

    private func updateDisplayLink() {
        guard needsFrames, !isPaused, window != nil else {
            displayLink?.invalidate()
            displayLink = nil
            lastTimestamp = nil
            return
        }
        guard displayLink == nil else { return }
        // CADisplayLink 会强引用目标，用中间对象避免视图无法释放。
        let link = CADisplayLink(target: FrameTarget(self), selector: #selector(FrameTarget.step))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private final class FrameTarget: NSObject {
        private weak var view: GlobeSceneView?
        init(_ view: GlobeSceneView) { self.view = view }
        @MainActor @objc func step(_ link: CADisplayLink) { view?.step(link) }
    }

    private func step(_ link: CADisplayLink) {
        // 从后台返回时两帧间隔很长，按最多 0.1 秒计算。
        let elapsed = min(lastTimestamp.map { link.timestamp - $0 } ?? 0, 0.1)
        lastTimestamp = link.timestamp
        if var current = transition {
            current.elapsed += elapsed
            let t = min(current.elapsed / 0.8, 1)
            transition = t < 1 ? current : nil
            // 开始和结束时较慢。
            move(to: current.from.interpolated(to: current.to, progress: t * t * (3 - 2 * t)))
        } else if velocity != .zero {
            move(to: camera.rotated(
                by: CGSize(width: velocity.width * elapsed, height: velocity.height * elapsed), in: viewport
            ))
            let decay = exp(-4 * elapsed)
            velocity = CGSize(width: velocity.width * decay, height: velocity.height * decay)
            if hypot(velocity.width, velocity.height) < 15 { velocity = .zero }
        }
        if content.animatedArc != nil {
            dotProgress = (dotProgress + elapsed / 2.4).truncatingRemainder(dividingBy: 1)
            updateMovingDot()
        }
        if !needsFrames { updateDisplayLink() }
    }

    // MARK: - 手势

    private func addGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan))
        pan.maximumNumberOfTouches = 1
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
        doubleTap.numberOfTapsRequired = 2
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.require(toFail: doubleTap)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch))
        for gesture in [pan, doubleTap, tap, pinch] { addGestureRecognizer(gesture) }
    }

    /// 手指碰到地球时立即停止正在进行的转动。
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        stopMotion()
    }

    private func stopMotion() {
        velocity = .zero
        transition = nil
        updateDisplayLink()
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            stopMotion()
            let translation = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            move(to: camera.rotated(by: CGSize(width: translation.x, height: translation.y), in: viewport))
        case .ended where !UIAccessibility.isReduceMotionEnabled:
            let speed = gesture.velocity(in: self)
            velocity = CGSize(width: speed.x, height: speed.y)
            updateDisplayLink()
        default:
            break
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed else { return }
        stopMotion()
        move(to: camera.zoomed(by: gesture.scale))
        gesture.scale = 1
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        move(to: camera.zoomed(by: 2), isAnimated: true)
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        onTap(GlobeHit.at(gesture.location(in: self), content: content, camera: camera, viewport: viewport))
    }
}
