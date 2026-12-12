import SwiftUI

/// 每次导入的记录，可以撤销。
struct ImportHistoryView: View {
    let userUuid: String
    @EnvironmentObject private var sync: CloudSyncStore
    @EnvironmentObject private var tripContext: TripContextStore
    @State private var records: [LocalImportRecord] = []
    @State private var selected: LocalImportRecord?
    @State private var isUndoing = false
    @State private var errorMessage = ""

    var body: some View {
        List {
            Section {
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(record.importedAt.formatted(date: .abbreviated, time: .shortened))
                        Text(record.fileNames.joined(separator: "\n")).font(.footnote).foregroundStyle(.secondary)
                        Text("新增\(record.counts.text)").font(.footnote).foregroundStyle(.secondary)
                        Button("撤销这次导入", role: .destructive) { selected = record }
                            .font(.footnote)
                            .buttonStyle(.borderless)
                            .disabled(isUndoing)
                    }
                    .padding(.vertical, 4)
                }
            } footer: {
                if !records.isEmpty {
                    Text("撤销会删除这次新增的轨迹、打卡、到访和交通行程。新建或恢复的行程、被文件内容覆盖的文字不会还原，全量替换时删除的旧数据也不能恢复。")
                }
            }
        }
        .overlay {
            if records.isEmpty { ContentUnavailableView("还没有导入记录", systemImage: "tray") }
            if isUndoing { ProgressView("正在撤销") }
        }
        .themedScrollBackground()
        .navigationTitle("导入记录")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .alert("撤销这次导入？", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }), presenting: selected) { record in
            Button("取消", role: .cancel) {}
            Button("撤销", role: .destructive) { Task { await undo(record) } }
        } message: { record in
            Text("将删除\(record.counts.text)，已上传到云端的副本也会删除。此操作不能恢复，需要时可以重新导入原文件。")
        }
        .alert("操作未完成", isPresented: Binding(get: { !errorMessage.isEmpty }, set: { if !$0 { errorMessage = "" } })) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }

    private func load() {
        do {
            records = try LocalTripStore.shared.importRecords(userUuid: userUuid)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func undo(_ record: LocalImportRecord) async {
        isUndoing = true
        defer { isUndoing = false }
        // 撤销后列表不能再访问已删除的记录，先从界面移除；如果撤销失败，下面会重新读取。
        records.removeAll { $0.batchUuid == record.batchUuid }
        do {
            try await ImportStore().undo(record, userUuid: userUuid, sync: sync, tripContext: tripContext)
        } catch {
            errorMessage = "\(error.localizedDescription)\n如果有记录已上传到云端，撤销时需要联网。"
        }
        load()
    }
}

private extension LocalImportRecord {
    var counts: ImportCounts {
        ImportCounts(points: pointCount, checkins: checkinCount, visits: visitCount, legs: legCount)
    }
}
