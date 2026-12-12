import Foundation

/// 一段交通行程归属的行程：已有的一份，或保存时新建一份。
enum TransportTripChoice: Hashable {
    case existing(String)
    case new

    /// 按出发和到达的当地日期推荐行程；有多份行程包含出发日期时返回 nil，由用户选择。
    static func suggestion(trips: [Trip], departureDay: Date) -> TransportTripChoice? {
        let matches = trips.filter { $0.startDate <= departureDay && departureDay <= $0.endDate }
        return switch matches.count {
        case 0: .new
        case 1: .existing(matches[0].uuid)
        default: nil
        }
    }

    /// 为一段交通行程新建行程，起止日期取两端当地日期中较早和较晚的一天。
    static func newTrip(uuid: String, title: String, departureDay: Date, arrivalDay: Date, today: Date) -> Trip {
        let start = min(departureDay, arrivalDay)
        let end = max(departureDay, arrivalDay)
        let status: TripStatus = end < today ? .ended : start > today ? .notStarted : .inProgress
        return Trip(
            uuid: uuid, title: title, destination: nil, startDate: start, endDate: end, status: status.rawValue
        )
    }
}
