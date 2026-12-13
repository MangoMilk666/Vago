import MapKit
import SwiftUI

/// 地图上的到访标记，相距很近的多次到访合并成一个。
struct FootprintVisitMarker: Identifiable {
    // 相距 30 米内视为同一地点；地图缩小后图标会互相遮挡，合并距离相应变大。
    static let samePlaceDistance: CLLocationDistance = 30
    private static let minimumSpacingPoints = 28.0

    let id: String
    let coordinate: CLLocationCoordinate2D
    // 按到达时间排列，至少一条。
    let visits: [FootprintDisplayPoint]

    var name: String {
        let first = visits[0].locationName ?? "未命名地点"
        let count = Set(visits.map(\.locationName)).count
        return count > 1 ? "\(first)等 \(count) 个地点" : first
    }

    /// 合并当前缩放下会互相遮挡的到访；metersPerPoint 是每个屏幕点对应的米数。
    static func markers(for visits: [FootprintDisplayPoint], metersPerPoint: Double = 0) -> [FootprintVisitMarker] {
        struct Cell: Hashable {
            let x: Int
            let y: Int
        }
        let mergeDistance = max(samePlaceDistance, minimumSpacingPoints * metersPerPoint)
        var groups: [(center: MKMapPoint, visits: [FootprintDisplayPoint])] = []
        // 按合并距离划分方格，只和周围 9 格内的标记比较距离，几千次到访也不会互相逐个比较。
        var groupIndexes: [Cell: [Int]] = [:]
        // 同一距离对应的地图单位随纬度增加；按所有到访中最大的值划分方格，避免漏掉相邻的标记。
        let unitsPerMeter = visits.map { MKMapPointsPerMeterAtLatitude($0.latitude) }.max() ?? 1
        let cellSize = mergeDistance * unitsPerMeter
        for visit in visits.sorted(by: { $0.recordedAt < $1.recordedAt }) {
            let point = MKMapPoint(visit.coordinate)
            let cell = Cell(x: Int(floor(point.x / cellSize)), y: Int(floor(point.y / cellSize)))
            var nearby: [Int] = []
            for x in (cell.x - 1)...(cell.x + 1) {
                for y in (cell.y - 1)...(cell.y + 1) {
                    nearby += groupIndexes[Cell(x: x, y: y)] ?? []
                }
            }
            // 如果附近有多个标记，归入最早出现的那个。
            if let index = nearby.filter({ groups[$0].center.distance(to: point) < mergeDistance }).min() {
                groups[index].visits.append(visit)
            } else {
                groupIndexes[cell, default: []].append(groups.count)
                groups.append((point, [visit]))
            }
        }
        return groups.map {
            FootprintVisitMarker(id: $0.visits[0].stableKey, coordinate: $0.center.coordinate, visits: $0.visits)
        }
    }

    /// 判断推断的停留是否与某次到访是同一次停留；是则只显示到访。
    static func isSameStay(_ stay: FootprintStay, _ visit: FootprintDisplayPoint) -> Bool {
        guard visit.recordedAt <= stay.departedAt, (visit.endedAt ?? visit.recordedAt) >= stay.arrivedAt else {
            return false
        }
        return CLLocation(latitude: stay.coordinate.latitude, longitude: stay.coordinate.longitude)
            .distance(from: CLLocation(latitude: visit.latitude, longitude: visit.longitude))
            <= FootprintTrackBuilder.stayRadiusMeters
    }
}

/// 点击到访标记后显示的名称、地址和每次到访的时间。
struct FootprintVisitSheet: View {
    let marker: FootprintVisitMarker
    @Environment(\.dismiss) private var dismiss

    /// 判断合并的到访是否包含多个地点；包含时在每次到访中分别显示名称和地址。
    private var hasSeveralPlaces: Bool { Set(marker.visits.map(\.locationName)).count > 1 }

    var body: some View {
        NavigationStack {
            List {
                if !hasSeveralPlaces, let address = marker.visits.compactMap(\.address).first {
                    Section("地址") { Text(address) }
                }
                Section {
                    ForEach(marker.visits) { visit in
                        VStack(alignment: .leading, spacing: 4) {
                            if hasSeveralPlaces {
                                Text(visit.locationName ?? "未命名地点")
                                if let address = visit.address {
                                    Text(address).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            Text(timeText(visit))
                            if let note = visit.note, !note.isEmpty {
                                Text(note).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("到访 \(marker.visits.count) 次")
                } footer: {
                    Text("到访由其他 App 识别并导入，不是手动打卡。")
                }
            }
            .navigationTitle(marker.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func timeText(_ visit: FootprintDisplayPoint) -> String {
        guard let endedAt = visit.endedAt else {
            return "\(visit.recordedAt.formatted(date: .abbreviated, time: .shortened)) 到达"
        }
        return (visit.recordedAt..<endedAt).formatted(date: .abbreviated, time: .shortened)
    }
}
