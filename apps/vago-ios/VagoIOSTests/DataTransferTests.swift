import CoreLocation
import Foundation
import XCTest
@testable import VagoIOS

@MainActor
final class DataTransferTests: XCTestCase {
    private let user = "user-a"
    private let batch = StableIdentifier.hex("batch")
    private let singapore = TimeZone(identifier: "Asia/Singapore")!

    /// 一个账号的本机数据库。
    @MainActor
    private struct Device {
        let userUuid: String
        let trips = LocalTripStore(inMemory: true)
        let footprints = LocalFootprintStore(inMemory: true)

        init(userUuid: String) { self.userUuid = userUuid }

        func context() async throws -> ImportContext {
            let records = try trips.trips(userUuid: userUuid)
            var days: [String: [ItineraryDay]] = [:]
            for record in records { days[record.uuid] = try trips.savedDays(userUuid: userUuid, tripUuid: record.uuid) }
            return ImportContext(
                userUuid: userUuid, trips: records.map(\.trip),
                removedTripUuids: Set(records.filter(\.isRemovedOnServer).map(\.uuid)), days: days,
                legs: try trips.legs(userUuid: userUuid),
                footprints: try await footprints.importSnapshot(userUuid: userUuid)
            )
        }

        func plan(_ files: [ImportReader.File], _ options: ImportOptions, batch: String) async throws -> ImportPlan {
            ImportPlanner.plan(
                bundle: try ImportReader.read(files), context: try await context(), options: options, batchUuid: batch
            )
        }

        func write(_ plan: ImportPlan, batch: String) async throws -> LocalImportRecord {
            let history = LocalImportRecord(
                batchUuid: batch, userUuid: userUuid, importedAt: Date(), fileNames: ["测试文件"],
                pointCount: plan.counts.points, checkinCount: plan.counts.checkins,
                visitCount: plan.counts.visits, legCount: plan.counts.legs
            )
            try trips.applyImport(plan.tripChanges, history: history, userUuid: userUuid)
            try await footprints.applyImport(plan.footprintChanges, userUuid: userUuid)
            return history
        }

        func exportFiles() async throws -> [ImportReader.File] {
            let trips = try trips.trips(userUuid: userUuid).map(\.trip)
            let content = ExportContent(
                userUuid: userUuid,
                trips: try trips.map { ($0, try self.trips.days(userUuid: userUuid, trip: $0)) },
                legs: try self.trips.legs(userUuid: userUuid),
                footprints: try await footprints.exportFootprints(
                    userUuid: userUuid, tripUuids: Set(trips.map(\.uuid))
                ),
                includesPoints: true
            )
            return try ExportBuilder.files(for: content).map { ImportReader.File(name: $0.name, data: $0.data) }
        }
    }

    // MARK: - 导出后再导入

    /// 测试：导出后导入空数据库，行程、日程、预算、足迹和交通行程逐字段一致，再次导入不新增内容。
    func testExportRoundTrip() async throws {
        let source = Device(userUuid: user)
        try fill(source)
        let files = try await source.exportFiles()
        XCTAssertEqual(files.count, 4)

        let target = Device(userUuid: user)
        let plan = try await target.plan(files, ImportOptions(), batch: batch)
        XCTAssertTrue(plan.groups.isEmpty)
        XCTAssertTrue(plan.notices.isEmpty, plan.notices.joined())
        XCTAssertEqual(plan.counts, ImportCounts(points: 2, checkins: 1, visits: 2, legs: 2))
        _ = try await target.write(plan, batch: batch)

        let trip = try XCTUnwrap(source.trips.trips(userUuid: user).first?.trip)
        let copy = try XCTUnwrap(target.trips.trips(userUuid: user).first?.trip)
        XCTAssertEqual(copy.uuid, trip.uuid)
        XCTAssertTrue(copy.hasSameDetails(as: trip))
        XCTAssertEqual(copy.status, trip.status)
        let days = try source.trips.days(userUuid: user, trip: trip)
        let copiedDays = try target.trips.days(userUuid: user, trip: copy)
        XCTAssertEqual(copiedDays.count, days.count)
        XCTAssertTrue(zip(days, copiedDays).allSatisfy { $0.hasSameContent(as: $1) && $0.dayDate == $1.dayDate })
        XCTAssertEqual(copiedDays[0].budgetDay, "300.50")
        let legs = try source.trips.legs(userUuid: user)
        let copiedLegs = try target.trips.legs(userUuid: user)
        XCTAssertEqual(copiedLegs.map(\.uuid), legs.map(\.uuid))
        XCTAssertTrue(zip(legs, copiedLegs).allSatisfy { $0.hasSameContent(as: $1) })

        let uuids: Set<String> = [trip.uuid]
        let footprints = try await source.footprints.exportFootprints(userUuid: user, tripUuids: uuids)
        let copiedFootprints = try await target.footprints.exportFootprints(userUuid: user, tripUuids: uuids)
        XCTAssertEqual(copiedFootprints.count, 5)
        for (item, copied) in zip(footprints, copiedFootprints) {
            XCTAssertEqual(copied.clientEventUuid, item.clientEventUuid)
            XCTAssertEqual(copied.footprintType, item.footprintType)
            XCTAssertEqual(copied.latitude, item.latitude)
            XCTAssertEqual(copied.longitude, item.longitude)
            XCTAssertEqual(copied.accuracyM, item.accuracyM)
            XCTAssertEqual(copied.speedMps, item.speedMps)
            XCTAssertEqual(copied.trackingSegmentUuid, item.trackingSegmentUuid)
            XCTAssertEqual(copied.locationName, item.locationName)
            XCTAssertEqual(copied.note, item.note)
            XCTAssertEqual(copied.address, item.address)
            XCTAssertEqual(copied.source, item.source)
            XCTAssertEqual(copied.occurredAt.timeIntervalSince(item.occurredAt), 0, accuracy: 0.001)
            XCTAssertEqual(copied.endedAt == nil, item.endedAt == nil)
        }

        let second = try await target.plan(files, ImportOptions(), batch: StableIdentifier.hex("second"))
        XCTAssertFalse(second.hasChanges)
        XCTAssertEqual(second.duplicateCount, 7)
        XCTAssertEqual(second.differingCount, 0)
    }

    /// 测试：导入到另一个账号时更换行程编号，重复导入仍识别为同一份行程。
    func testImportIntoAnotherAccount() async throws {
        let source = Device(userUuid: user)
        try fill(source)
        let files = try await source.exportFiles()
        let target = Device(userUuid: "user-b")
        _ = try await target.write(target.plan(files, ImportOptions(), batch: batch), batch: batch)

        let original = try XCTUnwrap(source.trips.trips(userUuid: user).first)
        let copy = try XCTUnwrap(target.trips.trips(userUuid: "user-b").first)
        XCTAssertNotEqual(copy.uuid, original.uuid)
        XCTAssertTrue(StableIdentifier.isHex32(copy.uuid))
        XCTAssertTrue(copy.shouldRestoreOnServer)
        XCTAssertEqual(target.footprints.footprints(userUuid: "user-b", tripUuid: copy.uuid).count, 5)

        // 只选轨迹 CSV 时也能找到换过编号的行程。
        let points = files.filter { $0.name.hasSuffix("pt.csv") }
        let second = try await target.plan(points, ImportOptions(), batch: "second")
        XCTAssertTrue(second.groups.isEmpty)
        XCTAssertEqual(second.duplicateCount, 2)
        XCTAssertFalse(second.hasChanges)
    }

    /// 测试：本机内容不同时默认保留，打开覆盖后才替换。
    func testOverwriteIsOptional() async throws {
        let source = Device(userUuid: user)
        try fill(source)
        let files = try await source.exportFiles()
        var trip = try XCTUnwrap(source.trips.trips(userUuid: user).first?.trip)
        trip.title = "改过的名称"
        try source.trips.saveLocal(trip, userUuid: user)
        let checkin = try XCTUnwrap(source.footprints.manualCheckins(userUuid: user, tripUuid: trip.uuid).first)
        source.footprints.updateCheckin(
            key: checkin.clientEventUuid, userUuid: user, locationName: "改过的地点", note: nil
        )

        var options = ImportOptions()
        let kept = try await source.plan(files, options, batch: batch)
        XCTAssertEqual(kept.differingCount, 2)
        XCTAssertFalse(kept.hasChanges)

        options.overwritesExisting = true
        _ = try await source.write(source.plan(files, options, batch: batch), batch: batch)
        XCTAssertEqual(try source.trips.trips(userUuid: user).first?.title, "新加坡")
        let names = try await source.footprints.exportFootprints(userUuid: user, tripUuids: [trip.uuid])
            .filter { $0.footprintType == .manualCheckin }.map(\.locationName)
        XCTAssertEqual(names, ["植物园"])
    }

    /// 测试：文件包含行程时，全量替换后只剩文件内容；编号相同的记录恢复成文件内容并重新等待上传，其他账号不受影响。
    func testReplaceAll() async throws {
        let device = Device(userUuid: user)
        try fill(device)
        let files = try await device.exportFiles()
        let first = try XCTUnwrap(device.trips.trips(userUuid: user).first)
        try device.trips.markOnServer(first)
        device.footprints.markUploaded(device.footprints.pendingUploads(userUuid: user))

        // 导出后又改了行程、日程和打卡，并新增一份行程、一段航班和一个轨迹点。
        var trip = first.trip
        trip.title = "改过的名称"
        try device.trips.saveLocal(trip, userUuid: user)
        try device.trips.saveLocal(
            ItineraryDay(dayDate: CalendarDay.next(trip.startDate), dayIndex: 2, notes: "导出后新增"),
            userUuid: user, tripUuid: trip.uuid
        )
        let extra = makeTrip(uuid: StableIdentifier.hex("extra"), start: "2026-11-01", end: "2026-11-02")
        try device.trips.saveLocal(extra, userUuid: user)
        var flight = makeFlight(trip: extra.uuid)
        flight = TransportLeg(
            uuid: StableIdentifier.hex("extra-flight"), tripUuid: extra.uuid, mode: .flight,
            departurePlace: "PVG", departureAt: flight.departureAt, departureUtcOffsetMinutes: 480,
            arrivalPlace: "SIN", arrivalAt: flight.arrivalAt, arrivalUtcOffsetMinutes: 480
        )
        try device.trips.saveLocal(flight, userUuid: user)
        device.footprints.saveLocal([footprint("extra", .automaticGPS, at: 1_793_500_000, trip: extra.uuid)], userUuid: user)
        try device.trips.saveLocal(makeTrip(uuid: StableIdentifier.hex("other")), userUuid: "user-b")
        device.footprints.saveLocal([footprint("other", .visit, at: 1, trip: "other")], userUuid: "user-b")

        var options = ImportOptions()
        options.mode = .replace
        let plan = try await device.plan(files, options, batch: batch)
        XCTAssertEqual(plan.replacement?.kinds, Set(ImportKind.allCases))
        XCTAssertEqual(plan.replacement?.tripCount, 2)
        XCTAssertEqual(plan.replacement?.counts, ImportCounts(points: 3, checkins: 1, visits: 2, legs: 3))
        XCTAssertEqual(plan.counts, ImportCounts(points: 2, checkins: 1, visits: 2, legs: 2))
        _ = try await device.write(plan, batch: batch)

        let records = try device.trips.trips(userUuid: user)
        XCTAssertEqual(records.map(\.title), ["新加坡"])
        XCTAssertTrue(records[0].isPendingUpload && records[0].shouldRestoreOnServer && !records[0].isOnServer)
        XCTAssertEqual(try device.trips.savedDays(userUuid: user, tripUuid: trip.uuid).map(\.budgetDay), ["300.50"])
        XCTAssertEqual(try device.trips.legs(userUuid: user).count, 2)
        let saved = device.footprints.footprints(userUuid: user, tripUuid: trip.uuid)
        XCTAssertEqual(saved.count, 5)
        XCTAssertTrue(saved.allSatisfy { $0.isPendingUpload && $0.serverUuid == nil && $0.importBatchUuid == batch })
        XCTAssertFalse(device.footprints.hasFootprints(userUuid: user, tripUuid: extra.uuid))
        XCTAssertEqual(try device.trips.trips(userUuid: "user-b").count, 1)
        XCTAssertTrue(device.footprints.hasFootprints(userUuid: "user-b", tripUuid: "other"))

        // 再次替换得到相同结果，上一次的导入记录不再保留。
        _ = try await device.write(device.plan(files, options, batch: "second"), batch: "second")
        XCTAssertEqual(device.footprints.footprints(userUuid: user, tripUuid: trip.uuid).count, 5)
        XCTAssertEqual(try device.trips.importRecords(userUuid: user).map(\.batchUuid), ["second"])
    }

    /// 测试：重新导入旧文件会恢复已删除的打卡并清除删除记录，之后能正常与服务端合并；不相关的删除记录保留。
    func testImportRestoresDeletedCheckin() async throws {
        let device = Device(userUuid: user)
        try fill(device)
        let files = try await device.exportFiles()
        let trip = try XCTUnwrap(device.trips.trips(userUuid: user).first?.uuid)
        let other = footprint("c2", .manualCheckin, at: 1_790_572_600, trip: trip)
        device.footprints.saveLocal([other], userUuid: user)
        let deleted = try XCTUnwrap(
            device.footprints.manualCheckins(userUuid: user, tripUuid: trip).first { $0.clientEventUuid != other.clientEventUuid }
        ).footprint
        try device.footprints.deleteCheckin(key: deleted.clientEventUuid, userUuid: user)
        try device.footprints.deleteCheckin(key: other.clientEventUuid, userUuid: user)

        let plan = try await device.plan(files, ImportOptions(), batch: batch)
        XCTAssertEqual(plan.counts, ImportCounts(checkins: 1))
        _ = try await device.write(plan, batch: batch)

        let restored = device.footprints.manualCheckins(userUuid: user, tripUuid: trip)
        XCTAssertEqual(restored.map(\.clientEventUuid), [deleted.clientEventUuid])
        XCTAssertTrue(restored.allSatisfy(\.isPendingUpload))
        XCTAssertEqual(try device.footprints.pendingCheckinDeletions(userUuid: user), [other.clientEventUuid])
        device.footprints.mergeRemote([deleted], userUuid: user, tripUuid: trip)
        XCTAssertEqual(device.footprints.pendingCheckin(clientEventUuid: deleted.clientEventUuid, userUuid: user), nil)
        XCTAssertEqual(device.footprints.manualCheckins(userUuid: user, tripUuid: trip).count, 1)
    }

    /// 测试：全量替换包含打卡时清除全部删除记录，只替换其他类别时保留。
    func testReplaceClearsCheckinDeletions() async throws {
        let device = Device(userUuid: user)
        try fill(device)
        let files = try await device.exportFiles()
        let trip = try XCTUnwrap(device.trips.trips(userUuid: user).first?.uuid)
        let extra = footprint("c2", .manualCheckin, at: 1_790_572_600, trip: trip)
        device.footprints.saveLocal([extra], userUuid: user)
        try device.footprints.deleteCheckin(key: extra.clientEventUuid, userUuid: user)
        var options = ImportOptions()
        options.mode = .replace

        let train = csv("rl.csv", "departureTimestamp,departureStation,arrivalStation,arrivalTimestamp\n"
            + "2026-09-27T08:00:00+08:00,上海虹桥,杭州东,2026-09-27T09:00:00+08:00\n")
        _ = try await device.write(device.plan([train], options, batch: batch), batch: batch)
        XCTAssertEqual(try device.footprints.pendingCheckinDeletions(userUuid: user), [extra.clientEventUuid])

        _ = try await device.write(device.plan(files, options, batch: "second"), batch: "second")
        XCTAssertTrue(try device.footprints.pendingCheckinDeletions(userUuid: user).isEmpty)
        XCTAssertEqual(device.footprints.manualCheckins(userUuid: user, tripUuid: trip).count, 1)
    }

    /// 测试：只导入火车文件时，全量替换只删除旧的火车记录；切换方式会清空已选的行程。
    func testReplaceOnlyKindsInFile() async throws {
        let device = Device(userUuid: user)
        try fill(device)
        let file = csv("rl.csv", "departureTimestamp,departureStation,arrivalStation,arrivalTimestamp\n"
            + "2026-09-27T08:00:00+08:00,上海虹桥,杭州东,2026-09-27T09:00:00+08:00\n")
        var options = ImportOptions()
        options.choices = ["a": .skip]
        options.mode = .replace
        XCTAssertTrue(options.choices.isEmpty)
        let plan = try await device.plan([file], options, batch: batch)
        XCTAssertEqual(plan.replacement?.kinds, [.trains])
        XCTAssertEqual(plan.replacement?.counts, ImportCounts(legs: 1))
        _ = try await device.write(plan, batch: batch)

        let legs = try device.trips.legs(userUuid: user)
        XCTAssertEqual(legs.filter { $0.mode == .train }.map(\.departurePlace), ["上海虹桥"])
        XCTAssertEqual(legs.filter { $0.mode == .flight }.count, 1)
        let trip = try XCTUnwrap(device.trips.trips(userUuid: user).first)
        XCTAssertEqual(device.footprints.footprints(userUuid: user, tripUuid: trip.uuid).count, 5)
    }

    /// 测试：已在网页端删除的行程，重新导入后标记为恢复并等待上传。
    func testRemovedTripIsRestored() async throws {
        let device = Device(userUuid: user)
        try fill(device)
        let files = try await device.exportFiles()
        let record = try XCTUnwrap(device.trips.trips(userUuid: user).first)
        try device.trips.markOnServer(record)
        try device.trips.markRemovedOnServer(record)

        let plan = try await device.plan(files, ImportOptions(), batch: batch)
        XCTAssertEqual(plan.summaries.filter(\.isRestored).count, 1)
        _ = try await device.write(plan, batch: batch)

        let restored = try XCTUnwrap(device.trips.tripsToUpload(userUuid: user).first)
        XCTAssertFalse(restored.isOnServer)
        XCTAssertTrue(restored.shouldRestoreOnServer)
    }

    // MARK: - 没有行程的记录

    /// 测试：日期没有对应行程时合成一组，选择新建后写入，撤销会删除新增记录并保留行程。
    func testGroupCreatesTripAndUndo() async throws {
        let device = Device(userUuid: user)
        let file = dotsPoints([
            row(1_790_572_220, speed: "-1.000"), row(1_790_572_257, speed: "1.882"), row(1_790_658_620, speed: "1.2"),
        ])
        var options = ImportOptions(timeZone: singapore)
        let first = try await device.plan([file], options, batch: batch)
        XCTAssertEqual(first.groups.count, 1)
        XCTAssertFalse(first.hasAllChoices(options))
        XCTAssertFalse(first.hasChanges)

        let uuid = StableIdentifier.hex("new-trip")
        options.choices[first.groups[0].id] = .new(uuid: uuid, title: "新行程")
        let plan = try await device.plan([file], options, batch: batch)
        XCTAssertTrue(plan.hasAllChoices(options))
        XCTAssertEqual(plan.counts.points, 3)
        let history = try await device.write(plan, batch: batch)
        let saved = device.footprints.footprints(userUuid: user, tripUuid: uuid)
        XCTAssertEqual(saved.count, 3)
        XCTAssertNil(saved[0].speedMps)
        XCTAssertEqual(saved[0].dataSource, DataSource.dotsOfLife)
        let trip = try XCTUnwrap(device.trips.trips(userUuid: user).first?.trip)
        XCTAssertEqual(CalendarDay.string(from: trip.startDate), "2026-09-28")
        XCTAssertEqual(CalendarDay.string(from: trip.endDate), "2026-09-29")

        // 再次导入时本机已有这些记录，不需要重新选择行程。
        let second = try await device.plan([file], ImportOptions(timeZone: singapore), batch: "second")
        XCTAssertTrue(second.groups.isEmpty)
        XCTAssertFalse(second.hasChanges)

        XCTAssertFalse(device.footprints.hasUploadedFootprints(userUuid: user, batchUuid: batch))
        try await device.footprints.deleteImportBatch(batch, userUuid: user)
        try device.trips.deleteImport(history, userUuid: user)
        let remaining = try await device.footprints.exportFootprints(userUuid: user, tripUuids: [uuid])
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertTrue(try device.trips.importRecords(userUuid: user).isEmpty)
        XCTAssertEqual(try device.trips.trips(userUuid: user).count, 1)
    }

    /// 测试：同一天属于两份行程时，由用户在这两份中选择。
    func testOverlappingTripsNeedChoice() async throws {
        let device = Device(userUuid: user)
        for name in ["a", "b"] {
            try device.trips.saveLocal(makeTrip(uuid: StableIdentifier.hex(name)), userUuid: user)
        }
        let file = dotsPoints([row(1_790_572_220)])
        var options = ImportOptions(timeZone: singapore)
        let first = try await device.plan([file], options, batch: batch)
        XCTAssertEqual(Set(first.groups[0].candidates), [StableIdentifier.hex("a"), StableIdentifier.hex("b")])
        options.choices[first.groups[0].id] = .existing(StableIdentifier.hex("b"))
        let plan = try await device.plan([file], options, batch: batch)
        XCTAssertEqual(plan.footprintChanges.additions.map(\.tripUuid), [StableIdentifier.hex("b")])
        options.choices[first.groups[0].id] = .skip
        let skipped = try await device.plan([file], options, batch: batch)
        XCTAssertEqual(skipped.skippedByChoiceCount, 1)
        XCTAssertFalse(skipped.hasChanges)
    }

    /// 测试：Vago 已在记录的时间内跳过 Dots of Life 的点，其他时间照常导入。
    func testOverlappingRecordingIsSkipped() async throws {
        let device = Device(userUuid: user)
        let trip = makeTrip()
        try device.trips.saveLocal(trip, userUuid: user)
        device.footprints.saveLocal([
            footprint("p1", .automaticGPS, at: 1_790_572_200, trip: trip.uuid),
            footprint("p2", .automaticGPS, at: 1_790_573_200, trip: trip.uuid),
        ], userUuid: user)
        let file = dotsPoints([row(1_790_572_220), row(1_790_573_100), row(1_790_573_300)])
        let plan = try await device.plan([file], ImportOptions(timeZone: singapore), batch: batch)
        XCTAssertEqual(plan.overlappingPointCount, 2)
        XCTAssertEqual(plan.counts.points, 1)
    }

    // MARK: - 航班和火车

    /// 测试：Dots of Life 航班按机场时区换算时差，None 换成空值，订座编号不保存，价格使用用户选择的币种。
    func testDotsOfLifeFlight() async throws {
        let header = "departureTimestamp,flightNumber,airlineIcao,departureAirport,arrivalAirport,arrivalTimestamp,price,"
            + "cabinClass,seatNumber,seatType,travelPurpose,aircraftType,tailNumber,pnr,notes,"
            + "param1,param2,param3,param4,param5,createdAt"
        let file = csv("fl.csv", """
        \(header)
        1790553600,SQ833,SIA,PVG,SIN,1790573400,1280.5,Economy,32A,None,None,A350,None,ABC123,,0,0,0,0,0,1790000000
        """)
        let device = Device(userUuid: user)
        try device.trips.saveLocal(makeTrip(), userUuid: user)
        var options = ImportOptions(timeZone: TimeZone(identifier: "Europe/London")!)
        options.currency = "SGD"
        let plan = try await device.plan([file], options, batch: batch)
        XCTAssertTrue(plan.needsCurrency)
        let leg = try XCTUnwrap(plan.tripChanges.legs.first)
        XCTAssertEqual(leg.departureUtcOffsetMinutes, 480)
        XCTAssertEqual(leg.currency, "SGD")
        XCTAssertNil(leg.seatType)
        XCTAssertEqual(leg.aircraftType, "A350")
        XCTAssertEqual(leg.dataSource, DataSource.dotsOfLife)
        XCTAssertEqual(try XCTUnwrap(leg.departureLatitude), 31.14, accuracy: 0.05)
        let content = try XCTUnwrap(String(data: JSONEncoder().encode(leg), encoding: .utf8))
        XCTAssertFalse(content.contains("ABC123"))

        _ = try await device.write(plan, batch: batch)
        let second = try await device.plan([file], options, batch: "second")
        XCTAssertEqual(second.duplicateCount, 1)
        XCTAssertFalse(second.hasChanges)
    }

    /// 测试：火车模板填写后可以导入，时间保留文件中的时差，模板不含编号和订座编号列。
    func testTrainTemplate() async throws {
        let template = try XCTUnwrap(String(data: TransportFile.template(mode: .train), encoding: .utf8))
        XCTAssertFalse(template.contains("legUuid"))
        XCTAssertFalse(template.lowercased().contains("pnr"))
        let line = "2026-09-28T08:00:00+08:00,G1,中国铁路,北京南,上海虹桥,2026-09-28T12:29:00+08:00,"
            + "662,CNY,二等座,05F,靠窗,,39.865,116.378,31.194,121.320"
        let file = ImportReader.File(
            name: "train.csv",
            data: Data((template.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" + line + "\n").utf8)
        )
        let leg = try XCTUnwrap(ImportReader.read([file]).legs.first)
        XCTAssertFalse(leg.needsDepartureOffset)
        XCTAssertFalse(leg.needsCurrency)
        XCTAssertEqual(leg.leg.mode, .train)
        XCTAssertEqual(leg.leg.departurePlace, "北京南")
        XCTAssertEqual(leg.leg.arrivalUtcOffsetMinutes, 480)
        XCTAssertEqual(leg.leg.arrivalLatitude, 31.194)
    }

    /// 测试：表格中间和末尾的空行会跳过，不计入记录数，空行之后的错误仍指向文件中的原位置。
    func testBlankRowsAreSkipped() throws {
        let template = try XCTUnwrap(String(data: TransportFile.template(mode: .flight), encoding: .utf8))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let blank = String(repeating: ",", count: template.count { $0 == "," })
        let flight = "2026-10-23T08:30:00+08:00,SQ833,SIA,PVG,SIN,2026-10-23T14:00:00+08:00,,,,,,,"
        let file = csv("fl.csv", [template, flight, blank, flight, blank, " " + blank].joined(separator: "\n") + "\n")
        XCTAssertEqual(try CSVTable(file).count, 2)
        XCTAssertEqual(try ImportReader.read([file]).legs.count, 2)

        let broken = flight.replacingOccurrences(of: "PVG", with: "")
        let brokenFile = csv("fl.csv", [template, flight, blank, broken].joined(separator: "\n") + "\n")
        XCTAssertThrowsError(try ImportReader.read([brokenFile])) { error in
            XCTAssertEqual((error as? ImportFileError)?.problems.map(\.row), [3])
        }
    }

    // MARK: - 编辑航班

    /// 测试：已保存的航班改到夏令时切换之后的日期，时差随机场时区变化，当地时间不变。
    func testEditedFlightFollowsDaylightSaving() throws {
        let times = TransferTimeFormat()
        let october = try XCTUnwrap(times.parse("2026-10-20T08:00:00-04:00")).date
        var endpoint = TransportLegForm.Endpoint(
            mode: .flight, place: "JFK", date: october, savedZone: TimeZone(secondsFromGMT: -4 * 3600)!,
            latitude: nil, longitude: nil
        )
        // 没有修改时，保存的时刻不变。
        XCTAssertEqual(endpoint.date, october)

        endpoint.wallTime = try XCTUnwrap(times.parse("2026-12-20T08:00:00Z")).date
        XCTAssertEqual(endpoint.date, times.parse("2026-12-20T08:00:00-05:00")?.date)
        XCTAssertEqual(endpoint.zone.offsetMinutes(at: endpoint.date), -300)
    }

    /// 测试：保存的时差与机场当时的时差不同，或者是火车时，编辑时保留原来的时差。
    func testEditedLegKeepsCustomOffset() throws {
        let date = try XCTUnwrap(TransferTimeFormat().parse("2026-10-20T12:00:00Z")).date
        for (mode, offset) in [(TransportMode.flight, 0), (.train, -4 * 3600)] {
            let endpoint = TransportLegForm.Endpoint(
                mode: mode, place: "JFK", date: date, savedZone: TimeZone(secondsFromGMT: offset)!,
                latitude: nil, longitude: nil
            )
            XCTAssertEqual(endpoint.zone, TimeZone(secondsFromGMT: offset)!)
            XCTAssertEqual(endpoint.date, date)
        }
    }

    // MARK: - 错误文件

    /// 测试：指出每处错误所在的记录；只要有一处错误就不返回内容。
    func testProblemsPointToRecords() throws {
        let file = dotsPoints([row(1_790_572_220), "1790572257,200,1.29,0,18,9,1,0,0,0,0,0,", "abc,103.7,1.29,0,18,9,1,0,0,0,0,0,"])
        XCTAssertThrowsError(try ImportReader.read([file])) { error in
            XCTAssertEqual((error as? ImportFileError)?.problems.compactMap(\.row), [2, 3])
        }
        XCTAssertThrowsError(try ImportReader.read([csv("other.csv", "name,value\na,1\n")]))
        XCTAssertThrowsError(try ImportReader.read([csv("broken.json", "{\"format\":\"vago-export\",")]))
        XCTAssertThrowsError(try ImportReader.read([csv("new.json", "{\"format\":\"vago-export\",\"version\":2}")]))
    }

    /// 测试：少选了同一次导出的文件时给出提示。
    func testMissingFileIsReported() async throws {
        let source = Device(userUuid: user)
        try fill(source)
        let files = try await source.exportFiles().filter { !$0.name.hasSuffix("pt.csv") }
        let bundle = try ImportReader.read(files)
        XCTAssertEqual(bundle.notices.count, 1)
        XCTAssertTrue(bundle.notices[0].contains("pt.csv"))
        XCTAssertTrue(bundle.isIncomplete)
    }

    // MARK: - 地图

    /// 测试：飞行期间的 GPS 点和到访不进入普通路线，没有 GPS 时用虚线连接两端机场。
    func testTransportRoutes() throws {
        var leg = makeFlight(trip: "t")
        let inside = displayPoint("in", .automaticGPS, at: leg.departureAt.addingTimeInterval(600))
        let outside = displayPoint("out", .automaticGPS, at: leg.arrivalAt.addingTimeInterval(600))
        let visit = displayPoint("visit", .visit, at: leg.arrivalAt.addingTimeInterval(700))
        let result = TransportRouteBuilder.build(locations: [inside, outside, visit], legs: [leg])
        XCTAssertEqual(result.routeLocations.map(\.stableKey), ["out"])
        XCTAssertFalse(result.routes[0].inferredLines.isEmpty)

        XCTAssertEqual(TransportRouteBuilder.build(locations: [], legs: [leg]).routes[0].inferredLines.count, 1)
        leg.arrivalLatitude = nil
        leg.arrivalLongitude = nil
        XCTAssertTrue(TransportRouteBuilder.build(locations: [], legs: [leg]).routes[0].inferredLines.isEmpty)
    }

    /// 测试：同一地点的多次到访合并成一个标记。
    func testVisitMarkersMerge() {
        let start = Date(timeIntervalSince1970: 1_790_572_220)
        let markers = FootprintVisitMarker.markers(for: [
            displayPoint("b", .visit, at: start.addingTimeInterval(7200)), displayPoint("a", .visit, at: start),
        ])
        XCTAssertEqual(markers.count, 1)
        XCTAssertEqual(markers[0].visits.map(\.stableKey), ["a", "b"])
    }

    // MARK: - 真实样例和大量数据

    /// 测试：真实 Dots of Life 样例导入 112 个点和 12 次到访。样例不提交到仓库，没有设置目录时跳过。
    func testDotsOfLifeSamples() async throws {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["VAGO_DOL_SAMPLE_DIR"] ?? "")
        try XCTSkipIf(path.isEmpty, "没有设置 VAGO_DOL_SAMPLE_DIR")
        let files = try ["footprints-sample.csv", "visits-markers-sample.json", "flights-sample.csv"].map {
            ImportReader.File(name: $0, data: try Data(contentsOf: URL(filePath: path).appending(path: $0)))
        }
        let device = Device(userUuid: user)
        try device.trips.saveLocal(makeTrip(start: "2026-09-01", end: "2026-12-31"), userUuid: user)
        let plan = try await device.plan(files, ImportOptions(timeZone: singapore), batch: batch)
        XCTAssertEqual(plan.counts, ImportCounts(points: 112, checkins: 0, visits: 12, legs: 0))
        XCTAssertEqual(plan.footprintChanges.additions.count { $0.footprintType == .automaticGPS && $0.speedMps == nil }, 31)
        _ = try await device.write(plan, batch: batch)
        let second = try await device.plan(files, ImportOptions(timeZone: singapore), batch: "second")
        XCTAssertEqual(second.duplicateCount, 124)
        XCTAssertFalse(second.hasChanges)
    }

    /// 测试：2.8 万个点可以一次导入，再次导入全部识别为重复。
    func testLargeTrack() async throws {
        let device = Device(userUuid: user)
        try device.trips.saveLocal(makeTrip(), userUuid: user)
        let file = dotsPoints((0..<28_000).map { row(1_790_524_800 + $0 * 20) })
        let options = ImportOptions(timeZone: singapore)
        let start = Date()
        let plan = try await device.plan([file], options, batch: batch)
        _ = try await device.write(plan, batch: batch)
        print("导入 28000 个点用时 \(Date().timeIntervalSince(start)) 秒")
        XCTAssertEqual(plan.counts.points, 28_000)
        let second = try await device.plan([file], options, batch: "second")
        XCTAssertEqual(second.duplicateCount, 28_000)
    }

    // MARK: - 测试数据

    private func fill(_ device: Device) throws {
        var trip = makeTrip()
        trip.status = TripStatus.ended.rawValue
        try device.trips.saveLocal(trip, userUuid: user)
        try device.trips.saveLocal(ItineraryDay(
            dayDate: trip.startDate, dayIndex: 1, transportation: "地铁", budgetDay: "300.50",
            notes: "第一行，\"引号\"\n第二行",
            spots: [ItinerarySpot(uuid: "s", name: "植物园", address: "路 1 号", category: 0, durationMinutes: 120, notes: nil)]
        ), userUuid: user, tripUuid: trip.uuid)
        try device.trips.saveLocal(makeFlight(trip: trip.uuid), userUuid: user)
        var train = makeFlight(trip: trip.uuid)
        train = TransportLeg(
            uuid: StableIdentifier.hex("train"), tripUuid: trip.uuid, mode: .train, serviceNumber: "G1",
            departurePlace: "北京南", departureAt: train.departureAt, departureUtcOffsetMinutes: 480,
            arrivalPlace: "上海虹桥", arrivalAt: train.arrivalAt, arrivalUtcOffsetMinutes: 480, notes: "备注，逗号"
        )
        try device.trips.saveLocal(train, userUuid: user)
        device.footprints.saveLocal([
            footprint("p1", .automaticGPS, at: 1_790_572_220.125, trip: trip.uuid),
            footprint("p2", .automaticGPS, at: 1_790_572_257, trip: trip.uuid),
            footprint("c1", .manualCheckin, at: 1_790_572_300, trip: trip.uuid),
            footprint("v1", .visit, at: 1_790_572_400, trip: trip.uuid, endedAt: 1_790_573_400),
            footprint("v2", .visit, at: 1_790_574_400, trip: trip.uuid),
        ], userUuid: user)
    }

    private func makeTrip(uuid: String? = nil, start: String = "2026-09-26", end: String = "2026-10-05") -> Trip {
        Trip(
            uuid: uuid ?? StableIdentifier.hex("trip"), title: "新加坡", destination: "新加坡",
            startDate: CalendarDay.day(from: start)!, endDate: CalendarDay.day(from: end)!,
            status: TripStatus.inProgress.rawValue
        )
    }

    private func makeFlight(trip: String) -> TransportLeg {
        let departure = AirportDirectory.airport("PVG")!
        let arrival = AirportDirectory.airport("SIN")!
        return TransportLeg(
            uuid: StableIdentifier.hex("flight"), tripUuid: trip, mode: .flight, carrier: "SIA", serviceNumber: "SQ833",
            departurePlace: departure.code, departureLatitude: departure.latitude, departureLongitude: departure.longitude,
            departureAt: Date(timeIntervalSince1970: 1_790_400_000), departureUtcOffsetMinutes: 480,
            arrivalPlace: arrival.code, arrivalLatitude: arrival.latitude, arrivalLongitude: arrival.longitude,
            arrivalAt: Date(timeIntervalSince1970: 1_790_419_800), arrivalUtcOffsetMinutes: 480,
            price: "1280.5", currency: "CNY"
        )
    }

    private func footprint(
        _ name: String, _ type: TravelFootprintType, at time: TimeInterval, trip: String, endedAt: TimeInterval? = nil
    ) -> TravelFootprint {
        let key = StableIdentifier.footprintKey(name)
        let isPoint = type == .automaticGPS
        return TravelFootprint(
            uuid: key, clientEventUuid: key, tripUuid: trip, footprintType: type, latitude: 1.296866,
            longitude: 103.773103, accuracyM: type == .manualCheckin ? nil : 18, speedMps: isPoint ? 1.882 : nil,
            trackingSegmentUuid: isPoint ? "segment" : nil, locationName: isPoint ? nil : "植物园",
            note: type == .manualCheckin ? "开门早" : nil, occurredAt: Date(timeIntervalSince1970: time),
            endedAt: endedAt.map { Date(timeIntervalSince1970: $0) }, address: type == .visit ? "路 1 号" : nil,
            dataSource: type == .visit ? DataSource.dotsOfLife : DataSource.vago
        )
    }

    private func displayPoint(
        _ key: String, _ kind: FootprintDisplayPoint.FootprintKind, at time: Date
    ) -> FootprintDisplayPoint {
        FootprintDisplayPoint(
            stableKey: key, tripUuid: "t", latitude: 1.296866, longitude: 103.773103, accuracyM: 10, speedMps: nil,
            trackingSegmentUuid: nil, recordedAt: time, kind: kind, locationName: nil, note: nil
        )
    }

    private func row(_ time: Int, speed: String = "1.2") -> String {
        "\(time),103.773103,1.296866,182.775,18,3,\(speed),37.722,47.553,-1.000,0,0,"
    }

    private func dotsPoints(_ rows: [String]) -> ImportReader.File {
        let header = "timestamp,longitude,latitude,heading,accuracy,verticalAccuracy,speed,distance,altitude,course,param1,param2,param3"
        return csv("pt.csv", ([header] + rows).joined(separator: "\n") + "\n")
    }

    private func csv(_ name: String, _ text: String) -> ImportReader.File {
        ImportReader.File(name: name, data: Data(text.utf8))
    }
}
