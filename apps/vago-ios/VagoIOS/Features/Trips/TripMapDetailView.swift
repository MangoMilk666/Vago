import SwiftUI

/// 指定行程的只读旅行地图；历史浏览与当前定位采集分开，避免误向历史行程写入足迹数据。
struct TripMapDetailView: View {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var sync: CloudSyncStore
    @EnvironmentObject private var tripContext: TripContextStore
    @ObservedObject private var footprintStore = LocalFootprintStore.shared
    @StateObject private var footprintRepository = FootprintRepository()
    let trip: Trip
    @State private var isLoading = false
    @State private var errorMessage = ""
    // 仅控制自动 GPS 圆点图层；轨迹折线与手动打卡标记始终保留。
    @State private var areFootprintSamplesVisible = false

    private var transportLegs: [TransportLeg] { tripContext.transportLegs(tripUuid: trip.uuid) }

    var body: some View {
        ZStack(alignment: .top) {
            TravelMapCanvas(
                locations: footprintRepository.displayPoints,
                transportLegs: transportLegs,
                currentLocation: nil,
                locateRequestID: 0,
                areFootprintSamplesVisible: areFootprintSamplesVisible,
                // 历史浏览页不承担打卡编辑职责，点击标记不会打开会改变事实的编辑流程。
                onSelectCheckin: { _ in }
            )
            .ignoresSafeArea(edges: .bottom)

            // 如果本机已有足迹，直接显示地图，不等待网络。
            if footprintRepository.displayPoints.isEmpty, transportLegs.isEmpty {
                if isLoading {
                    ProgressView("正在读取旅行地图")
                        .padding()
                        .background(.ultraThinMaterial, in: Capsule())
                } else {
                    ContentUnavailableView("暂无足迹数据", systemImage: "map", description: Text("这份行程在本机还没有轨迹或打卡。"))
                        .padding()
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .padding()
                }
            }
            if !errorMessage.isEmpty {
                Text("正在显示本机足迹，云端足迹读取失败：\(errorMessage)")
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(12)
            }
        }
        .navigationTitle("旅行地图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                FootprintLayerMenu(
                    areFootprintSamplesVisible: areFootprintSamplesVisible,
                    onToggleFootprintSamples: { areFootprintSamplesVisible.toggle() }
                )
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("刷新旅行地图")
            }
        }
        .task(id: trip.uuid) { await load() }
        .onChange(of: footprintStore.revision) { _, _ in footprintRepository.reload() }
    }

    /// 先显示本机足迹，再从服务端补充本机没有的部分，例如换手机之前上传过的足迹。
    private func load() async {
        guard let userUuid = session.profile?.uuid else { return }
        footprintRepository.show(userUuid: userUuid, tripUuid: trip.uuid)
        isLoading = true
        errorMessage = ""
        defer { isLoading = false }
        do {
            try await sync.downloadFootprints(tripUuid: trip.uuid)
        } catch {
            // 如果用户已离开页面，不显示取消造成的错误。
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}
