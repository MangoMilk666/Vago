import Foundation
import SwiftData

/// 行程日期只有年月日，没有时区。统一存成该日的 UTC 零点，避免换时区后日期前后移动一天。
enum CalendarDay {
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// 把日期选择器给出的本地时间换成行程日期。
    static func day(fromPicker date: Date) -> Date {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return utcCalendar.date(from: parts)!
    }

    /// 把行程日期换成日期选择器使用的本地时间。
    static func pickerDate(from day: Date) -> Date {
        let parts = utcCalendar.dateComponents([.year, .month, .day], from: day)
        return Calendar.current.date(from: parts)!
    }

    /// 接口使用的 yyyy-MM-dd 文本。
    static func string(from day: Date) -> String {
        let parts = utcCalendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    /// 读取 yyyy-MM-dd 文本；格式不符或日期不存在时返回 nil。
    static func day(from text: String) -> Date? {
        let numbers = text.split(separator: "-").compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        let parts = DateComponents(year: numbers[0], month: numbers[1], day: numbers[2])
        guard let day = utcCalendar.date(from: parts), string(from: day) == text else { return nil }
        return day
    }

    /// 某个时刻在指定时区的日期。
    static func day(containing date: Date, in timeZone: TimeZone) -> Date {
        let shifted = date.addingTimeInterval(TimeInterval(timeZone.secondsFromGMT(for: date)))
        return utcCalendar.startOfDay(for: shifted)
    }

    static func next(_ day: Date) -> Date { utcCalendar.date(byAdding: .day, value: 1, to: day)! }

    static func previous(_ day: Date) -> Date { utcCalendar.date(byAdding: .day, value: -1, to: day)! }

    /// 某个日期所在月份的第一天。
    static func monthStart(of day: Date) -> Date {
        utcCalendar.date(from: utcCalendar.dateComponents([.year, .month], from: day))!
    }

    /// 某个日期所在年份的第一天。
    static func yearStart(of day: Date) -> Date {
        utcCalendar.date(from: utcCalendar.dateComponents([.year], from: day))!
    }

    static func nextMonth(_ day: Date) -> Date { utcCalendar.date(byAdding: .month, value: 1, to: day)! }

    static func nextYear(_ day: Date) -> Date { utcCalendar.date(byAdding: .year, value: 1, to: day)! }

    /// 星期几，1 表示周日，7 表示周六。
    static func weekday(of day: Date) -> Int { utcCalendar.component(.weekday, from: day) }

    /// 某个日期在指定时区从 0 点到次日 0 点的时间范围，不含次日 0 点。
    static func interval(of day: Date, in timeZone: TimeZone) -> Range<Date> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        func start(of day: Date) -> Date {
            calendar.date(from: utcCalendar.dateComponents([.year, .month, .day], from: day))!
        }
        return start(of: day)..<start(of: next(day))
    }

    static func displayText(_ day: Date) -> String {
        day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt))
    }

    /// 从开始日期到结束日期的每一天，包含首尾。
    static func days(from start: Date, through end: Date) -> [Date] {
        let count = utcCalendar.dateComponents([.day], from: start, to: end).day!
        guard count >= 0 else { return [] }
        return (0...count).map { utcCalendar.date(byAdding: .day, value: $0, to: start)! }
    }
}

/// 手机上的一份行程。updatedAt 是内容最后一次修改的时间，用来和服务端比较哪一份更新。
@Model
final class LocalTripRecord {
    @Attribute(.unique) var storageKey: String
    var userUuid: String
    var uuid: String
    var title: String
    var destination: String?
    var startDate: Date
    var endDate: Date
    var status: Int
    var createdAt: Date
    var updatedAt: Date
    // 本机有修改还没上传。
    var isPendingUpload: Bool
    // 服务端已经有这份行程。
    var isOnServer: Bool
    // 行程已在网页端删除，因为本机还有足迹而保留；之后不再上传。
    var isRemovedOnServer: Bool
    // 由导入产生的行程：如果服务端有同编号的已删除行程，上传时恢复它。在声明处写默认值，已有数据库可以自动升级。
    var shouldRestoreOnServer: Bool = false

    init(userUuid: String, trip: Trip, isPendingUpload: Bool, isOnServer: Bool) {
        storageKey = Self.key(userUuid: userUuid, tripUuid: trip.uuid)
        self.userUuid = userUuid
        uuid = trip.uuid
        title = trip.title
        destination = trip.destination
        startDate = trip.startDate
        endDate = trip.endDate
        status = trip.status
        createdAt = trip.createdAt ?? .distantPast
        updatedAt = trip.updatedAt ?? .distantPast
        self.isPendingUpload = isPendingUpload
        self.isOnServer = isOnServer
        isRemovedOnServer = false
    }

    static func key(userUuid: String, tripUuid: String) -> String { "\(userUuid)|\(tripUuid)" }

    var trip: Trip {
        Trip(
            uuid: uuid, title: title, destination: destination, startDate: startDate, endDate: endDate,
            status: status, createdAt: createdAt, updatedAt: updatedAt
        )
    }

    fileprivate func copyContent(from trip: Trip) {
        title = trip.title
        destination = trip.destination
        startDate = trip.startDate
        endDate = trip.endDate
        status = trip.status
        createdAt = trip.createdAt ?? createdAt
        updatedAt = trip.updatedAt ?? updatedAt
    }
}

/// 手机上的一天日程，用日期而不是“第几天”定位，修改行程起止日期后内容仍留在原来的日期上。
@Model
final class LocalItineraryDayRecord {
    @Attribute(.unique) var storageKey: String
    var userUuid: String
    var tripUuid: String
    var dayDate: Date
    // ItineraryDay 的 JSON；日程只整天读写，不需要按地点查询。
    var content: Data
    var updatedAt: Date
    var isPendingUpload: Bool

    init(userUuid: String, tripUuid: String, dayDate: Date, content: Data, updatedAt: Date, isPendingUpload: Bool) {
        storageKey = Self.key(userUuid: userUuid, tripUuid: tripUuid, dayDate: dayDate)
        self.userUuid = userUuid
        self.tripUuid = tripUuid
        self.dayDate = dayDate
        self.content = content
        self.updatedAt = updatedAt
        self.isPendingUpload = isPendingUpload
    }

    static func key(userUuid: String, tripUuid: String, dayDate: Date) -> String {
        "\(userUuid)|\(tripUuid)|\(CalendarDay.string(from: dayDate))"
    }
}

/// 手机上的一段飞行或火车行程，与行程一起同步。
@Model
final class LocalTransportLegRecord {
    @Attribute(.unique) var storageKey: String
    var userUuid: String
    var uuid: String
    var tripUuid: String
    // TransportLeg 的 JSON；交通行程只整条读写。
    var content: Data
    var importBatchUuid: String?
    var updatedAt: Date
    var isPendingUpload: Bool
    // 服务端已经有这条记录。
    var isOnServer: Bool
    // 用户已删除，等服务端也删除后再移除记录。
    var isRemovedLocally: Bool

    init(userUuid: String, leg: TransportLeg, updatedAt: Date, isPendingUpload: Bool, isOnServer: Bool) throws {
        storageKey = Self.key(userUuid: userUuid, uuid: leg.uuid)
        self.userUuid = userUuid
        uuid = leg.uuid
        tripUuid = leg.tripUuid
        content = try JSONEncoder().encode(leg)
        importBatchUuid = leg.importBatchUuid
        self.updatedAt = updatedAt
        self.isPendingUpload = isPendingUpload
        self.isOnServer = isOnServer
        isRemovedLocally = false
    }

    static func key(userUuid: String, uuid: String) -> String { "\(userUuid)|\(uuid)" }

    fileprivate func update(_ leg: TransportLeg, updatedAt: Date, isPendingUpload: Bool) throws {
        tripUuid = leg.tripUuid
        content = try JSONEncoder().encode(leg)
        importBatchUuid = leg.importBatchUuid
        self.updatedAt = updatedAt
        self.isPendingUpload = isPendingUpload
        isRemovedLocally = false
    }

    func leg() throws -> TransportLeg {
        var leg = try JSONDecoder().decode(TransportLeg.self, from: content)
        leg.updatedAt = updatedAt
        return leg
    }
}

/// 一次导入的记录，用于列表显示和撤销。
@Model
final class LocalImportRecord {
    @Attribute(.unique) var batchUuid: String
    var userUuid: String
    var importedAt: Date
    var fileNames: [String]
    var pointCount: Int
    var checkinCount: Int
    var visitCount: Int
    var legCount: Int

    init(
        batchUuid: String, userUuid: String, importedAt: Date, fileNames: [String],
        pointCount: Int, checkinCount: Int, visitCount: Int, legCount: Int
    ) {
        self.batchUuid = batchUuid
        self.userUuid = userUuid
        self.importedAt = importedAt
        self.fileNames = fileNames
        self.pointCount = pointCount
        self.checkinCount = checkinCount
        self.visitCount = visitCount
        self.legCount = legCount
    }
}

/// 一次导入对行程数据库的全部修改。
struct TripImportChanges {
    struct Day {
        let tripUuid: String
        let day: ItineraryDay
    }

    // 写入前要删除旧内容的类别；为空时只追加。
    var replacedKinds: Set<ImportKind> = []

    // 新建的行程，以及用户选择用文件内容覆盖的行程。
    var trips: [Trip] = []
    // 已在网页端删除、这次要恢复的行程编号。
    var restoredTripUuids: Set<String> = []
    var days: [Day] = []
    var legs: [TransportLeg] = []
}

/// 本机行程和日程数据库，按账号隔离。同一份内容两边都改过时，保留修改时间较晚的一份。
@MainActor
final class LocalTripStore {
    static let shared = LocalTripStore()

    private let container: ModelContainer

    init(inMemory: Bool = false) {
        // 与足迹分开存放，行程表结构变化时不会影响足迹数据库。
        let configuration = ModelConfiguration("vago-trips", isStoredInMemoryOnly: inMemory)
        do {
            container = try ModelContainer(
                for: LocalTripRecord.self, LocalItineraryDayRecord.self,
                LocalTransportLegRecord.self, LocalImportRecord.self,
                configurations: configuration
            )
        } catch {
            fatalError("本地行程数据库无法打开：\(error)")
        }
    }

    private var context: ModelContext { container.mainContext }

    // MARK: - 行程

    func trips(userUuid: String) throws -> [LocalTripRecord] {
        let user = userUuid
        return try context.fetch(FetchDescriptor(
            predicate: #Predicate<LocalTripRecord> { $0.userUuid == user },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        ))
    }

    func trip(userUuid: String, tripUuid: String) throws -> LocalTripRecord? {
        let key = LocalTripRecord.key(userUuid: userUuid, tripUuid: tripUuid)
        return try context.fetch(FetchDescriptor(predicate: #Predicate<LocalTripRecord> { $0.storageKey == key })).first
    }

    /// 保存本机新建或修改的行程，等待联网后上传。
    func saveLocal(_ trip: Trip, userUuid: String, now: Date = Date()) throws {
        var edited = trip
        edited.updatedAt = now
        if let record = try self.trip(userUuid: userUuid, tripUuid: trip.uuid) {
            record.copyContent(from: edited)
            record.isPendingUpload = true
        } else {
            edited.createdAt = now
            context.insert(LocalTripRecord(userUuid: userUuid, trip: edited, isPendingUpload: true, isOnServer: false))
        }
        try context.save()
    }

    /// 合并服务端的完整行程列表。tripsToKeep 是本机还有足迹的行程，即使网页端删除了也要保留。
    func mergeRemote(_ remoteTrips: [Trip], userUuid: String, tripsToKeep: (String) -> Bool) throws {
        let records = Dictionary(uniqueKeysWithValues: try trips(userUuid: userUuid).map { ($0.uuid, $0) })
        for remote in remoteTrips {
            guard let record = records[remote.uuid] else {
                context.insert(LocalTripRecord(userUuid: userUuid, trip: remote, isPendingUpload: false, isOnServer: true))
                continue
            }
            // 如果手机刚上传了新行程却没收到响应，服务端的时间更晚，但内容仍以本机为准。
            let isFirstSeen = !record.isOnServer
            record.isOnServer = true
            record.isRemovedOnServer = false
            // 如果本机修改得更晚，保留本机内容等待上传。
            if record.isPendingUpload, isFirstSeen || record.updatedAt > remote.updatedAt ?? .distantPast { continue }
            record.copyContent(from: remote)
            record.isPendingUpload = false
        }
        let remoteUuids = Set(remoteTrips.map(\.uuid))
        for record in records.values where record.isOnServer && !remoteUuids.contains(record.uuid) {
            if tripsToKeep(record.uuid) {
                record.isRemovedOnServer = true
            } else {
                for day in try dayRecords(userUuid: userUuid, tripUuid: record.uuid) {
                    context.delete(day)
                }
                for leg in try legRecords(userUuid: userUuid) where leg.tripUuid == record.uuid {
                    context.delete(leg)
                }
                context.delete(record)
            }
        }
        try context.save()
    }

    /// 导入旧版本只缓存在 UserDefaults 中的行程列表。
    func importCached(_ trips: [Trip], userUuid: String) throws {
        for trip in trips where try self.trip(userUuid: userUuid, tripUuid: trip.uuid) == nil {
            context.insert(LocalTripRecord(userUuid: userUuid, trip: trip, isPendingUpload: false, isOnServer: true))
        }
        try context.save()
    }

    /// 本身有修改或日程有修改、并且还能上传的行程。
    func tripsToUpload(userUuid: String) throws -> [LocalTripRecord] {
        let user = userUuid
        let days = try context.fetch(FetchDescriptor(
            predicate: #Predicate<LocalItineraryDayRecord> { $0.userUuid == user && $0.isPendingUpload }
        ))
        let tripsWithEditedDays = Set(days.map(\.tripUuid))
        return try trips(userUuid: userUuid).filter {
            !$0.isRemovedOnServer && ($0.isPendingUpload || tripsWithEditedDays.contains($0.uuid))
        }
    }

    func markOnServer(_ record: LocalTripRecord) throws {
        record.isOnServer = true
        record.shouldRestoreOnServer = false
        try context.save()
    }

    func markRemovedOnServer(_ record: LocalTripRecord) throws {
        record.isRemovedOnServer = true
        try context.save()
    }

    /// 上传成功后采用服务端返回的内容；如果上传期间用户又改过，保留新修改等下次上传。
    func confirmUpload(_ record: LocalTripRecord, remote: Trip, uploadedVersion: Date) throws {
        guard record.updatedAt == uploadedVersion else { return }
        record.copyContent(from: remote)
        record.isPendingUpload = false
        try context.save()
    }

    // MARK: - 日程

    /// 按行程起止日期列出每一天；还没有内容的日期返回空日程，离线新建的行程也能直接安排。
    func days(userUuid: String, trip: Trip) throws -> [ItineraryDay] {
        let records = Dictionary(uniqueKeysWithValues: try dayRecords(userUuid: userUuid, tripUuid: trip.uuid).map {
            (CalendarDay.string(from: $0.dayDate), $0)
        })
        return try CalendarDay.days(from: trip.startDate, through: trip.endDate).enumerated().map { offset, date in
            guard let record = records[CalendarDay.string(from: date)] else {
                return ItineraryDay(dayDate: date, dayIndex: offset + 1)
            }
            var day = try JSONDecoder().decode(ItineraryDay.self, from: record.content)
            day.dayIndex = offset + 1
            return day
        }
    }

    /// 已保存过内容的日程，包括修改起止日期后不再显示的日期。
    func savedDays(userUuid: String, tripUuid: String) throws -> [ItineraryDay] {
        try dayRecords(userUuid: userUuid, tripUuid: tripUuid).map {
            try JSONDecoder().decode(ItineraryDay.self, from: $0.content)
        }
    }

    func saveLocal(_ day: ItineraryDay, userUuid: String, tripUuid: String, now: Date = Date()) throws {
        var edited = day
        edited.updatedAt = now
        try write(edited, userUuid: userUuid, tripUuid: tripUuid, updatedAt: now, isPendingUpload: true)
        try context.save()
    }

    func mergeRemote(_ remoteDays: [ItineraryDay], userUuid: String, tripUuid: String) throws {
        let records = Dictionary(uniqueKeysWithValues: try dayRecords(userUuid: userUuid, tripUuid: tripUuid).map {
            ($0.storageKey, $0)
        })
        for day in remoteDays {
            let key = LocalItineraryDayRecord.key(userUuid: userUuid, tripUuid: tripUuid, dayDate: day.dayDate)
            let remoteVersion = day.updatedAt ?? .distantPast
            if let record = records[key] {
                // 如果本机修改得更晚，保留本机内容等待上传。服务端会自动创建空日程，
                // 空日程的时间可能晚于手机离线编辑的时间，因此也不覆盖本机修改。
                if record.isPendingUpload, day.isEmpty || record.updatedAt > remoteVersion { continue }
                // 如果时间没变，说明内容已经一致。旧版本没有保存预算，这种情况仍要更新一次。
                let isMissingBudget = try day.budgetDay != nil
                    && JSONDecoder().decode(ItineraryDay.self, from: record.content).budgetDay == nil
                if !record.isPendingUpload, record.updatedAt == remoteVersion, !isMissingBudget { continue }
            }
            try write(day, userUuid: userUuid, tripUuid: tripUuid, updatedAt: remoteVersion, isPendingUpload: false)
        }
        try context.save()
    }

    /// 待上传的日程；已经不在行程起止日期内的日期没有对应的“第几天”，不上传。
    func daysToUpload(userUuid: String, trip: Trip) throws -> [ItineraryDay] {
        let pendingDates = Set(try dayRecords(userUuid: userUuid, tripUuid: trip.uuid)
            .filter(\.isPendingUpload)
            .map { CalendarDay.string(from: $0.dayDate) })
        return try days(userUuid: userUuid, trip: trip).filter { pendingDates.contains(CalendarDay.string(from: $0.dayDate)) }
    }

    func confirmUpload(of day: ItineraryDay, remote: ItineraryDay, userUuid: String, tripUuid: String) throws {
        let key = LocalItineraryDayRecord.key(userUuid: userUuid, tripUuid: tripUuid, dayDate: day.dayDate)
        let record = try dayRecords(userUuid: userUuid, tripUuid: tripUuid).first { $0.storageKey == key }
        // 如果上传期间用户又改过这一天，保留新修改等下次上传。
        guard let record, record.updatedAt == day.updatedAt else { return }
        try write(
            remote, userUuid: userUuid, tripUuid: tripUuid,
            updatedAt: remote.updatedAt ?? record.updatedAt, isPendingUpload: false
        )
        try context.save()
    }

    // MARK: - 交通行程

    /// 当前账号的交通行程，按出发时间排列，不含已删除的。
    func legs(userUuid: String) throws -> [TransportLeg] {
        try legRecords(userUuid: userUuid)
            .filter { !$0.isRemovedLocally }
            .map { try $0.leg() }
            .sorted { $0.departureAt == $1.departureAt ? $0.uuid < $1.uuid : $0.departureAt < $1.departureAt }
    }

    /// 保存交通行程。newTrip 是为它新建的行程，两者一次保存，失败时都不写入。
    func saveLocal(
        _ leg: TransportLeg, creating newTrip: Trip? = nil, userUuid: String, now: Date = Date()
    ) throws {
        do {
            if var newTrip {
                newTrip.createdAt = now
                newTrip.updatedAt = now
                context.insert(LocalTripRecord(
                    userUuid: userUuid, trip: newTrip, isPendingUpload: true, isOnServer: false
                ))
            }
            try writeLocal(leg, userUuid: userUuid, now: now)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// 删除交通行程；服务端还没有的直接移除，其余先标记，等服务端删除后再移除。
    func removeLeg(uuid: String, userUuid: String, now: Date = Date()) throws {
        guard let record = try legRecord(userUuid: userUuid, uuid: uuid) else { return }
        markRemoved(record, now: now)
        try context.save()
    }

    /// 合并服务端的全部交通行程。remoteTripUuids 是服务端现有的行程；行程在网页端删除但本机保留时，它的交通行程也保留。
    func mergeRemote(_ remoteLegs: [TransportLeg], userUuid: String, remoteTripUuids: Set<String>) throws {
        let records = Dictionary(uniqueKeysWithValues: try legRecords(userUuid: userUuid).map { ($0.uuid, $0) })
        for leg in remoteLegs {
            let remoteVersion = leg.updatedAt ?? .distantPast
            guard let record = records[leg.uuid] else {
                context.insert(try LocalTransportLegRecord(
                    userUuid: userUuid, leg: leg, updatedAt: remoteVersion, isPendingUpload: false, isOnServer: true
                ))
                continue
            }
            record.isOnServer = true
            // 如果本机修改或删除得更晚，保留本机的结果等待上传。
            if record.isPendingUpload, record.updatedAt > remoteVersion { continue }
            try record.update(leg, updatedAt: remoteVersion, isPendingUpload: false)
        }
        let remoteUuids = Set(remoteLegs.map(\.uuid))
        for record in records.values
        where record.isOnServer && !record.isPendingUpload && !remoteUuids.contains(record.uuid)
            && remoteTripUuids.contains(record.tripUuid) {
            context.delete(record)
        }
        try context.save()
    }

    /// 所属行程已在服务端、等待上传或删除的交通行程。
    func legsToUpload(userUuid: String) throws -> [LocalTransportLegRecord] {
        let uploadableTrips = Set(try trips(userUuid: userUuid)
            .filter { $0.isOnServer && !$0.isRemovedOnServer }
            .map(\.uuid))
        return try legRecords(userUuid: userUuid).filter {
            $0.isPendingUpload && uploadableTrips.contains($0.tripUuid)
        }
    }

    /// 上传成功后采用服务端的修改时间；如果上传期间用户又改过，保留新修改等下次上传。
    func confirmUpload(_ record: LocalTransportLegRecord, remote: TransportLeg, uploadedVersion: Date) throws {
        record.isOnServer = true
        if record.updatedAt == uploadedVersion, !record.isRemovedLocally {
            try record.update(remote, updatedAt: remote.updatedAt ?? uploadedVersion, isPendingUpload: false)
        }
        try context.save()
    }

    /// 服务端删除成功后移除本机记录；如果期间又重新导入了它，保留并等待上传。
    func confirmRemoval(_ record: LocalTransportLegRecord) throws {
        if record.isRemovedLocally {
            context.delete(record)
        } else {
            record.isOnServer = false
        }
        try context.save()
    }

    private func legRecords(userUuid: String) throws -> [LocalTransportLegRecord] {
        let user = userUuid
        return try context.fetch(FetchDescriptor(
            predicate: #Predicate<LocalTransportLegRecord> { $0.userUuid == user }
        ))
    }

    private func legRecord(userUuid: String, uuid: String) throws -> LocalTransportLegRecord? {
        let key = LocalTransportLegRecord.key(userUuid: userUuid, uuid: uuid)
        return try context.fetch(
            FetchDescriptor(predicate: #Predicate<LocalTransportLegRecord> { $0.storageKey == key })
        ).first
    }

    private func writeLocal(_ leg: TransportLeg, userUuid: String, now: Date) throws {
        if let record = try legRecord(userUuid: userUuid, uuid: leg.uuid) {
            try record.update(leg, updatedAt: now, isPendingUpload: true)
        } else {
            context.insert(try LocalTransportLegRecord(
                userUuid: userUuid, leg: leg, updatedAt: now, isPendingUpload: true, isOnServer: false
            ))
        }
    }

    private func markRemoved(_ record: LocalTransportLegRecord, now: Date) {
        if record.isOnServer {
            record.isRemovedLocally = true
            record.isPendingUpload = true
            record.updatedAt = now
        } else {
            context.delete(record)
        }
    }

    // MARK: - 导入

    /// 写入一次导入的行程、日程、交通行程和导入记录，全部修改一次保存，失败时撤回。
    func applyImport(
        _ changes: TripImportChanges, history: LocalImportRecord, userUuid: String, now: Date = Date()
    ) throws {
        do {
            try removeReplaced(by: changes, keeping: history.batchUuid, userUuid: userUuid)
            for trip in changes.trips {
                var edited = trip
                edited.updatedAt = now
                if let record = try self.trip(userUuid: userUuid, tripUuid: trip.uuid) {
                    record.copyContent(from: edited)
                    record.isPendingUpload = true
                } else {
                    edited.createdAt = now
                    let record = LocalTripRecord(
                        userUuid: userUuid, trip: edited, isPendingUpload: true, isOnServer: false
                    )
                    // 换手机后本机没有记录，行程可能曾在网页端删除，上传时一并恢复。
                    record.shouldRestoreOnServer = true
                    context.insert(record)
                }
            }
            for uuid in changes.restoredTripUuids {
                guard let record = try trip(userUuid: userUuid, tripUuid: uuid) else { continue }
                record.isRemovedOnServer = false
                record.isOnServer = false
                record.isPendingUpload = true
                record.shouldRestoreOnServer = true
                record.updatedAt = now
            }
            for item in changes.days {
                var edited = item.day
                edited.updatedAt = now
                try write(edited, userUuid: userUuid, tripUuid: item.tripUuid, updatedAt: now, isPendingUpload: true)
            }
            for leg in changes.legs {
                try writeLocal(leg, userUuid: userUuid, now: now)
            }
            context.insert(history)
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// 全量替换时删除文件中没有的旧内容。编号相同的记录保留下来由后面的步骤改写，
    /// 因为在一次保存中先删除再新增相同编号的记录会违反唯一约束。服务端的旧内容此时已经清除。
    private func removeReplaced(by changes: TripImportChanges, keeping batchUuid: String, userUuid: String) throws {
        let kinds = changes.replacedKinds
        if kinds.contains(.trips) {
            let tripUuids = Set(changes.trips.map(\.uuid))
            for record in try trips(userUuid: userUuid) {
                guard tripUuids.contains(record.uuid) else {
                    context.delete(record)
                    continue
                }
                record.isOnServer = false
                record.isRemovedOnServer = false
                record.shouldRestoreOnServer = true
            }
            let dayKeys = Set(changes.days.map {
                LocalItineraryDayRecord.key(userUuid: userUuid, tripUuid: $0.tripUuid, dayDate: $0.day.dayDate)
            })
            let user = userUuid
            for record in try context.fetch(FetchDescriptor(
                predicate: #Predicate<LocalItineraryDayRecord> { $0.userUuid == user }
            )) where !dayKeys.contains(record.storageKey) {
                context.delete(record)
            }
            // 以前各次导入的内容已经全部删除，不能再撤销。
            for record in try importRecords(userUuid: userUuid) where record.batchUuid != batchUuid {
                context.delete(record)
            }
        }
        let legUuids = Set(changes.legs.map(\.uuid))
        for record in try legRecords(userUuid: userUuid) where kinds.contains(ImportKind(try record.leg().mode)) {
            if legUuids.contains(record.uuid) {
                record.isOnServer = false
            } else {
                context.delete(record)
            }
        }
    }

    func importRecords(userUuid: String) throws -> [LocalImportRecord] {
        let user = userUuid
        return try context.fetch(FetchDescriptor(
            predicate: #Predicate<LocalImportRecord> { $0.userUuid == user },
            sortBy: [SortDescriptor(\.importedAt, order: .reverse)]
        ))
    }

    /// 撤销导入时删除该批次新增的交通行程和导入记录。
    func deleteImport(_ record: LocalImportRecord, userUuid: String, now: Date = Date()) throws {
        for leg in try legRecords(userUuid: userUuid)
        where leg.importBatchUuid == record.batchUuid && !leg.isRemovedLocally {
            markRemoved(leg, now: now)
        }
        context.delete(record)
        try context.save()
    }

    // MARK: - 内部方法

    private func dayRecords(userUuid: String, tripUuid: String) throws -> [LocalItineraryDayRecord] {
        let user = userUuid
        let trip = tripUuid
        return try context.fetch(FetchDescriptor(
            predicate: #Predicate<LocalItineraryDayRecord> { $0.userUuid == user && $0.tripUuid == trip }
        ))
    }

    private func write(
        _ day: ItineraryDay, userUuid: String, tripUuid: String, updatedAt: Date, isPendingUpload: Bool
    ) throws {
        let content = try JSONEncoder().encode(day)
        let key = LocalItineraryDayRecord.key(userUuid: userUuid, tripUuid: tripUuid, dayDate: day.dayDate)
        let existing = try context.fetch(
            FetchDescriptor(predicate: #Predicate<LocalItineraryDayRecord> { $0.storageKey == key })
        ).first
        if let existing {
            existing.content = content
            existing.updatedAt = updatedAt
            existing.isPendingUpload = isPendingUpload
        } else {
            context.insert(LocalItineraryDayRecord(
                userUuid: userUuid, tripUuid: tripUuid, dayDate: day.dayDate,
                content: content, updatedAt: updatedAt, isPendingUpload: isPendingUpload
            ))
        }
    }
}
