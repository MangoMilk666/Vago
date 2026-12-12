import CoreLocation
import SwiftUI

/// 地图上的到访标记，相距 30 米内的多次到访合并成一个。
struct FootprintVisitMarker: Identifiable {
    private static let mergeDistance: CLLocationDistance = 30

    let id: String
    let coordinate: CLLocationCoordinate2D
    // 按到达时间排列，至少一条。
    let visits: [FootprintDisplayPoint]

    var name: String { visits[0].locationName ?? "未命名地点" }

    static func markers(for visits: [FootprintDisplayPoint]) -> [FootprintVisitMarker] {
        var groups: [(center: CLLocation, visits: [FootprintDisplayPoint])] = []
        for visit in visits.sorted(by: { $0.recordedAt < $1.recordedAt }) {
            let location = CLLocation(latitude: visit.latitude, longitude: visit.longitude)
            if let index = groups.firstIndex(where: { $0.center.distance(from: location) < mergeDistance }) {
                groups[index].visits.append(visit)
            } else {
                groups.append((location, [visit]))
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

    var body: some View {
        NavigationStack {
            List {
                if let address = marker.visits.compactMap(\.address).first {
                    Section("地址") { Text(address) }
                }
                Section {
                    ForEach(marker.visits) { visit in
                        VStack(alignment: .leading, spacing: 4) {
                            // 合并的到访可能有不同名称。
                            if visit.locationName != marker.visits[0].locationName, let name = visit.locationName {
                                Text(name)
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
