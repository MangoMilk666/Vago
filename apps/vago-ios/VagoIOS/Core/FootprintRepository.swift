import Foundation

/// 从本机足迹数据库读取一份行程的足迹，供地图显示。
@MainActor
final class FootprintRepository: ObservableObject {
    @Published private(set) var displayPoints: [FootprintDisplayPoint] = []

    private let store: LocalFootprintStore
    private var userUuid: String?
    private var tripUuid: String?

    init(store: LocalFootprintStore = .shared) {
        self.store = store
    }

    func show(userUuid: String, tripUuid: String) {
        self.userUuid = userUuid
        self.tripUuid = tripUuid
        reload()
    }

    func reload() {
        guard let userUuid, let tripUuid else {
            displayPoints = []
            return
        }
        displayPoints = store.footprints(userUuid: userUuid, tripUuid: tripUuid)
            .map(FootprintDisplayPoint.init(record:))
            .sorted {
                $0.recordedAt == $1.recordedAt ? $0.stableKey < $1.stableKey : $0.recordedAt < $1.recordedAt
            }
    }
}
