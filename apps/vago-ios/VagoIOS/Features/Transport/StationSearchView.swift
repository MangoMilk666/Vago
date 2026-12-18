import MapKit
import SwiftUI

/// 查找车站：先列出用户火车行程里记录过的车站，再列出 Apple 地图的结果，选择后返回名称、坐标和时区。
/// 记录过的车站不需要联网；Apple 地图只发送输入的文字，不附带用户位置。不核对车站是否真实存在，也不是必填项。
struct StationSearchView: View {
    struct Station {
        enum Zone {
            // Apple 地图给出的地区时区，带夏令时规则。
            case region(TimeZone)
            // 记录过的车站只保存了固定时差，由表单决定沿用当前时区还是改为固定时差。
            case recorded(RecordedStation)
        }

        let name: String
        // 记录过的车站可能没有坐标，这时表单保留原来的坐标。
        let latitude: Double?
        let longitude: Double?
        // 为 nil 时表单保持原来的时区。
        let zone: Zone?
    }

    // 当前用户记录过的全部车站，由 RecordedStation.list(from:) 整理。
    let stations: [RecordedStation]
    let onSelect: (Station) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = StationSearchModel()
    @State private var query = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        let recorded = RecordedStation.matching(query, in: stations)
        List {
            if !recorded.isEmpty {
                Section(query.nonBlank == nil ? "最近使用的车站" : "我记录过的车站") {
                    ForEach(recorded) { station in
                        Button { choose(station) } label: {
                            RecordedStationRow(station: station)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoading)
                    }
                }
            }
            if query.nonBlank != nil {
                Section("Apple 地图") { mapResults }
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
            } else if query.nonBlank == nil, recorded.isEmpty {
                ContentUnavailableView(
                    "查找车站", systemImage: "magnifyingglass",
                    description: Text("输入车站名称，例如上海虹桥站。选择后会填入名称、坐标和时区。")
                )
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "车站名称")
        .autocorrectionDisabled()
        .onChange(of: query) { _, query in
            errorMessage = nil
            model.search(query)
        }
        .themedScrollBackground()
        .navigationTitle("查找车站")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Apple 地图一组的内容。断网和出错的提示只放在这一组，记录过的车站照常显示。
    @ViewBuilder
    private var mapResults: some View {
        if let message = errorMessage ?? model.errorMessage {
            Label(message, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
        } else if model.results.isEmpty {
            if model.isSearching {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Text("没有找到符合的地点").foregroundStyle(.secondary)
            }
        } else {
            ForEach(model.results, id: \.self) { completion in
                Button { choose(completion) } label: {
                    VStack(alignment: .leading) {
                        Text(completion.title)
                        if !completion.subtitle.isEmpty {
                            Text(completion.subtitle).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
            }
        }
    }

    /// 复制记录过的车站，不需要联网。
    private func choose(_ station: RecordedStation) {
        onSelect(Station(
            name: station.name, latitude: station.latitude, longitude: station.longitude,
            zone: .recorded(station)
        ))
        dismiss()
    }

    /// 取得选中地点的坐标和时区。
    private func choose(_ completion: MKLocalSearchCompletion) {
        isLoading = true
        errorMessage = nil
        Task {
            defer { isLoading = false }
            do {
                let item = try await StationSearchModel.mapItem(for: completion)
                let coordinate = item.placemark.coordinate
                onSelect(Station(
                    name: item.name ?? completion.title, latitude: coordinate.latitude,
                    longitude: coordinate.longitude, zone: item.timeZone.map(Station.Zone.region)
                ))
                dismiss()
            } catch {
                errorMessage = StationSearchModel.message(for: error)
            }
        }
    }
}

/// 记录过的车站一行：名称、上次乘车日期和次数。
private struct RecordedStationRow: View {
    let station: RecordedStation

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(station.name)
                Text("上次乘车 \(lastUsedText) · \(station.useCount) 次")
                    .font(.footnote).foregroundStyle(.secondary)
                if station.latitude == nil {
                    Text("没有坐标，只填入名称").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// 按那次乘车的当地日期显示；不是今年时带上年份。
    private var lastUsedText: String {
        let zone = TimeZone(secondsFromGMT: station.lastUsedOffsetMinutes * 60)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let isThisYear = calendar.component(.year, from: station.lastUsedAt)
            == calendar.component(.year, from: .now)
        var style = isThisYear
            ? Date.FormatStyle(date: .omitted, time: .omitted).month().day()
            : Date.FormatStyle(date: .omitted, time: .omitted).year().month().day()
        style.timeZone = zone
        return station.lastUsedAt.formatted(style)
    }
}

/// 用户火车行程里出现过的一个车站，出发站和到达站都算。站名去掉首尾空格后相同的视为同一个车站。
struct RecordedStation: Identifiable, Equatable {
    static let recentLimit = 8
    static let matchLimit = 5

    let name: String
    // 最近一次带坐标的记录中的坐标；所有记录都没有坐标时为 nil。
    let latitude: Double?
    let longitude: Double?
    // 与坐标取自同一条记录；没有坐标时取最近一次记录。记录里只有固定时差，没有地区时区。
    let utcOffsetMinutes: Int
    // 上面时差所在记录中这个车站的出发或到达时刻，用来比较表单时区在当时的时差。
    let offsetDate: Date
    // 作为出发站或到达站出现的次数。
    let useCount: Int
    // 最近一次记录的出发时刻，以及那次在这个车站的时差（用于显示当地日期）。
    let lastUsedAt: Date
    let lastUsedOffsetMinutes: Int

    var id: String { name }

    /// 从交通行程整理车站，只取火车。按最近使用时间从近到远排列。
    static func list(from legs: [TransportLeg]) -> [RecordedStation] {
        struct Endpoint {
            let name: String
            let coordinate: CLLocationCoordinate2D?
            let offsetMinutes: Int
            let at: Date
            let usedAt: Date
        }
        struct Builder {
            let first: Endpoint
            var located: Endpoint?
            var count = 0
        }

        // 最近的记录在前，第一次遇到的就是最近一次。
        let trains = legs.filter { $0.mode == .train }.sorted {
            $0.departureAt == $1.departureAt ? $0.uuid > $1.uuid : $0.departureAt > $1.departureAt
        }
        var builders: [String: Builder] = [:]
        for leg in trains {
            let endpoints = [
                Endpoint(
                    name: leg.departureStopName, coordinate: leg.departureCoordinate,
                    offsetMinutes: leg.departureUtcOffsetMinutes, at: leg.departureAt, usedAt: leg.departureAt
                ),
                Endpoint(
                    name: leg.arrivalStopName, coordinate: leg.arrivalCoordinate,
                    offsetMinutes: leg.arrivalUtcOffsetMinutes, at: leg.arrivalAt, usedAt: leg.departureAt
                ),
            ]
            for endpoint in endpoints where !endpoint.name.isEmpty {
                var builder = builders[endpoint.name] ?? Builder(first: endpoint)
                builder.count += 1
                if builder.located == nil, endpoint.coordinate != nil { builder.located = endpoint }
                builders[endpoint.name] = builder
            }
        }
        return builders.values.map { builder in
            let source = builder.located ?? builder.first
            return RecordedStation(
                name: builder.first.name, latitude: source.coordinate?.latitude,
                longitude: source.coordinate?.longitude, utcOffsetMinutes: source.offsetMinutes,
                offsetDate: source.at, useCount: builder.count, lastUsedAt: builder.first.usedAt,
                lastUsedOffsetMinutes: builder.first.offsetMinutes
            )
        }
        .sorted { $0.lastUsedAt == $1.lastUsedAt ? $0.name < $1.name : $0.lastUsedAt > $1.lastUsedAt }
    }

    /// 搜索框为空时返回最近使用的车站；有文字时返回名称包含输入内容的车站，不区分大小写和重音。
    /// 名称以输入内容开头的在前，然后按使用次数从多到少，再按最近使用时间从近到远。
    static func matching(_ query: String, in stations: [RecordedStation]) -> [RecordedStation] {
        guard let text = query.nonBlank else {
            return Array(stations.sorted {
                $0.lastUsedAt == $1.lastUsedAt ? $0.name < $1.name : $0.lastUsedAt > $1.lastUsedAt
            }.prefix(recentLimit))
        }
        let matched = stations.filter { $0.name.localizedStandardContains(text) }
        return Array(matched.sorted { left, right in
            let leftPrefix = left.startsWith(text)
            let rightPrefix = right.startsWith(text)
            if leftPrefix != rightPrefix { return leftPrefix }
            if left.useCount != right.useCount { return left.useCount > right.useCount }
            if left.lastUsedAt != right.lastUsedAt { return left.lastUsedAt > right.lastUsedAt }
            return left.name < right.name
        }.prefix(matchLimit))
    }

    /// 选中后表单使用的时区。表单当前时区在记录时刻的时差与记录相同时，沿用当前时区，保留夏令时规则；
    /// 不同时改为记录中的固定时差。
    func zone(keeping current: TimeZone) -> TimeZone {
        if current.offsetMinutes(at: offsetDate) == utcOffsetMinutes { return current }
        return TimeZone(secondsFromGMT: utcOffsetMinutes * 60)!
    }

    private func startsWith(_ text: String) -> Bool {
        name.range(of: text, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// 边输入边给出公共交通类地点的候选。
@MainActor
final class StationSearchModel: NSObject, ObservableObject, @preconcurrency MKLocalSearchCompleterDelegate {
    @Published private(set) var results: [MKLocalSearchCompletion] = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var isSearching = false

    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.resultTypes = .pointOfInterest
        completer.pointOfInterestFilter = MKPointOfInterestFilter(including: [.publicTransport])
        completer.delegate = self
    }

    func search(_ query: String) {
        errorMessage = nil
        guard let text = query.nonBlank else {
            completer.cancel()
            results = []
            isSearching = false
            return
        }
        isSearching = true
        completer.queryFragment = text
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        results = completer.results
        isSearching = false
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        results = []
        isSearching = false
        // 没有匹配的地点时也会走到这里，按没有结果显示。
        if (error as? MKError)?.code == .placemarkNotFound { return }
        errorMessage = Self.message(for: error)
    }

    /// 用候选项查找地点详情，只接受公共交通类地点。
    static func mapItem(for completion: MKLocalSearchCompletion) async throws -> MKMapItem {
        let request = MKLocalSearch.Request(completion: completion)
        request.resultTypes = .pointOfInterest
        request.pointOfInterestFilter = MKPointOfInterestFilter(including: [.publicTransport])
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else { throw StationSearchError.notFound }
        return item
    }

    static func message(for error: Error) -> String {
        if error is StationSearchError || (error as? MKError)?.code == .placemarkNotFound {
            return StationSearchError.notFound.localizedDescription
        }
        return "需要联网才能查找车站，也可以直接填写车站名称。"
    }
}

enum StationSearchError: LocalizedError {
    case notFound

    var errorDescription: String? { "没有找到这个车站的位置，可以直接填写车站名称。" }
}
