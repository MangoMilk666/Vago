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

    private static let sortedAirports = airports.values.sorted { $0.code < $1.code }

    static func airport(_ code: String) -> Airport? {
        airports[code.trimmingCharacters(in: .whitespaces).uppercased()]
    }

    /// 按三字码或英文名称查找，三字码匹配的排在前面，最多返回 50 个。
    static func search(_ query: String) -> [Airport] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        let byCode = sortedAirports.filter { $0.code.hasPrefix(text.uppercased()) }
        let codes = Set(byCode.map(\.code))
        let byName = sortedAirports.filter {
            !codes.contains($0.code) && $0.name.localizedCaseInsensitiveContains(text)
        }
        return Array((byCode + byName).prefix(50))
    }
}
