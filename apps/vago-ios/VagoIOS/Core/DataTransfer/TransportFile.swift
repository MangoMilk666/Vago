import Foundation

/// 航班 CSV 和火车 CSV。列名沿用 Dots of Life 航班文件，火车把机场换成车站，所以两者共用一套读写代码。
/// 订座编号能用来查询和修改订单，不读取也不写出。
enum TransportFile {
    private struct Columns {
        let number: String
        let carrier: String
        let departure: String
        let arrival: String
    }

    private static func columns(for mode: TransportMode) -> Columns {
        switch mode {
        case .flight:
            Columns(number: "flightNumber", carrier: "airlineIcao", departure: "departureAirport", arrival: "arrivalAirport")
        case .train:
            Columns(number: "trainNumber", carrier: "railwayCompany", departure: "departureStation", arrival: "arrivalStation")
        }
    }

    // MARK: - 写出

    static func encode(_ legs: [TransportLeg], mode: TransportMode) throws -> Data {
        try CSVTable.encode(userColumns(legs, mode: mode) + [
            ("tripUuid", legs.map(\.tripUuid)),
            ("legUuid", legs.map(\.uuid)),
            ("dataSource", legs.map(\.dataSource)),
        ])
    }

    /// 只有表头的模板，供用户批量填写；不含由 App 生成的编号列。
    static func template(mode: TransportMode) throws -> Data {
        try CSVTable.encode(userColumns([], mode: mode))
    }

    private static func userColumns(
        _ legs: [TransportLeg], mode: TransportMode
    ) -> [(name: String, values: [String?])] {
        let names = columns(for: mode)
        let times = TransferTimeFormat()
        var result: [(name: String, values: [String?])] = [
            ("departureTimestamp", legs.map { times.localText($0.departureAt, offsetMinutes: $0.departureUtcOffsetMinutes) }),
            (names.number, legs.map(\.serviceNumber)),
            (names.carrier, legs.map(\.carrier)),
            (names.departure, legs.map(\.departurePlace)),
            (names.arrival, legs.map(\.arrivalPlace)),
            ("arrivalTimestamp", legs.map { times.localText($0.arrivalAt, offsetMinutes: $0.arrivalUtcOffsetMinutes) }),
            ("price", legs.map(\.price)),
            ("currency", legs.map(\.currency)),
            ("cabinClass", legs.map(\.cabinClass)),
            ("seatNumber", legs.map(\.seatNumber)),
            ("seatType", legs.map(\.seatType)),
        ]
        if mode == .flight { result.append(("aircraftType", legs.map(\.aircraftType))) }
        result.append(("notes", legs.map(\.notes)))
        // 机场坐标可由三字码查出，车站没有对照表，坐标由用户选填。
        if mode == .train {
            result += [
                ("departureLatitude", legs.map { $0.departureLatitude.map { String($0) } }),
                ("departureLongitude", legs.map { $0.departureLongitude.map { String($0) } }),
                ("arrivalLatitude", legs.map { $0.arrivalLatitude.map { String($0) } }),
                ("arrivalLongitude", legs.map { $0.arrivalLongitude.map { String($0) } }),
            ]
        }
        return result
    }

    // MARK: - 读取

    private struct Endpoint {
        let place: String
        let latitude: Double?
        let longitude: Double?
        let date: Date
        let offsetMinutes: Int?
    }

    static func read(_ table: CSVTable, mode: TransportMode) throws -> [ImportBundle.Leg] {
        let names = columns(for: mode)
        // Dots of Life 的文件有订座编号和预留列，Vago 的文件和模板没有。
        let isDotsOfLife = table.has("pnr", "param1", "createdAt")

        /// Dots of Life 会把空值写成文字 None。
        func text(_ name: String, limit: Int) -> String? {
            let value = table.text(name, limit: limit)
            return isDotsOfLife && value == "None" ? nil : value
        }

        return try table.map {
            let departure = endpoint(table, "departure", placeColumn: names.departure, mode: mode)
            let arrival = endpoint(table, "arrival", placeColumn: names.arrival, mode: mode)
            let tripUuid = table.text("tripUuid", limit: 32)
            let rawLegUuid = table.text("legUuid", limit: 64)
            let serviceNumber = text(names.number, limit: 32)
            let carrier = text(names.carrier, limit: 100)
            let cabinClass = text("cabinClass", limit: 32)
            let seatNumber = text("seatNumber", limit: 16)
            let seatType = text("seatType", limit: 32)
            let aircraftType = mode == .flight ? text("aircraftType", limit: 64) : nil
            let notes = text("notes", limit: 2000)
            let price = price(table)
            let currency = currency(table)
            let source = table.text("dataSource", limit: 24) ?? (isDotsOfLife ? DataSource.dotsOfLife : DataSource.vago)
            if !DataSource.all.contains(source) { table.fail("dataSource 的值“\(source)”不正确") }
            if price == nil, currency != nil { table.fail("填写了 currency，但没有 price") }
            guard let departure, let arrival else { return nil }
            if arrival.date <= departure.date {
                table.fail("到达时间必须晚于出发时间")
                return nil
            }
            let departureSeconds = Int(departure.date.timeIntervalSince1970)
            let uuid = if let rawLegUuid {
                StableIdentifier.normalizedLegUuid(rawLegUuid)
            } else if isDotsOfLife {
                StableIdentifier.hex("dol:flight:\(departureSeconds):\(departure.place):\(arrival.place)")
            } else {
                StableIdentifier.hex(
                    "vago:leg:\(mode.rawValue):\(departureSeconds):\(departure.place):\(arrival.place):\(serviceNumber ?? "")"
                )
            }
            return ImportBundle.Leg(
                fileTripUuid: tripUuid,
                leg: TransportLeg(
                    uuid: uuid, tripUuid: tripUuid ?? "", mode: mode, carrier: carrier, serviceNumber: serviceNumber,
                    departurePlace: departure.place, departureLatitude: departure.latitude,
                    departureLongitude: departure.longitude, departureAt: departure.date,
                    departureUtcOffsetMinutes: departure.offsetMinutes ?? 0,
                    arrivalPlace: arrival.place, arrivalLatitude: arrival.latitude,
                    arrivalLongitude: arrival.longitude, arrivalAt: arrival.date,
                    arrivalUtcOffsetMinutes: arrival.offsetMinutes ?? 0,
                    cabinClass: cabinClass, seatNumber: seatNumber, seatType: seatType, aircraftType: aircraftType,
                    price: price, currency: currency, notes: notes, dataSource: source
                ),
                needsDepartureOffset: departure.offsetMinutes == nil,
                needsArrivalOffset: arrival.offsetMinutes == nil
            )
        }
    }

    private static func endpoint(
        _ table: CSVTable, _ prefix: String, placeColumn: String, mode: TransportMode
    ) -> Endpoint? {
        let place = table.requiredText(placeColumn, limit: 200)
        let time = table.requiredTime("\(prefix)Timestamp")
        var latitude = table.number("\(prefix)Latitude", in: TransferLimit.latitude)
        var longitude = table.number("\(prefix)Longitude", in: TransferLimit.longitude)
        if (latitude == nil) != (longitude == nil) {
            table.fail("\(prefix)Latitude 和 \(prefix)Longitude 必须同时填写")
        }
        guard let place, let time else { return nil }
        if let offset = time.offsetMinutes, !(-720...840).contains(offset) {
            table.fail("\(prefix)Timestamp 的时差不正确")
            return nil
        }
        var name = place
        var offset = time.offsetMinutes
        // 如果三字码在机场表中，坐标以机场表为准；文件没有写时差时用机场当地时差。
        if mode == .flight, let airport = AirportDirectory.airport(place) {
            name = airport.code
            latitude = airport.latitude
            longitude = airport.longitude
            offset = offset ?? airport.timeZone.offsetMinutes(at: time.date)
        }
        return Endpoint(place: name, latitude: latitude, longitude: longitude, date: time.date, offsetMinutes: offset)
    }

    /// 价格保留文件中的十进制文本。
    private static func price(_ table: CSVTable) -> String? {
        guard let value = table.text("price", limit: 32)?.trimmingCharacters(in: .whitespaces), value != "None" else {
            return nil
        }
        guard TransferLimit.isAmount(value) else {
            table.fail("price 的值“\(value)”不正确，请只填写数字，最多两位小数")
            return nil
        }
        return value
    }

    private static func currency(_ table: CSVTable) -> String? {
        guard let value = table.text("currency", limit: 16)?.trimmingCharacters(in: .whitespaces).uppercased() else {
            return nil
        }
        guard value.wholeMatch(of: /[A-Z]{3}/) != nil else {
            table.fail("currency 的值“\(value)”不正确，请填写三位代码，例如 CNY")
            return nil
        }
        return value
    }
}

extension StableIdentifier {
    /// 把文件中的交通行程编号换成 32 位小写十六进制；其他文字用原文换算。
    static func normalizedLegUuid(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if isHex32(value) { return value }
        if let uuid = UUID(uuidString: value) { return hex(uuid) }
        return hex("vago:leg:\(value)")
    }
}
