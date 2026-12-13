import Combine
import Foundation
import OSLog

/// 保存在手机缓存目录中的每日汇总。系统可能清理它，之后会重新计算。
struct FootprintStatisticsCache: Codable, Sendable {
    /// 飞行或火车中会影响统计的内容，用来找出哪些行程有变化。
    struct Leg: Codable, Hashable, Sendable {
        let uuid: String
        let mode: TransportMode
        let departureAt: Date
        let departureUtcOffsetMinutes: Int
        let arrivalAt: Date
        let coordinates: [Double?]

        init(_ leg: TransportLeg) {
            uuid = leg.uuid
            mode = leg.mode
            departureAt = leg.departureAt
            departureUtcOffsetMinutes = leg.departureUtcOffsetMinutes
            arrivalAt = leg.arrivalAt
            coordinates = [leg.departureLatitude, leg.departureLongitude, leg.arrivalLatitude, leg.arrivalLongitude]
        }
    }

    var days: [FootprintDaySummary]
    var transports: [TransportDistance]
    var legs: Set<Leg>
    let timeZoneIdentifier: String
    var computedAt: Date
}

/// 上次统计之后发生的足迹变化。
struct FootprintStatisticsChanges: Codable, Equatable {
    var days: Set<Date> = []
    // 如果无法知道哪些日期有变化，需要全部重新计算。
    var affectsAllDays = false
    // 如果不是新记录的足迹，而是导入、撤销导入、云端合并或删除打卡，不等满 30 分钟。
    var isUrgent = false

    init() {}

    init(_ kind: FootprintChange.Kind, timeZone: TimeZone) {
        switch kind {
        case .added(let footprints):
            for footprint in footprints {
                days.formUnion(FootprintOverview.days(
                    from: footprint.occurredAt, to: footprint.endedAt ?? footprint.occurredAt, in: timeZone
                ))
            }
        case .modified(_, let times?):
            for time in times {
                days.formUnion(FootprintOverview.days(from: time.lowerBound, to: time.upperBound, in: timeZone))
            }
            isUrgent = !days.isEmpty
        case .modified(_, nil):
            affectsAllDays = true
            isUrgent = true
        case .removed(let footprint):
            days = [CalendarDay.day(containing: footprint.occurredAt, in: timeZone)]
            isUrgent = true
        }
    }

    mutating func merge(_ other: FootprintStatisticsChanges) {
        days.formUnion(other.days)
        affectsAllDays = affectsAllDays || other.affectsAllDays
        isUrgent = isUrgent || other.isUrgent
    }
}

/// “统计”页面的内容。每日汇总最多使用 30 分钟，到期后只重算有变化的日期。
@MainActor
final class FootprintStatisticsStore: ObservableObject {
    static let shared = FootprintStatisticsStore()
    static let maximumAge: TimeInterval = 30 * 60
    // 计算规则改变时加 1，旧文件不再使用。
    private static let cacheVersion = 1

    private enum Update {
        case allDays
        case days(Set<Date>)
    }

    // 第一次计算完成前为空。
    @Published private(set) var report: FootprintStatisticsReport?
    @Published private(set) var statistics: FootprintStatistics?
    @Published private(set) var range: StatisticsRange?
    @Published private(set) var updatedAt: Date?
    @Published private(set) var isUpdating = false
    @Published private(set) var errorMessage: String?

    private let store: LocalFootprintStore
    private let directory: URL
    private let defaults: UserDefaults
    private let now: () -> Date

    private var userUuid: String?
    private var legs: [TransportLeg] = []
    private var isVisible = false
    private var cache: FootprintStatisticsCache?
    // 用户没有选择范围时，跟随数据显示默认的月份。
    private var hasManualRange = false
    // 最近查看的月份和年份，从其他范围切换回来时使用。
    private var lastMonth: StatisticsRange?
    private var lastYear: StatisticsRange?
    private var isRefreshRequested = false
    // 计算期间又发生的变化，不包含在本次结果中，留到下一次。
    private var changesDuringUpdate = FootprintStatisticsChanges()
    private var updateTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var rangeTask: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []

    init(
        store: LocalFootprintStore = .shared,
        directory: URL = URL.cachesDirectory.appending(path: "FootprintStatistics"),
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.directory = directory
        self.defaults = defaults
        self.now = now
        // 足迹只在主线程写入，通知也在主线程发出。
        store.changes.sink { [weak self] change in
            MainActor.assumeIsolated { self?.handle(change) }
        }
        .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.updateIfNeeded() } }
            .store(in: &subscriptions)
    }

    // MARK: - 页面调用

    /// 页面显示时，以及飞行和火车变化后调用。
    func show(userUuid: String, legs: [TransportLeg]) {
        if self.userUuid != userUuid {
            cancelTasks()
            self.userUuid = userUuid
            cache = nil
            report = nil
            statistics = nil
            range = nil
            updatedAt = nil
            errorMessage = nil
            hasManualRange = false
            lastMonth = nil
            lastYear = nil
            isRefreshRequested = false
        }
        self.legs = legs
        isVisible = true
        updateIfNeeded()
    }

    /// 离开页面后停止计算，也不再定时更新。
    func hide() {
        isVisible = false
        cancelTasks()
    }

    /// 用户点击刷新或重试，不等满 30 分钟。
    func refresh() {
        isRefreshRequested = true
        updateIfNeeded()
    }

    // MARK: - 统计范围

    func select(_ newRange: StatisticsRange) {
        hasManualRange = true
        setRange(newRange)
    }

    var previousRange: StatisticsRange? {
        guard let range else { return nil }
        return availableRanges.last { $0.start < range.start }
    }

    var nextRange: StatisticsRange? {
        guard let range else { return nil }
        return availableRanges.first { $0.start > range.start }
    }

    private var availableRanges: [StatisticsRange] {
        guard let report, let range else { return [] }
        return switch range {
        case .all: []
        case .month: report.months
        case .year: report.years
        }
    }

    /// 切换到全部足迹。
    func showAll() {
        guard let report, !report.isEmpty else { return }
        select(.all)
    }

    /// 切换到最近查看的年份；从月切换时就是该月所在的年份。
    func showYear() {
        if let recentYear { select(recentYear) }
    }

    /// 切换到上次查看的月份；如果之后又换了年份，显示该年最近有内容的月份。
    func showMonth() {
        guard let report, let recentYear else { return }
        let months = report.months.filter { recentYear.contains($0.start) }
        if let month = months.first(where: { $0 == lastMonth }) ?? months.last { select(month) }
    }

    /// 最近查看的年份；如果该年的内容已被删除，使用最近有内容的年份。
    private var recentYear: StatisticsRange? {
        guard let report else { return nil }
        return report.years.first { $0 == lastYear } ?? report.years.last
    }

    private func setRange(_ newRange: StatisticsRange?) {
        if range != newRange { range = newRange }
        switch newRange {
        case .month(let start):
            lastMonth = newRange
            lastYear = .year(CalendarDay.yearStart(of: start))
        case .year: lastYear = newRange
        case .all, nil: break
        }
        rangeTask?.cancel()
        guard let newRange, let report else {
            statistics = nil
            return
        }
        // 整年和全部足迹的方格较多，在后台合并；完成前保留原来的数字。
        rangeTask = Task {
            let result = await Task.detached { FootprintStatistics(report: report, range: newRange) }.value
            if !Task.isCancelled { statistics = result }
        }
    }

    // MARK: - 足迹变化

    private func handle(_ change: FootprintChange) {
        let new = FootprintStatisticsChanges(change.kind, timeZone: .current)
        guard !new.days.isEmpty || new.affectsAllDays else { return }
        let old = pendingChanges(userUuid: change.userUuid)
        var merged = old
        merged.merge(new)
        // 同一天的大量定位点只写入一次。
        if merged != old { savePending(merged, userUuid: change.userUuid) }
        guard change.userUuid == userUuid else { return }
        changesDuringUpdate.merge(new)
        if new.isUrgent { updateIfNeeded() }
    }

    // 页面没有打开、App 在后台记录时也要记下变化，所以保存在 UserDefaults，只包含日期，不包含位置。
    private static func pendingKey(_ userUuid: String) -> String { "vago.statistics.changes.\(userUuid)" }

    private func pendingChanges(userUuid: String) -> FootprintStatisticsChanges {
        guard let data = defaults.data(forKey: Self.pendingKey(userUuid)) else { return FootprintStatisticsChanges() }
        do {
            return try JSONDecoder().decode(FootprintStatisticsChanges.self, from: data)
        } catch {
            Logger().error("统计的变化记录无法读取，将全部重新计算：\(error.localizedDescription)")
            var changes = FootprintStatisticsChanges()
            changes.affectsAllDays = true
            return changes
        }
    }

    private func savePending(_ changes: FootprintStatisticsChanges, userUuid: String) {
        if changes == FootprintStatisticsChanges() {
            defaults.removeObject(forKey: Self.pendingKey(userUuid))
        } else {
            do {
                defaults.set(try JSONEncoder().encode(changes), forKey: Self.pendingKey(userUuid))
            } catch {
                fatalError("统计的变化记录无法编码：\(error)")
            }
        }
    }

    // MARK: - 计算

    private func cancelTasks() {
        for task in [updateTask, expiryTask, rangeTask] { task?.cancel() }
        updateTask = nil
        expiryTask = nil
        rangeTask = nil
        isUpdating = false
    }

    private func updateIfNeeded() {
        // 正在计算时不重复开始，本次完成后会再检查一遍。
        guard isVisible, let userUuid, updateTask == nil else { return }
        expiryTask?.cancel()
        updateTask = Task {
            await update(userUuid: userUuid)
            guard !Task.isCancelled else { return }
            updateTask = nil
            isUpdating = false
            scheduleExpiry()
        }
    }

    private func scheduleExpiry() {
        // 如果计算失败，由用户点击重试，不自动反复计算。
        guard let cache, errorMessage == nil else { return }
        let delay = max(Self.maximumAge - now().timeIntervalSince(cache.computedAt), 1)
        expiryTask = Task {
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { updateIfNeeded() }
        }
    }

    private func update(userUuid: String) async {
        if cache == nil {
            let loaded = await loadCache(userUuid: userUuid)
            // 如果读取期间切换了账号，不能使用原账号的内容。
            guard !Task.isCancelled else { return }
            cache = loaded
        }
        if report == nil || statistics == nil {
            await publish()
            guard !Task.isCancelled else { return }
        }
        while let update = nextUpdate(userUuid: userUuid) {
            isUpdating = true
            do {
                try await compute(update, userUuid: userUuid)
            } catch {
                guard !Task.isCancelled else { return }
                isRefreshRequested = false
                errorMessage = "统计失败：\(error.localizedDescription)"
                return
            }
            guard !Task.isCancelled else { return }
            await publish()
            guard !Task.isCancelled else { return }
        }
    }

    /// 现在需要重新计算哪些日期；还不需要计算时返回 nil。
    private func nextUpdate(userUuid: String) -> Update? {
        guard let cache, cache.timeZoneIdentifier == TimeZone.current.identifier else { return .allDays }
        let changes = pendingChanges(userUuid: userUuid)
        let changedLegs = cache.legs.symmetricDifference(legs.map(FootprintStatisticsCache.Leg.init))
        let age = now().timeIntervalSince(cache.computedAt)
        // 如果手机时间被调早，age 会是负数，也重新计算。
        guard isRefreshRequested || changes.isUrgent || !changedLegs.isEmpty || !(0..<Self.maximumAge).contains(age) else {
            return nil
        }
        if changes.affectsAllDays { return .allDays }
        var days = changes.days
        for leg in changedLegs where leg.departureAt <= leg.arrivalAt {
            days.formUnion(FootprintOverview.days(from: leg.departureAt, to: leg.arrivalAt, in: .current))
        }
        return .days(days)
    }

    private func compute(_ update: Update, userUuid: String) async throws {
        isRefreshRequested = false
        changesDuringUpdate = FootprintStatisticsChanges()
        let legs = legs
        let timeZone = TimeZone.current
        let days: Set<Date>? = if case .days(let days) = update { days } else { nil }
        let (summaries, transports) = try await store.statistics(
            userUuid: userUuid, legs: legs, timeZone: timeZone, days: days
        )
        try Task.checkCancellation()
        var allSummaries = summaries
        if let days, let cache { allSummaries += cache.days.filter { !days.contains($0.day) } }
        let newCache = FootprintStatisticsCache(
            days: allSummaries.sorted { $0.day < $1.day }, transports: transports,
            legs: Set(legs.map(FootprintStatisticsCache.Leg.init)), timeZoneIdentifier: timeZone.identifier,
            computedAt: now()
        )
        try await save(newCache, userUuid: userUuid)
        try Task.checkCancellation()
        // 保存成功后才清除变化记录，中途退出 App 时下次会重新计算。
        savePending(changesDuringUpdate, userUuid: userUuid)
        cache = newCache
        errorMessage = nil
    }

    /// 根据每日汇总更新页面。
    private func publish() async {
        guard let cache else { return }
        let now = now()
        let report = await Task.detached {
            FootprintStatisticsReport(days: cache.days, transports: cache.transports, now: now)
        }.value
        guard !Task.isCancelled else { return }
        self.report = report
        updatedAt = cache.computedAt
        // 如果所选范围的内容已被删除，也回到默认月份。
        let ranges = report.isEmpty ? [] : [.all] + report.months + report.years
        if let range, hasManualRange, ranges.contains(range) {
            setRange(range)
        } else {
            hasManualRange = false
            setRange(report.defaultMonth(today: CalendarDay.day(containing: now, in: .current)))
        }
    }

    // MARK: - 缓存文件

    private func cacheURL(userUuid: String) -> URL {
        directory.appending(path: "v\(Self.cacheVersion)-\(userUuid).plist")
    }

    private func loadCache(userUuid: String) async -> FootprintStatisticsCache? {
        let url = cacheURL(userUuid: userUuid)
        return await Task.detached {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            do {
                return try PropertyListDecoder().decode(FootprintStatisticsCache.self, from: Data(contentsOf: url))
            } catch {
                // 缓存可以由足迹重新算出，读不出来时全部重新计算。
                Logger().error("足迹统计缓存无法读取，将重新计算：\(error.localizedDescription)")
                return nil
            }
        }.value
    }

    private func save(_ cache: FootprintStatisticsCache, userUuid: String) async throws {
        let url = cacheURL(userUuid: userUuid)
        let directory = directory
        try await Task.detached {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // 汇总包含到过的位置，锁屏后不能读取。
            try encoder.encode(cache).write(to: url, options: [.atomic, .completeFileProtection])
        }.value
    }

    /// 等待正在进行的计算完成，供测试使用。
    func waitUntilUpdated() async {
        await updateTask?.value
        await rangeTask?.value
    }
}
