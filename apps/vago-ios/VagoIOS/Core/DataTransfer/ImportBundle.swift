import Foundation

/// 从一个或多个文件读出的内容，已统一成 Vago 的字段，还没有查重和匹配行程。
struct ImportBundle: Sendable {
    struct FileTrip: Sendable {
        let trip: Trip
        let days: [ItineraryDay]
    }

    struct Footprint: Sendable {
        // 文件中的行程编号；Dots of Life 没有行程，为空。
        let fileTripUuid: String?
        // 文件中的原始编号，用来识别以前用非标准编号保存的记录。
        let rawKey: String
        var footprint: TravelFootprint
    }

    struct Leg: Sendable {
        let fileTripUuid: String?
        var leg: TransportLeg
        // 文件只有 Unix 秒、又查不到机场时区时，由用户选择的时区决定时差。
        let needsDepartureOffset: Bool
        let needsArrivalOffset: Bool

        // 文件有价格但没有币种。
        var needsCurrency: Bool { leg.price != nil && leg.currency == nil }
    }

    var fileNames: [String] = []
    // 只有 Vago 行程文件有 accountKey。
    var accountKey: String?
    var trips: [FileTrip] = []
    var points: [Footprint] = []
    var checkins: [Footprint] = []
    var visits: [Footprint] = []
    var legs: [Leg] = []
    // 需要告诉用户、但不妨碍导入的情况。
    var notices: [String] = []
    // 缺少同一次导出的文件，或文件记录数不足。这时不能全量替换，否则会丢失缺少的部分。
    var isIncomplete = false

    var isEmpty: Bool { trips.isEmpty && points.isEmpty && checkins.isEmpty && visits.isEmpty && legs.isEmpty }
}

/// 读取用户选择的文件。任何一处有错误都会抛出 ImportFileError，不返回部分内容。
enum ImportReader {
    struct File: Sendable {
        let name: String
        let data: Data
    }

    static func read(_ files: [File], now: Date = Date()) throws -> ImportBundle {
        var bundle = ImportBundle()
        var problems: [ImportProblem] = []
        var declaredFiles: [VagoExportFile.FileInfo] = []
        var recordCounts: [String: Int] = [:]
        for file in files {
            do {
                bundle.fileNames.append(file.name)
                if isJSON(file) {
                    if let document = try VagoExportFile.read(file, now: now, into: &bundle) {
                        declaredFiles += document.files
                    } else {
                        try DotsOfLifeFile.readVisits(file, now: now, into: &bundle)
                    }
                } else {
                    recordCounts[file.name] = try readCSV(file, now: now, into: &bundle)
                }
            } catch let error as ImportFileError {
                problems += error.problems
            }
        }
        guard problems.isEmpty else { throw ImportFileError(problems: problems) }
        for declared in declaredFiles {
            if let count = recordCounts[declared.name] {
                if count != declared.count {
                    bundle.isIncomplete = true
                    bundle.notices.append("\(declared.name) 应有 \(declared.count) 条记录，实际读到 \(count) 条，文件可能不完整。")
                }
            } else {
                bundle.isIncomplete = true
                bundle.notices.append("没有选择同一次导出的 \(declared.name)，其中的 \(declared.count) 条记录不会导入。")
            }
        }
        return bundle
    }

    /// 判断文件内容是否为 JSON，不依赖扩展名。
    private static func isJSON(_ file: File) -> Bool {
        let blanks = Set<UInt8>([0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF])
        return file.data.first { !blanks.contains($0) } == UInt8(ascii: "{")
    }

    private static func readCSV(_ file: File, now: Date, into bundle: inout ImportBundle) throws -> Int {
        let table = try CSVTable(file)
        if table.has("client_event_uuid", "recorded_at") {
            bundle.points += try TrackPointFile.read(table, now: now)
        } else if table.has("departureTimestamp", "departureAirport") {
            bundle.legs += try TransportFile.read(table, mode: .flight)
        } else if table.has("departureTimestamp", "departureStation") {
            bundle.legs += try TransportFile.read(table, mode: .train)
        } else if table.has("timestamp", "longitude", "latitude") {
            bundle.points += try DotsOfLifeFile.readPoints(table, now: now)
        } else {
            throw ImportFileError(problems: [ImportProblem(fileName: file.name, message: "无法识别这种文件，表头与支持的格式不符。")])
        }
        return table.count
    }
}
