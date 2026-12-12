import Foundation

/// Vago 轨迹点 CSV。
enum TrackPointFile {
    static func encode(_ points: [TravelFootprint]) throws -> Data {
        let times = TransferTimeFormat()
        return try CSVTable.encode([
            ("client_event_uuid", points.map(\.clientEventUuid)),
            ("trip_uuid", points.map(\.tripUuid)),
            ("recorded_at", points.map { times.utcText($0.occurredAt) }),
            ("latitude", points.map { String($0.latitude) }),
            ("longitude", points.map { String($0.longitude) }),
            ("accuracy_m", points.map { $0.accuracyM.map { String($0) } }),
            ("speed_mps", points.map { $0.speedMps.map { String($0) } }),
            ("tracking_segment_uuid", points.map(\.trackingSegmentUuid)),
            ("data_source", points.map(\.source)),
        ])
    }

    static func read(_ table: CSVTable, now: Date) throws -> [ImportBundle.Footprint] {
        try table.map {
            let rawKey = table.requiredText("client_event_uuid", limit: 64)
            let tripUuid = table.requiredText("trip_uuid", limit: 32)
            let occurredAt = table.requiredPastTime("recorded_at", now: now)
            let latitude = table.requiredNumber("latitude", in: TransferLimit.latitude)
            let longitude = table.requiredNumber("longitude", in: TransferLimit.longitude)
            let accuracy = table.number("accuracy_m", in: TransferLimit.accuracy)
            let speed = table.number("speed_mps", in: TransferLimit.speed)
            let segment = table.text("tracking_segment_uuid", limit: 36)
            let source = table.text("data_source", limit: 24) ?? DataSource.vago
            if !DataSource.all.contains(source) { table.fail("data_source 的值“\(source)”不正确") }
            guard let rawKey, let tripUuid, let occurredAt, let latitude, let longitude else { return nil }
            let key = StableIdentifier.normalizedFootprintKey(rawKey)
            return ImportBundle.Footprint(
                fileTripUuid: tripUuid,
                rawKey: rawKey,
                footprint: TravelFootprint(
                    uuid: key, clientEventUuid: key, tripUuid: tripUuid, footprintType: .automaticGPS,
                    latitude: latitude, longitude: longitude, accuracyM: accuracy, speedMps: speed,
                    trackingSegmentUuid: segment, locationName: nil, note: nil, occurredAt: occurredAt,
                    dataSource: source
                )
            )
        }
    }
}
