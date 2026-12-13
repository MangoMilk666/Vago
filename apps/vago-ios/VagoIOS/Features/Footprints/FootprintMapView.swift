import MapKit
import SwiftUI
import UIKit

/// 用 MKMapView 显示足迹。SwiftUI 的 Map 会为每个圆点和每条线各建一个地图元素，几万个点时拖动很慢。
struct FootprintMapView: UIViewRepresentable {
    let content: FootprintMapContent?
    let currentLocation: CurrentLocationFix?
    // 每次增加表示用户要求回到当前位置。
    let locateRequestID: Int
    let areSamplesVisible: Bool
    let coloring: FootprintLineColoring
    let style: FootprintMapStyle
    // 地图上下被浮层遮住的高度，取景、指南针和比例尺都避开这些区域。
    let coveredInsets: UIEdgeInsets
    let onSelectCheckin: (FootprintDisplayPoint) -> Void
    let onSelectVisits: (FootprintVisitMarker) -> Void

    func makeCoordinator() -> FootprintMapCoordinator { FootprintMapCoordinator() }

    func makeUIView(context: Context) -> FootprintMKMapView {
        let mapView = FootprintMKMapView()
        context.coordinator.attach(to: mapView)
        return mapView
    }

    func updateUIView(_ mapView: FootprintMKMapView, context: Context) {
        context.coordinator.update(with: self, on: mapView)
    }
}

/// 地图第一次得到大小后才能取景，所以在布局完成时通知。
final class FootprintMKMapView: MKMapView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// 保存地图当前状态，把变化转换成图层、图标和镜头操作。
@MainActor
final class FootprintMapCoordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
    private enum CameraMode {
        case dayRange
        case following
        case freeBrowsing
    }

    /// 按可见宽度分成三档，决定线条粗细和是否显示名称。
    enum ZoomTier {
        case street
        case city
        case overview

        init(visibleWidthMeters: Double) {
            switch visibleWidthMeters {
            case ...2_500: self = .street
            case ...25_000: self = .city
            default: self = .overview
            }
        }

        var lineWidth: CGFloat {
            switch self {
            case .street: 2.5
            case .city: 2
            case .overview: 1.5
            }
        }
    }

    private struct LineStyle {
        let color: UIColor
        let width: CGFloat
        var dash: [NSNumber]?
        var cap = CGLineCap.round
    }

    private static let outlineExtraWidth: CGFloat = 1
    private static let inferredLineWidth: CGFloat = 1.5
    private static let minimumVisibleMeters = 900.0
    private static let fitPadding: CGFloat = 28

    private var input: FootprintMapView?
    private var cameraMode = CameraMode.dayRange
    private var fittedSelection: FootprintSelection?
    private var hasPositionedCamera = false
    private var hasLayout = false

    // 以 2 的幂表示每个屏幕点对应多少米；同一级内的小幅缩放不必重新抽稀。
    private var zoomLevel = 2
    private var zoomTier = ZoomTier.overview

    private var drawing = FootprintTrackDrawing()
    private var lineOverlays: [any MKOverlay] = []
    private var lineStyles: [ObjectIdentifier: LineStyle] = [:]
    private var dotOverlay: FootprintDotOverlay?
    private var drawnDotCount = 0
    private var annotations: [String: FootprintAnnotation] = [:]
    private var locationAnnotation: FootprintAnnotation?

    func attach(to mapView: FootprintMKMapView) {
        mapView.delegate = self
        // 降低底图饱和度并隐藏商户图标，让足迹成为画面主体。
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        configuration.pointOfInterestFilter = .excludingAll
        mapView.preferredConfiguration = configuration
        mapView.showsCompass = true
        mapView.showsScale = true
        mapView.register(
            FootprintAnnotationView.self, forAnnotationViewWithReuseIdentifier: FootprintAnnotationView.reuseIdentifier
        )
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleUserGesture))
        doubleTap.numberOfTapsRequired = 2
        // 与地图自带的手势同时识别，只用来得知用户动过地图。
        for recognizer in [
            UIPanGestureRecognizer(target: self, action: #selector(handleUserGesture)),
            UIPinchGestureRecognizer(target: self, action: #selector(handleUserGesture)),
            UIRotationGestureRecognizer(target: self, action: #selector(handleUserGesture)),
            doubleTap,
        ] {
            recognizer.delegate = self
            recognizer.cancelsTouchesInView = false
            mapView.addGestureRecognizer(recognizer)
        }
        mapView.onLayout = { [weak self, weak mapView] in
            guard let self, let mapView, !self.hasLayout, mapView.bounds.width > 0, mapView.bounds.height > 0 else { return }
            self.hasLayout = true
            // 如果布局完成前已经要求跟随当前位置，不再显示当天范围。
            if self.cameraMode == .following {
                self.moveToCurrentLocation(on: mapView)
            } else {
                self.positionCamera(on: mapView)
            }
            self.updateZoom(on: mapView)
        }
    }

    func update(with new: FootprintMapView, on mapView: MKMapView) {
        let old = input
        input = new
        if old?.coveredInsets != new.coveredInsets {
            mapView.layoutMargins = new.coveredInsets
        }
        let hasNewContent = old?.content != new.content
        let hasNewStyle = old?.style != new.style
        // 如果切换了行程，内容会先清空；新行程即使显示同一天也要重新取景。
        if new.content == nil { fittedSelection = nil }
        if hasNewContent || hasNewStyle || old?.coloring != new.coloring {
            redrawOverlays(on: mapView)
        }
        if hasNewStyle { restyleAnnotations(on: mapView) }
        if hasNewContent || old?.areSamplesVisible != new.areSamplesVisible {
            refreshMarkers(on: mapView)
        }
        let hasMoved = old?.currentLocation?.recordedAt != new.currentLocation?.recordedAt
        if hasMoved || old?.currentLocation?.headingDegrees != new.currentLocation?.headingDegrees {
            updateCurrentLocation(on: mapView)
        }
        if new.locateRequestID != old?.locateRequestID, new.locateRequestID > 0 {
            cameraMode = .following
            // 如果地图已显示过这一天，定位后不再移回当天范围。
            fittedSelection = new.content?.selection
            moveToCurrentLocation(on: mapView)
        } else if cameraMode == .following, hasMoved {
            moveToCurrentLocation(on: mapView)
        }
        if hasNewContent { positionCamera(on: mapView) }
    }

    // MARK: - 镜头

    @objc private func handleUserGesture(_ recognizer: UIGestureRecognizer) {
        if recognizer.state == .began || recognizer.state == .recognized { cameraMode = .freeBrowsing }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        true
    }

    /// 切换日期后移动到当天范围；切换到“全部”时保持当前位置和缩放。
    private func positionCamera(on mapView: MKMapView) {
        guard hasLayout, let content = input?.content else { return }
        let isNewSelection = fittedSelection != content.selection
        guard isNewSelection || !hasPositionedCamera else { return }
        fittedSelection = content.selection
        switch content.body {
        case .all(let map):
            guard !hasPositionedCamera, let bounds = map.bounds else { return }
            fit(bounds, on: mapView)
        case .day(let map):
            // 如果已经在跟随当前位置，同一天的内容更新不改变镜头。
            guard isNewSelection || cameraMode != .following else { return }
            if let bounds = map.bounds {
                cameraMode = .dayRange
                fit(bounds, on: mapView)
            } else {
                // 如果当天没有内容，显示当前位置。
                moveToCurrentLocation(on: mapView)
            }
        }
    }

    private func fit(_ bounds: MKMapRect, on mapView: MKMapView) {
        let center = MKMapPoint(x: bounds.midX, y: bounds.midY)
        // 只有一个地点时至少显示约 900 米，避免缩放过近。
        let minimumSize = Self.minimumVisibleMeters * MKMapPointsPerMeterAtLatitude(center.coordinate.latitude)
        let width = max(bounds.width, minimumSize)
        let height = max(bounds.height, minimumSize)
        // 地图会在 layoutMargins 之外再加上这里的留白。
        mapView.setVisibleMapRect(
            MKMapRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height),
            edgePadding: UIEdgeInsets(
                top: Self.fitPadding, left: Self.fitPadding, bottom: Self.fitPadding, right: Self.fitPadding
            ),
            animated: hasPositionedCamera
        )
        hasPositionedCamera = true
    }

    private func moveToCurrentLocation(on mapView: MKMapView) {
        guard hasLayout, let location = input?.currentLocation else { return }
        mapView.setRegion(
            MKCoordinateRegion(
                center: location.coordinate,
                latitudinalMeters: Self.minimumVisibleMeters, longitudinalMeters: Self.minimumVisibleMeters
            ),
            animated: hasPositionedCamera
        )
        hasPositionedCamera = true
    }

    private func updateZoom(on mapView: MKMapView) {
        guard hasLayout else { return }
        let visibleWidth = mapView.visibleMapRect.width
            * MKMetersPerMapPointAtLatitude(mapView.centerCoordinate.latitude)
        guard visibleWidth.isFinite, visibleWidth > 0 else { return }
        let level = Int(log2(visibleWidth / mapView.bounds.width).rounded())
        let tier = ZoomTier(visibleWidthMeters: visibleWidth)
        let hasChanged = level != zoomLevel || tier != zoomTier
        let hasNewTier = tier != zoomTier
        zoomLevel = level
        zoomTier = tier
        if hasChanged { redrawOverlays(on: mapView) }
        if hasNewTier { restyleAnnotations(on: mapView) }
        // 采样点按屏幕距离筛选，每次移动后都要重新选择。
        if hasChanged || input?.areSamplesVisible == true { refreshMarkers(on: mapView) }
    }

    // MARK: - 路线和位置圆点

    private func redrawOverlays(on mapView: MKMapView) {
        guard let input else { return }
        let oldLines = lineOverlays
        lineOverlays = []
        switch input.content?.body {
        case .day(let map):
            drawing = FootprintTrackDrawing(
                tracks: map.tracks, metersPerPoint: pow(2, Double(zoomLevel)), coloring: input.coloring
            )
            addLines(for: map, style: input.style, on: mapView)
            removeDots(from: mapView)
        case .all(let map):
            drawing = FootprintTrackDrawing()
            showDots(map.dots, color: input.style.emphasizedRoute, on: mapView)
        case nil:
            drawing = FootprintTrackDrawing()
            removeDots(from: mapView)
        }
        // 先加新线再移除旧线，缩放时路线不会闪烁。
        mapView.removeOverlays(oldLines)
        for overlay in oldLines { lineStyles[ObjectIdentifier(overlay)] = nil }
    }

    private func addLines(for map: FootprintDayMap, style: FootprintMapStyle, on mapView: MKMapView) {
        let color = style.emphasizedRoute
        for route in map.transportRoutes {
            let inferred = LineStyle(color: color.withAlphaComponent(0.55), width: Self.inferredLineWidth, dash: [8, 6])
            if route.mode == .flight {
                // 飞行按地球表面最短路线画成弧线。
                for line in route.inferredLines {
                    add(MKGeodesicPolyline(coordinates: line.coordinates, count: line.coordinates.count), inferred, on: mapView)
                }
            } else {
                add(route.inferredLines.map(\.coordinates), inferred, on: mapView)
            }
            add(
                route.measuredLines.map(\.coordinates),
                LineStyle(color: color.withAlphaComponent(0.7), width: Self.inferredLineWidth), on: mapView
            )
        }
        // 先画完全部描边再画主线，避免后一段的描边盖住前一段的路线。
        if zoomTier == .street {
            add(
                drawing.outlines.map(\.coordinates),
                LineStyle(color: style.routeOutline, width: zoomTier.lineWidth + Self.outlineExtraWidth), on: mapView
            )
        }
        // 虚线表示中间没有定位记录，直线只是推断的连接。
        add(
            drawing.inferredLines.map(\.coordinates),
            LineStyle(color: color.withAlphaComponent(0.6), width: Self.inferredLineWidth, dash: [2, 6]), on: mapView
        )
        // 颜色相同的线合并成一个图层；按第一次出现的顺序添加，晚走的路线画在上面。
        var colors: [FootprintLineColor] = []
        var lines: [FootprintLineColor: [[CLLocationCoordinate2D]]] = [:]
        for line in drawing.lines {
            if lines[line.color] == nil { colors.append(line.color) }
            lines[line.color, default: []].append(line.coordinates)
        }
        for lineColor in colors {
            let color = style.color(for: lineColor)
            add(lines[lineColor]!, LineStyle(
                color: zoomTier == .overview ? color.withAlphaComponent(0.7) : color, width: zoomTier.lineWidth,
                // 远景线条半透明，圆头会在分色处重叠出深色点，因此改用平头。
                cap: zoomTier == .overview ? .butt : .round
            ), on: mapView)
        }
    }

    private func add(_ lines: [[CLLocationCoordinate2D]], _ style: LineStyle, on mapView: MKMapView) {
        guard !lines.isEmpty else { return }
        add(MKMultiPolyline(lines.map { MKPolyline(coordinates: $0, count: $0.count) }), style, on: mapView)
    }

    private func add(_ overlay: any MKOverlay, _ style: LineStyle, on mapView: MKMapView) {
        lineStyles[ObjectIdentifier(overlay)] = style
        lineOverlays.append(overlay)
        mapView.addOverlay(overlay, level: .aboveRoads)
    }

    private func showDots(_ dots: FootprintDotIndex, color: UIColor, on mapView: MKMapView) {
        let count = dots.count
        if let dotOverlay, dotOverlay.dots === dots, dotOverlay.color == color {
            // 如果只增加了新点，只重画新点附近。
            if count > drawnDotCount, let bounds = dots.bounds(from: drawnDotCount),
               let renderer = mapView.renderer(for: dotOverlay) {
                let margin = FootprintDotRenderer.diameterPoints * mapView.visibleMapRect.width / mapView.bounds.width
                renderer.setNeedsDisplay(bounds.insetBy(dx: -margin, dy: -margin))
            }
        } else {
            let old = dotOverlay
            let overlay = FootprintDotOverlay(dots: dots, color: color)
            dotOverlay = overlay
            mapView.addOverlay(overlay, level: .aboveRoads)
            if let old { mapView.removeOverlay(old) }
        }
        drawnDotCount = count
    }

    private func removeDots(from mapView: MKMapView) {
        if let dotOverlay { mapView.removeOverlay(dotOverlay) }
        dotOverlay = nil
        drawnDotCount = 0
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        if let overlay = overlay as? FootprintDotOverlay { return FootprintDotRenderer(overlay) }
        let renderer: MKOverlayPathRenderer = if let lines = overlay as? MKMultiPolyline {
            MKMultiPolylineRenderer(multiPolyline: lines)
        } else {
            MKPolylineRenderer(overlay: overlay)
        }
        if let style = lineStyles[ObjectIdentifier(overlay)] {
            renderer.strokeColor = style.color
            renderer.lineWidth = style.width
            renderer.lineDashPattern = style.dash
            renderer.lineCap = style.cap
            renderer.lineJoin = .round
        }
        return renderer
    }

    // MARK: - 图标

    private func refreshMarkers(on mapView: MKMapView) {
        let markers = currentMarkers(on: mapView)
        var remaining = annotations
        var updated: [String: FootprintAnnotation] = [:]
        var added: [FootprintAnnotation] = []
        for marker in markers {
            if let annotation = remaining[marker.id], annotation.marker.looksSame(as: marker) {
                annotation.marker = marker
                updated[marker.id] = annotation
                remaining[marker.id] = nil
            } else if updated[marker.id] == nil {
                let annotation = FootprintAnnotation(marker)
                updated[marker.id] = annotation
                added.append(annotation)
            }
        }
        annotations = updated
        mapView.removeAnnotations(Array(remaining.values))
        mapView.addAnnotations(added)
    }

    private func currentMarkers(on mapView: MKMapView) -> [FootprintMarker] {
        guard let input else { return [] }
        let metersPerPoint = pow(2, Double(zoomLevel))
        switch input.content?.body {
        case .day(let map):
            let visits = FootprintVisitMarker.markers(for: map.visits, metersPerPoint: metersPerPoint)
            return drawing.isolatedPoints.map(FootprintMarker.init(isolatedPoint:))
                + drawing.stayMarkers.map(FootprintMarker.init(stay:))
                + map.transportStops.map(FootprintMarker.init(stop:))
                + visits.map(FootprintMarker.init(visits:))
                + map.checkins.map(FootprintMarker.init(checkin:))
                + (input.areSamplesVisible ? visibleSamples(of: map, on: mapView) : [])
        case .all(let map):
            // 几百次到访只在街道级显示，否则图标会盖住定位点。
            let visits = zoomTier == .street
                ? FootprintVisitMarker.markers(for: map.visits, metersPerPoint: metersPerPoint) : []
            return visits.map(FootprintMarker.init(visits:)) + map.checkins.map(FootprintMarker.init(checkin:))
        case nil:
            return []
        }
    }

    /// 采样点按屏幕距离筛选，避免圆点互相遮挡；筛选不改变路线。
    private func visibleSamples(of map: FootprintDayMap, on mapView: MKMapView) -> [FootprintMarker] {
        let keys = FootprintPointSelector.visibleAutomaticKeys(
            in: map.segments,
            manualCheckins: map.checkins + map.visits,
            visibleWidthMeters: mapView.visibleMapRect.width
                * MKMetersPerMapPointAtLatitude(mapView.centerCoordinate.latitude),
            project: { mapView.convert($0, toPointTo: mapView) },
            visibleRect: mapView.bounds.insetBy(dx: -20, dy: -20)
        )
        return map.segments.flatMap(\.locations).filter { keys.contains($0.stableKey) }
            .map(FootprintMarker.init(sample:))
    }

    private func updateCurrentLocation(on mapView: MKMapView) {
        guard let location = input?.currentLocation else {
            if let locationAnnotation { mapView.removeAnnotation(locationAnnotation) }
            locationAnnotation = nil
            return
        }
        if let locationAnnotation {
            locationAnnotation.coordinate = location.coordinate
        } else {
            let annotation = FootprintAnnotation(FootprintMarker(
                id: "current-location", coordinate: location.coordinate, appearance: .currentLocation,
                name: "当前位置", accessibilityLabel: "当前位置"
            ))
            locationAnnotation = annotation
            mapView.addAnnotation(annotation)
        }
        rotateLocationArrow(on: mapView)
    }

    /// 箭头方向以正北为准；地图旋转后减去地图的角度，箭头仍指向实际方向。
    private func rotateLocationArrow(on mapView: MKMapView) {
        guard let locationAnnotation,
              let view = mapView.view(for: locationAnnotation) as? FootprintAnnotationView else { return }
        view.rotateSymbol(degrees: (input?.currentLocation?.headingDegrees ?? 0) - mapView.camera.heading)
    }

    private func restyleAnnotations(on mapView: MKMapView) {
        guard let style = input?.style else { return }
        for annotation in Array(annotations.values) + [locationAnnotation].compactMap({ $0 }) {
            (mapView.view(for: annotation) as? FootprintAnnotationView)?
                .configure(annotation.marker, style: style, showsName: zoomTier == .street)
        }
    }

    func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        guard let annotation = annotation as? FootprintAnnotation, let style = input?.style else { return nil }
        let view = mapView.dequeueReusableAnnotationView(
            withIdentifier: FootprintAnnotationView.reuseIdentifier, for: annotation
        ) as! FootprintAnnotationView
        view.configure(annotation.marker, style: style, showsName: zoomTier == .street)
        if annotation === locationAnnotation {
            view.rotateSymbol(degrees: (input?.currentLocation?.headingDegrees ?? 0) - mapView.camera.heading)
        }
        return view
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let annotation = view.annotation as? FootprintAnnotation else { return }
        switch annotation.marker.action {
        case .none, .showDescription:
            break
        case .showCheckin(let checkin):
            // 立即取消选中，关闭详情后可以再次点击同一个图标。
            mapView.deselectAnnotation(annotation, animated: false)
            input?.onSelectCheckin(checkin)
        case .showVisits(let visits):
            mapView.deselectAnnotation(annotation, animated: false)
            input?.onSelectVisits(visits)
        }
    }

    // MARK: - 地图移动

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        rotateLocationArrow(on: mapView)
    }

    /// 手势或动画结束后再更新，移动过程中不重新计算。
    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        updateZoom(on: mapView)
    }
}
