import Foundation
import XCTest
@testable import VagoIOS

@MainActor
final class LocalTripStoreTests: XCTestCase {
    private let user = "user-a"

    /// 测试：离线创建的行程待上传，按日期列出空日程，并且只对所属账号可见。
    func testOfflineTripIsPendingAndListsEveryDay() throws {
        let store = LocalTripStore(inMemory: true)
        let trip = makeTrip()

        try store.saveLocal(trip, userUuid: user)

        let record = try XCTUnwrap(store.tripsToUpload(userUuid: user).first)
        XCTAssertFalse(record.isOnServer)
        XCTAssertEqual(try store.days(userUuid: user, trip: trip).map(\.dayIndex), [1, 2, 3])
        XCTAssertTrue(try store.trips(userUuid: "user-b").isEmpty)
    }

    /// 测试：两边都改过行程时，保留修改时间较晚的一份。
    func testLaterTripEditWins() throws {
        let store = LocalTripStore(inMemory: true)
        var trip = makeTrip(updatedAt: date(100))
        try merge([trip], into: store)
        trip.title = "手机修改"
        try store.saveLocal(trip, userUuid: user, now: date(200))

        try merge([makeTrip(title: "网页较早修改", updatedAt: date(150))], into: store)
        XCTAssertEqual(try store.trips(userUuid: user).first?.title, "手机修改")
        XCTAssertEqual(try store.tripsToUpload(userUuid: user).count, 1)

        try merge([makeTrip(title: "网页较晚修改", updatedAt: date(300))], into: store)
        XCTAssertEqual(try store.trips(userUuid: user).first?.title, "网页较晚修改")
        XCTAssertTrue(try store.tripsToUpload(userUuid: user).isEmpty)
    }

    /// 测试：新行程上传成功但没收到响应时，服务端较晚的时间不会覆盖本机内容。
    func testLostCreateResponseKeepsLocalTrip() throws {
        let store = LocalTripStore(inMemory: true)
        var trip = makeTrip()
        trip.status = TripStatus.inProgress.rawValue
        try store.saveLocal(trip, userUuid: user, now: date(100))

        try merge([makeTrip(updatedAt: date(200))], into: store)

        let record = try XCTUnwrap(store.tripsToUpload(userUuid: user).first)
        XCTAssertTrue(record.isOnServer)
        XCTAssertEqual(record.status, TripStatus.inProgress.rawValue)
    }

    /// 测试：网页端删除行程后，本机有足迹的保留并停止上传，没有足迹的移除。
    func testTripDeletedOnWebIsKeptOnlyWithFootprints() throws {
        let store = LocalTripStore(inMemory: true)
        let kept = makeTrip(uuid: "kept", updatedAt: date(100))
        let removed = makeTrip(uuid: "removed", updatedAt: date(100))
        try merge([kept, removed], into: store)
        try store.saveLocal(kept, userUuid: user, now: date(200))

        try store.mergeRemote([], userUuid: user) { $0 == "kept" }

        let records = try store.trips(userUuid: user)
        XCTAssertEqual(records.map(\.uuid), ["kept"])
        XCTAssertTrue(records[0].isRemovedOnServer)
        XCTAssertTrue(try store.tripsToUpload(userUuid: user).isEmpty)
    }

    /// 测试：服务端自动创建的空日程不会覆盖手机离线编辑的内容，网页端较晚的编辑则会写入。
    func testEmptyRemoteDayDoesNotReplaceOfflineEdit() throws {
        let store = LocalTripStore(inMemory: true)
        let trip = makeTrip()
        try store.saveLocal(trip, userUuid: user, now: date(100))
        var day = try store.days(userUuid: user, trip: trip)[1]
        day.notes = "看海"
        day.spots = [.new()]
        try store.saveLocal(day, userUuid: user, tripUuid: trip.uuid, now: date(100))

        let empty = ItineraryDay(dayDate: day.dayDate, dayIndex: 2, updatedAt: date(200))
        try store.mergeRemote([empty], userUuid: user, tripUuid: trip.uuid)
        XCTAssertEqual(try store.daysToUpload(userUuid: user, trip: trip).map(\.notes), ["看海"])

        let webEdit = ItineraryDay(dayDate: day.dayDate, dayIndex: 2, notes: "改去爬山", updatedAt: date(300))
        try store.mergeRemote([webEdit], userUuid: user, tripUuid: trip.uuid)
        XCTAssertEqual(try store.days(userUuid: user, trip: trip)[1].notes, "改去爬山")
        XCTAssertTrue(try store.daysToUpload(userUuid: user, trip: trip).isEmpty)
    }

    /// 测试：上传期间又修改的日程继续等待上传。
    func testDayEditedDuringUploadStaysPending() throws {
        let store = LocalTripStore(inMemory: true)
        let trip = makeTrip()
        try store.saveLocal(trip, userUuid: user)
        var day = try store.days(userUuid: user, trip: trip)[0]
        day.notes = "第一次"
        try store.saveLocal(day, userUuid: user, tripUuid: trip.uuid, now: date(100))
        let uploading = try XCTUnwrap(store.daysToUpload(userUuid: user, trip: trip).first)
        day.notes = "第二次"
        try store.saveLocal(day, userUuid: user, tripUuid: trip.uuid, now: date(110))

        var response = uploading
        response.updatedAt = date(120)
        try store.confirmUpload(of: uploading, remote: response, userUuid: user, tripUuid: trip.uuid)

        let latest = try XCTUnwrap(store.daysToUpload(userUuid: user, trip: trip).first)
        XCTAssertEqual(latest.notes, "第二次")
        try store.confirmUpload(of: latest, remote: latest, userUuid: user, tripUuid: trip.uuid)
        XCTAssertTrue(try store.daysToUpload(userUuid: user, trip: trip).isEmpty)
    }

    /// 测试：行程日期改变后，日程内容留在原来的日期上。
    func testDayContentStaysOnItsDateAfterTripShift() throws {
        let store = LocalTripStore(inMemory: true)
        var trip = makeTrip()
        var day = try store.days(userUuid: user, trip: trip)[1]
        day.notes = "看海"
        try store.saveLocal(day, userUuid: user, tripUuid: trip.uuid)

        trip.startDate = day.dayDate

        XCTAssertEqual(try store.days(userUuid: user, trip: trip).map(\.notes), ["看海", nil])
    }

    /// 测试：清空的内容在请求中写成 null，预算不写入请求，避免覆盖网页端填写的预算。
    func testDayRequestWritesNullForClearedText() throws {
        let request = ItineraryDayUpdateRequest(day: ItineraryDay(dayDate: date(0), dayIndex: 1, notes: "备注"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])

        XCTAssertTrue(json["transportation"] is NSNull)
        XCTAssertEqual(json["notes"] as? String, "备注")
        XCTAssertNil(json["budgetDay"])
    }

    /// 测试：日期选择器的本地日期与行程日期相互换算后，年月日不变。
    func testPickerDateRoundTripKeepsCalendarDay() {
        let day = date(1_797_724_800)
        XCTAssertEqual(CalendarDay.day(fromPicker: CalendarDay.pickerDate(from: day)), day)
        XCTAssertEqual(CalendarDay.string(from: day), "2026-12-20")
    }

    private func merge(_ trips: [Trip], into store: LocalTripStore) throws {
        try store.mergeRemote(trips, userUuid: user) { _ in false }
    }

    private func makeTrip(uuid: String = "trip-a", title: String = "海边", updatedAt: Date? = nil) -> Trip {
        Trip(
            uuid: uuid, title: title, destination: nil,
            startDate: date(1_797_724_800), endDate: date(1_797_897_600),
            status: TripStatus.notStarted.rawValue, createdAt: updatedAt, updatedAt: updatedAt
        )
    }

    private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
}
