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
                // 如果时间没变，说明内容已经一致。
                if !record.isPendingUpload, record.updatedAt == remoteVersion { continue }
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
