import SwiftUI
import UniformTypeIdentifiers

/// 选择文件、预览并导入。
struct ImportView: View {
    let userUuid: String
    @EnvironmentObject private var sync: CloudSyncStore
    @EnvironmentObject private var tripContext: TripContextStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = ImportStore()
    @State private var isPickerPresented = false
    @State private var templates: [URL] = []

    var body: some View {
        Group {
            switch store.phase {
            case .choosing:
                introduction
            case let .working(message):
                ProgressView(message).frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(problems):
                problemList(problems)
            case let .preview(plan):
                ImportPreview(store: store, plan: plan) {
                    Task { await store.commit(sync: sync, tripContext: tripContext) }
                }
            case let .finished(counts):
                ContentUnavailableView {
                    Label("导入完成", systemImage: "checkmark.circle")
                } description: {
                    if store.options.mode == .replace {
                        Text("旧数据已删除，写入\(counts.text)。")
                    } else {
                        Text("新增\(counts.text)。可以在“导入记录”中撤销。")
                    }
                } actions: {
                    Button("完成") { dismiss() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .themedScrollBackground()
        .navigationTitle("导入数据")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $isPickerPresented, allowedContentTypes: [.json, .commaSeparatedText],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                guard !urls.isEmpty else { return }
                Task { await store.open(urls, userUuid: userUuid, sync: sync) }
            case let .failure(error):
                store.errorMessage = error.localizedDescription
            }
        }
        .alert("导入未完成", isPresented: Binding(
            get: { !store.errorMessage.isEmpty }, set: { if !$0 { store.errorMessage = "" } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(store.errorMessage)
        }
    }

    private var introduction: some View {
        List {
            Section {
                Button("选择文件", systemImage: "doc.badge.plus") { isPickerPresented = true }
            } footer: {
                Text("可以一次选择多个 JSON 或 CSV 文件：Vago 导出的文件，Dots of Life 导出的轨迹、到访和航班文件，或填好的航班、火车表格。确认预览之前不会写入任何内容。")
            }
            Section {
                if templates.isEmpty {
                    Button("生成航班和火车表格模板", systemImage: "tablecells") {
                        do {
                            templates = try ExportBuilder.writeTemplates()
                        } catch {
                            store.errorMessage = error.localizedDescription
                        }
                    }
                } else {
                    ShareLink(items: templates) { Label("分享表格模板", systemImage: "square.and.arrow.up") }
                }
            } footer: {
                Text("模板只有表头。机场填写三字码，例如 PVG；时间写成 2026-10-23T08:30:00+08:00，加号后面是当地时差。")
            }
        }
    }

    private func problemList(_ problems: [ImportProblem]) -> some View {
        List {
            Section {
                ForEach(problems.prefix(20)) { problem in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(problem.message)
                        Text(problem.row.map { "\(problem.fileName) · 第 \($0) 条记录" } ?? problem.fileName)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(problems.count > 20 ? "共 \(problems.count) 处错误，以下是前 20 处" : "共 \(problems.count) 处错误")
            } footer: {
                Text("没有写入任何内容。记录从 1 开始计数，不含表头。")
            }
            Button("重新选择文件") { isPickerPresented = true }
        }
    }
}

extension ImportCounts {
    /// 例如“ 112 个轨迹点、12 次到访”。
    var text: String {
        let parts = [
            (points, "个轨迹点"), (checkins, "次打卡"), (visits, "次到访"), (legs, "段交通行程"),
        ].filter { $0.0 > 0 }.map { " \($0.0) \($0.1)" }
        return parts.isEmpty ? " 0 条记录" : parts.joined(separator: "、")
    }
}

private extension ImportReplacement {
    /// 例如“ 3 份行程、112 个轨迹点”。
    var text: String {
        guard kinds.contains(.trips) else { return counts.text }
        return " \(tripCount) 份行程及日程" + (counts.total > 0 ? "、\(counts.text)" : "")
    }

    /// 说明替换范围。
    var scopeText: String {
        if kinds.contains(.trips) { return "文件包含行程，账号中的全部行程、日程、足迹和交通行程都会换成文件内容。" }
        let names: [(ImportKind, String)] = [
            (.points, "轨迹"), (.checkins, "打卡"), (.visits, "到访"), (.flights, "飞行"), (.trains, "火车"),
        ]
        let replaced = names.filter { kinds.contains($0.0) }.map(\.1).joined(separator: "、")
        return "只替换文件中有的类别：\(replaced)。行程和其他记录不变。"
    }
}

/// 写入前的预览，用户在这里决定没有行程的记录放到哪里。
private struct ImportPreview: View {
    @ObservedObject var store: ImportStore
    let plan: ImportPlan
    let commit: () -> Void
    @EnvironmentObject private var sync: CloudSyncStore
    @State private var isConfirmingReplacement = false

    var body: some View {
        List {
            modeSection
            Section("文件") {
                ForEach(store.bundle.fileNames, id: \.self) { Text($0) }
                ForEach(plan.notices, id: \.self) { notice in
                    Label(notice, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                NavigationLink {
                    TimeZoneList(selection: $store.options.timeZone)
                } label: {
                    LabeledContent("时区", value: store.options.timeZone.displayName)
                }
                if plan.needsCurrency {
                    CurrencyPicker(title: "票价币种", selection: $store.options.currency)
                }
            } footer: {
                Text("没有写明行程的记录按这个时区换算日期，再放入当天的行程。文件没有写明当地时差的火车和未知机场也使用这个时区。")
            }
            ForEach(plan.groups) { group in
                ImportGroupSection(group: group, trips: plan.trips, choice: $store.options.choices[group.id])
            }
            Section("导入后") {
                if plan.summaries.isEmpty {
                    Text("没有新增内容").foregroundStyle(.secondary)
                }
                ForEach(plan.summaries) { summary in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(summary.trip.title)
                            if summary.isNew { Text("新建").font(.caption).foregroundStyle(.secondary) }
                            if summary.isRestored { Text("恢复").font(.caption).foregroundStyle(.secondary) }
                        }
                        Text(summaryText(summary)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if plan.summaries.contains(where: \.isRestored) {
                    Text("已在网页端删除的行程会恢复。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            skippedSection
            if plan.replacement == nil, plan.differingCount > 0 {
                Section {
                    Toggle("用文件内容覆盖", isOn: $store.options.overwritesExisting)
                } footer: {
                    Text("有 \(plan.differingCount) 条行程、日程、打卡文字或交通行程与本机不同。关闭时保留本机内容；打开后会替换，撤销导入不能恢复被替换的内容。")
                }
            }
            Section {
                if plan.replacement == nil {
                    Button("导入", action: commit)
                        .disabled(!plan.hasAllChoices(store.options) || !plan.hasChanges)
                } else {
                    Button("删除旧数据并导入", role: .destructive) { isConfirmingReplacement = true }
                        .disabled(
                            !plan.hasAllChoices(store.options) || !plan.hasChanges
                                || store.bundle.isIncomplete || !sync.isNetworkAvailable
                        )
                }
            } footer: {
                if plan.replacement != nil, store.bundle.isIncomplete {
                    Text("文件不完整，不能全量替换。请选齐同一次导出的全部文件。")
                } else if plan.replacement != nil, !sync.isNetworkAvailable {
                    Text("全量替换需要联网，以便同时删除云端的旧数据。")
                } else if !plan.hasAllChoices(store.options) {
                    Text("请先为每组日期选择去向。")
                } else if sync.isFootprintUploadEnabled {
                    Text("“上传足迹到云端”已打开，导入的轨迹、打卡和到访也会上传。")
                } else {
                    Text("轨迹、打卡和到访只保存在本机；行程、日程和交通行程会自动同步到网页端。")
                }
            }
        }
    }

    private var modeSection: some View {
        Section {
            Picker("导入方式", selection: $store.options.mode) {
                Text("追加").tag(ImportMode.append)
                Text("全量替换").tag(ImportMode.replace)
            }
            .pickerStyle(.segmented)
            if let replacement = plan.replacement {
                LabeledContent("将删除", value: replacement.text)
            }
        } header: {
            Text("导入方式")
        } footer: {
            if let replacement = plan.replacement {
                Text("\(replacement.scopeText)本机和云端的旧数据都会删除，包括云端还没有下载到本机的内容，不能恢复。建议先用“导出数据”保存一份。")
            } else {
                Text("保留已有数据，只增加文件中的新记录。")
            }
        }
        .alert("删除旧数据并导入？", isPresented: $isConfirmingReplacement, presenting: plan.replacement) { _ in
            Button("取消", role: .cancel) {}
            Button("删除并导入", role: .destructive, action: commit)
        } message: { replacement in
            Text("将删除\(replacement.text)，然后写入文件内容。本机和云端的旧数据都不能恢复。")
        }
    }

    @ViewBuilder
    private var skippedSection: some View {
        let reasons = [
            (plan.duplicateCount, "本机已有相同记录"),
            (plan.overlappingPointCount, "另一个 App 在同一时间已记录轨迹"),
            (plan.tooCloseCheckinCount, "与已有打卡相距不足 30 米"),
            (plan.skippedByChoiceCount, "没有选择行程或选择不导入"),
        ].filter { $0.0 > 0 }
        if !reasons.isEmpty {
            Section("跳过的记录") {
                ForEach(reasons, id: \.1) { count, reason in LabeledContent(reason, value: "\(count)") }
            }
        }
    }

    private func summaryText(_ summary: ImportTripSummary) -> String {
        let dates = "\(CalendarDay.displayText(summary.trip.startDate)) - \(CalendarDay.displayText(summary.trip.endDate))"
        let days = summary.dayCount > 0 ? "，\(summary.dayCount) 天日程" : ""
        let records = summary.counts.total > 0 ? "，新增\(summary.counts.text)" : ""
        return dates + days + records
    }
}

/// 一组日期的去向选择。
private struct ImportGroupSection: View {
    private enum Option: Hashable {
        case undecided, skip, new
        case existing(String)
    }

    let group: ImportDateGroup
    let trips: [Trip]
    @Binding var choice: ImportTripChoice?

    private var availableTrips: [Trip] {
        group.candidates.isEmpty ? trips : trips.filter { group.candidates.contains($0.uuid) }
    }

    var body: some View {
        Section {
            Picker("放入", selection: option) {
                Text("请选择").tag(Option.undecided)
                if group.candidates.isEmpty { Text("新建行程").tag(Option.new) }
                ForEach(availableTrips) { Text($0.title).tag(Option.existing($0.uuid)) }
                Text("不导入").tag(Option.skip)
            }
            if case let .new(uuid, title) = choice {
                TextField("行程名称", text: Binding(
                    get: { title }, set: { choice = .new(uuid: uuid, title: $0) }
                ))
                if title.unicodeScalars.count > 100 {
                    Text("行程名称不能超过 100 个字").font(.footnote).foregroundStyle(.red)
                }
            }
        } header: {
            Text(dates)
        } footer: {
            Text("\(group.candidates.isEmpty ? "这些日期没有对应的行程" : "这些日期同时属于多份行程")，共有\(group.counts.text)。")
        }
    }

    private var dates: String {
        let start = CalendarDay.displayText(group.start)
        return group.start == group.end ? start : "\(start) - \(CalendarDay.displayText(group.end))"
    }

    private var option: Binding<Option> {
        Binding(
            get: {
                switch choice {
                case nil: .undecided
                case .skip: .skip
                case .new: .new
                case let .existing(uuid): .existing(uuid)
                }
            },
            set: {
                switch $0 {
                case .undecided: choice = nil
                case .skip: choice = .skip
                case .new: choice = .new(uuid: StableIdentifier.hex(UUID()), title: "")
                case let .existing(uuid): choice = .existing(uuid)
                }
            }
        )
    }
}
