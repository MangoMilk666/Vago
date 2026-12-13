import SwiftUI

/// 地图图层菜单：选择路线颜色的含义，以及是否显示原始 GPS 采样点。
struct FootprintLayerMenu: View {
    // 与 TravelMapCanvas 共用同一个存储键，记录页和历史行程地图保持一致。
    static let coloringStorageKey = "vago.footprint.line-coloring"

    let areFootprintSamplesVisible: Bool
    // “全部”只显示位置，没有路线，所以两个选项都不可用。
    let isShowingAll: Bool
    let onToggleFootprintSamples: () -> Void
    @AppStorage(Self.coloringStorageKey) private var coloring = FootprintLineColoring.time

    var body: some View {
        Menu {
            Picker("路线颜色", selection: $coloring) {
                ForEach(FootprintLineColoring.allCases) { Text($0.title).tag($0) }
            }
            .disabled(isShowingAll)
            if coloring == .speed, !isShowingAll {
                Section("颜色含义（按速度推断）") {
                    ForEach(FootprintSpeedLevel.allCases, id: \.self) { level in
                        Text("\(level.colorName)：\(level.title)")
                    }
                }
            }
            Toggle("显示 GPS 采样点", isOn: Binding(
                get: { areFootprintSamplesVisible },
                set: { _ in onToggleFootprintSamples() }
            ))
            .disabled(isShowingAll)
        } label: {
            Image(systemName: "square.3.layers.3d")
        }
        .accessibilityLabel("地图图层")
    }
}

extension FootprintSpeedLevel {
    var title: String {
        switch self {
        case .walking: "步行速度，低于 2 m/s"
        case .cycling: "骑行速度，2–8 m/s"
        case .driving: "车行速度，8–30 m/s"
        case .express: "高速，30 m/s 以上"
        }
    }

    var color: Color {
        switch self {
        case .walking: .green
        case .cycling: .blue
        case .driving: .orange
        case .express: .pink
        }
    }

    var colorName: String {
        switch self {
        case .walking: "绿色"
        case .cycling: "蓝色"
        case .driving: "橙色"
        case .express: "粉色"
        }
    }
}
