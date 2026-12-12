import SwiftUI

/// 行程 Tab 展示用户自己的正式行程，并管理独立于状态的唯一前台足迹记录目标。
struct CurrentTripView: View {
    @EnvironmentObject private var tripContext: TripContextStore
    @EnvironmentObject private var sync: CloudSyncStore
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var createError = ""
    @State private var isCreatorPresented = false

    private var errorMessage: String? { tripContext.storageError ?? sync.tripError }

    private var inProgressTrips: [Trip] { tripContext.trips.filter { $0.status == TripStatus.inProgress.rawValue } }
    private var notStartedTrips: [Trip] { tripContext.trips.filter { $0.status == TripStatus.notStarted.rawValue } }
    private var endedTrips: [Trip] { tripContext.trips.filter { $0.status == TripStatus.ended.rawValue } }

    var body: some View {
        NavigationStack {
            Group {
                if tripContext.trips.isEmpty && sync.isSyncing {
                    ProgressView("正在读取行程")
                } else if tripContext.trips.isEmpty, let errorMessage {
                    ContentUnavailableView {
                        Label("暂时无法读取行程", systemImage: "wifi.slash")
                    } description: {
                        Text("\(errorMessage)\n没有网络时也可以点右上角加号创建行程，联网后自动上传。")
                    } actions: {
                        Button("重新读取") { Task { await sync.sync() } }
                            .buttonStyle(.borderedProminent)
                    }
                } else if tripContext.trips.isEmpty {
                    ContentUnavailableView("暂无正式行程", systemImage: "suitcase", description: Text("创建或转换一份计划后，行程会在这里出现。"))
                } else {
                    List {
                        if let errorMessage {
                            Text("同步未完成：\(errorMessage)")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        tripSection("进行中", trips: inProgressTrips)
                        tripSection("未开始", trips: notStartedTrips)
                        tripSection("已结束", trips: endedTrips)
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.background(for: colorScheme))
            .navigationTitle("行程")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { isCreatorPresented = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("新增行程")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await sync.sync() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(sync.isSyncing)
                        .accessibilityLabel("刷新行程列表")
                }
            }
            .sheet(isPresented: $isCreatorPresented) {
                TripFormSheet(trip: nil, errorMessage: $createError, save: createTrip)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
    }

    @ViewBuilder
    private func tripSection(_ title: String, trips: [Trip]) -> some View {
        // 分支条件：空状态分类不渲染空 Section，避免列表出现没有内容的分组标题。
        if !trips.isEmpty {
            Section(title) {
                ForEach(trips) { trip in
                    NavigationLink {
                        TripDetailView(trip: trip)
                    } label: {
                        TripRow(trip: trip)
                    }
                }
            }
        }
    }

    /// 新行程先保存在本机，没有网络也能创建；不会自动改变足迹记录行程。
    private func createTrip(_ form: TripForm) {
        do {
            try tripContext.createTrip(
                title: form.title, destination: form.destination, startDate: form.startDate, endDate: form.endDate
            )
            createError = ""
            isCreatorPresented = false
        } catch {
            // 创建失败时保留表单和输入内容，由 Sheet 在原位置展示具体错误。
            createError = error.localizedDescription
        }
    }
}

/// 单个行程在列表中的摘要，不把状态只交给颜色表达，方便无障碍与快速扫描。
private struct TripRow: View {
    let trip: Trip

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(trip.title).font(.headline)
                Spacer()
                Text(TripStatus(rawValue: trip.status)?.title ?? "未知")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(statusColor)
            }
            if let destination = trip.destination, !destination.isEmpty {
                Label(destination, systemImage: "mappin.and.ellipse")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text("\(CalendarDay.displayText(trip.startDate)) - \(CalendarDay.displayText(trip.endDate))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    private var statusColor: Color {
        switch TripStatus(rawValue: trip.status) {
        case .notStarted: return .orange
        case .inProgress: return .green
        case .ended: return .secondary
        case nil: return .red
        }
    }
}

/// 行程详情：内容读写都在本机，已结束的行程只能查看或改回未结束。
private struct TripDetailView: View {
    let initialTrip: Trip
    @EnvironmentObject private var tripContext: TripContextStore
    @State private var days: [ItineraryDay] = []
    @State private var dayError = ""
    @State private var actionError = ""
    @State private var editorError = ""
    @State private var isEditorPresented = false

    init(trip: Trip) {
        initialTrip = trip
    }

    // 始终显示最新内容，包括停留在本页期间从网页端拉取到的修改。
    private var trip: Trip { tripContext.trips.first { $0.uuid == initialTrip.uuid } ?? initialTrip }

    private var canEdit: Bool { trip.status != TripStatus.ended.rawValue }

    var body: some View {
        List {
            Section("行程信息") {
                LabeledContent("目的地", value: trip.destination?.isEmpty == false ? trip.destination! : "未设置")
                LabeledContent("日期") {
                    Text("\(CalendarDay.displayText(trip.startDate)) - \(CalendarDay.displayText(trip.endDate))")
                        .multilineTextAlignment(.trailing)
                }
                Picker("状态", selection: Binding(
                    get: { TripStatus(rawValue: trip.status) ?? .notStarted },
                    set: { updateStatus($0) }
                )) {
                    ForEach(TripStatus.allCases, id: \.rawValue) { status in
                        Text(status.title).tag(status)
                    }
                }
                if tripContext.removedOnServerUuids.contains(trip.uuid) {
                    Text("这份行程已在网页端删除。因为本机还有它的足迹，所以继续保留，之后的修改不会上传。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("旅行记录") {
                NavigationLink {
                    TripMapDetailView(trip: trip)
                } label: {
                    Label("查看点位与轨迹", systemImage: "map")
                }
                Text("地图仅用于浏览这份行程的足迹，不会改变当前正在记录的行程。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("足迹记录") {
                Button(tripContext.recordingTrip?.uuid == trip.uuid ? "当前足迹记录行程" : "设为足迹记录行程") {
                    tripContext.selectRecordingTrip(trip)
                }
                .disabled(tripContext.recordingTrip?.uuid == trip.uuid)
                Text("GPS 足迹和手动打卡只会写入当前选定的这一份行程，与行程状态无关。定位权限为“始终”时，选定后会自动持续记录。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            TransportSection(tripUuid: trip.uuid)

            Section("每日安排") {
                if !dayError.isEmpty {
                    ContentUnavailableView("暂时无法读取日程", systemImage: "exclamationmark.triangle", description: Text(dayError))
                } else {
                    ForEach(days) { day in
                        NavigationLink {
                            ItineraryDayView(day: day, canEdit: canEdit) { edited in
                                try tripContext.saveDay(edited, tripUuid: trip.uuid)
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text("第 \(day.dayIndex) 天 · \(CalendarDay.displayText(day.dayDate))")
                                Text(day.spots.map(\.name).joined(separator: " · ").isEmpty ? "暂未安排地点" : day.spots.map(\.name).joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
        .themedScrollBackground()
        .navigationTitle(trip.title)
        .toolbar {
            if canEdit {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { isEditorPresented = true } label: { Image(systemName: "pencil") }
                        .accessibilityLabel("编辑行程")
                }
            }
        }
        .onChange(of: tripContext.daysRevision, initial: true) { _, _ in loadDays() }
        .sheet(isPresented: $isEditorPresented) {
            TripFormSheet(trip: trip, errorMessage: $editorError, save: updateTrip)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .alert("行程操作失败", isPresented: Binding(get: { !actionError.isEmpty }, set: { if !$0 { actionError = "" } })) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(actionError)
        }
    }

    private func loadDays() {
        do {
            days = try tripContext.days(for: trip)
            dayError = ""
        } catch {
            dayError = error.localizedDescription
        }
    }

    private func updateTrip(_ form: TripForm) {
        var edited = trip
        edited.title = form.title
        edited.destination = form.destination
        edited.startDate = form.startDate
        edited.endDate = form.endDate
        do {
            try tripContext.save(edited)
            editorError = ""
            isEditorPresented = false
        } catch {
            editorError = error.localizedDescription
        }
    }

    private func updateStatus(_ status: TripStatus) {
        guard status.rawValue != trip.status else { return }
        var edited = trip
        edited.status = status.rawValue
        do {
            try tripContext.save(edited)
        } catch {
            actionError = error.localizedDescription
        }
    }
}

/// 查看和编辑一天的安排；修改先保存在本机，联网后自动上传。
private struct ItineraryDayView: View {
    let canEdit: Bool
    let save: (ItineraryDay) throws -> Void
    private let original: ItineraryDay
    @State private var draft: ItineraryDay
    @State private var isEditing = false
    @State private var errorMessage = ""

    // 与服务端的长度限制一致，避免保存到本机后无法上传。
    private static let shortTextLimit = 200
    private static let longTextLimit = 300

    init(day: ItineraryDay, canEdit: Bool, save: @escaping (ItineraryDay) throws -> Void) {
        original = day
        self.canEdit = canEdit
        self.save = save
        _draft = State(initialValue: day)
    }

    var body: some View {
        Group {
            if isEditing {
                editor
            } else {
                details
            }
        }
        .themedScrollBackground()
        .navigationTitle("第 \(original.dayIndex) 天")
        .navigationBarBackButtonHidden(isEditing)
        .toolbar {
            if isEditing {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        errorMessage = ""
                        isEditing = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: saveDraft)
                        .disabled(!isDraftValid)
                }
            } else if canEdit {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("编辑") {
                        draft = original
                        isEditing = true
                    }
                }
            }
        }
    }

    private var details: some View {
        List {
            if original.isEmpty {
                Text("暂无安排").foregroundStyle(.secondary)
            }
            if !original.spots.isEmpty {
                Section("地点") {
                    ForEach(original.spots) { spot in
                        VStack(alignment: .leading) {
                            Text(spot.name)
                            if let address = spot.address, !address.isEmpty {
                                Text(address).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            textSection("交通", original.transportation)
            textSection("住宿", original.accommodation)
            textSection("早餐", original.mealBreakfast)
            textSection("午餐", original.mealLunch)
            textSection("晚餐", original.mealDinner)
            textSection("备注", original.notes)
        }
    }

    private var editor: some View {
        Form {
            if !errorMessage.isEmpty {
                Text(errorMessage).font(.footnote).foregroundStyle(.red)
            }
            Section("地点") {
                ForEach($draft.spots) { $spot in
                    VStack(alignment: .leading) {
                        TextField("地点名称", text: $spot.name)
                        TextField("地址（可选）", text: optionalText($spot.address))
                            .font(.subheadline)
                    }
                }
                .onDelete { draft.spots.remove(atOffsets: $0) }
                .onMove { draft.spots.move(fromOffsets: $0, toOffset: $1) }
                Button("添加地点", systemImage: "plus") { draft.spots.append(.new()) }
            }
            Section("交通与住宿") {
                TextField("交通（可选）", text: optionalText($draft.transportation), axis: .vertical)
                TextField("住宿（可选）", text: optionalText($draft.accommodation), axis: .vertical)
            }
            Section("餐饮") {
                TextField("早餐（可选）", text: optionalText($draft.mealBreakfast))
                TextField("午餐（可选）", text: optionalText($draft.mealLunch))
                TextField("晚餐（可选）", text: optionalText($draft.mealDinner))
            }
            Section("备注") {
                TextField("备注（可选）", text: optionalText($draft.notes), axis: .vertical)
                    .lineLimit(3...8)
            }
            if !isDraftValid {
                Text("地点名称不能为空，且不超过 100 个字；地址和住宿不超过 300 个字，交通和餐饮不超过 200 个字，备注不超过 2000 个字。")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private func textSection(_ title: String, _ text: String?) -> some View {
        if let text, !text.isEmpty {
            Section(title) { Text(text) }
        }
    }

    /// 输入框清空时保存为没有内容，而不是空字符串。
    private func optionalText(_ value: Binding<String?>) -> Binding<String> {
        Binding(
            get: { value.wrappedValue ?? "" },
            set: { value.wrappedValue = $0.isEmpty ? nil : $0 }
        )
    }

    /// 判断输入是否符合服务端的长度限制。
    private var isDraftValid: Bool {
        let shortTexts = [draft.transportation, draft.mealBreakfast, draft.mealLunch, draft.mealDinner]
        return shortTexts.allSatisfy { ($0?.unicodeScalars.count ?? 0) <= Self.shortTextLimit }
            && (draft.accommodation?.unicodeScalars.count ?? 0) <= Self.longTextLimit
            && (draft.notes?.unicodeScalars.count ?? 0) <= 2000
            && draft.spots.allSatisfy {
                let name = $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return !name.isEmpty && $0.name.unicodeScalars.count <= 100
                    && ($0.address?.unicodeScalars.count ?? 0) <= Self.longTextLimit
            }
    }

    private func saveDraft() {
        do {
            try save(draft)
            errorMessage = ""
            isEditing = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 行程表单填写的内容，日期已换算为行程日期。
private struct TripForm {
    let title: String
    let destination: String?
    let startDate: Date
    let endDate: Date
}

/// 新增和编辑行程共用的表单；日期由 DatePicker 提供，避免用户输入格式错误的日期字符串。
private struct TripFormSheet: View {
    let isCreating: Bool
    @Binding var errorMessage: String
    let save: (TripForm) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var destination: String
    @State private var startDate: Date
    @State private var endDate: Date

    init(trip: Trip?, errorMessage: Binding<String>, save: @escaping (TripForm) -> Void) {
        isCreating = trip == nil
        _errorMessage = errorMessage
        self.save = save
        _title = State(initialValue: trip?.title ?? "")
        _destination = State(initialValue: trip?.destination ?? "")
        let today = Date()
        _startDate = State(initialValue: trip.map { CalendarDay.pickerDate(from: $0.startDate) } ?? today)
        _endDate = State(initialValue: trip.map { CalendarDay.pickerDate(from: $0.endDate) }
            ?? Calendar.current.date(byAdding: .day, value: 1, to: today)!)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedDestination: String { destination.trimmingCharacters(in: .whitespacesAndNewlines) }
    // 与服务端的长度限制一致，避免保存到本机后无法上传。
    private var isTextTooLong: Bool {
        trimmedTitle.unicodeScalars.count > 100 || trimmedDestination.unicodeScalars.count > 200
    }
    private var isDateRangeValid: Bool {
        CalendarDay.day(fromPicker: startDate) <= CalendarDay.day(fromPicker: endDate)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("行程名称", text: $title)
                    TextField("目的地（可选）", text: $destination)
                }
                Section("日期") {
                    DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                    DatePicker("结束日期", selection: $endDate, in: startDate..., displayedComponents: .date)
                    if !isDateRangeValid {
                        Text("结束日期不能早于开始日期").foregroundStyle(.red)
                    }
                }
                if isTextTooLong {
                    Text("行程名称不能超过 100 个字，目的地不能超过 200 个字").foregroundStyle(.red)
                }
                if !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .themedScrollBackground()
            .navigationTitle(isCreating ? "新增行程" : "编辑行程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCreating ? "创建" : "保存") {
                        save(TripForm(
                            title: trimmedTitle,
                            destination: trimmedDestination.isEmpty ? nil : trimmedDestination,
                            startDate: CalendarDay.day(fromPicker: startDate),
                            endDate: CalendarDay.day(fromPicker: endDate)
                        ))
                    }
                    .disabled(trimmedTitle.isEmpty || isTextTooLong || !isDateRangeValid)
                }
            }
        }
    }
}
