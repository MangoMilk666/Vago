import CoreLocation
import Foundation

enum TransportMode: String, Codable, CaseIterable, Identifiable {
    case flight = "FLIGHT"
    case train = "TRAIN"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .flight: "飞行"
        case .train: "火车"
        }
    }

    var symbol: String {
        switch self {
        case .flight: "airplane"
        case .train: "tram.fill"
        }
    }
}

/// 一段飞行或火车行程，字段与服务端接口一致。时间是确切时刻，时差单独保存，用来显示当地时间。
struct TransportLeg: Codable, Identifiable, Equatable {
    let uuid: String
    var tripUuid: String
    var mode: TransportMode
    // 航空公司 ICAO 代码或铁路公司。
    var carrier: String? = nil
    // 航班号或车次。
    var serviceNumber: String? = nil
    // 飞行保存机场三字码，火车保存车站名称。
    var departurePlace: String
    var departureLatitude: Double? = nil
    var departureLongitude: Double? = nil
    var departureAt: Date
    var departureUtcOffsetMinutes: Int
    var arrivalPlace: String
    var arrivalLatitude: Double? = nil
    var arrivalLongitude: Double? = nil
    var arrivalAt: Date
    var arrivalUtcOffsetMinutes: Int
    var cabinClass: String? = nil
    var seatNumber: String? = nil
    var seatType: String? = nil
    var aircraftType: String? = nil
    // 十进制文本，避免小数经过 Double 后改变。
    var price: String? = nil
    var currency: String? = nil
    var notes: String? = nil
    var dataSource: String = DataSource.vago
    var importBatchUuid: String? = nil
    var updatedAt: Date? = nil

    var id: String { uuid }

    var departureCoordinate: CLLocationCoordinate2D? {
        Self.coordinate(departureLatitude, departureLongitude)
    }

    var arrivalCoordinate: CLLocationCoordinate2D? {
        Self.coordinate(arrivalLatitude, arrivalLongitude)
    }

    var departureZone: TimeZone { TimeZone(secondsFromGMT: departureUtcOffsetMinutes * 60)! }
    var arrivalZone: TimeZone { TimeZone(secondsFromGMT: arrivalUtcOffsetMinutes * 60)! }

    /// 判断用户能看到的内容是否与另一条记录相同，不比较来源、导入批次和修改时间。
    func hasSameContent(as other: TransportLeg) -> Bool {
        var copy = other
        copy.tripUuid = tripUuid
        copy.dataSource = dataSource
        copy.importBatchUuid = importBatchUuid
        copy.updatedAt = updatedAt
        // 价格文本可能写成 1280.5 或 1280.50，按数值比较。
        if let price, let otherPrice = other.price, Decimal(string: price) == Decimal(string: otherPrice) {
            copy.price = price
        }
        return self == copy
    }

    private static func coordinate(_ latitude: Double?, _ longitude: Double?) -> CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
