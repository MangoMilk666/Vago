import Foundation
import XCTest
@testable import VagoIOS

/// 连接本机运行的后端，检查导入、同步、恢复和撤销。需要先启动后端并取得验证码：
/// VAGO_LIVE_PHONE、VAGO_LIVE_CODE 是测试账号，VAGO_DOL_SAMPLE_DIR 是 Dots of Life 样例目录。
/// 验证码只能使用一次，每次只运行一个测试；全量替换会清空账号数据，只能使用专门的测试账号。
@MainActor
final class DataTransferLiveTests: XCTestCase {
    /// 一台手机：本机数据库为空，登录同一个账号。
    @MainActor
    private final class Device {
        let trips = LocalTripStore(inMemory: true)
        let footprints = LocalFootprintStore(inMemory: true)
        let context: TripContextStore
        let sync: CloudSyncStore
        let userUuid: String

        init(session: SessionStore) throws {
            userUuid = try XCTUnwrap(session.profile?.uuid)
            context = TripContextStore(store: trips, defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
            sync = CloudSyncStore(trips: trips, footprints: footprints)
            context.load(for: userUuid)
            sync.activate(userUuid: userUuid, session: session, tripContext: context)
        }

        func waitForNetwork() async throws {
            for _ in 0..<50 where !sync.isNetworkAvailable { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertTrue(sync.isNetworkAvailable)
        }

        func syncAll() async {
            await sync.sync()
            XCTAssertNil(sync.syncError)
        }

        func footprintCount(_ tripUuid: String) async throws -> Int {
            try await sync.downloadFootprints(tripUuid: tripUuid)
            return footprints.footprints(userUuid: userUuid, tripUuid: tripUuid).count
        }

        /// 走完选择文件、选择行程和写入，与界面调用的方法相同。
        func importFiles(
            _ urls: [URL], mode: ImportMode = .append, choose: (ImportPlan) -> [String: ImportTripChoice]
        ) async throws -> ImportCounts {
            let store = ImportStore(trips: trips, footprints: footprints)
            await store.open(urls, userUuid: userUuid, sync: sync)
            if mode == .replace {
                store.options.mode = .replace
                // 等待预览按新的方式重新计算。
                for _ in 0..<50 {
                    if case let .preview(plan) = store.phase, plan.replacement != nil { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            guard case let .preview(plan) = store.phase else {
                throw XCTSkip("没有进入预览：\(store.phase) \(store.errorMessage)")
            }
            store.options.choices = choose(plan)
            await store.commit(sync: sync, tripContext: context)
            guard case let .finished(counts) = store.phase else {
                XCTFail("没有完成导入：\(store.errorMessage)")
                return ImportCounts()
            }
            return counts
        }
    }

    /// 测试：导入样例并上传后，另一台手机能取得全部内容；网页端删除行程后能恢复；撤销后两端都不再有导入的足迹。
    func testImportSyncRestoreAndUndo() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let phone = environment["VAGO_LIVE_PHONE"], let code = environment["VAGO_LIVE_CODE"],
              let samples = environment["VAGO_DOL_SAMPLE_DIR"] else {
            throw XCTSkip("没有设置测试账号")
        }
        let session = SessionStore()
        try await session.login(phone: phone, code: code)

        let first = try Device(session: session)
        try await first.waitForNetwork()
        first.sync.setFootprintUploadEnabled(true)
        let urls = ["footprints-sample.csv", "visits-markers-sample.json"].map { URL(filePath: samples).appending(path: $0) }
        let tripUuid = StableIdentifier.hex(UUID())
        let counts = try await first.importFiles(urls) { plan in
            Dictionary(uniqueKeysWithValues: plan.groups.enumerated().map { index, group in
                // 全部记录放入第一组新建的行程。
                (group.id, index == 0 ? .new(uuid: tripUuid, title: "导入测试") : .skip)
            })
        }
        XCTAssertGreaterThan(counts.points, 0)
        XCTAssertGreaterThan(counts.visits, 0)
        let total = counts.points + counts.visits

        // 已结束行程中的日程和交通行程也要能同步，并且状态不变。
        var trip = try XCTUnwrap(first.context.trips.first { $0.uuid == tripUuid })
        trip.status = TripStatus.ended.rawValue
        try first.context.save(trip)
        try first.context.saveDay(
            ItineraryDay(dayDate: trip.startDate, dayIndex: 1, budgetDay: "300.50", notes: "导入测试"), tripUuid: tripUuid
        )
        let departure = try XCTUnwrap(AirportDirectory.airport("PVG"))
        let arrival = try XCTUnwrap(AirportDirectory.airport("SIN"))
        try first.context.saveLeg(TransportLeg(
            uuid: StableIdentifier.hex(UUID()), tripUuid: tripUuid, mode: .flight, serviceNumber: "SQ833",
            departurePlace: "PVG", departureLatitude: departure.latitude, departureLongitude: departure.longitude,
            departureAt: trip.startDate, departureUtcOffsetMinutes: 480, arrivalPlace: "SIN",
            arrivalLatitude: arrival.latitude, arrivalLongitude: arrival.longitude,
            arrivalAt: trip.startDate.addingTimeInterval(19_800), arrivalUtcOffsetMinutes: 480,
            price: "1280.50", currency: "CNY"
        ))
        await first.syncAll()
        XCTAssertEqual(first.footprints.pendingCount(userUuid: first.userUuid), 0)

        let second = try Device(session: session)
        try await second.waitForNetwork()
        await second.syncAll()
        let copy = try XCTUnwrap(second.context.trips.first { $0.uuid == tripUuid })
        XCTAssertEqual(copy.status, TripStatus.ended.rawValue)
        XCTAssertEqual(try second.context.days(for: copy).first?.budgetDay, "300.50")
        XCTAssertEqual(second.context.transportLegs(tripUuid: tripUuid).first?.price, "1280.50")
        var count = try await second.footprintCount(tripUuid)
        XCTAssertEqual(count, total)

        // 导出后在服务端删除行程，再导入同一份文件。
        let content = ExportContent(
            userUuid: first.userUuid, trips: [(trip, try first.context.days(for: trip))],
            legs: first.context.transportLegs(tripUuid: tripUuid),
            footprints: try await first.footprints.exportFootprints(userUuid: first.userUuid, tripUuids: [tripUuid]),
            includesPoints: true
        )
        let files = try ExportBuilder.write(ExportBuilder.files(for: content))
        // 服务端不允许删除已结束的行程，先改回进行中。
        trip.status = TripStatus.inProgress.rawValue
        try first.context.save(trip)
        await first.syncAll()
        try await APIClient().requestWithoutResponse(
            path: "travel/trips/\(tripUuid)", method: "DELETE", body: [String: String](), tokenProvider: session
        )
        await first.syncAll()
        XCTAssertTrue(first.context.removedOnServerUuids.contains(tripUuid))
        _ = try await first.importFiles(files) { _ in [:] }
        await first.syncAll()
        XCTAssertFalse(first.context.removedOnServerUuids.contains(tripUuid))
        let third = try Device(session: session)
        try await third.waitForNetwork()
        await third.syncAll()
        XCTAssertEqual(third.context.trips.first { $0.uuid == tripUuid }?.status, TripStatus.inProgress.rawValue)
        XCTAssertEqual(third.context.transportLegs(tripUuid: tripUuid).count, 1)
        count = try await third.footprintCount(tripUuid)
        XCTAssertEqual(count, total)

        // 撤销第一次导入，服务端和本机的足迹都要删除，行程和手动添加的航班保留。
        let record = try XCTUnwrap(first.trips.importRecords(userUuid: first.userUuid).last)
        try await ImportStore(trips: first.trips, footprints: first.footprints).undo(
            record, userUuid: first.userUuid, sync: first.sync, tripContext: first.context
        )
        await first.syncAll()
        count = try await first.footprintCount(tripUuid)
        XCTAssertEqual(count, 0)
        let fourth = try Device(session: session)
        try await fourth.waitForNetwork()
        await fourth.syncAll()
        count = try await fourth.footprintCount(tripUuid)
        XCTAssertEqual(count, 0)
        XCTAssertEqual(fourth.context.transportLegs(tripUuid: tripUuid).count, 1)

        // 删除航班后服务端也删除。
        try first.context.deleteLeg(uuid: XCTUnwrap(first.context.transportLegs(tripUuid: tripUuid).first).uuid)
        await first.syncAll()
        await fourth.syncAll()
        XCTAssertTrue(fourth.context.transportLegs(tripUuid: tripUuid).isEmpty)
        for device in [first, second, third, fourth] { device.sync.deactivate() }
    }

    /// 测试：关闭上传后仍能删除云端的打卡，删除后可在原处重新打卡；另一台手机保留原有内容，修改后不反复报错。
    func testDeleteCheckinOnServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let phone = environment["VAGO_LIVE_PHONE"], let code = environment["VAGO_LIVE_CODE"] else {
            throw XCTSkip("没有设置测试账号")
        }
        let session = SessionStore()
        try await session.login(phone: phone, code: code)
        let first = try Device(session: session)
        try await first.waitForNetwork()
        first.sync.setFootprintUploadEnabled(true)
        let trip = Trip(
            uuid: StableIdentifier.hex(UUID()), title: "删除打卡测试", destination: nil,
            startDate: CalendarDay.day(from: "2026-09-26")!, endDate: CalendarDay.day(from: "2026-09-28")!,
            status: TripStatus.inProgress.rawValue
        )
        try first.context.save(trip)
        func checkin(_ name: String) -> TravelFootprint {
            .local(
                tripUuid: trip.uuid, kind: .manualCheckin, latitude: 1.3, longitude: 103.8,
                trackingSegmentUuid: nil, locationName: name, occurredAt: trip.startDate
            )
        }
        let deleted = checkin("要删除")
        first.footprints.saveLocal([deleted], userUuid: first.userUuid)
        await first.syncAll()
        XCTAssertEqual(first.footprints.pendingCount(userUuid: first.userUuid), 0)
        let second = try Device(session: session)
        try await second.waitForNetwork()
        await second.syncAll()
        var count = try await second.footprintCount(trip.uuid)
        XCTAssertEqual(count, 1)

        first.sync.setFootprintUploadEnabled(false)
        try first.footprints.deleteCheckin(key: deleted.clientEventUuid, userUuid: first.userUuid)
        await first.syncAll()
        XCTAssertTrue(try first.footprints.pendingCheckinDeletions(userUuid: first.userUuid).isEmpty)
        count = try await first.footprintCount(trip.uuid)
        XCTAssertEqual(count, 0)

        second.sync.setFootprintUploadEnabled(true)
        second.footprints.updateCheckin(
            key: deleted.clientEventUuid, userUuid: second.userUuid, locationName: "另一台手机改名", note: nil
        )
        await second.syncAll()
        XCTAssertEqual(second.footprints.pendingCount(userUuid: second.userUuid), 0)
        XCTAssertEqual(
            second.footprints.manualCheckins(userUuid: second.userUuid, tripUuid: trip.uuid).map(\.locationName),
            ["另一台手机改名"]
        )

        // 同一轮同步中先删除旧打卡，再上传原处的新打卡。
        first.sync.setFootprintUploadEnabled(true)
        let replaced = checkin("第二次打卡")
        first.footprints.saveLocal([replaced], userUuid: first.userUuid)
        await first.syncAll()
        try first.footprints.deleteCheckin(key: replaced.clientEventUuid, userUuid: first.userUuid)
        first.footprints.saveLocal([checkin("第三次打卡")], userUuid: first.userUuid)
        await first.syncAll()
        let third = try Device(session: session)
        try await third.waitForNetwork()
        await third.syncAll()
        count = try await third.footprintCount(trip.uuid)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(
            third.footprints.manualCheckins(userUuid: third.userUuid, tripUuid: trip.uuid).map(\.locationName),
            ["第三次打卡"]
        )
        for device in [first, second, third] { device.sync.deactivate() }
    }

    /// 测试：全量替换后，云端和另一台手机都只剩文件内容，包括修改已结束的行程和删除后来新建的行程。
    func testReplaceAllOnServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let phone = environment["VAGO_LIVE_PHONE"], let code = environment["VAGO_LIVE_CODE"] else {
            throw XCTSkip("没有设置测试账号")
        }
        let session = SessionStore()
        try await session.login(phone: phone, code: code)
        let first = try Device(session: session)
        try await first.waitForNetwork()
        first.sync.setFootprintUploadEnabled(true)

        let trip = Trip(
            uuid: StableIdentifier.hex(UUID()), title: "原名称", destination: nil,
            startDate: CalendarDay.day(from: "2026-09-26")!, endDate: CalendarDay.day(from: "2026-09-28")!,
            status: TripStatus.ended.rawValue
        )
        try first.context.save(trip)
        try first.context.saveDay(ItineraryDay(dayDate: trip.startDate, dayIndex: 1, notes: "原备注"), tripUuid: trip.uuid)
        func point(_ offset: TimeInterval, trip: Trip) -> TravelFootprint {
            let key = UUID().uuidString.lowercased()
            return TravelFootprint(
                uuid: key, clientEventUuid: key, tripUuid: trip.uuid, footprintType: .automaticGPS,
                latitude: 1.3, longitude: 103.8, accuracyM: 5, speedMps: 1, trackingSegmentUuid: nil,
                locationName: nil, note: nil, occurredAt: trip.startDate.addingTimeInterval(offset)
            )
        }
        first.footprints.saveLocal([point(0, trip: trip), point(60, trip: trip)], userUuid: first.userUuid)
        await first.syncAll()
        let content = ExportContent(
            userUuid: first.userUuid, trips: [(trip, try first.context.days(for: trip))], legs: [],
            footprints: try await first.footprints.exportFootprints(userUuid: first.userUuid, tripUuids: [trip.uuid]),
            includesPoints: true
        )
        let files = try ExportBuilder.write(ExportBuilder.files(for: content))

        // 导出后修改原行程，并新建一份有足迹的行程，全部上传。
        var edited = trip
        edited.title = "改过的名称"
        try first.context.save(edited)
        try first.context.saveDay(
            ItineraryDay(dayDate: trip.endDate, dayIndex: 3, notes: "导出后新增"), tripUuid: trip.uuid
        )
        var extra = trip
        extra = Trip(
            uuid: StableIdentifier.hex(UUID()), title: "后来新建", destination: nil,
            startDate: trip.startDate, endDate: trip.endDate, status: TripStatus.inProgress.rawValue
        )
        try first.context.save(extra)
        first.footprints.saveLocal([point(120, trip: trip), point(180, trip: extra)], userUuid: first.userUuid)
        await first.syncAll()

        let counts = try await first.importFiles(files, mode: .replace) { _ in [:] }
        XCTAssertEqual(counts.points, 2)
        await first.syncAll()
        XCTAssertEqual(first.footprints.pendingCount(userUuid: first.userUuid), 0)

        let second = try Device(session: session)
        try await second.waitForNetwork()
        await second.syncAll()
        for device in [first, second] {
            XCTAssertEqual(device.context.trips.map(\.title), ["原名称"])
            XCTAssertEqual(device.context.trips.first?.status, TripStatus.ended.rawValue)
            XCTAssertEqual(try device.context.days(for: trip).map(\.notes), ["原备注", nil, nil])
            let count = try await device.footprintCount(trip.uuid)
            XCTAssertEqual(count, 2)
            device.sync.deactivate()
        }
    }
}
