import Foundation

/// Vago 行程文件：行程、日程、地点安排、打卡和到访。时间保存为 ISO 8601 文本，日期保存为 yyyy-MM-dd。
struct VagoExportFile: Codable {
    struct FileInfo: Codable {
        let name: String
        let kind: String
        let count: Int
    }

    struct TripItem: Codable {
        let uuid: String
        let title: String
        let destination: String?
        let startDate: String
        let endDate: String
        let status: String
        let days: [DayItem]
    }

    struct DayItem: Codable {
        let date: String
        let transportation: String?
        let accommodation: String?
        let mealBreakfast: String?
        let mealLunch: String?
        let mealDinner: String?
        let budgetDay: String?
        let notes: String?
        let spots: [SpotItem]
    }

    struct SpotItem: Codable {
        let name: String
        let address: String?
        let category: String
        let durationMinutes: Int?
        let notes: String?
    }

    struct CheckinItem: Codable {
        let clientEventUuid: String
        let tripUuid: String
        let occurredAt: String
        let latitude: Double
        let longitude: Double
        let locationName: String
        let note: String?
        let trackingSegmentUuid: String?
        let dataSource: String
    }

    struct VisitItem: Codable {
        let clientEventUuid: String
        let tripUuid: String
        let startedAt: String
        let endedAt: String?
        let latitude: Double
        let longitude: Double
        let accuracyM: Double?
        let locationName: String
        let address: String?
        let note: String?
        let dataSource: String
    }

    static let formatName = "vago-export"
    static let currentVersion = 1
    private static let statusNames = [1: "NOT_STARTED", 2: "IN_PROGRESS", 3: "ENDED"]
    // 下标就是数据库中的分类编号。
    private static let categoryNames = ["SIGHT", "RESTAURANT", "SHOPPING", "ENTERTAINMENT", "TRANSIT", "OTHER"]

    let format: String
    let version: Int
    let exportedAt: String
    let accountKey: String
    let files: [FileInfo]
    let trips: [TripItem]
    let checkins: [CheckinItem]
    let visits: [VisitItem]
}

// MARK: - 写出

extension VagoExportFile {
    init(
        userUuid: String, exportedAt: Date, files: [FileInfo], trips: [(trip: Trip, days: [ItineraryDay])],
        checkins: [TravelFootprint], visits: [TravelFootprint]
    ) {
        let times = TransferTimeFormat()
        format = Self.formatName
        version = Self.currentVersion
        self.exportedAt = times.utcText(exportedAt)
        accountKey = StableIdentifier.accountKey(userUuid: userUuid)
        self.files = files
        self.trips = trips.map { trip, days in
            TripItem(
                uuid: trip.uuid, title: trip.title, destination: trip.destination,
                startDate: CalendarDay.string(from: trip.startDate), endDate: CalendarDay.string(from: trip.endDate),
                status: Self.statusNames[trip.status]!,
                days: days.filter { !$0.isEmpty }.map(Self.dayItem)
            )
        }
        self.checkins = checkins.map {
            CheckinItem(
                clientEventUuid: $0.clientEventUuid, tripUuid: $0.tripUuid, occurredAt: times.utcText($0.occurredAt),
                latitude: $0.latitude, longitude: $0.longitude, locationName: $0.locationName ?? "未命名地点",
                note: $0.note, trackingSegmentUuid: $0.trackingSegmentUuid, dataSource: $0.source
            )
        }
        self.visits = visits.map {
            VisitItem(
                clientEventUuid: $0.clientEventUuid, tripUuid: $0.tripUuid, startedAt: times.utcText($0.occurredAt),
                endedAt: $0.endedAt.map(times.utcText), latitude: $0.latitude, longitude: $0.longitude,
                accuracyM: $0.accuracyM, locationName: $0.locationName ?? "未命名地点", address: $0.address,
                note: $0.note, dataSource: $0.source
            )
        }
    }

    private static func dayItem(_ day: ItineraryDay) -> DayItem {
        DayItem(
            date: CalendarDay.string(from: day.dayDate), transportation: day.transportation,
            accommodation: day.accommodation, mealBreakfast: day.mealBreakfast, mealLunch: day.mealLunch,
            mealDinner: day.mealDinner, budgetDay: day.budgetDay, notes: day.notes,
            spots: day.spots.map {
                SpotItem(
                    name: $0.name, address: $0.address, category: categoryNames[$0.category],
                    durationMinutes: $0.durationMinutes, notes: $0.notes
                )
            }
        )
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

// MARK: - 读取

extension VagoExportFile {
    private struct Header: Decodable {
        let format: String?
        let version: Int?
    }

    /// 读取 Vago 行程文件并加入 bundle；如果不是 Vago 文件，返回 nil。
    static func read(_ file: ImportReader.File, now: Date, into bundle: inout ImportBundle) throws -> VagoExportFile? {
        let header = try JSONFileReader.decode(Header.self, from: file)
        guard header.format == formatName else { return nil }
        guard header.version == currentVersion else {
            throw ImportFileError(problems: [ImportProblem(fileName: file.name, message: "暂不支持此版本的 Vago 文件。")])
        }
        let document = try JSONFileReader.decode(VagoExportFile.self, from: file)
        // 一次只能导入一个账号的一份行程文件，否则无法判断行程编号属于谁。
        if let accountKey = bundle.accountKey, accountKey != document.accountKey {
            throw ImportFileError(problems: [
                ImportProblem(fileName: file.name, message: "所选文件来自不同账号，请分开导入。"),
            ])
        }
        let check = JSONFileReader(fileName: file.name, now: now)
        let trips = document.trips.enumerated().compactMap { document.tripContent($1, name: "第 \($0 + 1) 份行程", check: check) }
        let checkins = document.checkins.enumerated().compactMap { index, item in
            footprint(item, name: "第 \(index + 1) 条打卡", check: check)
        }
        let visits = document.visits.enumerated().compactMap { index, item in
            footprint(item, name: "第 \(index + 1) 条到访", check: check)
        }
        try check.finish()
        bundle.accountKey = document.accountKey
        bundle.trips += trips
        bundle.checkins += checkins
        bundle.visits += visits
        return document
    }

    private func tripContent(_ item: TripItem, name: String, check: JSONFileReader) -> ImportBundle.FileTrip? {
        check.text(item.title, limit: 100, "\(name)的名称")
        check.text(item.destination, limit: 200, "\(name)的目的地")
        if !StableIdentifier.isHex32(item.uuid) { check.fail("\(name)的编号不正确") }
        let status = Self.statusNames.first { $0.value == item.status }?.key
        if status == nil { check.fail("\(name)的状态“\(item.status)”不正确") }
        guard let start = check.day(item.startDate, "\(name)的开始日期"),
              let end = check.day(item.endDate, "\(name)的结束日期"), let status else { return nil }
        if end < start {
            check.fail("\(name)的结束日期早于开始日期")
            return nil
        }
        let trip = Trip(
            uuid: item.uuid, title: item.title, destination: item.destination, startDate: start, endDate: end,
            status: status
        )
        let days = item.days.compactMap { day -> ItineraryDay? in
            let dayName = "\(name) \(day.date) 的日程"
            guard let date = check.day(day.date, dayName) else { return nil }
            if date < start || date > end { check.fail("\(dayName)不在行程起止日期内") }
            return Self.dayContent(day, date: date, name: dayName, check: check)
        }
        if Set(days.map(\.dayDate)).count != days.count { check.fail("\(name)有重复的日期") }
        return ImportBundle.FileTrip(trip: trip, days: days)
    }

    private static func dayContent(_ item: DayItem, date: Date, name: String, check: JSONFileReader) -> ItineraryDay {
        for text in [item.transportation, item.mealBreakfast, item.mealLunch, item.mealDinner] {
            check.text(text, limit: 200, name)
        }
        check.text(item.accommodation, limit: 300, name)
        check.text(item.notes, limit: 2000, name)
        if let budget = item.budgetDay, !TransferLimit.isAmount(budget) {
            check.fail("\(name)的预算“\(budget)”不正确")
        }
        let spots = item.spots.map { spot in
            check.text(spot.name, limit: 100, "\(name)的地点名称", isRequired: true)
            check.text(spot.address, limit: 300, "\(name)的地点地址")
            check.text(spot.notes, limit: 500, "\(name)的地点备注")
            if let duration = spot.durationMinutes, duration < 0 { check.fail("\(name)的停留时长不正确") }
            let category = categoryNames.firstIndex(of: spot.category)
            if category == nil { check.fail("\(name)的地点分类“\(spot.category)”不正确") }
            return ItinerarySpot(
                uuid: UUID().uuidString, name: spot.name, address: spot.address, category: category ?? 0,
                durationMinutes: spot.durationMinutes, notes: spot.notes
            )
        }
        return ItineraryDay(
            dayDate: date, dayIndex: 0, transportation: item.transportation, accommodation: item.accommodation,
            mealBreakfast: item.mealBreakfast, mealLunch: item.mealLunch, mealDinner: item.mealDinner,
            budgetDay: item.budgetDay, notes: item.notes, spots: spots
        )
    }

    private static func footprint(
        _ item: CheckinItem, name: String, check: JSONFileReader
    ) -> ImportBundle.Footprint? {
        check.place(name: item.locationName, note: item.note, address: nil, source: item.dataSource, item: name)
        check.coordinate(item.latitude, item.longitude, name)
        check.text(item.trackingSegmentUuid, limit: 36, "\(name)的记录段编号")
        guard let occurredAt = check.pastTime(item.occurredAt, name) else { return nil }
        let key = StableIdentifier.normalizedFootprintKey(item.clientEventUuid)
        return ImportBundle.Footprint(
            fileTripUuid: item.tripUuid, rawKey: item.clientEventUuid,
            footprint: TravelFootprint(
                uuid: key, clientEventUuid: key, tripUuid: item.tripUuid, footprintType: .manualCheckin,
                latitude: item.latitude, longitude: item.longitude, accuracyM: nil, speedMps: nil,
                trackingSegmentUuid: item.trackingSegmentUuid, locationName: item.locationName, note: item.note,
                occurredAt: occurredAt, dataSource: item.dataSource
            )
        )
    }

    private static func footprint(
        _ item: VisitItem, name: String, check: JSONFileReader
    ) -> ImportBundle.Footprint? {
        check.place(name: item.locationName, note: item.note, address: item.address, source: item.dataSource, item: name)
        check.coordinate(item.latitude, item.longitude, name)
        if let accuracy = item.accuracyM, !TransferLimit.accuracy.contains(accuracy) { check.fail("\(name)的精度不正确") }
        let endedAt = item.endedAt.flatMap { check.pastTime($0, name) }
        guard let startedAt = check.pastTime(item.startedAt, name) else { return nil }
        if let endedAt, endedAt < startedAt { check.fail("\(name)的离开时间早于到达时间") }
        let key = StableIdentifier.normalizedFootprintKey(item.clientEventUuid)
        return ImportBundle.Footprint(
            fileTripUuid: item.tripUuid, rawKey: item.clientEventUuid,
            footprint: TravelFootprint(
                uuid: key, clientEventUuid: key, tripUuid: item.tripUuid, footprintType: .visit,
                latitude: item.latitude, longitude: item.longitude, accuracyM: item.accuracyM, speedMps: nil,
                trackingSegmentUuid: nil, locationName: item.locationName, note: item.note, occurredAt: startedAt,
                endedAt: endedAt, address: item.address, dataSource: item.dataSource
            )
        )
    }
}

/// 检查 JSON 内容并收集错误，最后一起抛出。
final class JSONFileReader {
    private let fileName: String
    private let now: Date
    private let times = TransferTimeFormat()
    private var problems: [ImportProblem] = []

    init(fileName: String, now: Date) {
        self.fileName = fileName
        self.now = now
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from file: ImportReader.File) throws -> Value {
        do {
            return try JSONDecoder().decode(type, from: file.data)
        } catch let error as DecodingError {
            throw ImportFileError(problems: [
                ImportProblem(fileName: file.name, message: "JSON 内容不正确：\(description(of: error))"),
            ])
        }
    }

    private static func description(of error: DecodingError) -> String {
        func path(_ context: DecodingError.Context) -> String {
            context.codingPath.map { $0.intValue.map { "第 \($0 + 1) 项" } ?? $0.stringValue }.joined(separator: " > ")
        }
        switch error {
        case let .keyNotFound(key, context): return "\(path(context)) 缺少 \(key.stringValue)"
        case let .typeMismatch(_, context), let .valueNotFound(_, context): return "\(path(context)) 的类型不正确"
        case .dataCorrupted: return "文件已损坏或不完整"
        @unknown default: return error.localizedDescription
        }
    }

    func fail(_ message: String) {
        problems.append(ImportProblem(fileName: fileName, message: message))
    }

    func finish() throws {
        guard problems.isEmpty else { throw ImportFileError(problems: problems) }
    }

    func text(_ value: String?, limit: Int, _ name: String, isRequired: Bool = false) {
        if isRequired, value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { fail("\(name)没有内容") }
        if let value, value.unicodeScalars.count > limit { fail("\(name)不能超过 \(limit) 个字") }
    }

    func text(_ value: String, limit: Int, _ name: String) {
        text(value, limit: limit, name, isRequired: true)
    }

    func place(name: String, note: String?, address: String?, source: String, item: String) {
        text(name, limit: 256, "\(item)的地点名称")
        text(note, limit: 2000, "\(item)的备注")
        text(address, limit: 512, "\(item)的地址")
        if !DataSource.all.contains(source) { fail("\(item)的来源“\(source)”不正确") }
    }

    func coordinate(_ latitude: Double, _ longitude: Double, _ name: String) {
        if !TransferLimit.latitude.contains(latitude) || !TransferLimit.longitude.contains(longitude) {
            fail("\(name)的坐标不正确")
        }
    }

    func day(_ value: String, _ name: String) -> Date? {
        guard let day = CalendarDay.day(from: value) else {
            fail("\(name)“\(value)”不正确")
            return nil
        }
        return day
    }

    func pastTime(_ value: String, _ name: String) -> Date? {
        guard let time = times.parse(value) else {
            fail("\(name)的时间“\(value)”不正确")
            return nil
        }
        return pastTime(time.date, name)
    }

    func pastTime(_ date: Date, _ name: String) -> Date? {
        if date > now {
            fail("\(name)的时间晚于当前时间")
            return nil
        }
        return date
    }
}
