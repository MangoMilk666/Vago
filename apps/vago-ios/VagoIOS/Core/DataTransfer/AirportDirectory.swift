import Foundation
import TabularData

struct Airport: Sendable {
    let code: String
    let name: String
    let latitude: Double
    let longitude: Double
    let timeZone: TimeZone
}

/// 随 App 打包的机场表，按三字码查找，不联网。数据来自 mwgg/Airports（MIT 许可，见 airports-LICENSE.txt）。
enum AirportDirectory {
    private static let airports: [String: Airport] = {
        do {
            let frame = try DataFrame(
                contentsOfCSVFile: Bundle.main.url(forResource: "airports", withExtension: "csv")!,
                types: [
                    "iata": .string, "name": .string, "latitude": .double, "longitude": .double, "timezone": .string,
                ]
            )
            var result: [String: Airport] = [:]
            for row in frame.rows {
                let code = row["iata", String.self]!
                // 如果系统不认识某个时区名称，说明打包的数据有问题，应当立即发现。
                result[code] = Airport(
                    code: code,
                    name: row["name", String.self] ?? code,
                    latitude: row["latitude", Double.self]!,
                    longitude: row["longitude", Double.self]!,
                    timeZone: TimeZone(identifier: row["timezone", String.self]!)!
                )
            }
            return result
        } catch {
            fatalError("机场表无法读取：\(error)")
        }
    }()

    static func airport(_ code: String) -> Airport? {
        airports[code.trimmingCharacters(in: .whitespaces).uppercased()]
    }
}
