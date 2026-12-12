import Foundation

/// 一次导出的全部内容。
struct ExportContent: Sendable {
    let userUuid: String
    let trips: [(trip: Trip, days: [ItineraryDay])]
    let legs: [TransportLeg]
    let footprints: [TravelFootprint]
    let includesPoints: Bool
}

/// 生成导出文件。文件只在分享期间保存在 App 的临时目录，锁屏后无法读取。
enum ExportBuilder {
    struct File {
        let name: String
        let data: Data
    }

    static func files(for content: ExportContent, now: Date = Date()) throws -> [File] {
        // 文件名按手机当地日期命名，固定使用公历。
        let day = CalendarDay.string(from: CalendarDay.day(containing: now, in: .current))
        let prefix = "Vago_" + day.dropFirst(2).replacingOccurrences(of: "-", with: "")
        let points = content.footprints.filter { $0.footprintType == .automaticGPS }
        let checkins = content.footprints.filter { $0.footprintType == .manualCheckin }
        let visits = content.footprints.filter { $0.footprintType == .visit }

        var csvFiles: [(file: File, kind: String, count: Int)] = []
        if content.includesPoints, !points.isEmpty {
            let file = File(name: "\(prefix)_\(points.count)pt.csv", data: try TrackPointFile.encode(points))
            csvFiles.append((file, "trackPoints", points.count))
        }
        for (mode, suffix, kind) in [(TransportMode.flight, "fl", "flights"), (.train, "rl", "trains")] {
            let legs = content.legs.filter { $0.mode == mode }
            guard !legs.isEmpty else { continue }
            let file = File(name: "\(prefix)_\(legs.count)\(suffix).csv", data: try TransportFile.encode(legs, mode: mode))
            csvFiles.append((file, kind, legs.count))
        }
        let document = VagoExportFile(
            userUuid: content.userUuid, exportedAt: now,
            files: csvFiles.map { VagoExportFile.FileInfo(name: $0.file.name, kind: $0.kind, count: $0.count) },
            trips: content.trips, checkins: checkins, visits: visits
        )
        let name = "\(prefix)_\(content.trips.count)tr_\(checkins.count)ck_\(visits.count)vi.json"
        return [File(name: name, data: try document.encoded())] + csvFiles.map(\.file)
    }

    private static var directory: URL { FileManager.default.temporaryDirectory.appending(path: "VagoExports") }

    /// 写入临时目录并返回文件地址，上一次导出的文件会先删除。
    static func write(_ files: [File]) throws -> [URL] {
        try removeFiles()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try files.map { file in
            let url = directory.appending(path: file.name)
            try file.data.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        }
    }

    /// 只有表头的航班和火车表格。
    static func writeTemplates() throws -> [URL] {
        try write([
            File(name: "Vago_航班模板.csv", data: try TransportFile.template(mode: .flight)),
            File(name: "Vago_火车模板.csv", data: try TransportFile.template(mode: .train)),
        ])
    }

    static func removeFiles() throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try FileManager.default.removeItem(at: directory)
    }
}
