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
    @State private var panelPosition = GlobePanelPosition.middle
    @State private var command = GlobeCommand(id: 0, action: .fit([]), isAnimated: false)
    @State private var editor: Editor?
    @State private var flightToDelete: TransportLeg?
    @State private var errorMessage: String?

    var body: some View {
        let summary = TransportSummary(legs: tripContext.transportLegs, mode: .flight, year: year)
        NavigationStack {
            VStack(spacing: 0) {
                if summary.years.count > 0 {
                    // 地球画布会伸到年份按钮下面，看不见但仍能接收点击，所以按钮要放在最上层。
                    yearPicker(summary.years).zIndex(1)
                }
                GlobePanelLayout(
                    position: $panelPosition, panelName: "机票面板",
                    globe: { visibleSize, isHidden in
                        GlobeView(
                            content: globeContent(summary), visibleSize: visibleSize, command: command,
                            isPaused: isHidden || !isActive, onTap: { select($0, in: summary) }
                        )
                    },
                    controls: { controls(summary) },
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
            fitAll(TransportSummary(legs: tripContext.transportLegs, mode: .flight, year: year))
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

    private func globeContent(_ summary: TransportSummary) -> GlobeContent {
        let palette = GlobePalette.palette(for: colorScheme)
        var content = GlobeContent(
            mode: .flight, routes: summary.routes, stops: summary.stops,
            // 日间固定用近黑色；夜间取主题中较亮的一端，在深色地球上更清楚。
            accent: palette.route ?? theme.routeColor(step: 1, of: 2, for: colorScheme),
            palette: palette
        )
        switch selection {
        case let .flight(uuid):
            guard let flight = summary.legs.first(where: { $0.uuid == uuid }), let arc = flight.arc else { break }
            content.highlightedRouteIDs = [GlobeRoute.id(for: flight)]
            content.highlightedStopNames = [flight.departureStopName, flight.arrivalStopName]
            content.animatedArc = arc
        case let .airport(code):
            let routes = summary.routes.filter { $0.stopNames.contains(code) }
            content.highlightedRouteIDs = Set(routes.map(\.id))
            content.highlightedStopNames = Set(routes.flatMap(\.stopNames)).union([code])
        case nil:
            break
        }
        return content
    }

    private func controls(_ summary: TransportSummary) -> some View {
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

    private func showInitialPosition(_ summary: TransportSummary) {
        if let route = summary.latestRoute() {
            send(.fit(route.arc.framingPoints), isAnimated: false)
        } else {
            // 没有航班时按当前时区估计经度，不请求定位。
            send(.longitude(Double(TimeZone.current.secondsFromGMT()) / 240), isAnimated: false)
        }
    }

    private func fitAll(_ summary: TransportSummary) {
        // 如果只有缺少坐标的航班，保持当前视角。
        if !summary.stops.isEmpty { send(.fit(summary.stops.map(\.direction))) }
    }

    private func select(_ hit: GlobeHit?, in summary: TransportSummary) {
        switch hit {
        case let .stop(code): selection = .airport(code)
        case let .route(id):
            selection = summary.routes.first { $0.id == id }.map { .flight($0.legs[0].uuid) }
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

    private func panelContent(_ summary: TransportSummary) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if summary.legs.isEmpty {
                        emptyContent
                    } else {
                        TransportStatisticsCard(mode: .flight, statistics: summary.statistics)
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
    private func tickets(_ summary: TransportSummary) -> some View {
        let groups = Dictionary(grouping: summary.legs, by: \.departureYear)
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
