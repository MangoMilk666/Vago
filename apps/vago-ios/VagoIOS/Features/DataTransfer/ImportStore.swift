import Foundation

/// 一次导入从选择文件到写入的全过程。
@MainActor
final class ImportStore: ObservableObject {
    enum Phase {
        case choosing
        case working(String)
        case failed([ImportProblem])
        case preview(ImportPlan)
        case finished(ImportCounts)
    }

    @Published private(set) var phase = Phase.choosing
    @Published private(set) var bundle = ImportBundle()
    @Published var options = ImportOptions() {
        didSet { updatePlan() }
    }
    @Published var errorMessage = ""

    private let trips: LocalTripStore
    private let footprints: LocalFootprintStore
    private var userUuid = ""
    private var context: ImportContext?
    private var planTask: Task<Void, Never>?
    // 写入失败后重试时仍使用同一个编号，撤销时能一并删除。
    private var batchUuid = StableIdentifier.hex(UUID())
    private var savedLegCount = 0

    init(trips: LocalTripStore = .shared, footprints: LocalFootprintStore = .shared) {
        self.trips = trips
        self.footprints = footprints
    }

    func reset() {
        planTask?.cancel()
        context = nil
        bundle = ImportBundle()
        batchUuid = StableIdentifier.hex(UUID())
        savedLegCount = 0
        options = ImportOptions()
        errorMessage = ""
        phase = .choosing
    }

    // MARK: - 读取文件

    func open(_ urls: [URL], userUuid: String, sync: CloudSyncStore) async {
        reset()
        self.userUuid = userUuid
        phase = .working("正在检查文件")
        do {
            let result = try await Task.detached { try ImportReader.read(Self.readFiles(urls)) }.value
            guard !result.isEmpty else {
                phase = .failed([ImportProblem(fileName: urls[0].lastPathComponent, message: "文件中没有可以导入的内容。")])
                return
            }
            bundle = result
            await completeLocalContent(sync: sync)
            let context = try await makeContext()
            self.context = context
            phase = .preview(await makePlan(context: context))
        } catch let error as ImportFileError {
            phase = .failed(error.problems)
        } catch {
            errorMessage = error.localizedDescription
            phase = .choosing
        }
    }

    private nonisolated static func readFiles(_ urls: [URL]) throws -> [ImportReader.File] {
        try urls.map { url in
            // 文件在 App 目录之外，读取前后需要向系统申请和归还访问权限。
            let isAccessing = url.startAccessingSecurityScopedResource()
            defer { if isAccessing { url.stopAccessingSecurityScopedResource() } }
            return ImportReader.File(name: url.lastPathComponent, data: try Data(contentsOf: url))
        }
    }

    /// 先补齐本机缺少的行程和足迹，否则换手机后无法识别已经上传过的记录。
    private func completeLocalContent(sync: CloudSyncStore) async {
        phase = .working("正在同步行程")
        guard sync.isNetworkAvailable else {
            bundle.notices.append("当前没有联网，只与本机已有内容比较重复记录。")
            return
        }
        await sync.syncTrips()
        do {
            phase = .working("正在读取已有足迹")
            let failed = await sync.downloadFootprints(tripUuids: try relatedTripUuids())
            if sync.tripError != nil || !failed.isEmpty {
                bundle.notices.append("部分云端内容没有读取成功，只与本机已有内容比较重复记录。")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 文件中写明的行程，以及起止日期与文件内容有重叠的行程。
    private func relatedTripUuids() throws -> [String] {
        let items = bundle.points + bundle.checkins + bundle.visits
        guard let first = items.map(\.footprint.occurredAt).min(), let last = items.map(\.footprint.occurredAt).max() else {
            return []
        }
        // 前后各多算一天，用户之后改时区也不会漏掉行程。
        let day: TimeInterval = 24 * 60 * 60
        let fileTrips = Set(items.compactMap(\.fileTripUuid))
        return try trips.trips(userUuid: userUuid).filter {
            fileTrips.contains($0.uuid)
                || ($0.startDate <= last.addingTimeInterval(day) && $0.endDate >= first.addingTimeInterval(-2 * day))
        }.map(\.uuid)
    }

    // MARK: - 计算预览

    private func makeContext() async throws -> ImportContext {
        let records = try trips.trips(userUuid: userUuid)
        var days: [String: [ItineraryDay]] = [:]
        if !bundle.trips.isEmpty {
            for record in records {
                days[record.uuid] = try trips.savedDays(userUuid: userUuid, tripUuid: record.uuid)
            }
        }
        return ImportContext(
            userUuid: userUuid,
            trips: records.map(\.trip),
            removedTripUuids: Set(records.filter(\.isRemovedOnServer).map(\.uuid)),
            days: days,
            legs: try trips.legs(userUuid: userUuid),
            footprints: try await footprints.importSnapshot(userUuid: userUuid)
        )
    }

    private func makePlan(context: ImportContext) async -> ImportPlan {
        let (bundle, options, batchUuid) = (bundle, options, batchUuid)
        return await Task.detached {
            ImportPlanner.plan(bundle: bundle, context: context, options: options, batchUuid: batchUuid)
        }.value
    }

    private func updatePlan() {
        guard let context, case .preview = phase else { return }
        planTask?.cancel()
        planTask = Task {
            let plan = await makePlan(context: context)
            // 如果计算期间用户又改了选择，只显示最后一次的结果。
            guard !Task.isCancelled, case .preview = phase else { return }
            phase = .preview(plan)
        }
    }

    // MARK: - 写入

    func commit(sync: CloudSyncStore, tripContext: TripContextStore) async {
        guard case let .preview(preview) = phase else { return }
        // 如果刚切换导入方式、预览还没更新，用户看到的不是将要执行的内容，先不写入。
        guard (preview.replacement != nil) == (options.mode == .replace) else { return }
        planTask?.cancel()
        phase = .working("正在写入本机")
        var hasSavedTrips = false
        var hasClearedServer = false
        do {
            var counts = ImportCounts()
            try await sync.withSyncPaused {
                // 预览之后本机内容可能已经改变，写入前重新计算一次。
                let context = try await makeContext()
                self.context = context
                let plan = await makePlan(context: context)
                guard plan.hasAllChoices(options) else { throw ImportStoreError.contentChanged }
                counts = plan.counts
                if let replacement = plan.replacement {
                    guard !bundle.isIncomplete else { throw ImportStoreError.incompleteFiles }
                    guard sync.isNetworkAvailable else { throw ImportStoreError.replaceNeedsNetwork }
                    // 先清除云端；如果这一步失败，本机内容没有任何变化。
                    try await sync.clearServerData(replacement.kinds)
                    hasClearedServer = true
                    // 重试时上一次写入的交通行程也会被替换，不能重复计数。
                    savedLegCount = 0
                }
                let history = LocalImportRecord(
                    batchUuid: batchUuid, userUuid: userUuid, importedAt: Date(), fileNames: bundle.fileNames,
                    pointCount: counts.points, checkinCount: counts.checkins, visitCount: counts.visits,
                    legCount: savedLegCount + counts.legs
                )
                try trips.applyImport(plan.tripChanges, history: history, userUuid: userUuid)
                savedLegCount += counts.legs
                hasSavedTrips = true
                try tripContext.reload()
                try await footprints.applyImport(plan.footprintChanges, userUuid: userUuid)
            }
            phase = .finished(counts)
        } catch {
            errorMessage = error.localizedDescription
            // 行程和足迹在两个数据库中，如果只写完了行程，再次导入会补齐足迹。
            if hasSavedTrips {
                errorMessage += "\n行程已写入，足迹还没有写入。再次点“导入”会补齐，不会重复。"
            } else if hasClearedServer {
                errorMessage += "\n云端旧数据已删除，文件内容还没有写入。请保留文件并再次点“导入”。"
            }
            phase = .preview(preview)
            updatePlan()
        }
    }

    // MARK: - 撤销

    /// 删除某次导入新增的足迹和交通行程；已上传过的记录需要联网，先删除云端副本再删除本机记录。
    func undo(_ record: LocalImportRecord, userUuid: String, sync: CloudSyncStore, tripContext: TripContextStore) async throws {
        let batchUuid = record.batchUuid
        try await sync.withSyncPaused {
            // 如果只删除本机记录，下次同步会重新下载回来。
            // 上传开关打开时，可能有已经上传但没收到响应的记录，也要请求服务端删除。
            if sync.isFootprintUploadEnabled
                || footprints.hasUploadedFootprints(userUuid: userUuid, batchUuid: batchUuid) {
                try await sync.deleteUploadedImport(batchUuid: batchUuid)
            }
            try await footprints.deleteImportBatch(batchUuid, userUuid: userUuid)
            try trips.deleteImport(record, userUuid: userUuid)
            try tripContext.reload()
        }
    }
}

private enum ImportStoreError: LocalizedError {
    case contentChanged
    case incompleteFiles
    case replaceNeedsNetwork

    var errorDescription: String? {
        switch self {
        case .contentChanged: "本机行程已经改变，请重新确认每组记录的去向。"
        case .incompleteFiles: "文件不完整，不能全量替换。请选齐同一次导出的全部文件。"
        case .replaceNeedsNetwork: "全量替换需要联网，以便同时删除云端的旧数据。"
        }
    }
}
