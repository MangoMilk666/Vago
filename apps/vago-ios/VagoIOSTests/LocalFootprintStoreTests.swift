import Foundation
import SwiftData
import XCTest
@testable import VagoIOS

@MainActor
final class LocalFootprintStoreTests: XCTestCase {
    private let user = "user-a"
    private let trip = "trip-a"

    /// 测试：重新打开数据库后足迹仍在，并且只对所属账号可见。
    func testFootprintsSurviveReopenAndRemainUserIsolated() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vago-footprints-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let databaseURL = directory.appendingPathComponent("footprints.store")
        let footprint = checkin()

        var firstStore: LocalFootprintStore? = LocalFootprintStore(storeURL: databaseURL)
        firstStore?.saveLocal([footprint], userUuid: user)
        XCTAssertNil(firstStore?.persistenceError)
        firstStore = nil

        var restoredStore: LocalFootprintStore? = LocalFootprintStore(storeURL: databaseURL)
        let restored = try XCTUnwrap(restoredStore?.footprints(userUuid: user, tripUuid: trip).first)
        XCTAssertEqual(restored.footprint.clientEventUuid, footprint.clientEventUuid)
        XCTAssertTrue(restored.isPendingUpload)
        XCTAssertEqual(restoredStore?.hasFootprints(userUuid: "user-b", tripUuid: trip), false)
        restoredStore = nil
        try FileManager.default.removeItem(at: directory)
    }

    /// 测试：服务端没有返回某条足迹时，本机记录不会被删除。
    func testRemoteSnapshotNeverDeletesLocalFootprints() {
        let store = LocalFootprintStore(inMemory: true)
        let uploaded = checkin(name: "已上传")
        store.saveLocal([uploaded], userUuid: user)
        store.markUploaded(store.pendingUploads(userUuid: user))

        store.mergeRemote([], userUuid: user, tripUuid: trip)

        XCTAssertEqual(store.footprints(userUuid: user, tripUuid: trip).map(\.locationName), ["已上传"])
        XCTAssertEqual(store.pendingCount(userUuid: user), 0)
    }

    /// 测试：服务端足迹补充到本机，大小写不同的编号视为同一条，更新后的文字也会写入。
    func testRemoteFootprintsAreAddedOnceAndUpdated() {
        let store = LocalFootprintStore(inMemory: true)
        let local = checkin(name: "旧名称")
        store.saveLocal([local], userUuid: user)
        let uppercase = remote(of: local, name: "旧名称", event: local.clientEventUuid.uppercased())
        let other = remote(of: checkin(), name: "换手机前的打卡")
        store.mergeRemote([uppercase, other], userUuid: user, tripUuid: trip)
        XCTAssertEqual(store.pendingCount(userUuid: user), 0)

        store.mergeRemote([remote(of: local, name: "新名称"), other], userUuid: user, tripUuid: trip)

        let names = store.footprints(userUuid: user, tripUuid: trip).compactMap(\.locationName)
        XCTAssertEqual(Set(names), ["新名称", "换手机前的打卡"])
        XCTAssertEqual(names.count, 2)
    }

    /// 测试：上传过的打卡在本机修改后，服务端旧内容不会覆盖它，并保留服务端编号供更新时使用。
    func testLocalCheckinEditIsKeptUntilUploaded() throws {
        let store = LocalFootprintStore(inMemory: true)
        let original = remote(of: checkin(), name: "旧名称")
        store.mergeRemote([original], userUuid: user, tripUuid: trip)

        store.updateCheckin(key: original.clientEventUuid, userUuid: user, locationName: "新名称", note: nil)
        store.mergeRemote([original], userUuid: user, tripUuid: trip)

        let edited = try XCTUnwrap(store.pendingUploads(userUuid: user).first)
        XCTAssertEqual(edited.locationName, "新名称")
        XCTAssertEqual(edited.serverUuid, original.uuid)

        store.mergeRemote([remote(of: original, name: "新名称", note: "")], userUuid: user, tripUuid: trip)
        XCTAssertEqual(store.pendingCount(userUuid: user), 0)
    }

    /// 测试：旧版本存在 UserDefaults 的待传 GPS 点移入数据库，原数据随后清除。
    func testLegacyPendingSamplesAreImported() throws {
        let suite = "vago-legacy-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "vago.location.pending.\(user)"
        let sample = PendingLocationSample(
            clientUuid: UUID(), tripUuid: trip, latitude: 1.3, longitude: 103.8,
            accuracyM: 8, speedMps: 1, trackingSegmentUuid: "segment-a", recordedAt: Date(timeIntervalSince1970: 1_000)
        )
        defaults.set(try JSONEncoder().encode([sample]), forKey: key)
        let store = LocalFootprintStore(inMemory: true)

        store.importLegacySamples(userUuid: user, defaults: defaults)

        let record = try XCTUnwrap(store.pendingUploads(userUuid: user).first)
        XCTAssertEqual(record.clientEventUuid, sample.clientUuid.uuidString.lowercased())
        XCTAssertEqual(LocationSampleUpload(footprint: record.footprint).clientUuid, sample.clientUuid.uuidString)
        XCTAssertNil(defaults.data(forKey: key))
    }

    /// 测试：服务端返回的内容与本机完全相同时，不要求地图重新读取。
    func testUnchangedRemoteSnapshotDoesNotReloadMap() {
        let store = LocalFootprintStore(inMemory: true)
        let local = checkin(name: "已上传")
        store.mergeRemote([remote(of: local, name: "已上传")], userUuid: user, tripUuid: trip)
        var changeCount = 0
        let subscription = store.changes.sink { _ in changeCount += 1 }

        store.mergeRemote([remote(of: local, name: "已上传")], userUuid: user, tripUuid: trip)
        XCTAssertEqual(changeCount, 0)
        store.mergeRemote([remote(of: local, name: "网页端改名")], userUuid: user, tripUuid: trip)
        XCTAssertEqual(changeCount, 1)
        subscription.cancel()
    }

    // MARK: - 删除打卡

    /// 测试：只删除指定的打卡，并记下编号等待服务端删除；其他打卡、GPS 点和其他账号不变。
    func testDeleteCheckinOnlyRemovesOne() throws {
        let store = LocalFootprintStore(inMemory: true)
        let deleted = checkin(name: "要删除")
        let point = TravelFootprint.local(
            tripUuid: trip, kind: .automaticGPS, latitude: 1.3, longitude: 103.8,
            trackingSegmentUuid: "segment-a", occurredAt: Date(timeIntervalSince1970: 900)
        )
        store.saveLocal([deleted, checkin(name: "保留", second: 2_000), point], userUuid: user)
        store.saveLocal([deleted], userUuid: "user-b")
        var requestCount = 0
        let subscription = store.checkinDeletions.sink { requestCount += 1 }

        try store.deleteCheckin(key: point.clientEventUuid, userUuid: user)
        XCTAssertEqual(requestCount, 0)
        try store.deleteCheckin(key: deleted.clientEventUuid.uppercased(), userUuid: user)
        // 重复删除没有效果。
        try store.deleteCheckin(key: deleted.clientEventUuid, userUuid: user)

        XCTAssertEqual(requestCount, 1)
        XCTAssertEqual(store.footprints(userUuid: user, tripUuid: trip).map(\.locationName), [nil, "保留"])
        XCTAssertNil(store.pendingCheckin(clientEventUuid: deleted.clientEventUuid, userUuid: user))
        XCTAssertEqual(try store.pendingCheckinDeletions(userUuid: user), [deleted.clientEventUuid])
        XCTAssertEqual(store.manualCheckins(userUuid: "user-b", tripUuid: trip).count, 1)
        XCTAssertTrue(try store.pendingCheckinDeletions(userUuid: "user-b").isEmpty)
        subscription.cancel()
    }

    /// 测试：删除后重新打开 App，服务端返回的旧副本不会写回；服务端删除成功后才清除删除记录。
    func testDeletedCheckinIsNotRestoredAfterReopen() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vago-deletion-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let databaseURL = directory.appendingPathComponent("footprints.store")
        let original = remote(of: checkin(), name: "已上传")

        var firstStore: LocalFootprintStore? = LocalFootprintStore(storeURL: databaseURL)
        firstStore?.mergeRemote([original], userUuid: user, tripUuid: trip)
        try firstStore?.deleteCheckin(key: original.clientEventUuid, userUuid: user)
        firstStore = nil

        var store: LocalFootprintStore? = LocalFootprintStore(storeURL: databaseURL)
        let uppercase = remote(of: original, name: "已上传", event: original.clientEventUuid.uppercased())
        store?.mergeRemote([uppercase, remote(of: checkin(), name: "其他打卡")], userUuid: user, tripUuid: trip)
        XCTAssertEqual(store?.footprints(userUuid: user, tripUuid: trip).map(\.locationName), ["其他打卡"])
        XCTAssertEqual(try store?.pendingCheckinDeletions(userUuid: user), [original.clientEventUuid])

        try store?.confirmCheckinDeletion(clientEventUuid: original.clientEventUuid, userUuid: user)
        XCTAssertEqual(try store?.pendingCheckinDeletions(userUuid: user), [])
        store = nil
        try FileManager.default.removeItem(at: directory)
    }

    /// 测试：下载开始后才完成云端删除时，较晚返回的旧内容也不会写回。
    func testLateDownloadDoesNotRestoreDeletedCheckin() throws {
        let store = LocalFootprintStore(inMemory: true)
        let original = remote(of: checkin(), name: "已上传")
        store.mergeRemote([original], userUuid: user, tripUuid: trip)
        try store.deleteCheckin(key: original.clientEventUuid, userUuid: user)
        try store.confirmCheckinDeletion(clientEventUuid: original.clientEventUuid, userUuid: user)

        store.mergeRemote([original], userUuid: user, tripUuid: trip)
        XCTAssertFalse(store.hasFootprints(userUuid: user, tripUuid: trip))
    }

    /// 测试：没有删除记录表的旧数据库可以直接打开，原有足迹完整，并且能够删除打卡。
    func testOldDatabaseIsUpgraded() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("vago-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let databaseURL = directory.appendingPathComponent("footprints.store")
        let first = checkin(name: "第一个")
        var oldContainer: ModelContainer? = try ModelContainer(
            for: LocalFootprintRecord.self, configurations: ModelConfiguration(url: databaseURL)
        )
        for footprint in [first, checkin(name: "第二个", second: 2_000)] {
            oldContainer?.mainContext.insert(
                LocalFootprintRecord(userUuid: user, footprint: footprint, isPendingUpload: true)
            )
        }
        try oldContainer?.mainContext.save()
        oldContainer = nil

        var store: LocalFootprintStore? = LocalFootprintStore(storeURL: databaseURL)
        XCTAssertNil(store?.persistenceError)
        XCTAssertEqual(store?.footprints(userUuid: user, tripUuid: trip).map(\.locationName), ["第一个", "第二个"])
        try store?.deleteCheckin(key: first.clientEventUuid, userUuid: user)
        XCTAssertEqual(store?.footprints(userUuid: user, tripUuid: trip).map(\.locationName), ["第二个"])
        store = nil
        try FileManager.default.removeItem(at: directory)
    }

    private func checkin(name: String = "离线打卡", second: TimeInterval = 1_000) -> TravelFootprint {
        .local(
            tripUuid: trip, kind: .manualCheckin, latitude: 1.3, longitude: 103.8,
            trackingSegmentUuid: "segment-a", locationName: name, occurredAt: Date(timeIntervalSince1970: second)
        )
    }

    private func remote(
        of footprint: TravelFootprint, name: String, note: String? = nil, event: String? = nil
    ) -> TravelFootprint {
        TravelFootprint(
            uuid: "server-\(footprint.clientEventUuid)", clientEventUuid: event ?? footprint.clientEventUuid,
            tripUuid: footprint.tripUuid, footprintType: footprint.footprintType,
            latitude: footprint.latitude, longitude: footprint.longitude, accuracyM: nil, speedMps: nil,
            trackingSegmentUuid: footprint.trackingSegmentUuid, locationName: name, note: note,
            occurredAt: footprint.occurredAt
        )
    }
}
