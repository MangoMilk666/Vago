import Foundation

/// Dots of Life 导出的轨迹 CSV 和到访 JSON。航班 CSV 与 Vago 航班文件列名相同，由 TransportFile 读取。
enum DotsOfLifeFile {
    private struct Document: Decodable {
        struct Place: Decodable {
            let id: Int
            let name: String
            let address: String?
        }

        struct Marker: Decodable {
            let timestamp: Int
            let departureTimestamp: Int?
            let latitude: Double
            let longitude: Double
            let horizontalAccuracy: Double?
            // 对应的地点编号。
            let param1: String
            let title: String?
            let subtitle: String?
            let isDeleted: Int?
        }

        /// 结构未知的内容，只用来计数。
        struct Unknown: Decodable {
            init(from decoder: Decoder) throws {}
        }

        let visitPlaces: [Place]
        let markers: [Marker]
        let flashNotes: [Unknown]?
    }

    private struct Header: Decodable {
        let version: Int?
    }

    static func readVisits(_ file: ImportReader.File, now: Date, into bundle: inout ImportBundle) throws {
        let keys = try JSONFileReader.decode([String: Document.Unknown].self, from: file)
        guard keys["visitPlaces"] != nil, keys["markers"] != nil else {
            throw ImportFileError(problems: [ImportProblem(fileName: file.name, message: "无法识别这种 JSON 文件。")])
        }
        guard try JSONFileReader.decode(Header.self, from: file).version == 4 else {
            throw ImportFileError(problems: [
                ImportProblem(fileName: file.name, message: "暂不支持此版本的 Dots of Life 文件，目前只支持版本 4。"),
            ])
        }
        let document = try JSONFileReader.decode(Document.self, from: file)
        let places = Dictionary(document.visitPlaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let check = JSONFileReader(fileName: file.name, now: now)
        let visits = document.markers.enumerated().compactMap { index, marker -> ImportBundle.Footprint? in
            // 用户在 Dots of Life 中已经删除的到访不导入。
            guard marker.isDeleted != 1 else { return nil }
            let item = "第 \(index + 1) 条到访"
            guard let place = Int(marker.param1).flatMap({ places[$0] }) else {
                check.fail("\(item)找不到对应的地点（编号 \(marker.param1)）")
                return nil
            }
            let name = marker.title?.nonBlank ?? place.name.nonBlank ?? "未命名地点"
            let note = marker.subtitle?.nonBlank
            let address = place.address?.nonBlank
            check.place(name: name, note: note, address: address, source: DataSource.dotsOfLife, item: item)
            check.coordinate(marker.latitude, marker.longitude, item)
            let endedAt = marker.departureTimestamp.flatMap {
                check.pastTime(Date(timeIntervalSince1970: TimeInterval($0)), item)
            }
            guard let startedAt = check.pastTime(Date(timeIntervalSince1970: TimeInterval(marker.timestamp)), item) else {
                return nil
            }
            if let endedAt, endedAt < startedAt { check.fail("\(item)的离开时间早于到达时间") }
            // 合并地点后地点编号会改变，所以编号只用到达时间生成。
            let key = StableIdentifier.footprintKey("dol:visit:\(marker.timestamp)")
            return ImportBundle.Footprint(
                fileTripUuid: nil, rawKey: key,
                footprint: TravelFootprint(
                    uuid: key, clientEventUuid: key, tripUuid: "", footprintType: .visit,
                    latitude: marker.latitude, longitude: marker.longitude,
                    accuracyM: marker.horizontalAccuracy.flatMap { TransferLimit.accuracy.contains($0) ? $0 : nil },
                    speedMps: nil, trackingSegmentUuid: nil, locationName: name, note: note, occurredAt: startedAt,
                    endedAt: endedAt, address: address, dataSource: DataSource.dotsOfLife
                )
            )
        }
        try check.finish()
        bundle.visits += visits
        if let notes = document.flashNotes, !notes.isEmpty {
            bundle.notices.append("\(file.name) 中有 \(notes.count) 条闪念笔记，Vago 没有对应的内容，不会导入。")
        }
    }

    static func readPoints(_ table: CSVTable, now: Date) throws -> [ImportBundle.Footprint] {
        // 数值缺失时文件写 -1，换成空值。
        func positive(_ name: String, in range: ClosedRange<Double>) -> Double? {
            table.number(name, in: -1...range.upperBound).flatMap { $0 < 0 ? nil : $0 }
        }
        return try table.map {
            let time = table.requiredPastTime("timestamp", now: now)
            let latitude = table.requiredNumber("latitude", in: TransferLimit.latitude)
            let longitude = table.requiredNumber("longitude", in: TransferLimit.longitude)
            let accuracy = positive("accuracy", in: TransferLimit.accuracy)
            let speed = positive("speed", in: TransferLimit.speed)
            guard let time, let latitude, let longitude else { return nil }
            let key = StableIdentifier.footprintKey("dol:pt:\(Int(time.timeIntervalSince1970))")
            return ImportBundle.Footprint(
                fileTripUuid: nil, rawKey: key,
                footprint: TravelFootprint(
                    uuid: key, clientEventUuid: key, tripUuid: "", footprintType: .automaticGPS,
                    latitude: latitude, longitude: longitude, accuracyM: accuracy, speedMps: speed,
                    trackingSegmentUuid: nil, locationName: nil, note: nil, occurredAt: time,
                    dataSource: DataSource.dotsOfLife
                )
            )
        }
    }
}

extension String {
    /// 去掉首尾空白；没有内容时返回 nil。
    var nonBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
