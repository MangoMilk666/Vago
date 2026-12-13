import Foundation

/// 用户等级，由全部足迹重新计算，不单独保存。
struct TravelerLevel: Equatable, Sendable {
    // 每天最多有这么多个新方格计入经验，避免一次长途乘车连升很多级。
    static let dailyBlockLimit = 100
    static let experiencePerArea = 50
    static let experiencePerDay = 10

    // 三项来源各得到的经验。
    let blockExperience: Int
    let areaExperience: Int
    let dayExperience: Int

    /// days 必须从早到晚排列，因为每天的上限按方格第一次到过的日期计算。
    init(days: [FootprintDaySummary]) {
        var blocks = Set<Int64>()
        var areas = Set<Int64>()
        var blockExperience = 0
        var dayCount = 0
        for day in days where day.hasFootprint {
            dayCount += 1
            let oldCount = blocks.count
            // 超过上限的方格也记为到过，以后再去不补算。
            blocks.formUnion(day.blocks)
            blockExperience += min(blocks.count - oldCount, Self.dailyBlockLimit)
            areas.formUnion(day.stayedAreas)
        }
        self.blockExperience = blockExperience
        areaExperience = areas.count * Self.experiencePerArea
        dayExperience = dayCount * Self.experiencePerDay
    }

    var experience: Int { blockExperience + areaExperience + dayExperience }

    var level: Int {
        var level = 1
        while Self.requiredExperience(for: level + 1) <= experience { level += 1 }
        return level
    }

    var title: String {
        switch level {
        case ..<10: "初行者"
        case ..<20: "漫游者"
        case ..<30: "旅人"
        case ..<40: "探索者"
        default: "远行家"
        }
    }

    /// 距离下一级还差多少经验。
    var remainingExperience: Int { Self.requiredExperience(for: level + 1) - experience }

    /// 当前等级内的进度，从 0 到 1。
    var progress: Double {
        let start = Self.requiredExperience(for: level)
        return Double(experience - start) / Double(Self.requiredExperience(for: level + 1) - start)
    }

    /// 升到某一级需要的累计经验。
    static func requiredExperience(for level: Int) -> Int { 50 * level * (level - 1) }
}
