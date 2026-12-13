import SwiftUI

/// 热力图使用 GitHub 的日间和夜间绿色，不随主题颜色改变。
struct FootprintHeatmapPalette {
    // 第 0 项是没有足迹，后面四项颜色依次加深。
    let colors: [Color]
    // 写在方块上的日期使用的颜色，与 colors 对应。
    let textColors: [Color]

    static func palette(for scheme: ColorScheme) -> FootprintHeatmapPalette { scheme == .dark ? night : day }

    private static let day = FootprintHeatmapPalette(
        colors: [0xEBEDF0, 0x9BE9A8, 0x40C463, 0x30A14E, 0x216E39].map(color),
        textColors: [.black, .black, .black, .black, .white]
    )
    private static let night = FootprintHeatmapPalette(
        colors: [0x161B22, 0x0E4429, 0x006D32, 0x26A641, 0x39D353].map(color),
        textColors: [.white, .white, .white, .black, .black]
    )

    private static func color(_ hex: Int) -> Color {
        Color(
            red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255
        )
    }
}

/// 每日足迹热力图：整年按周排列成列，整月显示为月历；“全部”每次显示一年，在右上角切换年份。
struct FootprintHeatmapCard: View {
    let range: StatisticsRange
    // 至少有一张，从早到晚排列。
    let heatmaps: [FootprintHeatmap]
    let today: Date
    @State private var selectedDay: Date?
    // 在“全部”中选择的年份，为空时显示最近的一年。
    @State private var selectedYear: StatisticsRange?
    @Environment(\.colorScheme) private var colorScheme
    // 每周从哪一天开始，跟随手机的地区设置。
    private let firstWeekday = Calendar.current.firstWeekday

    private var palette: FootprintHeatmapPalette { .palette(for: colorScheme) }
    // 正在显示的热力图在 heatmaps 中的位置；如果所选年份的内容已被删除，显示最近的一年。
    private var index: Int { heatmaps.firstIndex { $0.range == selectedYear } ?? heatmaps.count - 1 }
    private var heatmap: FootprintHeatmap { heatmaps[index] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("每日足迹").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if range == .all {
                    StatisticsRangeStepper(
                        title: heatmap.range.title,
                        previous: index > 0 ? heatmaps[index - 1].range : nil,
                        next: index + 1 < heatmaps.count ? heatmaps[index + 1].range : nil,
                        onSelect: { selectedYear = $0 }
                    )
                }
            }
            switch heatmap.range {
            case .all:
                // “全部”按年份分别生成热力图，不会出现这种范围。
                EmptyView()
            case .month:
                FootprintMonthHeatmap(
                    heatmap: heatmap, today: today, firstWeekday: firstWeekday, palette: palette,
                    selectedDay: $selectedDay
                )
            case .year:
                FootprintYearHeatmap(
                    heatmap: heatmap, today: today, firstWeekday: firstWeekday, palette: palette,
                    selectedDay: $selectedDay
                )
                .accessibilityElement()
                .accessibilityLabel(summary)
            }
            legend
            if let day = heatmap.days.first(where: { $0.day == selectedDay }) {
                Text(Self.detail(of: day)).font(.subheadline)
            }
        }
        .statisticsCard()
        .onChange(of: heatmap.range) { selectedDay = nil }
    }

    private var legend: some View {
        HStack(spacing: 4) {
            Text("少")
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 3)
                    .fill(palette.colors[level])
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    .frame(width: 12, height: 12)
            }
            Text("多")
            Spacer()
            Text("按当天的足迹点数")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("颜色越深，当天的足迹点越多")
    }

    private var summary: String {
        let active = heatmap.days.filter { $0.level > 0 }
        guard let busiest = active.max(by: { $0.dotCount < $1.dotCount }) else {
            return "\(heatmap.range.title)，没有足迹"
        }
        return "\(heatmap.range.title)，\(active.count) 天有足迹，最多的一天 \(busiest.dotCount) 个点"
    }

    /// 例如“2026年12月1日 · 420 个点 · 足迹 5.2 km · 飞行 3,800.0 km”。
    static func detail(of day: FootprintHeatmap.Day) -> String {
        let date = day.day.formatted(Date.FormatStyle(
            date: .long, time: .omitted, locale: Locale(identifier: "zh_CN"), timeZone: .gmt
        ))
        let dots = day.level == 0 ? "没有足迹" : "\(day.dotCount) 个点"
        return ([date, dots] + StatisticsText.parts(of: day.distance)).joined(separator: " · ")
    }
}

/// 与 GitHub 相同：每列一周，每行是一周中的同一天。
private struct FootprintYearHeatmap: View {
    private static let side = 13.0
    private static let spacing = 3.0
    private static let labelHeight = 18.0
    private static var step: Double { side + spacing }

    let heatmap: FootprintHeatmap
    let today: Date
    let firstWeekday: Int
    let palette: FootprintHeatmapPalette
    @Binding var selectedDay: Date?

    // 1 月 1 日前面空出的格数。
    private var offset: Int { FootprintHeatmap.weekdayIndex(of: heatmap.range.start, firstWeekday: firstWeekday) }
    private var columnCount: Int { (offset + heatmap.days.count + 6) / 7 }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                Canvas { context, _ in draw(in: context) }
                    .frame(
                        width: Double(columnCount) * Self.step - Self.spacing,
                        height: Self.labelHeight + 7 * Self.step - Self.spacing
                    )
                    .overlay(alignment: .leading) {
                        // 滚动时用来定位的空白列。
                        HStack(spacing: 0) {
                            ForEach(0..<columnCount, id: \.self) { Color.clear.frame(width: Self.step).id($0) }
                        }
                        .allowsHitTesting(false)
                    }
                    .gesture(SpatialTapGesture().onEnded { select(at: $0.location) })
            }
            .scrollIndicators(.hidden)
            .onAppear { scrollToLatest(scroll) }
            .onChange(of: heatmap.range) { scrollToLatest(scroll) }
        }
    }

    private func draw(in context: GraphicsContext) {
        for (index, day) in heatmap.days.enumerated() where day.day <= today {
            let path = Path(roundedRect: rect(at: index), cornerRadius: 3)
            context.fill(path, with: .color(palette.colors[day.level]))
            if day.day == selectedDay {
                context.stroke(path, with: .color(.primary), lineWidth: 1.5)
            } else if day.level == 0 {
                // 夜间没有足迹的方块与面板颜色接近，用细边框区分。
                context.stroke(path, with: .color(.primary.opacity(0.12)), lineWidth: 0.5)
            }
        }
        var start = heatmap.range.start
        for month in 1...12 {
            let index = heatmap.days.firstIndex { $0.day == start }!
            context.draw(
                Text("\(month)月").font(.system(size: 10)).foregroundStyle(.secondary),
                at: CGPoint(x: rect(at: index).minX, y: 0), anchor: .topLeading
            )
            start = CalendarDay.nextMonth(start)
        }
    }

    private func rect(at index: Int) -> CGRect {
        let position = offset + index
        return CGRect(
            x: Double(position / 7) * Self.step, y: Self.labelHeight + Double(position % 7) * Self.step,
            width: Self.side, height: Self.side
        )
    }

    private func select(at location: CGPoint) {
        guard location.y >= Self.labelHeight else { return }
        let row = min(Int((location.y - Self.labelHeight) / Self.step), 6)
        let index = Int(location.x / Self.step) * 7 + row - offset
        guard heatmap.days.indices.contains(index), heatmap.days[index].day <= today else { return }
        selectedDay = heatmap.days[index].day
    }

    private func scrollToLatest(_ scroll: ScrollViewProxy) {
        guard let index = heatmap.days.lastIndex(where: { $0.level > 0 }) else { return }
        scroll.scrollTo((offset + index) / 7, anchor: .trailing)
    }
}

/// 普通月历，方块中显示日期。
private struct FootprintMonthHeatmap: View {
    let heatmap: FootprintHeatmap
    let today: Date
    let firstWeekday: Int
    let palette: FootprintHeatmapPalette
    @Binding var selectedDay: Date?

    var body: some View {
        let offset = FootprintHeatmap.weekdayIndex(of: heatmap.range.start, firstWeekday: firstWeekday)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 7), spacing: 5) {
            ForEach(0..<7, id: \.self) { index in
                Text(["日", "一", "二", "三", "四", "五", "六"][(index + firstWeekday - 1) % 7])
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            // 1 日前面的空白。编号使用负数，不与日期重复。
            ForEach(0..<offset, id: \.self) { Color.clear.frame(height: 38).id(-1 - $0).accessibilityHidden(true) }
            ForEach(heatmap.days, id: \.day) { day in
                if day.day <= today { square(day) } else { Color.clear.frame(height: 38).accessibilityHidden(true) }
            }
        }
    }

    private func square(_ day: FootprintHeatmap.Day) -> some View {
        let isSelected = day.day == selectedDay
        return Button { selectedDay = day.day } label: {
            Text(String(Int(CalendarDay.string(from: day.day).suffix(2))!))
                .font(.footnote.monospacedDigit())
                .minimumScaleFactor(0.5)
                .foregroundStyle(palette.textColors[day.level])
                .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38)
                .background(palette.colors[day.level], in: RoundedRectangle(cornerRadius: 7))
                .overlay {
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color.primary.opacity(isSelected ? 1 : 0.1), lineWidth: isSelected ? 2 : 0.5)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(FootprintHeatmapCard.detail(of: day))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
