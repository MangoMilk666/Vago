import SwiftUI

/// 选择行程并生成导出文件。
struct ExportView: View {
    private enum Phase {
        case choosing
        case working(String)
        // 部分行程的云端足迹没有读取成功，由用户决定重试还是继续。
        case incomplete([Trip])
        case ready([URL])
    }

    let userUuid: String
    @EnvironmentObject private var sync: CloudSyncStore
    @EnvironmentObject private var tripContext: TripContextStore
    @State private var phase = Phase.choosing
    @State private var excludedTripUuids: Set<String> = []
    @State private var includesPoints = true
    @State private var errorMessage = ""

    private var selectedTrips: [Trip] { tripContext.trips.filter { !excludedTripUuids.contains($0.uuid) } }

    var body: some View {
        Group {
            if case let .working(message) = phase {
                ProgressView(message).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    switch phase {
                    case .choosing, .working: choices
                    case let .incomplete(trips): incompleteSection(trips)
                    case let .ready(urls): readySection(urls)
                    }
                    Section {
                        Label("文件没有加密，包含你去过的地点和时间，可能暴露住址和工作地点。", systemImage: "lock.open")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .themedScrollBackground()
        .navigationTitle("导出数据")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear(perform: removeFiles)
        .alert("导出未完成", isPresented: Binding(get: { !errorMessage.isEmpty }, set: { if !$0 { errorMessage = "" } })) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    @ViewBuilder
    private var choices: some View {
        Section("行程") {
            if tripContext.trips.isEmpty { Text("还没有行程").foregroundStyle(.secondary) }
            ForEach(tripContext.trips) { trip in
                Toggle(isOn: Binding(
                    get: { !excludedTripUuids.contains(trip.uuid) },
                    set: { isOn in
                        if isOn { excludedTripUuids.remove(trip.uuid) } else { excludedTripUuids.insert(trip.uuid) }
                    }
                )) {
                    VStack(alignment: .leading) {
                        Text(trip.title)
                        Text("\(CalendarDay.displayText(trip.startDate)) - \(CalendarDay.displayText(trip.endDate))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        Section {
            Toggle("包含 GPS 轨迹", isOn: $includesPoints)
        } footer: {
            Text("行程、日程、打卡、到访和交通行程始终包含。")
        }
        Section {
            Button("生成文件") { Task { await prepare() } }.disabled(selectedTrips.isEmpty)
        }
    }

    @ViewBuilder
    private func incompleteSection(_ trips: [Trip]) -> some View {
        Section {
            ForEach(trips) { Text($0.title) }
        } header: {
            Text("云端足迹没有读取成功")
        } footer: {
            Text("如果换过手机，这些行程在本机的足迹可能不完整。")
        }
        Section {
            Button("重试") { Task { await prepare() } }
            Button("只导出本机已有的内容") { Task { await generate() } }
        }
    }

    @ViewBuilder
    private func readySection(_ urls: [URL]) -> some View {
        Section("文件") {
            ForEach(urls, id: \.self) { Text($0.lastPathComponent) }
        }
        Section {
            ShareLink(items: urls) { Label("保存或分享", systemImage: "square.and.arrow.up") }
            Button("重新选择") {
                removeFiles()
                phase = .choosing
            }
        } footer: {
            Text("离开本页后会删除 App 内的临时文件。")
        }
    }

    /// 先从云端补齐选中行程缺少的内容，再生成文件。
    private func prepare() async {
        phase = .working("正在同步行程")
        let selected = selectedTrips
        let uploaded = selected.filter { !tripContext.removedOnServerUuids.contains($0.uuid) }
        guard sync.isNetworkAvailable else {
            phase = .incomplete(uploaded)
            return
        }
        await sync.syncTrips()
        phase = .working("正在读取云端足迹")
        let failed = Set(await sync.downloadFootprints(tripUuids: uploaded.map(\.uuid)))
        if failed.isEmpty {
            await generate()
        } else {
            phase = .incomplete(selected.filter { failed.contains($0.uuid) })
        }
    }

    private func generate() async {
        phase = .working("正在生成文件")
        do {
            let trips = selectedTrips
            let uuids = Set(trips.map(\.uuid))
            let content = ExportContent(
                userUuid: userUuid,
                trips: try trips.map { ($0, try tripContext.days(for: $0)) },
                legs: tripContext.transportLegs.filter { uuids.contains($0.tripUuid) },
                footprints: try await LocalFootprintStore.shared.exportFootprints(userUuid: userUuid, tripUuids: uuids),
                includesPoints: includesPoints
            )
            let urls = try await Task.detached { try ExportBuilder.write(ExportBuilder.files(for: content)) }.value
            phase = .ready(urls)
        } catch {
            errorMessage = error.localizedDescription
            phase = .choosing
        }
    }

    private func removeFiles() {
        do {
            try ExportBuilder.removeFiles()
        } catch {
            errorMessage = "临时文件没有删除：\(error.localizedDescription)"
        }
    }
}
