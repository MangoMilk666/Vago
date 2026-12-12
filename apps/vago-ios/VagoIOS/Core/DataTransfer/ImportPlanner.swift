import CoreLocation
import Foundation

/// 没有行程的一组记录要放到哪里。
enum ImportTripChoice: Hashable, Sendable {
    case existing(String)
    // 编号在用户选择时生成，重新计算预览不会改变。
    case new(uuid: String, title: String)
    case skip
}

/// 用户在预览页上可以调整的内容。
struct ImportOptions: Sendable {
    var mode = ImportMode.append {
        // 替换后可选的行程不同，原来的选择可能指向将被删除的行程。
        didSet { if mode != oldValue { choices = [:] } }
    }
    var timeZone: TimeZone = .current
    var currency = "CNY"
    var overwritesExisting = false
    var choices: [String: ImportTripChoice] = [:]
}

/// 计算预览所需的本机已有内容。
struct ImportContext: Sendable {
    let userUuid: String
    let trips: [Trip]
    let removedTripUuids: Set<String>
    // 键是行程编号，只需要包含文件中出现过的行程。
    let days: [String: [ItineraryDay]]
    let legs: [TransportLeg]
    let footprints: [ExistingFootprint]
}

struct ImportCounts: Equatable, Sendable {
    var points = 0
    var checkins = 0
    var visits = 0
    var legs = 0

    var total: Int { points + checkins + visits + legs }
}

/// 日期连续、无法自动确定行程的一组记录。
struct ImportDateGroup: Identifiable, Sendable {
    let id: String
    let start: Date
    var end: Date
    // 起止日期包含这些日期的行程；为空表示没有对应的行程。
    let candidates: [String]
    var counts = ImportCounts()
}

struct ImportTripSummary: Identifiable, Sendable {
    let trip: Trip
    let isNew: Bool
    let isRestored: Bool
    var counts = ImportCounts()
    var dayCount = 0

    var id: String { trip.uuid }
}

/// 按当前选择计算出的导入结果；预览显示的数量就是将要写入的数量。
struct ImportPlan {
    // 只有选择全量替换时才有值。
    var replacement: ImportReplacement?
    var groups: [ImportDateGroup] = []
    // 可供用户选择的行程：本机已有的和文件中的。
    var trips: [Trip] = []
    var summaries: [ImportTripSummary] = []
    var tripChanges = TripImportChanges()
    var footprintChanges = FootprintImportChanges()
    var counts = ImportCounts()
    var duplicateCount = 0
    var overlappingPointCount = 0
    var tooCloseCheckinCount = 0
    var skippedByChoiceCount = 0
    // 与本机内容不同的行程、日程、打卡和交通行程数量。
    var differingCount = 0
    var needsCurrency = false
    var notices: [String] = []

    /// 判断每一组记录是否都已经有去处。
    func hasAllChoices(_ options: ImportOptions) -> Bool {
        groups.allSatisfy { group in
            switch options.choices[group.id] {
            case nil: false
            case let .new(_, title): title.nonBlank != nil && title.unicodeScalars.count <= 100
            case .existing, .skip: true
            }
        }
    }

    var hasChanges: Bool {
        !footprintChanges.isEmpty || !tripChanges.trips.isEmpty || !tripChanges.restoredTripUuids.isEmpty
            || !tripChanges.days.isEmpty || !tripChanges.legs.isEmpty
    }
}

/// 查重、匹配行程并计算要写入的内容。只做计算，不读写数据库，可以在后台线程反复执行。
struct ImportPlanner {
    // 同一个 App 的相邻点间隔不超过 20 分钟时，视为一直在记录。
    private static let recordingGap: TimeInterval = 20 * 60
    private static let minimumCheckinDistance: CLLocationDistance = 30
    private static let fastSpeed = 55.0
    private static let fastPointNoticeCount = 3

    private let bundle: ImportBundle
    private let context: ImportContext
    private let options: ImportOptions
    private let batchUuid: String
    private let today: Date
    private let existingFootprints: [String: ExistingFootprint]
    private let existingLegs: [String: TransportLeg]
    private var plan = ImportPlan()
    private var addedKeys = Set<String>()
    private var tripsByUuid: [String: Trip] = [:]
    private var tripOrder: [String] = []
    private var summaries: [String: ImportTripSummary] = [:]
    // 文件中的行程编号与导入后编号的对应关系。
    private var fileTripTargets: [String: String] = [:]

    static func plan(
        bundle: ImportBundle, context: ImportContext, options: ImportOptions, batchUuid: String, now: Date = Date()
    ) -> ImportPlan {
        let replacement = options.mode == .replace ? ImportReplacement(bundle: bundle, context: context) : nil
        var planner = ImportPlanner(
            bundle: bundle, context: replacement.map { context.removing($0.kinds) } ?? context,
            options: options, batchUuid: batchUuid,
            today: CalendarDay.day(containing: now, in: options.timeZone)
        )
        var plan = planner.run()
        if let replacement {
            plan.replacement = replacement
            plan.tripChanges.replacedKinds = replacement.kinds
            plan.footprintChanges.replacedKinds = replacement.kinds
        }
        return plan
    }

    private init(bundle: ImportBundle, context: ImportContext, options: ImportOptions, batchUuid: String, today: Date) {
        self.bundle = bundle
        self.context = context
        self.options = options
        self.batchUuid = batchUuid
        self.today = today
        existingFootprints = Dictionary(
            context.footprints.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }
        )
        existingLegs = Dictionary(context.legs.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private mutating func run() -> ImportPlan {
        plan.notices = bundle.notices
        for trip in context.trips { addTrip(trip) }
        mergeTrips()
        plan.trips = tripOrder.map { tripsByUuid[$0]! }

        let assignments = assignTrips()
        plan.groups = assignments.groups
        for group in plan.groups {
            createTripIfChosen(for: group)
        }
        addLegs(assignments.legs)
        addCheckins(assignments.checkins)
        addVisits(assignments.visits)
        addAllPoints(assignments.points)
        noticeFastPoints()
        plan.summaries = tripOrder.compactMap { summaries[$0] }
            .filter { $0.isNew || $0.isRestored || $0.counts.total > 0 || $0.dayCount > 0 }
        return plan
    }

    private mutating func addTrip(_ trip: Trip, isNew: Bool = false, isRestored: Bool = false) {
        if tripsByUuid[trip.uuid] == nil { tripOrder.append(trip.uuid) }
        tripsByUuid[trip.uuid] = trip
        summaries[trip.uuid] = ImportTripSummary(trip: trip, isNew: isNew, isRestored: isRestored)
    }

    // MARK: - 行程和日程

    private mutating func mergeTrips() {
        let isSameAccount = bundle.accountKey == StableIdentifier.accountKey(userUuid: context.userUuid)
        for item in bundle.trips {
            // 服务端的行程编号在所有用户之间唯一，其他账号导出的行程要换一个编号。
            let uuid = isSameAccount ? item.trip.uuid : derivedTripUuid(item.trip.uuid)
            // 同时选了同一行程的两份文件时，只使用第一份。
            guard fileTripTargets[item.trip.uuid] == nil else { continue }
            fileTripTargets[item.trip.uuid] = uuid
            let trip = Trip(
                uuid: uuid, title: item.trip.title, destination: item.trip.destination,
                startDate: item.trip.startDate, endDate: item.trip.endDate, status: item.trip.status
            )
            if let existing = tripsByUuid[uuid] {
                let isRestored = context.removedTripUuids.contains(uuid)
                if isRestored { plan.tripChanges.restoredTripUuids.insert(uuid) }
                addTrip(existing, isRestored: isRestored)
                if !(existing.hasSameDetails(as: trip) && existing.status == trip.status) {
                    plan.differingCount += 1
                    if options.overwritesExisting {
                        plan.tripChanges.trips.append(trip)
                        addTrip(trip, isRestored: isRestored)
                    }
                }
            } else {
                plan.tripChanges.trips.append(trip)
                addTrip(trip, isNew: true)
            }
            mergeDays(item.days, tripUuid: uuid)
        }
    }

    private mutating func mergeDays(_ days: [ItineraryDay], tripUuid: String) {
        let existing = Dictionary(
            (context.days[tripUuid] ?? []).map { ($0.dayDate, $0) }, uniquingKeysWith: { first, _ in first }
        )
        for day in days {
            if let current = existing[day.dayDate], !current.isEmpty {
                if current.hasSameContent(as: day) { continue }
                plan.differingCount += 1
                guard options.overwritesExisting else { continue }
            }
            plan.tripChanges.days.append(TripImportChanges.Day(tripUuid: tripUuid, day: day))
            summaries[tripUuid]?.dayCount += 1
        }
    }

    private func derivedTripUuid(_ uuid: String) -> String {
        StableIdentifier.hex("vago:trip:\(context.userUuid):\(uuid)")
    }

    private mutating func createTripIfChosen(for group: ImportDateGroup) {
        guard case let .new(uuid, title) = options.choices[group.id] else { return }
        let status: TripStatus = group.end < today ? .ended : group.start > today ? .notStarted : .inProgress
        let trip = Trip(
            uuid: uuid, title: title.trimmingCharacters(in: .whitespacesAndNewlines), destination: nil,
            startDate: group.start, endDate: group.end, status: status.rawValue
        )
        plan.tripChanges.trips.append(trip)
        addTrip(trip, isNew: true)
    }

    // MARK: - 匹配行程

    /// 每条记录的去处：行程编号，或等待用户选择的日期分组。
    private enum Target {
        case trip(String)
        case group(String)
    }

    private struct Assignments {
        var groups: [ImportDateGroup] = []
        var points: [Target] = []
        var checkins: [Target] = []
        var visits: [Target] = []
        var legs: [Target] = []
    }

    private func assignTrips() -> Assignments {
        enum Place {
            case trip(String)
            case day(Date)
        }
        var candidatesByDay: [Date: [String]] = [:]

        func place(fileTripUuid: String?, day: () -> Date) -> Place {
            if let fileTripUuid, let uuid = resolveTrip(fileTripUuid) { return .trip(uuid) }
            let date = day()
            if candidatesByDay[date] == nil {
                candidatesByDay[date] = tripOrder.filter {
                    tripsByUuid[$0]!.startDate <= date && date <= tripsByUuid[$0]!.endDate
                }
            }
            // 如果当天只属于一份行程，直接放入这份行程。
            let candidates = candidatesByDay[date]!
            return candidates.count == 1 ? .trip(candidates[0]) : .day(date)
        }
        func places(_ items: [ImportBundle.Footprint]) -> [Place] {
            items.map { item in
                // 如果本机已有这条记录，它已经有行程，不需要用户再选。
                if let record = existingRecord(item) { return .trip(record.tripUuid) }
                return place(fileTripUuid: item.fileTripUuid) {
                    CalendarDay.day(containing: item.footprint.occurredAt, in: options.timeZone)
                }
            }
        }

        let points = places(bundle.points)
        let checkins = places(bundle.checkins)
        let visits = places(bundle.visits)
        let legs = bundle.legs.map { item -> Place in
            if let existing = existingLegs[item.leg.uuid] { return .trip(existing.tripUuid) }
            return place(fileTripUuid: item.fileTripUuid) {
                // 如果文件写明了出发地时差，按出发地当天的日期匹配。
                let zone = item.needsDepartureOffset ? options.timeZone : item.leg.departureZone
                return CalendarDay.day(containing: item.leg.departureAt, in: zone)
            }
        }

        // 候选行程相同的连续日期合成一组，由用户一次选择。
        var result = Assignments()
        var groupByDay: [Date: Int] = [:]
        for day in candidatesByDay.filter({ $0.value.count != 1 }).keys.sorted() {
            let candidates = candidatesByDay[day]!
            if let last = result.groups.last, CalendarDay.next(last.end) == day, last.candidates == candidates {
                result.groups[result.groups.count - 1].end = day
            } else {
                result.groups.append(ImportDateGroup(
                    id: "\(CalendarDay.string(from: day))|\(candidates.joined(separator: ","))",
                    start: day, end: day, candidates: candidates
                ))
            }
            groupByDay[day] = result.groups.count - 1
        }

        func targets(_ places: [Place], _ count: WritableKeyPath<ImportCounts, Int>) -> [Target] {
            places.map { place in
                switch place {
                case let .trip(uuid):
                    return .trip(uuid)
                case let .day(day):
                    let index = groupByDay[day]!
                    result.groups[index].counts[keyPath: count] += 1
                    return .group(result.groups[index].id)
                }
            }
        }
        let pointTargets = targets(points, \.points)
        let checkinTargets = targets(checkins, \.checkins)
        let visitTargets = targets(visits, \.visits)
        let legTargets = targets(legs, \.legs)
        result.points = pointTargets
        result.checkins = checkinTargets
        result.visits = visitTargets
        result.legs = legTargets
        return result
    }

    /// 只选了 CSV、没有行程文件时，在本机查找原编号和换算后的编号。
    private func resolveTrip(_ fileTripUuid: String) -> String? {
        if let target = fileTripTargets[fileTripUuid] { return target }
        return [fileTripUuid, derivedTripUuid(fileTripUuid)].first { tripsByUuid[$0] != nil }
    }

    /// 返回记录最终所属的行程；用户选择不导入或还没有选择时为 nil。
    private func tripUuid(for target: Target) -> String? {
        switch target {
        case let .trip(uuid): uuid
        case let .group(id):
            switch options.choices[id] {
            case let .existing(uuid): uuid
            case let .new(uuid, _): uuid
            case .skip, nil: nil
            }
        }
    }

    private mutating func count(_ path: WritableKeyPath<ImportCounts, Int>, tripUuid: String) {
        plan.counts[keyPath: path] += 1
        summaries[tripUuid]?.counts[keyPath: path] += 1
    }

    // MARK: - 交通行程

    private mutating func addLegs(_ targets: [Target]) {
        var known = existingLegs
        for (item, target) in zip(bundle.legs, targets) {
            guard let tripUuid = tripUuid(for: target) else {
                plan.skippedByChoiceCount += 1
                continue
            }
            var leg = item.leg
            leg.tripUuid = tripUuid
            leg.importBatchUuid = batchUuid
            if item.needsDepartureOffset { leg.departureUtcOffsetMinutes = options.timeZone.offsetMinutes(at: leg.departureAt) }
            if item.needsArrivalOffset { leg.arrivalUtcOffsetMinutes = options.timeZone.offsetMinutes(at: leg.arrivalAt) }
            if item.needsCurrency {
                plan.needsCurrency = true
                leg.currency = options.currency
            }
            if let existing = known[leg.uuid] {
                if existing.hasSameContent(as: leg) {
                    plan.duplicateCount += 1
                    continue
                }
                plan.differingCount += 1
                guard options.overwritesExisting else { continue }
                // 覆盖已有记录时保留它原来的行程和导入批次，撤销这次导入不会删掉它。
                leg.tripUuid = existing.tripUuid
                leg.importBatchUuid = existing.importBatchUuid
                plan.tripChanges.legs.append(leg)
            } else {
                plan.tripChanges.legs.append(leg)
                count(\.legs, tripUuid: tripUuid)
            }
            known[leg.uuid] = leg
        }
        var unknownAirports = Set<String>()
        for item in bundle.legs where item.leg.mode == .flight {
            if item.leg.departureLatitude == nil { unknownAirports.insert(item.leg.departurePlace) }
            if item.leg.arrivalLatitude == nil { unknownAirports.insert(item.leg.arrivalPlace) }
        }
        if !unknownAirports.isEmpty {
            let names = unknownAirports.sorted().joined(separator: "、")
            plan.notices.append("机场表中没有 \(names)，相关航班不会在地图上画线。")
        }
    }

    // MARK: - 足迹

    /// 找出本机已有的同一条记录；以前可能用文件中的原始编号保存过。
    private func existingRecord(_ item: ImportBundle.Footprint) -> ExistingFootprint? {
        existingFootprints[item.footprint.clientEventUuid]
            ?? existingFootprints[FootprintMergeKey.normalize(item.rawKey)]
    }

    private mutating func addVisits(_ targets: [Target]) {
        for (item, target) in zip(bundle.visits, targets) {
            if let record = existingRecord(item) {
                // 如果上次导入时还没有离开，这次补上离开时间。
                if record.kind == .visit, record.endedAt == nil, let endedAt = item.footprint.endedAt {
                    plan.footprintChanges.departures[record.key] = endedAt
                } else {
                    plan.duplicateCount += 1
                }
                continue
            }
            add(item, target: target, path: \.visits)
        }
    }

    private mutating func addAllPoints(_ targets: [Target]) {
        // 先处理 Vago 自己的轨迹，再处理 Dots of Life 的轨迹，后者要避开前者已经记录的时间。
        var timesBySource: [String: [String: [Date]]] = [:]
        for record in context.footprints where record.kind == .automaticGPS {
            timesBySource[record.tripUuid, default: [:]][record.dataSource, default: []].append(record.occurredAt)
        }
        let items = Array(zip(bundle.points, targets))
        addPoints(items.filter { $0.0.fileTripUuid != nil }, &timesBySource)
        addPoints(items.filter { $0.0.fileTripUuid == nil }, &timesBySource)
    }

    private mutating func addCheckins(_ targets: [Target]) {
        var checkinsByTrip: [String: [CLLocation]] = [:]
        for record in context.footprints where record.kind == .manualCheckin {
            checkinsByTrip[record.tripUuid, default: []].append(
                CLLocation(latitude: record.latitude, longitude: record.longitude)
            )
        }
        for (item, target) in zip(bundle.checkins, targets) {
            if let record = existingRecord(item) {
                let footprint = item.footprint
                if record.locationName == footprint.locationName, (record.note ?? "") == (footprint.note ?? "") {
                    plan.duplicateCount += 1
                    continue
                }
                plan.differingCount += 1
                if options.overwritesExisting, record.kind == .manualCheckin {
                    plan.footprintChanges.checkinTexts[record.key] = FootprintImportChanges.CheckinText(
                        locationName: footprint.locationName ?? "未命名地点", note: footprint.note
                    )
                }
                continue
            }
            let location = CLLocation(latitude: item.footprint.latitude, longitude: item.footprint.longitude)
            if let tripUuid = tripUuid(for: target) {
                // 服务端不允许同一行程的两次打卡相距不足 30 米，导入后会一直上传失败。
                if checkinsByTrip[tripUuid, default: []].contains(where: {
                    $0.distance(from: location) < Self.minimumCheckinDistance
                }) {
                    plan.tooCloseCheckinCount += 1
                    continue
                }
                checkinsByTrip[tripUuid, default: []].append(location)
            }
            add(item, target: target, path: \.checkins)
        }
    }

    private mutating func addPoints(
        _ items: [(ImportBundle.Footprint, Target)],
        _ timesBySource: inout [String: [String: [Date]]]
    ) {
        var recordedBySource: [String: [String: RecordedTimes]] = [:]
        var addedTimes: [String: [String: [Date]]] = [:]
        for (item, target) in items {
            if existingRecord(item) != nil {
                plan.duplicateCount += 1
                continue
            }
            let source = item.footprint.source
            if let tripUuid = tripUuid(for: target) {
                // 如果另一个 App 在这段时间已经记录过，跳过，否则两组点交错后路线会反复断开。
                if recordedBySource[tripUuid]?[source] == nil {
                    let others = (timesBySource[tripUuid] ?? [:]).filter { $0.key != source }.values.flatMap { $0 }
                    recordedBySource[tripUuid, default: [:]][source] = RecordedTimes(others, maximumGap: Self.recordingGap)
                }
                if recordedBySource[tripUuid]![source]!.contains(item.footprint.occurredAt) {
                    plan.overlappingPointCount += 1
                    continue
                }
                addedTimes[tripUuid, default: [:]][source, default: []].append(item.footprint.occurredAt)
            }
            add(item, target: target, path: \.points)
        }
        for (tripUuid, sources) in addedTimes {
            for (source, times) in sources {
                timesBySource[tripUuid, default: [:]][source, default: []] += times
            }
        }
    }

    private mutating func add(
        _ item: ImportBundle.Footprint, target: Target, path: WritableKeyPath<ImportCounts, Int>
    ) {
        guard let tripUuid = tripUuid(for: target) else {
            plan.skippedByChoiceCount += 1
            return
        }
        // 如果同一批文件里有重复的编号，只导入第一条。
        guard addedKeys.insert(item.footprint.clientEventUuid).inserted else {
            plan.duplicateCount += 1
            return
        }
        var footprint = item.footprint
        footprint.tripUuid = tripUuid
        footprint.importBatchUuid = batchUuid
        plan.footprintChanges.additions.append(footprint)
        count(path, tripUuid: tripUuid)
    }

    /// 发现多个超过 198 km/h、又没有对应航班或火车的点时，提醒用户补充交通行程。
    private mutating func noticeFastPoints() {
        let legs = context.legs + plan.tripChanges.legs
        let count = plan.footprintChanges.additions.count { point in
            (point.speedMps ?? 0) > Self.fastSpeed && !legs.contains {
                $0.tripUuid == point.tripUuid && ($0.departureAt...$0.arrivalAt).contains(point.occurredAt)
            }
        }
        if count >= Self.fastPointNoticeCount {
            plan.notices.append("有 \(count) 个轨迹点的速度超过 198 km/h，可能在飞机或高铁上。同时导入航班或火车文件后，地图才会画出这段路线。")
        }
    }
}

/// 一组时间合并成的多个连续时间段，用来判断某个时刻是否落在其中。
private struct RecordedTimes {
    private var ranges: [ClosedRange<Date>] = []

    init(_ times: [Date], maximumGap: TimeInterval) {
        for time in times.sorted() {
            if let last = ranges.last, time.timeIntervalSince(last.upperBound) <= maximumGap {
                ranges[ranges.count - 1] = last.lowerBound...time
            } else {
                ranges.append(time...time)
            }
        }
    }

    func contains(_ time: Date) -> Bool {
        // 二分查找第一个结束时间不早于 time 的时间段。
        var low = 0
        var high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].upperBound < time { low = middle + 1 } else { high = middle }
        }
        return low < ranges.count && ranges[low].lowerBound <= time
    }
}
