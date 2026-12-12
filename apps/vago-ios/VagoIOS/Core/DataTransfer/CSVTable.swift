import Foundation
import TabularData

/// 读取 CSV 并逐条检查。所有列先按文字读入，再由调用方换算，这样每处错误都能指出是第几条记录。
final class CSVTable {
    let fileName: String
    // 有内容的记录数，不含空行。
    var count: Int { filledRows.count }
    private let columns: [String: [String?]]
    // 有内容的行在文件中的位置。表格软件可能在末尾留下只有逗号的空行，读取时跳过。
    private let filledRows: [Int]
    private var row = 0
    private var problems: [ImportProblem] = []
    private let times = TransferTimeFormat()

    init(_ file: ImportReader.File) throws {
        fileName = file.name
        do {
            // 先只读表头，得到全部列名，再要求每一列都按文字读取。
            let names = try DataFrame(csvData: file.data, rows: 0..<0).columns.map(\.name)
            var options = CSVReadingOptions()
            // 默认会把 NA、null 等文字当作空值，这里只把真正的空白当作空值。
            options.nilEncodings = [""]
            let frame = try DataFrame(
                csvData: file.data,
                types: Dictionary(names.map { ($0, CSVType.string) }, uniquingKeysWith: { first, _ in first }),
                options: options
            )
            let columns = Dictionary(
                names.map { ($0, Array(frame[$0, String.self])) }, uniquingKeysWith: { first, _ in first }
            )
            self.columns = columns
            filledRows = (0..<frame.rows.count).filter { row in
                columns.values.contains { $0[row]?.allSatisfy(\.isWhitespace) == false }
            }
        } catch {
            throw ImportFileError(problems: [
                ImportProblem(fileName: file.name, message: "CSV 无法读取：\(error.localizedDescription)"),
            ])
        }
    }

    /// 判断表头是否包含指定的全部列。
    func has(_ names: String...) -> Bool { names.allSatisfy { columns[$0] != nil } }

    /// 逐条读取并跳过空行；有错误的记录继续读下一条，最后一起抛出。
    func map<Value>(_ transform: () -> Value?) throws -> [Value] {
        var result: [Value] = []
        result.reserveCapacity(count)
        for index in filledRows {
            row = index
            if let value = transform() { result.append(value) }
        }
        guard problems.isEmpty else { throw ImportFileError(problems: problems) }
        return result
    }

    // MARK: - 读取当前这一条

    func fail(_ message: String) {
        problems.append(ImportProblem(fileName: fileName, row: row + 1, message: message))
    }

    /// 可选文字；只有空格的内容视为没有填写。
    func text(_ name: String, limit: Int) -> String? {
        guard let value = columns[name]?[row], !value.allSatisfy(\.isWhitespace) else { return nil }
        if value.unicodeScalars.count > limit {
            fail("\(name) 不能超过 \(limit) 个字")
            return nil
        }
        return value
    }

    func requiredText(_ name: String, limit: Int) -> String? {
        let problemCount = problems.count
        let value = text(name, limit: limit)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if value == nil, problems.count == problemCount { fail("缺少 \(name)") }
        return value
    }

    func number(_ name: String, in range: ClosedRange<Double>) -> Double? {
        guard let value = text(name, limit: 64) else { return nil }
        guard let number = Double(value.trimmingCharacters(in: .whitespaces)), range.contains(number) else {
            fail("\(name) 的值“\(value)”不正确")
            return nil
        }
        return number
    }

    func requiredNumber(_ name: String, in range: ClosedRange<Double>) -> Double? {
        let problemCount = problems.count
        let value = number(name, in: range)
        if value == nil, problems.count == problemCount { fail("缺少 \(name)") }
        return value
    }

    func requiredTime(_ name: String) -> TransferTime? {
        guard let value = requiredText(name, limit: 64) else { return nil }
        guard let time = times.parse(value) else {
            fail("\(name) 的值“\(value)”不正确，请写成 2026-10-23T08:30:00+08:00 或 Unix 秒")
            return nil
        }
        return time
    }

    /// 足迹已经发生，时间不能晚于现在。
    func requiredPastTime(_ name: String, now: Date) -> Date? {
        guard let time = requiredTime(name) else { return nil }
        if time.date > now {
            fail("\(name) 不能晚于当前时间")
            return nil
        }
        return time.date
    }

    // MARK: - 写出

    /// 生成 UTF-8 CSV，开头带 BOM，Excel 才能正确显示中文。
    static func encode(_ columns: [(name: String, values: [String?])]) throws -> Data {
        var frame = DataFrame()
        for column in columns {
            frame.append(column: Column(name: column.name, contents: column.values))
        }
        var options = CSVWritingOptions()
        options.nilEncoding = ""
        return Data([0xEF, 0xBB, 0xBF]) + (try frame.csvRepresentation(options: options))
    }
}
