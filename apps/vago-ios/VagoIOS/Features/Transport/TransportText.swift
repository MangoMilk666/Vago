import Foundation

/// “飞行”和“火车”页面共用的文字格式。
enum TransportText {
    static func distance(_ kilometers: Double) -> String {
        "\(kilometers.formatted(.number.precision(.fractionLength(0)).grouping(.automatic))) km"
    }

    /// 例如“1 天 14 小时”或“5 小时 30 分”。
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        let (days, hours) = (minutes / 1440, minutes / 60 % 24)
        if days > 0 { return hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天" }
        if hours > 0 { return minutes % 60 > 0 ? "\(hours) 小时 \(minutes % 60) 分" : "\(hours) 小时" }
        return "\(minutes) 分"
    }

    /// 当地时间，固定使用 24 小时制，例如“09:05”。
    static func time(_ date: Date, _ zone: TimeZone) -> String {
        date.formatted(Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: zone, calendar: Calendar(identifier: .gregorian)
        ))
    }

    /// 到达日期与出发日期不同时显示，例如“+1”；相同时为空。
    static func dayOffset(_ leg: TransportLeg) -> String {
        let offset = leg.arrivalDayOffset
        return offset == 0 ? "" : offset > 0 ? "+\(offset)" : "\(offset)"
    }
}
