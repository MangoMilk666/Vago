import SwiftUI

/// “飞行”子页面：上方是地球，下方是可以拖动的统计和机票面板。
struct FlightsView: View {
    private enum Selection: Equatable {
        case flight(String)
        case airport(String)
    }

    private enum Editor: Identifiable {
        case create
        case edit(TransportLeg)

        var id: String {
            switch self {
            case .create: "create"
            case let .edit(flight): flight.uuid
            }
        }
    }

    let isActive: Bool
    @EnvironmentObject private var tripContext: TripContextStore
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var year: Int?
    @State private var selection: Selection?
    // 每次加 1，机票列表就滚动到选中的航班。
    @State private var scrollRequest = 0
    @State private var panelPosition = FlightPanelPosition.middle
    @State private var command = GlobeCommand(id: 0, action: .fit([]), isAnimated: false)
    @State private var editor: Editor?
    @State private var flightToDelete: TransportLeg?
    @State private var errorMessage: String?

    var body: some View {
        let summary = FlightSummary(legs: tripContext.transportLegs, year: year)
        NavigationStack {
            VStack(spacing: 0) {
                if summary.years.count > 0 {
                    // 地球画布会伸到年份按钮下面，看不见但仍能接收点击，所以按钮要放在最上层。
                    yearPicker(summary.years).zIndex(1)
                }
                FlightPanelLayout(
                    position: $panelPosition,
                    globe: { visibleSize, isHidden in
                        GlobeView(
                            content: globeContent(summary), visibleSize: visibleSize, command: command,
                            isPaused: isHidden || !isActive, onTap: { select($0, in: summary) }
                        )
                    },
                    controls: { controls(summary) },
                    header: { panelHeader(summary.statistics) },
                    content: { panelContent(summary) }
                )
            }
            .background(theme.background(for: colorScheme).ignoresSafeArea())
            .navigationTitle("我的飞行")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { TransportCloseButton() }
                ToolbarItem(placement: .primaryAction) {
                    Button("添加航班", systemImage: "plus") { editor = .create }
                }
            }
        }
        .onAppear {
            // 首次打开时对准最近一段已出发的航线；从其他子页面回来时保留原来的视角。
            if command.id == 0 { showInitialPosition(summary) }
        }
        .onChange(of: year) { _, year in
            selection = nil
            fitAll(FlightSummary(legs: tripContext.transportLegs, year: year))
        }
        .onChange(of: summary.years) { _, years in
            // 如果所选年份的最后一段航班被删除，回到全部年份。
            if let year, !years.contains(year) { self.year = nil }
        }
        .sheet(item: $editor) { editor in
            switch editor {
            case .create:
                TransportLegForm(tripUuid: nil, leg: nil, fixedMode: .flight, onSave: showSaved)
            case let .edit(flight):
                TransportLegForm(tripUuid: flight.tripUuid, leg: flight, fixedMode: .flight, onSave: showSaved)
            }
        }
        .alert("删除这段航班？", isPresented: isPresented($flightToDelete), presenting: flightToDelete) { flight in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { delete(flight) }
        } message: { flight in
            Text("\(CalendarDay.displayText(flight.departureDay)) \(flight.departurePlace) → \(flight.arrivalPlace)。会同时从云端删除，所属行程不受影响。")
        }
        .alert("删除失败", isPresented: isPresented($errorMessage), presenting: errorMessage) { _ in
            Button("好") {}
        } message: { Text($0) }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding { value.wrappedValue != nil } set: { if !$0 { value.wrappedValue = nil } }
    }

    // MARK: - 地球

    private func globeContent(_ summary: FlightSummary) -> GlobeContent {
        let palette = GlobePalette.palette(for: colorScheme)
        var content = GlobeContent(
            routes: summary.routes, airports: summary.airports,
            // 日间固定用近黑色；夜间取主题中较亮的一端，在深色地球上更清楚。
            accent: palette.route ?? theme.routeColor(step: 1, of: 2, for: colorScheme),
            palette: palette
        )
        switch selection {
        case let .flight(uuid):
            guard let flight = summary.flights.first(where: { $0.uuid == uuid }), let arc = flight.arc else { break }
            content.highlightedRouteIDs = [FlightRoute.id(for: flight)]
            content.highlightedCodes = [flight.departurePlace, flight.arrivalPlace]
            content.animatedArc = arc
        case let .airport(code):
            let routes = summary.routes.filter { $0.codes.contains(code) }
            content.highlightedRouteIDs = Set(routes.map(\.id))
            content.highlightedCodes = Set(routes.flatMap(\.codes)).union([code])
        case nil:
            break
        }
        return content
    }

    private func controls(_ summary: FlightSummary) -> some View {
        VStack(spacing: 8) {
            Button("放大", systemImage: "plus.magnifyingglass") { send(.zoom(2)) }
            Button("缩小", systemImage: "minus.magnifyingglass") { send(.zoom(0.5)) }
            Button("显示全部航线", systemImage: "arrow.counterclockwise") {
                selection = nil
                fitAll(summary)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .padding(12)
    }

    private func send(_ action: GlobeCommand.Action, isAnimated: Bool = true) {
        command = GlobeCommand(id: command.id + 1, action: action, isAnimated: isAnimated)
    }

    private func showInitialPosition(_ summary: FlightSummary) {
        if let route = summary.latestRoute() {
            send(.fit(route.arc.framingPoints), isAnimated: false)
        } else {
            // 没有航班时按当前时区估计经度，不请求定位。
            send(.longitude(Double(TimeZone.current.secondsFromGMT()) / 240), isAnimated: false)
        }
    }

    private func fitAll(_ summary: FlightSummary) {
        // 如果只有缺少坐标的航班，保持当前视角。
        if !summary.airports.isEmpty { send(.fit(summary.airports.map(\.direction))) }
    }

    private func select(_ hit: GlobeHit?, in summary: FlightSummary) {
        switch hit {
        case let .airport(code): selection = .airport(code)
        case let .route(id):
            selection = summary.routes.first { $0.id == id }.map { .flight($0.flights[0].uuid) }
            scrollRequest += 1
        case nil: selection = nil
        }
    }

    private func select(_ flight: TransportLeg) {
        selection = .flight(flight.uuid)
        // 如果地球被面板遮住，先露出来。面板变矮后才知道列表要滚动多远，所以等它停下再滚动。
        if panelPosition == .expanded {
            withAnimation(.snappy) { panelPosition = .middle } completion: { scrollRequest += 1 }
        } else {
            scrollRequest += 1
        }
        if let arc = flight.arc { send(.fit(arc.framingPoints)) }
    }

    // MARK: - 面板

    private func yearPicker(_ years: [Int]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                yearButton("全部", value: nil)
                ForEach(years, id: \.self) { yearButton(String($0), value: $0) }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }

    private func yearButton(_ title: String, value: Int?) -> some View {
        Button(title) { year = value }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(year == value ? 0.24 : 0.06), in: Capsule())
            .buttonStyle(.plain)
            .accessibilityAddTraits(year == value ? .isSelected : [])
    }

    private func panelHeader(_ statistics: FlightStatistics) -> some View {
        Text("\(statistics.count) 次飞行 · \(FlightText.distance(statistics.distanceKilometers))")
            .font(.headline)
            // 大字号时缩小到一行内，距离不会被截断。
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func panelContent(_ summary: FlightSummary) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if summary.flights.isEmpty {
                        emptyContent
                    } else {
                        FlightStatisticsCard(statistics: summary.statistics)
                        tickets(summary)
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 20)
            }
            .onChange(of: scrollRequest) {
                guard case let .flight(uuid) = selection else { return }
                withAnimation { scroll.scrollTo(uuid, anchor: .top) }
            }
        }
    }

    private var emptyContent: some View {
        ContentUnavailableView {
            Label("还没有飞行记录", systemImage: "airplane")
        } description: {
            Text("可以手动添加，也可以在“我的 > 数据”中从文件导入。")
        } actions: {
            Button("添加航班") { editor = .create }.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    private func tickets(_ summary: FlightSummary) -> some View {
        let groups = Dictionary(grouping: summary.flights, by: \.departureYear)
        ForEach(groups.keys.sorted(by: >), id: \.self) { year in
            HStack {
                Text(String(year)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(groups[year]!) { flight in
                FlightTicketCard(
                    flight: flight, isSelected: selection == .flight(flight.uuid),
                    onSelect: { select(flight) }, onEdit: { editor = .edit(flight) },
                    onDelete: { flightToDelete = flight }
                )
                .id(flight.uuid)
            }
        }
    }

    // MARK: - 增删改

    private func showSaved(_ flight: TransportLeg) {
        // 如果保存后的年份不在当前筛选中，改为显示全部。
        if let year, flight.departureYear != year { self.year = nil }
        // 等年份筛选的变化处理完，再选中这段航班，否则选中状态会被清空。
        Task { select(flight) }
    }

    private func delete(_ flight: TransportLeg) {
        do {
            try tripContext.deleteLeg(uuid: flight.uuid)
            if selection == .flight(flight.uuid) { selection = nil }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

enum FlightText {
    static func distance(_ kilometers: Double) -> String {
        "\(kilometers.formatted(.number.precision(.fractionLength(0)).grouping(.automatic))) km"
    }

    /// 例如“1 天 14 小时”或“5 小时 30 分”。
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        let (days, hours) = (minutes / 1440, minutes / 60 % 24)
        if days > 0 { return hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天" }
        if hours > 0 { return minutes % 60 > 0 ? "\(hours) 小时 \(minutes % 60) 分" : "\(hours) 小时" }
        return "\(minutes) 分"
    }
}

private struct FlightStatisticsCard: View {
    let statistics: FlightStatistics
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
                airports
            } else {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 16) {
                    GridRow {
                        count
                        distance
                    }
                    GridRow {
                        duration
                        airports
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

    private var count: some View { item("飞行", "\(statistics.count) 次") }
    private var distance: some View { item("距离", FlightText.distance(statistics.distanceKilometers)) }
    private var duration: some View { item("飞行时长", FlightText.duration(statistics.duration)) }
    private var airports: some View { item("机场", "\(statistics.airportCount) 个") }

    private func item(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline).foregroundStyle(.white.opacity(0.85))
            Text(value).font(.title2.bold()).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var footnote: String {
        var text = "距离按最短航线估算。"
        if statistics.missingDistanceCount > 0 { text += "\(statistics.missingDistanceCount) 段缺少机场坐标，未计入距离。" }
        if statistics.upcomingCount > 0 { text += "另有 \(statistics.upcomingCount) 段未出发。" }
        return text
    }
}
