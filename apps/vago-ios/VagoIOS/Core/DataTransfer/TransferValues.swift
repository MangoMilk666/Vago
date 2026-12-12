import CryptoKit
import Foundation

/// 用固定规则从文字生成编号：同样的文字总是得到同样的编号，重复导入时据此识别同一条记录。
enum StableIdentifier {
    // 只供 Vago 使用的 UUIDv5 命名空间，改变它会让以前导入过的记录无法识别。
    private static let namespace = UUID(uuidString: "6F0B5C5E-3C1A-4B0E-9B53-2D7C8A41E6F9")!

    static func uuid(_ name: String) -> UUID {
        var hash = Insecure.SHA1()
        withUnsafeBytes(of: namespace.uuid) { hash.update(bufferPointer: $0) }
        hash.update(data: Data(name.utf8))
        var bytes = Array(hash.finalize().prefix(16))
        // 按 RFC 9562 写入版本号 5 和变体标记。
        bytes[6] = bytes[6] & 0x0F | 0x50
        bytes[8] = bytes[8] & 0x3F | 0x80
        return NSUUID(uuidBytes: bytes) as UUID
    }

    /// 足迹编号使用的格式：小写、带连字符。
    static func footprintKey(_ name: String) -> String {
        uuid(name).uuidString.lowercased()
    }

    /// 行程和交通行程编号使用的格式：32 位小写十六进制。
    static func hex(_ name: String) -> String { hex(uuid(name)) }

    static func hex(_ uuid: UUID) -> String {
        uuid.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    /// 把文件中的足迹编号换成标准 UUID；不是 UUID 的编号用原文换算，打卡上传要求编号必须是 UUID。
    static func normalizedFootprintKey(_ raw: String) -> String {
        if let uuid = UUID(uuidString: raw) { return uuid.uuidString.lowercased() }
        if isHex32(raw.lowercased()) { return hyphenated(raw.lowercased()) }
        return footprintKey("vago:event:\(raw)")
    }

    /// 判断文字是否为 32 位小写十六进制编号。
    static func isHex32(_ text: String) -> Bool {
        text.wholeMatch(of: /[0-9a-f]{32}/) != nil
    }

    /// 文件中的 accountKey，用来判断文件是否来自当前账号，不写出用户编号本身。
    static func accountKey(userUuid: String) -> String {
        SHA256.hash(data: Data(userUuid.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func hyphenated(_ hex: String) -> String {
        var text = hex
        for position in [20, 16, 12, 8] {
            text.insert("-", at: text.index(text.startIndex, offsetBy: position))
        }
        return text
    }
}

/// 文件中的一个时间。Unix 秒没有时差信息，offsetMinutes 为空。
struct TransferTime: Equatable {
    let date: Date
    let offsetMinutes: Int?
}

/// 读写文件中的时间。ISO8601DateFormatter 创建较慢，读取一个文件时共用一份。
struct TransferTimeFormat {
    private let standard = ISO8601DateFormatter()
    private let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// 读取 Unix 秒或带时差的 ISO 8601 时间。
    func parse(_ text: String) -> TransferTime? {
        let value = text.trimmingCharacters(in: .whitespaces)
        if let seconds = Int(value) {
            // 如果数值太小，通常是表格软件里的日期序号或没有填写，不是 Unix 秒。
            guard seconds >= 100_000_000, seconds < 10_000_000_000 else { return nil }
            return TransferTime(date: Date(timeIntervalSince1970: TimeInterval(seconds)), offsetMinutes: nil)
        }
        guard let date = standard.date(from: value) ?? fractional.date(from: value) else { return nil }
        guard let match = value.firstMatch(of: /([+-])(\d{2}):?(\d{2})$/) else {
            return TransferTime(date: date, offsetMinutes: 0)
        }
        let minutes = Int(match.2)! * 60 + Int(match.3)!
        return TransferTime(date: date, offsetMinutes: match.1 == "-" ? -minutes : minutes)
    }

    /// 足迹时间：UTC，保留毫秒。
    func utcText(_ date: Date) -> String { fractional.string(from: date) }

    /// 交通行程时间：带当地时差，例如 2026-10-23T08:30:00+08:00。
    func localText(_ date: Date, offsetMinutes: Int) -> String {
        ISO8601DateFormatter.string(
            from: date, timeZone: TimeZone(secondsFromGMT: offsetMinutes * 60)!, formatOptions: [.withInternetDateTime]
        )
    }
}

extension TimeZone {
    /// 某个时刻的时差，单位分钟。
    func offsetMinutes(at date: Date) -> Int { secondsFromGMT(for: date) / 60 }
}

/// 文件中的一处错误；row 是 CSV 的第几条记录，从 1 开始，不含表头。
struct ImportProblem: Identifiable, Equatable, Sendable {
    let id = UUID()
    let fileName: String
    var row: Int? = nil
    let message: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fileName == rhs.fileName && lhs.row == rhs.row && lhs.message == rhs.message
    }
}

/// 文件内容有错误时抛出，整批都不导入。
struct ImportFileError: LocalizedError {
    let problems: [ImportProblem]

    var errorDescription: String? {
        problems.map { problem in
            let position = problem.row.map { "第 \($0) 条记录：" } ?? ""
            return "\(problem.fileName)：\(position)\(problem.message)"
        }.joined(separator: "\n")
    }
}

/// 与服务端一致的取值范围，避免导入后无法上传。
enum TransferLimit {
    static let latitude = -90.0...90.0
    static let longitude = -180.0...180.0
    static let accuracy = 0.0...100_000.0
    static let speed = 0.0...500.0

    /// 判断文字是否为金额：最多 8 位整数和 2 位小数。
    static func isAmount(_ text: String) -> Bool {
        text.wholeMatch(of: /\d{1,8}(\.\d{1,2})?/) != nil
    }
}
