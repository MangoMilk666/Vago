import SwiftUI

/// 指定行程的只读旅行地图；历史浏览与当前定位采集分开，避免误向历史行程写入足迹数据。
struct TripMapDetailView: View {
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var sync: CloudSyncStore
    @EnvironmentObject private var tripContext: TripContextStore
    @StateObject private var footprintRepository = FootprintRepository()
    let trip: Trip
    @State private var isLoading = false
    @State private var errorMessage = ""
    // 仅控制自动 GPS 圆点图层；轨迹折线与手动打卡标记始终保留。
    @State private var areFootprintSamplesVisible = false

    // 底部日期控件的高度，地图取景时避开。
    private static let coveredInsets = UIEdgeInsets(top: 0, left: 0, bottom: 64, right: 0)

    private var transportLegs: [TransportLeg] { tripContext.transportLegs(tripUuid: trip.uuid) }

    var body: some View {
        ZStack(alignment: .top) {
            TravelMapCanvas(
                content: footprintRepository.content,
                currentLocation: nil,
                locateRequestID: 0,
                areFootprintSamplesVisible: areFootprintSamplesVisible,
                coveredInsets: Self.coveredInsets,
                // 历史浏览页不承担打卡编辑职责，点击标记不会打开会改变事实的编辑流程。
                onSelectCheckin: { _ in }
            )
            .ignoresSafeArea(edges: .bottom)

            // 如果本机已有足迹，直接显示地图，不等待网络。
            if footprintRepository.days.isEmpty {
                if isLoading || footprintRepository.content == nil && footprintRepository.errorMessage == nil {
                    ProgressView("正在读取旅行地图")
                        .padding()
                        .background(.ultraThinMaterial, in: Capsule())
                } else if footprintRepository.errorMessage == nil {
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
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                // 没有任何足迹时已有整页提示，这里只显示读取失败和某一天没有内容。
                if !footprintRepository.days.isEmpty || footprintRepository.errorMessage != nil {
                    FootprintDayStatus(repository: footprintRepository)
                }
                if !footprintRepository.days.isEmpty {
                    FootprintDateBar(
                        repository: footprintRepository,
                        showsToday: footprintRepository.days.contains(footprintRepository.today)
                    )
                }
            }
            .padding(.bottom, 12)
        }
        .navigationTitle("旅行地图")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                FootprintLayerMenu(
                    areFootprintSamplesVisible: areFootprintSamplesVisible,
                    isShowingAll: footprintRepository.selection == .all,
                    onToggleFootprintSamples: { areFootprintSamplesVisible.toggle() }
                )
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("刷新旅行地图")
            }
        }
        .task(id: trip.uuid) { await load() }
        .onChange(of: transportLegs) { _, _ in showLocalFootprints() }
        .onAppear { footprintRepository.setVisible(true) }
        .onDisappear { footprintRepository.setVisible(false) }
    }

    private func showLocalFootprints() {
        guard let userUuid = session.profile?.uuid else { return }
        footprintRepository.show(userUuid: userUuid, tripUuid: trip.uuid, legs: transportLegs)
    }

    /// 先显示本机足迹，再从服务端补充本机没有的部分，例如换手机之前上传过的足迹。
    private func load() async {
        guard session.profile != nil else { return }
        showLocalFootprints()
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
