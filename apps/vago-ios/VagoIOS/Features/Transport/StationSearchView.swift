import MapKit
import SwiftUI

/// 用 Apple 地图查找车站，选择后返回名称、坐标和时区。需要联网；只发送输入的文字，不附带用户位置。
/// 不核对车站是否真实存在，也不是必填项。
struct StationSearchView: View {
    struct Station {
        let name: String
        let latitude: Double
        let longitude: Double
        // 地点没有时区时为 nil，表单保持原来的时区。
        let timeZone: TimeZone?
    }

    let onSelect: (Station) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = StationSearchModel()
    @State private var query = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        List(model.results, id: \.self) { completion in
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
        .overlay {
            if let message = errorMessage ?? model.errorMessage {
                ContentUnavailableView("无法查找车站", systemImage: "wifi.exclamationmark", description: Text(message))
            } else if isLoading {
                ProgressView()
            } else if query.nonBlank == nil {
                ContentUnavailableView(
                    "查找车站", systemImage: "magnifyingglass",
                    description: Text("输入车站名称，例如上海虹桥站。选择后会填入名称、坐标和时区。")
                )
            } else if model.results.isEmpty, !model.isSearching {
                ContentUnavailableView.search(text: query)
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
                    longitude: coordinate.longitude, timeZone: item.timeZone
                ))
                dismiss()
            } catch {
                errorMessage = StationSearchModel.message(for: error)
            }
        }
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
