import Combine
import Foundation

/// 决定地图显示哪一天或全部足迹，并保存算好的内容。数据库读取和轨迹计算都在后台进行。
@MainActor
final class FootprintRepository: ObservableObject {
    private struct Target: Equatable {
        let userUuid: String
        let tripUuid: String
        var legs: [TransportLeg]
    }

    @Published private(set) var selection: FootprintSelection
    // 有足迹、飞行或火车的日期，从早到晚排列。
    @Published private(set) var days: [Date] = []
    // 第一次读取完成前为空；切换日期时保留原内容，直到新内容算好。
    @Published private(set) var content: FootprintMapContent?
    @Published private(set) var errorMessage: String?
    // 最近查看的日期，显示“全部”时用它返回。
    @Published private(set) var lastDay: Date

    private let store: LocalFootprintStore
    private var target: Target?
    private var timeZone = TimeZone.current
    private var hasManualSelection = false
    // 删除打卡后留在当前日期，即使这一天已经没有足迹；有新足迹或到了第二天再恢复默认选择。
    private var isStayingAfterRemoval = false
    private var isVisible = false
    private var overview: FootprintOverview?
    private var allMap: FootprintAllMap?
    private var dayMaps: [Date: FootprintDayMap] = [:]
    private var loadTask: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []

    init(store: LocalFootprintStore = .shared) {
        self.store = store
        let today = CalendarDay.day(containing: Date(), in: .current)
        lastDay = today
        selection = .day(today)
        // 通知都在主线程发出：足迹只在主线程写入，系统通知先转到主线程。
        store.changes.sink { [weak self] change in
            MainActor.assumeIsolated { self?.handle(change) }
        }
        .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isStayingAfterRemoval = false
                    self?.refresh()
                }
            }
            .store(in: &subscriptions)
    }

    // MARK: - 日期

    var today: Date { CalendarDay.day(containing: Date(), in: timeZone) }

    var previousDay: Date? {
        guard case .day(let day) = selection else { return nil }
        return days.last { $0 < day }
    }

    var nextDay: Date? {
        guard case .day(let day) = selection else { return nil }
        return days.first { $0 > day }
    }

    /// 所选范围没有内容时的提示；内容尚未读完时不提示。
    var emptyDescription: String? {
        guard let content, content.selection == selection else { return nil }
        switch content.body {
        case .all:
            return days.isEmpty ? "这份行程还没有足迹" : nil
        case .day(let map):
            guard map.isEmpty else { return nil }
            return map.day == today ? "今天还没有足迹" : "这一天没有可以显示的足迹"
        }
    }

    /// 用户没有选择日期时显示的一天：今天，或今天之前最近的一天，否则是之后最早的一天。
    static func defaultDay(today: Date, days: [Date]) -> Date {
        days.last { $0 <= today } ?? days.first ?? today
    }

    // MARK: - 页面调用

    func show(userUuid: String, tripUuid: String, legs: [TransportLeg]) {
        let newTarget = Target(userUuid: userUuid, tripUuid: tripUuid, legs: legs)
        if newTarget != target {
            // 如果只有飞行或火车变化，保留用户选择的日期。
            if target?.userUuid != userUuid || target?.tripUuid != tripUuid {
                hasManualSelection = false
                isStayingAfterRemoval = false
                content = nil
                days = []
            }
            target = newTarget
            discardLoadedData()
        }
        refresh()
    }

    /// 页面不可见时不读取也不计算，重新显示时再一次更新。
    func setVisible(_ isVisible: Bool) {
        guard self.isVisible != isVisible else { return }
        self.isVisible = isVisible
        if isVisible { refresh() }
    }

    func select(_ newSelection: FootprintSelection) {
        hasManualSelection = true
        setSelection(newSelection)
        refresh()
    }

    // MARK: - 读取

    private func setSelection(_ newSelection: FootprintSelection) {
        if selection != newSelection { selection = newSelection }
        if case .day(let day) = newSelection, lastDay != day { lastDay = day }
    }

    private func discardLoadedData() {
        overview = nil
        allMap = nil
        dayMaps = [:]
    }

    private func handle(_ change: FootprintChange) {
        guard let target, change.userUuid == target.userUuid else { return }
        switch change.kind {
        case .modified(let tripUuid, _):
            guard tripUuid == nil || tripUuid == target.tripUuid else { return }
            discardLoadedData()
            refresh()
        case .added(let footprints):
            let added = footprints.filter { $0.tripUuid == target.tripUuid }
            if !added.isEmpty { add(added) }
        case .removed(let footprint):
            guard footprint.tripUuid == target.tripUuid else { return }
            isStayingAfterRemoval = true
            discardLoadedData()
            refresh()
        }
    }

    private func add(_ footprints: [TravelFootprint]) {
        isStayingAfterRemoval = false
        // 如果概况还没读取完，读取结果可能不包含新足迹，重新开始读取。
        guard var overview else {
            refresh()
            return
        }
        overview.addPositions(footprints.filter { $0.footprintType == .automaticGPS }.map {
            FootprintPosition(
                recordedAt: $0.occurredAt, latitude: $0.latitude, longitude: $0.longitude,
                accuracyM: $0.accuracyM, speedMps: $0.speedMps
            )
        })
        overview.addMarkers(footprints.filter { $0.footprintType != .automaticGPS }.map(FootprintDisplayPoint.init(footprint:)))
        overview.finishDays()
        self.overview = overview
        allMap = nil
        let changedDays = Set(footprints.flatMap {
            FootprintOverview.days(from: $0.occurredAt, to: $0.endedAt ?? $0.occurredAt, in: timeZone)
        })
        for day in changedDays { dayMaps[day] = nil }
        // 如果正在看没有变化的某一天，只需要更新日历标记。
        if hasManualSelection, case .day(let day) = selection, !changedDays.contains(day) {
            if days != overview.days { days = overview.days }
        } else {
            refresh()
        }
    }

    private func refresh() {
        guard isVisible, target != nil else { return }
        if timeZone != TimeZone.current {
            timeZone = .current
            discardLoadedData()
        }
        loadTask?.cancel()
        loadTask = Task { await load() }
    }

    private func load() async {
        guard let target else { return }
        do {
            if overview == nil {
                let loaded = try await store.mapOverview(
                    userUuid: target.userUuid, tripUuid: target.tripUuid, legs: target.legs, timeZone: timeZone
                )
                guard !Task.isCancelled else { return }
                overview = loaded
            }
            guard let overview else { return }
            if days != overview.days { days = overview.days }
            if !hasManualSelection, !isStayingAfterRemoval {
                setSelection(.day(Self.defaultDay(today: today, days: overview.days)))
            }
            switch selection {
            case .all:
                let map = allMap ?? FootprintAllMap(
                    dots: overview.dots, checkins: overview.checkins, visits: overview.visits
                )
                allMap = map
                publish(FootprintMapContent(map))
            case .day(let day):
                var map = dayMaps[day]
                if map == nil {
                    map = try await store.mapDay(
                        day, userUuid: target.userUuid, tripUuid: target.tripUuid, legs: target.legs, timeZone: timeZone
                    )
                    guard !Task.isCancelled else { return }
                }
                guard let map else { return }
                dayMaps[day] = map
                publish(FootprintMapContent(map))
            }
            errorMessage = nil
        } catch {
            // 如果读取期间又开始了新的读取，由新的读取给出结果。
            guard !Task.isCancelled else { return }
            errorMessage = "足迹读取失败：\(error.localizedDescription)"
        }
    }

    private func publish(_ newContent: FootprintMapContent) {
        if content != newContent { content = newContent }
    }

    /// 等待正在进行的读取完成，供测试使用。
    func waitUntilLoaded() async {
        while let task = loadTask {
            await task.value
            if loadTask == task { return }
        }
    }
}
