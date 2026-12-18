import SwiftUI

/// “飞行”和“火车”页面的统计面板：次数、距离、时长、机场或车站数量。
struct TransportStatisticsCard: View {
    let mode: TransportMode
    let statistics: TransportStatistics
    // 火车距离计算失败时的说明。
    var distanceError: String?
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 如果使用辅助功能字号，改为单列，数字不会被截断。
            if typeSize.isAccessibilitySize {
                count
                distance
                duration
                stops
            } else {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 16) {
                    GridRow {
                        count
                        distance
                    }
                    GridRow {
                        duration
                        stops
                    }
                }
            }
            Text(footnote).font(.caption).foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                // 日间面板是白色，底部过于透明时白字看不清。
                colors: [theme.accent, theme.accent.opacity(colorScheme == .dark ? 0.65 : 0.88)],
                startPoint: .top, endPoint: .bottom
            ),
            in: RoundedRectangle(cornerRadius: 20)
        )
    }

    private var isFlight: Bool { mode == .flight }

    private var count: some View { item(isFlight ? "飞行" : "乘车", "\(statistics.count) 次") }
    private var distance: some View {
        let value = if distanceError != nil {
            "-"
        } else {
            statistics.distanceKilometers.map(TransportText.distance) ?? "计算中"
        }
        return item("距离", value)
    }
    private var duration: some View {
        item(isFlight ? "飞行时长" : "乘车时长", TransportText.duration(statistics.duration))
    }
    private var stops: some View { item(isFlight ? "机场" : "车站", "\(statistics.stopCount) 个") }

    private func item(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.white.opacity(0.85))
            Text(value).font(.title2.bold()).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var footnote: String {
        var text = isFlight
            ? "距离按最短航线估算。"
            : "地球上的路线为两站直线连接，不是实际铁路线。距离在有乘车期间的 GPS 时按轨迹计算，否则按两站直线距离估算。"
        if let distanceError { text += distanceError }
        if statistics.missingDistanceCount > 0 {
            text += "\(statistics.missingDistanceCount) 段缺少\(isFlight ? "机场" : "车站")坐标，未计入距离。"
        }
        if statistics.upcomingCount > 0 { text += "另有 \(statistics.upcomingCount) 段未出发。" }
        return text
    }
}
