import MapKit
import SwiftUI
import UIKit

/// 地图配色，由主题和日间、夜间模式共同决定。
struct FootprintMapStyle: Equatable {
    let theme: AppTheme
    let colorScheme: ColorScheme

    /// 停留点、虚线等没有先后含义的元素使用最醒目的一档颜色。
    var emphasizedRoute: UIColor { uiColor(theme.routeColor(step: 1, of: 2, for: colorScheme)) }
    var routeOutline: UIColor { uiColor(theme.routeOutline(for: colorScheme)) }
    var route: UIColor { uiColor(theme.route) }
    var checkin: UIColor { uiColor(theme.checkin) }
    var accent: UIColor { uiColor(theme.accent) }

    func color(for line: FootprintLineColor) -> UIColor {
        switch line {
        case .time(let step):
            uiColor(theme.routeColor(step: step, of: FootprintTrackDrawing.timeColorCount, for: colorScheme))
        case .speed(let level):
            uiColor(level.color)
        }
    }

    /// 后台绘制时没有界面环境，因此先按当前模式取出固定的颜色。
    private func uiColor(_ color: Color) -> UIColor {
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light))
    }
}

/// 地图上的一个图标。
struct FootprintMarker {
    /// 图标的外观；相同外观共用一张图片。
    enum Appearance: Hashable {
        case sample
        case isolatedPoint
        case stay(diameter: Double)
        case visit
        case checkin
        case transportStop(symbol: String)
        case currentLocation
    }

    enum Action {
        case none
        case showCheckin(FootprintDisplayPoint)
        case showVisits(FootprintVisitMarker)
        // 在图标上方显示说明。
        case showDescription(title: String, detail: String)
    }

    let id: String
    let coordinate: CLLocationCoordinate2D
    let appearance: Appearance
    // 显示在图标下方的名称，只在街道级缩放时显示。
    var name: String?
    let accessibilityLabel: String
    var action = Action.none

    /// 判断两个图标画出来是否相同；相同时只更新点击后显示的内容，不重新添加图标。
    func looksSame(as other: FootprintMarker) -> Bool {
        appearance == other.appearance && name == other.name
            && coordinate.latitude == other.coordinate.latitude && coordinate.longitude == other.coordinate.longitude
    }
}

extension FootprintMarker {
    init(stay: FootprintStayMarker) {
        let text = stay.description
        self.init(
            id: "stay-\(stay.id)", coordinate: stay.coordinate, appearance: .stay(diameter: stay.diameter),
            accessibilityLabel: "停留：\(text.title)，\(text.detail)",
            action: .showDescription(title: text.title, detail: text.detail)
        )
    }

    init(visits: FootprintVisitMarker) {
        self.init(
            id: "visit-\(visits.id)", coordinate: visits.coordinate, appearance: .visit, name: visits.name,
            accessibilityLabel: "查看到访：\(visits.name)", action: .showVisits(visits)
        )
    }

    init(checkin: FootprintDisplayPoint) {
        self.init(
            id: "checkin-\(checkin.stableKey)", coordinate: checkin.coordinate, appearance: .checkin,
            name: checkin.locationName ?? "打卡",
            accessibilityLabel: "查看打卡：\(checkin.locationName ?? "未命名地点")", action: .showCheckin(checkin)
        )
    }

    init(stop: TransportStop) {
        self.init(
            id: "stop-\(stop.id)", coordinate: stop.coordinate, appearance: .transportStop(symbol: stop.mode.symbol),
            name: stop.name, accessibilityLabel: "\(stop.mode.title)：\(stop.name)"
        )
    }

    init(sample: FootprintDisplayPoint) {
        self.init(
            id: "sample-\(sample.stableKey)", coordinate: sample.coordinate, appearance: .sample,
            accessibilityLabel: "自动 GPS 采样点"
        )
    }

    init(isolatedPoint: FootprintLine) {
        self.init(
            id: "isolated-\(isolatedPoint.id)", coordinate: isolatedPoint.coordinates[0], appearance: .isolatedPoint,
            accessibilityLabel: "单个足迹点"
        )
    }
}

private extension FootprintStayMarker {
    var diameter: Double {
        // 4 分钟为 8 pt，停留时长每翻一倍增加 1.2 pt，最大 16 pt；取整后相近大小共用图片。
        let doublings = log2(max(1, totalDuration / FootprintTrackBuilder.minimumStayDuration))
        return (min(16, 8 + 1.2 * doublings) * 2).rounded() / 2
    }

    var description: (title: String, detail: String) {
        let duration = Duration.seconds(totalDuration)
            .formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))
        guard stays.count == 1, let stay = stays.first else {
            return ("停留 \(stays.count) 次", "共 \(duration)")
        }
        let interval = (stay.arrivedAt..<stay.departedAt).formatted(date: .abbreviated, time: .shortened)
        return (interval, "停留 \(duration)")
    }
}

/// 交给 MKMapView 的图标对象，标题用于点击后显示的说明。
final class FootprintAnnotation: NSObject, MKAnnotation {
    var marker: FootprintMarker
    // MKMapView 通过 KVO 得知位置变化，因此需要 dynamic。
    @objc dynamic var coordinate: CLLocationCoordinate2D

    init(_ marker: FootprintMarker) {
        self.marker = marker
        coordinate = marker.coordinate
    }

    var title: String? {
        if case .showDescription(let title, _) = marker.action { title } else { marker.name }
    }

    var subtitle: String? {
        if case .showDescription(_, let detail) = marker.action { detail } else { nil }
    }
}

/// 图标的显示：中间是图片，下方是可选的名称。
final class FootprintAnnotationView: MKAnnotationView {
    static let reuseIdentifier = "footprint-marker"
    // 圆点很小，扩大可点击范围。
    private static let minimumTouchSize: CGFloat = 32

    private let symbolView = UIImageView()
    private let nameLabel = UILabel()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        nameLabel.font = .preferredFont(forTextStyle: .caption2)
        nameLabel.textAlignment = .center
        addSubview(symbolView)
        addSubview(nameLabel)
        isAccessibilityElement = true
        // 打卡和停留是用户要看的内容，不因为与地图文字重叠而隐藏。
        displayPriority = .required
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("不从界面文件创建") }

    func configure(_ marker: FootprintMarker, style: FootprintMapStyle, showsName: Bool) {
        let image = FootprintMarkerImages.image(for: marker.appearance, style: style)
        bounds = CGRect(origin: .zero, size: image.size)
        symbolView.image = image
        symbolView.bounds = bounds
        symbolView.center = CGPoint(x: bounds.midX, y: bounds.midY)

        nameLabel.isHidden = !showsName || marker.name == nil
        nameLabel.text = marker.name
        // 文字描上与底图同明暗的边，避免和道路混在一起。
        nameLabel.textColor = style.colorScheme == .dark ? .white : .black
        nameLabel.layer.shadowColor = (style.colorScheme == .dark ? UIColor.black : UIColor.white).cgColor
        nameLabel.layer.shadowOffset = .zero
        nameLabel.layer.shadowRadius = 1.5
        nameLabel.layer.shadowOpacity = 1
        let labelSize = nameLabel.sizeThatFits(CGSize(width: 140, height: 20))
        nameLabel.frame = CGRect(
            x: bounds.midX - min(140, labelSize.width) / 2, y: bounds.maxY + 1,
            width: min(140, labelSize.width), height: labelSize.height
        )

        accessibilityLabel = marker.accessibilityLabel
        switch marker.action {
        case .none:
            isEnabled = false
            canShowCallout = false
            accessibilityTraits = .image
        case .showCheckin, .showVisits:
            isEnabled = true
            canShowCallout = false
            accessibilityTraits = .button
        case .showDescription:
            isEnabled = true
            canShowCallout = true
            accessibilityTraits = .button
        }
        zPriority = switch marker.appearance {
        case .currentLocation: .max
        case .checkin: MKAnnotationViewZPriority(rawValue: 900)
        case .visit, .transportStop: MKAnnotationViewZPriority(rawValue: 700)
        case .stay: .defaultUnselected
        case .isolatedPoint, .sample: .min
        }
    }

    /// 只旋转图片，名称保持水平。
    func rotateSymbol(degrees: Double) {
        symbolView.transform = CGAffineTransform(rotationAngle: degrees * .pi / 180)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        symbolView.transform = .identity
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let extra = max(0, Self.minimumTouchSize - min(bounds.width, bounds.height)) / 2
        return bounds.insetBy(dx: -extra, dy: -extra).contains(point)
    }
}

/// 按外观和配色保存画好的图片，几百个图标共用几张图。
@MainActor
private enum FootprintMarkerImages {
    private struct Key: Hashable {
        let appearance: FootprintMarker.Appearance
        let theme: AppTheme
        let isDark: Bool
    }

    private static var images: [Key: UIImage] = [:]

    static func image(for appearance: FootprintMarker.Appearance, style: FootprintMapStyle) -> UIImage {
        let key = Key(appearance: appearance, theme: style.theme, isDark: style.colorScheme == .dark)
        if let image = images[key] { return image }
        let image = draw(appearance, style: style)
        images[key] = image
        return image
    }

    private static func draw(_ appearance: FootprintMarker.Appearance, style: FootprintMapStyle) -> UIImage {
        switch appearance {
        case .sample:
            circle(diameter: 7, fill: style.route.withAlphaComponent(0.72), stroke: .white.withAlphaComponent(0.7), lineWidth: 0.75)
        case .isolatedPoint:
            circle(diameter: 6, fill: style.emphasizedRoute, stroke: nil, lineWidth: 0)
        case .stay(let diameter):
            circle(diameter: diameter, fill: style.emphasizedRoute, stroke: style.routeOutline, lineWidth: 2)
        case .visit:
            symbol("building.2.crop.circle.fill", size: 20, colors: [.white, style.emphasizedRoute])
        case .checkin:
            symbol("mappin.circle.fill", size: 22, colors: [.white, style.checkin])
        case .transportStop(let name):
            badge(name, size: 12, color: .white, background: style.emphasizedRoute, padding: 5)
        case .currentLocation:
            badge("location.north.fill", size: 24, color: style.accent, background: .white.withAlphaComponent(0.92), padding: 5)
        }
    }

    private static func circle(diameter: Double, fill: UIColor, stroke: UIColor?, lineWidth: Double) -> UIImage {
        let size = diameter + lineWidth
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { _ in
            let path = UIBezierPath(ovalIn: CGRect(x: lineWidth / 2, y: lineWidth / 2, width: diameter, height: diameter))
            fill.setFill()
            path.fill()
            if let stroke {
                stroke.setStroke()
                path.lineWidth = lineWidth
                path.stroke()
            }
        }
    }

    private static func symbol(_ name: String, size: Double, colors: [UIColor]) -> UIImage {
        let configuration = UIImage.SymbolConfiguration(pointSize: size)
            .applying(UIImage.SymbolConfiguration(paletteColors: colors))
        return UIImage(systemName: name, withConfiguration: configuration)!
    }

    /// 圆形底色中间放一个图标。
    private static func badge(
        _ name: String, size: Double, color: UIColor, background: UIColor, padding: Double
    ) -> UIImage {
        let icon = UIImage(
            systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold)
        )!.withTintColor(color, renderingMode: .alwaysOriginal)
        let side = max(icon.size.width, icon.size.height) + padding * 2
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            background.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).fill()
            icon.draw(at: CGPoint(x: (side - icon.size.width) / 2, y: (side - icon.size.height) / 2))
        }
    }
}
