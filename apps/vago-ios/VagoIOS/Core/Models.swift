import CoreLocation
import Foundation

/// 对齐 FastAPI `{ code, message, data }` 响应；`Value` 是泛型，调用处决定 data 的具体模型。
struct APIEnvelope<Value: Decodable>: Decodable {
    // 业务状态码，与 HTTP status code 配合使用。
    let code: Int
    // 后端返回的可展示消息，失败时用于 iOS 的错误提示。
    let message: String
    // 可选值表示部分成功响应可能不携带业务数据，例如注销接口。
    let data: Value?
}

/// Agent 会话摘要；对应 FastAPI `/agent/conversations`，用于 iOS 的会话切换列表。
struct AgentConversation: Codable, Identifiable {
    let uuid: String
    let title: String
    let useRag: Bool
    let usePersonalContext: Bool
    let createdAt: Date
    let updatedAt: Date

    var id: String { uuid }
}

/// 已持久化的 Agent 消息。服务端保存的执行事件可在重新进入会话时回放。
struct AgentConversationMessage: Codable, Identifiable {
    let uuid: String
    let role: String
    let content: String
    let sources: [AgentSource]
    let contextLabels: [String]
    let agentEvents: [AgentEvent]
    let createdAt: Date

    var id: String { uuid }
}

/// 服务端以倒序查询、正序返回的一页聊天记录；游标不为空时可继续读取更早消息。
struct AgentConversationMessagePage: Decodable {
    let messages: [AgentConversationMessage]
    let nextBeforeUuid: String?
}

/// RAG 命中的个人资料摘要；iOS 当前只显示标题与相关文本，不把原始资料全文带入页面。
struct AgentSource: Codable, Identifiable {
    let sourceUuid: String
    let title: String
    let chunkText: String
    let score: Double

    var id: String { sourceUuid }
}

/// Agent Runtime 对用户公开的执行状态，不包含模型内部思考或原始 GPS 经纬度。
struct AgentEvent: Codable, Identifiable {
    let type: String
    let label: String?
    // Runtime 只对 tool.started / tool.completed / tool.failed 发送此字段，用于向用户说明实际调用边界。
    let tool: String?
    let content: String?
    let message: String?
    let labels: [String]?
    let sources: [AgentSource]?

    // 同一类型在一轮中可能出现多次，组合展示文本与 UUID 以提供 SwiftUI 稳定标识。
    var id: String { "\(type)-\(label ?? content ?? message ?? UUID().uuidString)" }

    private enum CodingKeys: String, CodingKey {
        case type, label, tool, content, message, labels, sources
    }

    init(type: String, label: String? = nil, tool: String? = nil, content: String? = nil, message: String? = nil, labels: [String]? = nil, sources: [AgentSource]? = nil) {
        self.type = type
        self.label = label
        self.tool = tool
        self.content = content
        self.message = message
        self.labels = labels
        self.sources = sources
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        label = try container.decodeIfPresent(String.self, forKey: .label)
        tool = try container.decodeIfPresent(String.self, forKey: .tool)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        labels = try container.decodeIfPresent([String].self, forKey: .labels)
        sources = try container.decodeIfPresent([AgentSource].self, forKey: .sources)
        // 分支条件：模型供应商偶尔会把 token 编成数组；拼接后仍能维持流式回答可读。
        if let text = try? container.decode(String.self, forKey: .content) {
            content = text
        } else if let chunks = try? container.decode([String].self, forKey: .content) {
            content = chunks.joined()
        } else {
            content = nil
        }
    }
}

/// 与 ChatRequest 的 messages 元素对齐；iOS 只传必要的 role 与 content。
struct AgentChatMessage: Encodable {
    let role: String
    let content: String
}

/// 创建空白会话的最小请求；第一条用户消息会由服务端自动生成初始标题。
struct AgentConversationCreateRequest: Encodable {
    let useRag: Bool
    let usePersonalContext: Bool
}

/// 用户显式修改 Agent 会话标题的请求体。
struct AgentConversationUpdateRequest: Encodable {
    let title: String
}

/// 复用 Web 与 FastAPI 的聊天合同，确保两端访问的是同一段持久化会话。
struct AgentChatStreamRequest: Encodable {
    let messages: [AgentChatMessage]
    let useRag: Bool
    let usePersonalContext: Bool
    let conversationUuid: String
}

/// Codable 同时包含 Encodable / Decodable，可在 JSON 与 Keychain 二进制数据之间转换。
struct TokenPair: Codable {
    // 短期访问令牌，用于携带在 Authorization 请求头中。
    let accessToken: String
    // 用于换取新 access token 的长期令牌，不能放入 UserDefaults。
    let refreshToken: String
    // 后端声明的 access token 有效秒数，当前客户端保留以兼容接口。
    let expiresIn: Int
    // 服务端会话标识，可能为空以兼容历史登录响应。
    let sessionId: String?
}

/// 登录接口返回的业务数据，字段名通过 Codable 自动映射同名 JSON camelCase 字段。
struct LoginResponse: Decodable {
    // 登录接口把 token 与用户资料一起返回，避免客户端额外请求一次 profile。
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let sessionId: String?
    let userInfo: UserProfile

    var tokens: TokenPair {
        // 计算属性不占用额外存储；在保存 Keychain 前将接口模型转换为领域内的 TokenPair。
        TokenPair(accessToken: accessToken, refreshToken: refreshToken, expiresIn: expiresIn, sessionId: sessionId)
    }
}

/// Identifiable 提供稳定 id，SwiftUI 的 List / ForEach 用它识别列表元素。
struct UserProfile: Codable, Identifiable {
    // 与 FastAPI user_uuid 对应，也是 SwiftUI 列表的稳定主键来源。
    let uuid: String
    // 用户主动设置的展示名称。
    let nickname: String
    // 手机号、邮箱和头像都允许服务端为空，因此 Swift 使用 Optional（?）接收。
    let phone: String?
    let email: String?
    let avatarUrl: String?

    // Identifiable 要求 id；使用后端 UUID 可避免列表刷新时错误复用视图。
    var id: String { uuid }
}

/// 正式行程摘要。status 与 FastAPI Trip 状态一致：1 未开始、2 进行中、3 已结束。
struct Trip: Codable, Identifiable {
    // 行程主键，同时作为 SwiftUI 列表稳定标识。
    let uuid: String
    // 用户输入或计划转换后生成的行程名称。
    var title: String
    // 目的地可以暂未设置，所以用 Optional 接收 JSON null。
    var destination: String?
    // 行程起止日期统一为该日的 UTC 零点，换算和显示都使用 CalendarDay。
    var startDate: Date
    var endDate: Date
    // 1=未开始、2=进行中、3=已结束；状态不决定足迹记录目标。
    var status: Int
    var createdAt: Date? = nil
    // 最近修改时间，用来比较本机和服务端哪一份更新。
    var updatedAt: Date? = nil

    var id: String { uuid }

    /// 判断名称、目的地和起止日期是否与另一份行程相同，不比较状态。
    func hasSameDetails(as other: Trip) -> Bool {
        title == other.title && destination == other.destination
            && startDate == other.startDate && endDate == other.endDate
    }
}

/// 与 FastAPI Trip 的状态值保持一致，避免页面散落难以理解的 1/2/3 魔法数字。
enum TripStatus: Int, CaseIterable {
    case notStarted = 1
    case inProgress = 2
    case ended = 3

    var title: String {
        switch self {
        case .notStarted: return "未开始"
        case .inProgress: return "进行中"
        case .ended: return "已结束"
        }
    }
}

/// 上传行程名称、目的地和日期；封面上传尚未实现，因此不会伪造 coverImageKey 写入能力。
struct TripUpdateRequest: Encodable {
    let trip: Trip

    private enum CodingKeys: String, CodingKey {
        case title, destination, startDate, endDate
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(trip.title, forKey: .title)
        // 服务端把“没有这个字段”当作不修改，所以清空目的地时要明确写出 null。
        try container.encode(trip.destination, forKey: .destination)
        try container.encode(CalendarDay.string(from: trip.startDate), forKey: .startDate)
        try container.encode(CalendarDay.string(from: trip.endDate), forKey: .endDate)
    }
}

/// 仅修改行程状态，避免状态切换意外覆盖行程的其他元数据。
struct TripStatusUpdateRequest: Encodable {
    let status: Int
}

/// 上传在手机上创建的行程。编号由手机生成，网络重试不会创建第二份；服务端把新行程固定为“未开始”。
struct TripCreateRequest: Encodable {
    let uuid: String
    let title: String
    let destination: String?
    let startDate: String
    let endDate: String
    // 重新导入曾在网页端删除的行程时为 true，服务端会恢复原行程。
    let restoreDeleted: Bool

    init(trip: Trip, restoreDeleted: Bool) {
        self.restoreDeleted = restoreDeleted
        uuid = trip.uuid
        title = trip.title
        destination = trip.destination
        startDate = CalendarDay.string(from: trip.startDate)
        endDate = CalendarDay.string(from: trip.endDate)
    }
}

/// 一天的日程，以日期作为标识；所有内容都可以只填一部分。
struct ItineraryDay: Codable, Identifiable {
    let dayDate: Date
    // 第几天，由行程起止日期决定。
    var dayIndex: Int
    var transportation: String? = nil
    var accommodation: String? = nil
    var mealBreakfast: String? = nil
    var mealLunch: String? = nil
    var mealDinner: String? = nil
    // 十进制文本，按接口返回的内容保存；目前只在网页端编辑。
    var budgetDay: String? = nil
    var notes: String? = nil
    var spots: [ItinerarySpot] = []
    var updatedAt: Date? = nil

    var id: Date { dayDate }

    /// 判断这一天是否没有任何安排。
    var isEmpty: Bool {
        let texts = [transportation, accommodation, mealBreakfast, mealLunch, mealDinner, budgetDay, notes]
        return spots.isEmpty && texts.allSatisfy { $0?.isEmpty != false }
    }

    /// 判断安排是否与另一天相同，不比较第几天、地点编号和修改时间；没有内容和空文字视为相同。
    func hasSameContent(as other: ItineraryDay) -> Bool {
        func texts(_ day: ItineraryDay) -> [String] {
            [day.transportation, day.accommodation, day.mealBreakfast, day.mealLunch, day.mealDinner, day.notes]
                .map { $0 ?? "" }
        }
        let budget = budgetDay.flatMap { Decimal(string: $0) }
        let otherBudget = other.budgetDay.flatMap { Decimal(string: $0) }
        return texts(self) == texts(other) && budget == otherBudget && spots.elementsEqual(other.spots) {
            $0.name == $1.name && ($0.address ?? "") == ($1.address ?? "") && $0.category == $1.category
                && $0.durationMinutes == $1.durationMinutes && ($0.notes ?? "") == ($1.notes ?? "")
        }
    }
}

struct ItinerarySpot: Codable, Identifiable {
    let uuid: String
    var name: String
    var address: String?
    // 以下三项目前只在网页端编辑；手机上传整天日程时原样带回，避免丢失。
    var category: Int
    var durationMinutes: Int?
    var notes: String?

    var id: String { uuid }

    /// 在手机上新增的地点，编号只用于列表显示，上传后由服务端重新生成。
    static func new() -> Self {
        Self(uuid: UUID().uuidString, name: "", address: nil, category: 0, durationMinutes: nil, notes: nil)
    }
}

/// 一份行程及其全部日程，供一次更新本机副本。
struct TripDays: Decodable {
    let tripUuid: String
    let days: [ItineraryDay]
}

/// 上传手机上编辑过的一天日程。手机没有预算时不写入请求，服务端会保留原值。
struct ItineraryDayUpdateRequest: Encodable {
    let day: ItineraryDay

    private enum CodingKeys: String, CodingKey {
        case transportation, accommodation, mealBreakfast, mealLunch, mealDinner, budgetDay, notes, spots
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // 没有内容的项目明确写出 null，服务端才会清空它们。
        try container.encode(day.transportation, forKey: .transportation)
        try container.encode(day.accommodation, forKey: .accommodation)
        try container.encode(day.mealBreakfast, forKey: .mealBreakfast)
        try container.encode(day.mealLunch, forKey: .mealLunch)
        try container.encode(day.mealDinner, forKey: .mealDinner)
        try container.encodeIfPresent(day.budgetDay, forKey: .budgetDay)
        try container.encode(day.notes, forKey: .notes)
        try container.encode(day.spots, forKey: .spots)
    }
}

/// 上传一个 GPS 点；clientUuid 是服务端去重使用的编号。
struct LocationSampleUpload: Encodable {
    let clientUuid: String
    let latitude: Double
    let longitude: Double
    let accuracyM: Double?
    let speedMps: Double?
    let trackingSegmentUuid: String?
    let recordedAt: Date
    let dataSource: String
    let importBatchUuid: String?

    init(footprint: TravelFootprint) {
        dataSource = footprint.source
        importBatchUuid = footprint.importBatchUuid
        // 服务端按原文区分大小写去重。旧版本上传的是大写编号，这里保持一致，升级后重传不会产生重复点。
        clientUuid = UUID(uuidString: footprint.clientEventUuid)?.uuidString ?? footprint.clientEventUuid
        latitude = footprint.latitude
        longitude = footprint.longitude
        accuracyM = footprint.accuracyM
        speedMps = footprint.speedMps
        trackingSegmentUuid = footprint.trackingSegmentUuid
        recordedAt = footprint.occurredAt
    }
}

/// 上传一次从其他 App 导入的到访。
struct VisitUpload: Encodable {
    let clientEventUuid: String
    let locationName: String
    let address: String?
    let note: String?
    let latitude: Double
    let longitude: Double
    let accuracyM: Double?
    let startedAt: Date
    let endedAt: Date?
    let dataSource: String
    let importBatchUuid: String?

    init(footprint: TravelFootprint) {
        clientEventUuid = footprint.clientEventUuid
        locationName = footprint.locationName ?? "未命名地点"
        address = footprint.address
        note = footprint.note
        latitude = footprint.latitude
        longitude = footprint.longitude
        accuracyM = footprint.accuracyM
        startedAt = footprint.occurredAt
        endedAt = footprint.endedAt
        dataSource = footprint.source
        importBatchUuid = footprint.importBatchUuid
    }
}

/// 旧版本存在 UserDefaults 里的待传 GPS 点，只用于升级后导入本机足迹数据库。
struct PendingLocationSample: Codable {
    let clientUuid: UUID
    let tripUuid: String
    let latitude: Double
    let longitude: Double
    let accuracyM: Double?
    let speedMps: Double?
    let trackingSegmentUuid: String?
    let recordedAt: Date

    var footprint: TravelFootprint {
        .local(
            id: clientUuid, tripUuid: tripUuid, kind: .automaticGPS, latitude: latitude, longitude: longitude,
            accuracyM: accuracyM, speedMps: speedMps, trackingSegmentUuid: trackingSegmentUuid, occurredAt: recordedAt
        )
    }
}

/// 当前可用于地图定位或打卡的单次定位结果；它不等同于已保存的足迹样本。
struct CurrentLocationFix {
    // Core Location 的坐标、采样时间和水平误差共同决定此位置是否足够新鲜、可信。
    let coordinate: CLLocationCoordinate2D
    let recordedAt: Date
    let accuracyM: CLLocationAccuracy
    // 0 度表示正北、顺时针增加；为空时地图仅展示当前位置，不强行猜测箭头朝向。
    let headingDegrees: CLLocationDirection?

    /// 单次定位过期后仍可展示在地图上，但打卡等操作应重新请求系统定位。
    func isFresh(within interval: TimeInterval = 30, now: Date = Date()) -> Bool {
        now.timeIntervalSince(recordedAt) <= interval
    }
}

/// 批量上传 GPS 的结果；请求成功后这批点不再等待上传，但仍保存在手机上。
struct LocationSyncResult: Decodable {
    let acceptedCount: Int
    // 服务端此前已经收到的数量。
    let duplicateCount: Int
    // 离已有打卡太近、服务端没有保存的数量。
    let skippedCount: Int?
}

/// 手动打卡请求，使用当前位置并绑定用户选定的正式行程；Encodable 表示仅需要写入 JSON。
struct CheckinRequest: Encodable {
    // 归属行程、展示地点、坐标、可选备注和用户触发时刻组成一次打卡事实。
    let tripUuid: String
    // 与自动 GPS 相同，手动打卡也在客户端预先生成事件键，网络重试不会重复创建事实。
    let clientEventUuid: UUID
    let locationName: String
    let latitude: Double
    let longitude: Double
    let note: String?
    // 正在记录时携带当前段，允许打卡作为真实路线顶点；未记录时为空以避免伪造连线。
    let trackingSegmentUuid: String?
    let checkedAt: Date
    let dataSource: String
    let importBatchUuid: String?
}

/// 手动打卡详情面板保存时的可编辑字段；坐标与发生时间不在该请求中。
struct CheckinUpdateRequest: Encodable {
    let locationName: String
    let note: String
}

/// 足迹点位类型；手动打卡也是足迹点位，但保留独立的用户确认语义。
enum TravelFootprintType: String, Decodable {
    case automaticGPS = "AUTO_GPS"
    case manualCheckin = "MANUAL_CHECKIN"
    // 从其他 App 导入的到访，带起止时间，未经用户当场确认。
    case visit = "VISIT"
}

/// 足迹和交通行程来自哪个 App，取值与服务端一致。
enum DataSource {
    static let vago = "VAGO"
    static let dotsOfLife = "DOTS_OF_LIFE"
    static let all: Set<String> = [vago, dotsOfLife]
}

/// FastAPI 返回的统一旅行足迹点位，供地图与旅行上下文读取事实。
struct TravelFootprint: Decodable, Identifiable {
    let uuid: String
    let clientEventUuid: String
    var tripUuid: String
    let footprintType: TravelFootprintType
    let latitude: Double
    let longitude: Double
    let accuracyM: Double?
    let speedMps: Double?
    let trackingSegmentUuid: String?
    let locationName: String?
    let note: String?
    let occurredAt: Date
    // 到访的离开时间和地址，其他类型为空。
    var endedAt: Date? = nil
    var address: String? = nil
    var dataSource: String? = nil
    // 属于哪一次导入；App 自己记录的足迹为空。
    var importBatchUuid: String? = nil

    var id: String { uuid }
    var source: String { dataSource ?? DataSource.vago }

    /// 在手机上产生的足迹；上传前还没有服务端编号，uuid 暂时与手机生成的编号相同。
    static func local(
        id: UUID = UUID(),
        tripUuid: String,
        kind: TravelFootprintType,
        latitude: Double,
        longitude: Double,
        accuracyM: Double? = nil,
        speedMps: Double? = nil,
        trackingSegmentUuid: String?,
        locationName: String? = nil,
        note: String? = nil,
        occurredAt: Date
    ) -> Self {
        let key = id.uuidString.lowercased()
        return Self(
            uuid: key, clientEventUuid: key, tripUuid: tripUuid, footprintType: kind,
            latitude: latitude, longitude: longitude, accuracyM: accuracyM, speedMps: speedMps,
            trackingSegmentUuid: trackingSegmentUuid, locationName: locationName, note: note, occurredAt: occurredAt
        )
    }
}
