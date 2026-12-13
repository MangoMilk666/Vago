import CoreLocation
import SwiftUI

/// 旅行中记录页：以地图作为主画布，叠加定位控制与手动打卡入口。
struct TrackingView: View {
    // 地图只显示本机足迹；定位、保存和上传分别由对应的 Store 负责。
    @EnvironmentObject private var session: SessionStore
    // 行程上下文来自行程 Tab；足迹记录目标由用户单独选择，不由 Trip 状态推断。
    @EnvironmentObject private var tripContext: TripContextStore
    // 离开记录 Tab 不会停止记录。
    @EnvironmentObject private var tracking: LocationTrackingStore
    @EnvironmentObject private var sync: CloudSyncStore
    @ObservedObject private var footprintStore = LocalFootprintStore.shared
    @StateObject private var footprintRepository = FootprintRepository()
    @State private var isRefreshing = false
    @State private var isPreparingCheckin = false
    @State private var isTrackingSheetPresented = false
    @State private var isCheckinSheetPresented = false
    @State private var isTransportPresented = false
    // 被点击的手动打卡会驱动详情 sheet；自动 GPS 点没有详情编辑入口。
    @State private var selectedCheckin: FootprintDisplayPoint?
    @State private var checkinDetailError = ""
    @State private var message = ""
    @State private var checkinError = ""
    // 用户点“打卡”时冻结这一次的新位置，填写表单期间不会因共享位置过期而禁用提交。
    @State private var checkinLocation: CurrentLocationFix?
    @State private var isNearbyCheckinAlertPresented = false
    // 已经请求过当前位置的行程，和已经决定过地图初始位置的行程。
    @State private var requestedLocationTripUuid: String?
    @State private var locatedTripUuid: String?
    // 每次点击定位按钮递增，Canvas 据此恢复跟随模式；不是位置数据本身。
    @State private var locateRequestID = 0
    // 采样点过密时可仅查看平滑轨迹；该开关不影响打卡标记或服务端数据。
    @State private var areFootprintSamplesVisible = false
    // 保存提示的异步任务，以便连续打卡或离开页面时取消旧的三秒计时。
    @State private var messageDismissTask: Task<Void, Never>?
    @State private var isPageVisible = false
    // 定位和方向每秒都可能刷新界面，待上传数量只在足迹写入后查询一次。
    @State private var pendingUploadCount = 0
    @Environment(\.scenePhase) private var scenePhase

    // 顶部控件和底部日期控件的高度，地图取景时避开；右侧按钮不计入，当前位置保持在屏幕左右居中。
    private static let coveredInsets = UIEdgeInsets(top: 108, left: 0, bottom: 64, right: 0)

    private var recordingTransportLegs: [TransportLeg] {
        tripContext.recordingTrip.map { tripContext.transportLegs(tripUuid: $0.uuid) } ?? []
    }

    var body: some View {
        Group {
            if let trip = tripContext.recordingTrip {
                mapContent(for: trip)
            } else {
                ContentUnavailableView {
                    Label("尚未选择记录行程", systemImage: "location.slash")
                } description: {
                    Text("足迹必须归属于一份行程。请先创建行程，并在行程详情中设为足迹记录行程。")
                } actions: {
                    // 查看飞行记录不需要选择记录行程。
                    Button("交通路线", systemImage: "airplane") { isTransportPresented = true }
                }
            }
        }
        .fullScreenCover(isPresented: $isTransportPresented) { TransportHubView() }
        // 交通路线也有底部标签；外层标签栏被遮住后旁白仍会读到它，所以先隐藏。
        .toolbar(isTransportPresented ? .hidden : .visible, for: .tabBar)
        // 让 Tab 内的每一种状态都按屏幕可用空间布局，而不是跟随内容高度收缩。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: tripContext.recordingTrip?.uuid) { showRecordingTrip() }
        .onChange(of: recordingTransportLegs) { _, _ in showRecordingTrip() }
        .onChange(of: footprintRepository.content?.selection) { _, _ in locateWhenShowingToday() }
        .onChange(of: footprintStore.revision) { _, _ in updatePendingUploadCount() }
        .onChange(of: sync.isFootprintUploadEnabled) { _, _ in updatePendingUploadCount() }
        .onChange(of: scenePhase) { _, _ in updateVisibility() }
        .onAppear {
            isPageVisible = true
            updateVisibility()
        }
        .onDisappear {
            isPageVisible = false
            updateVisibility()
            messageDismissTask?.cancel()
        }
        .sheet(isPresented: $isCheckinSheetPresented) {
            CheckinSheet(
                errorMessage: $checkinError,
                isNearbyCheckinAlertPresented: $isNearbyCheckinAlertPresented
            ) { locationName, note in
                guard let trip = tripContext.recordingTrip, let checkinLocation else { return }
                createCheckin(for: trip, location: checkinLocation, locationName: locationName, note: note)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func mapContent(for trip: Trip) -> some View {
        // 返回 some View 是不透明返回类型：调用者不需知道复杂的 ZStack 具体组合类型。
        ZStack {
            // 地图延伸至屏幕边缘并位于 TabBar 下方，保持 Apple Maps 式的连续地图画布。
            TravelMapCanvas(
                content: footprintRepository.content,
                currentLocation: tracking.currentLocation,
                locateRequestID: locateRequestID,
                areFootprintSamplesVisible: areFootprintSamplesVisible,
                coveredInsets: Self.coveredInsets,
                onSelectCheckin: { checkin in
                    checkinDetailError = ""
                    selectedCheckin = checkin
                }
            )
                .ignoresSafeArea()

            TravelMapControls(
                trip: trip,
                footprintRepository: footprintRepository,
                recordingMode: tracking.recordingMode,
                isTracking: tracking.isTracking,
                isRefreshing: isRefreshing,
                isPreparingCheckin: isPreparingCheckin,
                message: message,
                storageDescription: storageDescription,
                syncError: sync.syncError,
                locationError: tracking.locationError ?? footprintStore.persistenceError,
                connectionStatus: sync.connectionStatus,
                onShowTrackingControls: { isTrackingSheetPresented = true },
                onStopRecording: {
                    tracking.stopTracking()
                    showTransientMessage("手动记录已停止")
                },
                onRefresh: { Task { await refreshMap() } },
                areFootprintSamplesVisible: areFootprintSamplesVisible,
                onToggleFootprintSamples: { areFootprintSamplesVisible.toggle() },
                onLocate: {
                    locateRequestID += 1
                    tracking.requestCurrentLocation()
                },
                onCheckIn: {
                    Task { await prepareCheckin() }
                },
                onShowTransport: { isTransportPresented = true }
            )
        }
        // Map 画布可延伸到 TabBar 下方，但浮层保持在系统计算的安全区内。
        .safeAreaPadding(.horizontal)
        .safeAreaPadding(.vertical, 12)
        .sheet(isPresented: $isTrackingSheetPresented) {
            TrackingControlSheet(
                trip: trip,
                tracking: tracking,
                storageDescription: storageDescription
            )
            .presentationDetents([.height(360), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $selectedCheckin) { checkin in
            CheckinDetailSheet(
                checkin: checkin,
                errorMessage: checkinDetailError,
                save: { locationName, note in
                    updateCheckin(checkin, locationName: locationName, note: note)
                },
                delete: { deleteCheckin(checkin) }
            )
            .presentationDetents([.height(470), .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func showRecordingTrip() {
        guard let trip = tripContext.recordingTrip, let userUuid = session.profile?.uuid else { return }
        footprintRepository.show(userUuid: userUuid, tripUuid: trip.uuid, legs: recordingTransportLegs)
        updatePendingUploadCount()
        // 切换到新的记录行程时请求一次当前位置，定位本身不会保存足迹。
        if requestedLocationTripUuid != trip.uuid {
            requestedLocationTripUuid = trip.uuid
            tracking.requestCurrentLocation()
        }
    }

    /// 切换到新的记录行程后，如果显示的是今天，让地图跟随当前位置；如果是以前的日期，保留当天范围。
    private func locateWhenShowingToday() {
        guard let trip = tripContext.recordingTrip, let selection = footprintRepository.content?.selection,
              locatedTripUuid != trip.uuid else { return }
        locatedTripUuid = trip.uuid
        if selection == .day(footprintRepository.today) {
            locateRequestID += 1
        }
    }

    /// 页面被其他标签遮住或 App 在后台时不更新地图，重新显示后再一次读取。
    private func updateVisibility() {
        footprintRepository.setVisible(isPageVisible && scenePhase != .background)
    }

    private func updatePendingUploadCount() {
        // 如果没有打开上传，界面不显示这个数量，不必查询。
        guard sync.isFootprintUploadEnabled, let userUuid = session.profile?.uuid else { return }
        pendingUploadCount = footprintStore.pendingCount(userUuid: userUuid)
    }

    private func refreshMap() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await sync.sync()
    }

    private var storageDescription: String {
        guard sync.isFootprintUploadEnabled else {
            return "足迹只保存在本机，可在“我的”中打开云端上传"
        }
        // 如果行程已在网页端删除，足迹不能再上传。
        if let trip = tripContext.recordingTrip, tripContext.removedOnServerUuids.contains(trip.uuid) {
            return "行程已在网页端删除，足迹只保存在本机"
        }
        return pendingUploadCount == 0 ? "本机足迹已全部上传" : "\(pendingUploadCount) 条足迹等待上传"
    }

    private func prepareCheckin() async {
        guard !isPreparingCheckin else { return }
        isPreparingCheckin = true
        defer { isPreparingCheckin = false }
        do {
            // 打卡前主动获取并冻结新坐标，静止超过 30 秒也不会让入口悄悄失效。
            checkinLocation = try await tracking.requestFreshLocation()
            checkinError = ""
            isNearbyCheckinAlertPresented = false
            isCheckinSheetPresented = true
        } catch {
            showTransientMessage(error.localizedDescription)
        }
    }

    private func createCheckin(for trip: Trip, location: CurrentLocationFix, locationName: String, note: String) {
        guard let userUuid = session.profile?.uuid else {
            checkinError = "登录资料暂不可用，请稍后重试。"
            return
        }
        // 分支条件：30 米内已有打卡时不禁用表单按钮，而是保留用户输入并弹出明确的换位置提示。
        // 地图可能只显示某一天，所以要检查这份行程的全部打卡。
        if footprintStore.manualCheckins(userUuid: userUuid, tripUuid: trip.uuid).contains(where: { checkin in
            CLLocation(latitude: checkin.latitude, longitude: checkin.longitude)
                .distance(from: CLLocation(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude))
                < 30
        }) {
            isNearbyCheckinAlertPresented = true
            return
        }
        if let error = textLimitError(locationName: locationName, note: note) {
            checkinError = error
            return
        }
        footprintStore.saveLocal([.local(
            tripUuid: trip.uuid,
            kind: .manualCheckin,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            trackingSegmentUuid: tracking.activeTrackingSegmentUuid,
            locationName: locationName,
            note: note.isEmpty ? nil : note,
            occurredAt: Date()
        )], userUuid: userUuid)
        if let error = footprintStore.persistenceError {
            checkinError = error
            return
        }
        isCheckinSheetPresented = false
        showTransientMessage(sync.isFootprintUploadEnabled ? "打卡已保存，稍后自动上传" : "打卡已保存在本机")
    }

    /// 名称和备注先保存在本机；如果打开了上传，再由同步服务更新服务端副本。
    private func updateCheckin(_ checkin: FootprintDisplayPoint, locationName: String, note: String) {
        guard let userUuid = session.profile?.uuid else { return }
        if let error = textLimitError(locationName: locationName, note: note) {
            checkinDetailError = error
            return
        }
        footprintStore.updateCheckin(
            key: checkin.stableKey, userUuid: userUuid, locationName: locationName, note: note.isEmpty ? nil : note
        )
        if let error = footprintStore.persistenceError {
            checkinDetailError = error
            return
        }
        selectedCheckin = nil
        showTransientMessage("打卡已更新")
    }

    /// 立即删除本机的打卡，不等待网络；云端副本由同步服务删除。
    private func deleteCheckin(_ checkin: FootprintDisplayPoint) {
        guard let userUuid = session.profile?.uuid else {
            checkinDetailError = "登录资料暂不可用，请稍后重试。"
            return
        }
        do {
            try footprintStore.deleteCheckin(key: checkin.stableKey, userUuid: userUuid)
        } catch {
            checkinDetailError = "打卡没有删除：\(error.localizedDescription)"
            return
        }
        selectedCheckin = nil
        showTransientMessage("打卡已删除")
    }

    /// 与服务端的长度限制一致，避免保存到本机后无法上传。
    private func textLimitError(locationName: String, note: String) -> String? {
        if locationName.unicodeScalars.count > 256 { return "地点名称不能超过 256 个字。" }
        if note.unicodeScalars.count > 2000 { return "备注不能超过 2000 个字。" }
        return nil
    }

    private func showTransientMessage(_ text: String) {
        messageDismissTask?.cancel()
        message = text
        // 新提示会取消旧任务，且仅在文本未被后续状态替换时才自动收起。
        messageDismissTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, message == text else { return }
            message = ""
        }
    }
}

/// 手动打卡详情：用户可补充文本或删除整条打卡，但不会修改已经发生的坐标、时间与路线事实。
private struct CheckinDetailSheet: View {
    private enum InputField {
        case locationName
        case note
    }

    let checkin: FootprintDisplayPoint
    let errorMessage: String
    let save: (String, String) -> Void
    let delete: () -> Void

    @State private var isEditing = false
    @State private var locationName = ""
    @State private var note = ""
    @State private var isPhotoPreviewPresented = false
    @State private var isDeleteAlertPresented = false
    @FocusState private var focusedField: InputField?

    private var trimmedLocationName: String {
        locationName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    if isEditing {
                        Text("编辑打卡")
                            .font(.title3.bold())
                    } else {
                        Text(checkin.locationName ?? "未命名地点")
                            .font(.title3.bold())
                            .lineLimit(2)
                    }
                    Spacer()
                    Button {
                        if isEditing {
                            resetEditableText()
                            focusedField = nil
                        }
                        isEditing.toggle()
                    } label: {
                        Image(systemName: isEditing ? "xmark" : "pencil")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(isEditing ? "取消编辑打卡" : "编辑打卡")
                }

                if isEditing {
                    TextField("地点名称", text: $locationName)
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .locationName)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .note }
                    TextField("记录备注（可选）", text: $note, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                        .lineLimit(3...6)
                        .focused($focusedField, equals: .note)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                } else {
                    Text(checkin.note?.isEmpty == false ? checkin.note! : "暂未添加备注")
                        .font(.body)
                        .foregroundStyle(checkin.note?.isEmpty == false ? .primary : .secondary)
                }

                Button {
                    isPhotoPreviewPresented = true
                } label: {
                    VStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 34, weight: .medium))
                        Text("照片功能准备中")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 154)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全屏查看打卡照片占位图")

                HStack(spacing: 8) {
                    Image(systemName: "clock")
                    Text(checkin.recordedAt, format: .dateTime.year().month().day().hour().minute())
                }
                .font(.footnote)
                .foregroundStyle(.secondary)

                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if isEditing {
                    Button("保存修改") {
                        focusedField = nil
                        save(trimmedLocationName, note.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .disabled(trimmedLocationName.isEmpty)
                } else {
                    // 编辑时不显示删除按钮，避免误触。
                    Button(role: .destructive) {
                        isDeleteAlertPresented = true
                    } label: {
                        Label("删除打卡", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(.red)
                }
            }
            .padding(24)
        }
        .contentShape(Rectangle())
        .onTapGesture { focusedField = nil }
        .onAppear(perform: resetEditableText)
        .alert("删除这次打卡？", isPresented: $isDeleteAlertPresented) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive, action: delete)
        } message: {
            Text("这次打卡的名称、备注和位置将被删除，不能恢复。如果云端有副本，联网后也会删除。")
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") { focusedField = nil }
            }
        }
        .fullScreenCover(isPresented: $isPhotoPreviewPresented) {
            CheckinPhotoPlaceholderPreview(locationName: checkin.locationName)
        }
    }

    private func resetEditableText() {
        locationName = checkin.locationName ?? ""
        note = checkin.note ?? ""
    }
}

/// 真实照片上传尚未实施时，保留完整的全屏查看交互，不把占位卡伪装为用户照片。
private struct CheckinPhotoPlaceholderPreview: View {
    let locationName: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 76, weight: .light))
                Text(locationName ?? "打卡照片")
                    .font(.title3.weight(.semibold))
                Text("照片上传功能准备中")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(.white)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
            }
            .padding()
            .accessibilityLabel("关闭全屏照片预览")
        }
    }
}

private struct CheckinSheet: View {
    // Sheet 将输入流程与地图主画布隔离，避免键盘或表单永久遮挡地图。
    private enum InputField {
        case locationName
        case note
    }

    // Binding 指向父视图状态，子 Sheet 可以读取更新后的错误而不复制一份数据。
    @Binding var errorMessage: String
    // 接收父视图的附近打卡提示状态，Alert 显示时不会关闭用户正在填写的表单。
    @Binding var isNearbyCheckinAlertPresented: Bool
    let submit: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var locationName = ""
    @State private var note = ""
    // 弹层单独维护焦点，使用户可通过键盘完成键或点击输入区外主动收起键盘。
    @FocusState private var focusedField: InputField?

    var body: some View {
        // ScrollView 使较小屏幕、横屏或键盘弹出时仍能滚动到确认按钮。
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("在当前位置打卡")
                        .font(.title3.bold())
                    Spacer()
                    Button("取消") { dismiss() }
                }
                Text("保存这一刻的地点和感受，它会显示在本次旅行地图中。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("地点名称", text: $locationName)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .locationName)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .note }
                TextField("记录一点感受（可选）", text: $note, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...4)
                    .focused($focusedField, equals: .note)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }
                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Button("确认打卡") {
                    focusedField = nil
                    submit(
                        locationName.trimmingCharacters(in: .whitespacesAndNewlines),
                        note.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .disabled(locationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .contentShape(Rectangle())
        .onTapGesture { focusedField = nil }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    // 无论使用哪种系统键盘，都提供一致、明确的键盘收起操作。
                    focusedField = nil
                }
            }
        }
        .alert("暂时无法打卡", isPresented: $isNearbyCheckinAlertPresented) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("和其他打卡点太近啦，请换个位置重试")
        }
    }
}
