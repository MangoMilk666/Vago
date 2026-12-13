import SwiftUI

/// “统计”子页面：上方是显示到过位置的地球，下方是等级、每日热力图和数字。
struct StatisticsView: View {
    private enum RangeKind { case month, year, all }

    let isActive: Bool
    @ObservedObject private var store = FootprintStatisticsStore.shared
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var tripContext: TripContextStore
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var panelPosition = GlobePanelPosition.middle
    // 没有足迹时按当前时区估计经度，不请求定位。
    @State private var command = GlobeCommand(
        id: 0, action: .longitude(Double(TimeZone.current.secondsFromGMT()) / 240), isAnimated: false
    )
    // 地球已经对准的范围，同一范围的数字更新时不移动地球。
    @State private var fittedRange: StatisticsRange?

    private var isVisible: Bool { isActive && scenePhase != .background }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let range = store.range {
                    // 地球画布会伸到范围按钮下面，看不见但仍能接收点击，所以按钮要放在最上层。
                    rangeBar(range).zIndex(1)
                }
                GlobePanelLayout(
                    position: $panelPosition, panelName: "统计面板",
                    globe: { visibleSize, isHidden in
                        GlobeView(
                            content: globeContent, visibleSize: visibleSize, command: command,
                            isPaused: isHidden || !isVisible, onTap: { _ in }
                        )
                    },
                    controls: { controls },
                    content: { panelContent }
                )
            }
            .background(theme.background(for: colorScheme).ignoresSafeArea())
            .navigationTitle("足迹统计")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { TransportCloseButton() } }
        }
        .onAppear { updateStore() }
        .onDisappear { store.hide() }
        .onChange(of: isVisible) { updateStore() }
        .onChange(of: session.profile?.uuid) { updateStore() }
        .onChange(of: tripContext.transportLegs) { updateStore() }
        .onChange(of: store.statistics?.range, initial: true) { _, range in
            guard let range, range != fittedRange else { return }
            // 第一次显示时直接到达，切换范围时转过去。
            fitPlaces(isAnimated: fittedRange != nil)
            fittedRange = range
        }
    }

    private func updateStore() {
        if isVisible, let userUuid = session.profile?.uuid {
            store.show(userUuid: userUuid, legs: tripContext.transportLegs)
        } else {
            store.hide()
        }
    }

    // MARK: - 统计范围

    private func rangeBar(_ range: StatisticsRange) -> some View {
        HStack(spacing: 8) {
            Picker("统计范围", selection: rangeKind(range)) {
                Text("月").tag(RangeKind.month)
                Text("年").tag(RangeKind.year)
                Text("全部").tag(RangeKind.all)
            }
            .pickerStyle(.segmented)
            .frame(width: 160)
            Spacer(minLength: 0)
            if range == .all {
                Text(allYearsTitle)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    // 与左右箭头一样高，切换范围时下方的地球不移动。
                    .frame(height: 36)
            } else {
                StatisticsRangeStepper(
                    title: range.title, previous: store.previousRange, next: store.nextRange,
                    onSelect: { store.select($0) }
                )
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private func rangeKind(_ range: StatisticsRange) -> Binding<RangeKind> {
        Binding {
            switch range {
            case .month: .month
            case .year: .year
            case .all: .all
            }
        } set: { kind in
            switch kind {
            case .month: store.showMonth()
            case .year: store.showYear()
            case .all: store.showAll()
            }
        }
    }

    /// “全部”包含的年份，例如“2023年–2026年”。
    private var allYearsTitle: String {
        guard let years = store.report?.years, let first = years.first, let last = years.last else { return "" }
        return first == last ? first.title : "\(first.title)–\(last.title)"
    }

    // MARK: - 地球

    private var globeContent: GlobeContent {
        GlobeContent(
            // 日间用在海洋和陆地上都清楚的橙色；夜间取主题中较亮的一端。
            accent: colorScheme == .dark
                ? theme.routeColor(step: 1, of: 2, for: colorScheme) : Color(GlobePalette.day.movingDot),
            places: store.statistics?.places,
            palette: .palette(for: colorScheme)
        )
    }

    private var controls: some View {
        VStack(spacing: 8) {
            Button("放大", systemImage: "plus.magnifyingglass") { send(.zoom(2)) }
            Button("缩小", systemImage: "minus.magnifyingglass") { send(.zoom(0.5)) }
            Button("显示全部位置", systemImage: "arrow.counterclockwise") { fitPlaces(isAnimated: true) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .padding(12)
    }

    private func send(_ action: GlobeCommand.Action, isAnimated: Bool = true) {
        command = GlobeCommand(id: command.id + 1, action: action, isAnimated: isAnimated)
    }

    private func fitPlaces(isAnimated: Bool) {
        // 如果所选范围只有飞行或火车，没有到过的位置，保持当前视角。
        guard let places = store.statistics?.places, places.count > 0 else { return }
        send(.fit(places.framingPoints), isAnimated: isAnimated)
    }

    // MARK: - 面板

    private var panelContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let message = store.errorMessage { errorCard(message) }
                if let report = store.report, report.isEmpty {
                    ContentUnavailableView(
                        "还没有足迹", systemImage: "shoeprints.fill",
                        description: Text("可以在“记录”页开始记录，也可以在“我的 > 数据”中从文件导入。")
                    )
                    TravelerLevelCard(level: report.level)
                } else if let report = store.report, let statistics = store.statistics {
                    TravelerLevelCard(level: report.level)
                    FootprintHeatmapCard(
                        range: statistics.range, heatmaps: statistics.heatmaps,
                        today: CalendarDay.day(containing: Date(), in: .current)
                    )
                    StatisticsNumbersCard(statistics: statistics)
                } else if store.errorMessage == nil {
                    ProgressView("正在统计").frame(maxWidth: .infinity).padding(.vertical, 40)
                }
                if store.report != nil { footer }
            }
            .padding(.horizontal)
            .padding(.bottom, 20)
        }
    }

    private func errorCard(_ message: String) -> some View {
        HStack {
            Label(message, systemImage: "exclamationmark.triangle").font(.subheadline)
            Spacer()
            Button("重试") { store.refresh() }
        }
        .statisticsCard()
    }

    private var footer: some View {
        HStack {
            if store.isUpdating {
                ProgressView().controlSize(.small)
                Text("正在更新")
            } else if let updatedAt = store.updatedAt {
                Text("更新于 \(updatedAt.formatted(date: .omitted, time: .shortened))")
            }
            Spacer()
            Button("刷新", systemImage: "arrow.clockwise") { store.refresh() }
                .disabled(store.isUpdating)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
    }
}

/// 左右箭头和中间的月份或年份，没有更早或更晚的内容时箭头不可点击。
struct StatisticsRangeStepper: View {
    let title: String
    let previous: StatisticsRange?
    let next: StatisticsRange?
    let onSelect: (StatisticsRange) -> Void

    var body: some View {
        HStack(spacing: 8) {
            stepButton("前一个有记录的范围", symbol: "chevron.left", range: previous)
            Text(title)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minWidth: 92)
            stepButton("后一个有记录的范围", symbol: "chevron.right", range: next)
        }
    }

    private func stepButton(_ label: String, symbol: String, range: StatisticsRange?) -> some View {
        Button {
            if let range { onSelect(range) }
        } label: {
            Image(systemName: symbol).frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .disabled(range == nil)
        .accessibilityLabel(label)
    }
}

enum StatisticsText {
    static func distance(_ kilometers: Double) -> String {
        "\(kilometers.formatted(.number.precision(.fractionLength(1)).grouping(.automatic))) km"
    }

    /// 三项距离，为 0 的不显示。
    static func parts(of distance: FootprintDistance) -> [String] {
        [("足迹", distance.footprint), ("飞行", distance.flight), ("火车", distance.train)]
            .filter { $0.1 > 0 }
            .map { "\($0.0) \(Self.distance($0.1))" }
    }
}

private struct StatisticsCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }
}

extension View {
    /// “统计”页面中灰色卡片的外观。
    func statisticsCard() -> some View { modifier(StatisticsCardModifier()) }
}

/// 距离、足迹点、探索面积和天数。
private struct StatisticsNumbersCard: View {
    let statistics: FootprintStatistics
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 如果使用辅助功能字号，改为单列，数字不会被截断。
            if typeSize.isAccessibilitySize {
                distance
                dots
                area
                days
            } else {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 16) {
                    GridRow {
                        distance
                        dots
                    }
                    GridRow {
                        area
                        days
                    }
                }
            }
            Text(footnote).font(.caption).foregroundStyle(.secondary)
        }
        .statisticsCard()
    }

    private var distance: some View { item("距离", StatisticsText.distance(statistics.distance.total)) }
    private var dots: some View { item("足迹点", statistics.dotCount.formatted()) }
    private var area: some View {
        item("探索面积", "\(statistics.squareKilometers.formatted(.number.precision(.fractionLength(2)))) km²")
    }
    private var days: some View { item("天数", "\(statistics.dayCount) 天") }

    private func item(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var footnote: String {
        var lines = [StatisticsText.parts(of: statistics.distance).joined(separator: " · ")].filter { !$0.isEmpty }
        lines.append("距离和面积为估算值。")
        if statistics.missingDistanceCount > 0 {
            lines.append("另有 \(statistics.missingDistanceCount) 段飞行或火车缺少坐标，未计入距离。")
        }
        return lines.joined(separator: "\n")
    }
}

/// 等级卡片，点击查看经验来源。
private struct TravelerLevelCard: View {
    let level: TravelerLevel
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDetailPresented = false

    var body: some View {
        Button { isDetailPresented = true } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(level.level) 级").font(.title.bold())
                    Text(level.title).font(.headline)
                    Spacer()
                    Text("全部足迹").font(.caption)
                    Image(systemName: "info.circle").font(.caption)
                }
                ProgressView(value: level.progress).tint(.white)
                Text("\(level.experience.formatted()) 经验 · 距离下一级还差 \(level.remainingExperience.formatted())")
                    .font(.caption)
            }
            .foregroundStyle(.white)
            .padding(18)
            .background(
                LinearGradient(
                    // 日间面板是白色，底部过于透明时白字看不清。
                    colors: [theme.accent, theme.accent.opacity(colorScheme == .dark ? 0.65 : 0.88)],
                    startPoint: .top, endPoint: .bottom
                ),
                in: RoundedRectangle(cornerRadius: 20)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("查看经验来源")
        .sheet(isPresented: $isDetailPresented) { TravelerLevelDetail(level: level) }
    }
}

private struct TravelerLevelDetail: View {
    let level: TravelerLevel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("探索新方格", level.blockExperience, "第一次到过的 100 米方格，每个 1 经验，每天最多 \(TravelerLevel.dailyBlockLimit)")
                    row("停留过的新区域", level.areaExperience, "第一次停留、到访或打卡的 10 公里方格，每个 \(TravelerLevel.experiencePerArea) 经验")
                    row("记录天数", level.dayExperience, "每个有足迹的日期 \(TravelerLevel.experiencePerDay) 经验")
                } footer: {
                    Text("等级按这部手机上的全部足迹计算，不随所选范围改变。乘坐飞机和火车期间不产生经验；撤销导入或替换数据后，等级可能降低。")
                }
            }
            .navigationTitle("\(level.level) 级 · \(level.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ title: String, _ experience: Int, _ rule: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(experience.formatted()).bold().monospacedDigit()
            }
            Text(rule).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
