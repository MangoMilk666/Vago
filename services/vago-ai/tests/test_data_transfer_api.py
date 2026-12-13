from collections.abc import Callable, Generator
from datetime import date

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.api.v1 import api_v1_router
from app.core.database import Base, get_db
from app.core.exceptions import register_exception_handlers
from app.dependencies.auth import get_current_user_uuid
from app.footprints import service as footprint_service
from app.memory import service as memory_service
from app.travel import service as travel_service

USER = "import-user"
OTHER_USER = "other-user"
TRIP = "a" * 32
BATCH = "b" * 32
LEG = "c" * 32
FOOTPRINTS = "/api/v1/footprints"
TRAVEL = "/api/v1/travel"


@pytest.fixture()
def sessions() -> Generator[sessionmaker[Session], None, None]:
    """使用内存 SQLite 和真实数据表。"""
    from app.memory import models as _memory_models  # noqa: F401

    engine = create_engine("sqlite://", connect_args={"check_same_thread": False}, poolclass=StaticPool, future=True)
    Base.metadata.create_all(engine)
    yield sessionmaker(bind=engine, expire_on_commit=False, class_=Session)
    engine.dispose()


@pytest.fixture()
def client_for(sessions: sessionmaker[Session]) -> Callable[[str], TestClient]:
    """按用户创建走真实路由的客户端，多个用户共用一个数据库。"""

    def make(user_uuid: str) -> TestClient:
        app = FastAPI()
        register_exception_handlers(app)
        app.include_router(api_v1_router, prefix="/api/v1")

        def database() -> Generator[Session, None, None]:
            with sessions() as session:
                yield session

        app.dependency_overrides[get_db] = database
        app.dependency_overrides[get_current_user_uuid] = lambda: user_uuid
        return TestClient(app)

    return make


def _create_trip(client: TestClient, **fields: object) -> dict:
    """创建编号固定的行程。"""
    payload = {"uuid": TRIP, "title": "新加坡", "startDate": "2026-09-26", "endDate": "2026-10-05", **fields}
    response = client.post(f"{TRAVEL}/trips", json=payload)
    assert response.status_code == 200, response.text
    return response.json()["data"]


def _visit(**fields: object) -> dict:
    """一次从 Dots of Life 导入的到访。"""
    return {
        "clientEventUuid": "visit-1",
        "locationName": "食堂",
        "address": "肯特岗路 31 号",
        "latitude": 1.298579,
        "longitude": 103.775071,
        "accuracyM": 77.2,
        "startedAt": "2026-09-28T10:26:36Z",
        "dataSource": "DOTS_OF_LIFE",
        "importBatchUuid": BATCH,
        **fields,
    }


def _leg(**fields: object) -> dict:
    """一段从上海飞往新加坡的航班。"""
    return {
        "tripUuid": TRIP,
        "mode": "FLIGHT",
        "carrier": "SIA",
        "serviceNumber": "SQ833",
        "departurePlace": "PVG",
        "departureLatitude": 31.1434,
        "departureLongitude": 121.805,
        "departureAt": "2026-09-26T23:30:00+08:00",
        "departureUtcOffsetMinutes": 480,
        "arrivalPlace": "SIN",
        "arrivalLatitude": 1.35019,
        "arrivalLongitude": 103.994,
        "arrivalAt": "2026-09-27T05:00:00+08:00",
        "arrivalUtcOffsetMinutes": 480,
        "cabinClass": "经济舱",
        "seatNumber": "45A",
        "seatType": "靠窗",
        "aircraftType": "A350",
        "price": "1280.50",
        "currency": "CNY",
        **fields,
    }


def _sync_visits(client: TestClient, *visits: dict):
    return client.post(f"{FOOTPRINTS}/visits/sync", json={"tripUuid": TRIP, "visits": list(visits)})


def test_visits_sync_is_idempotent_and_fills_departure(client_for):
    """测试：重复上传到访不新增记录，并补上原来没有的离开时间。"""
    client = client_for(USER)
    _create_trip(client)
    assert _sync_visits(client, _visit()).json()["data"]["acceptedCount"] == 1
    repeated = _sync_visits(client, _visit(endedAt="2026-09-28T11:08:05Z", locationName="改过的名称")).json()["data"]
    assert (repeated["acceptedCount"], repeated["duplicateCount"]) == (0, 1)

    # 旧客户端不认识到访，默认不返回。
    assert client.get(f"{FOOTPRINTS}/trips/{TRIP}/footprints").json()["data"] == []
    visit = client.get(f"{FOOTPRINTS}/trips/{TRIP}/footprints?includeVisits=true").json()["data"][0]
    assert visit["footprintType"] == "VISIT"
    assert visit["endedAt"] == "2026-09-28T11:08:05Z"
    assert visit["locationName"] == "食堂"
    assert visit["address"] == "肯特岗路 31 号"
    assert visit["dataSource"] == "DOTS_OF_LIFE"


def test_visits_at_same_place_are_all_kept(client_for):
    """测试：多次到访同一地点全部保留，并且不影响附近的 GPS 点。"""
    client = client_for(USER)
    _create_trip(client)
    visits = [_visit(clientEventUuid=f"visit-{day}", startedAt=f"2026-09-{day}T10:00:00Z") for day in (27, 28, 29, 30)]
    assert _sync_visits(client, *visits).json()["data"]["acceptedCount"] == 4
    sample = {"clientUuid": "gps-1", "latitude": 1.298579, "longitude": 103.775071, "recordedAt": "2026-09-28T10:00:00Z"}
    result = client.post(f"{FOOTPRINTS}/location-samples/sync", json={"tripUuid": TRIP, "samples": [sample]})
    assert result.json()["data"]["acceptedCount"] == 1


@pytest.mark.parametrize("fields", [{"endedAt": "2026-09-28T09:00:00Z"}, {"startedAt": "2026-09-28T10:26:36"}])
def test_visit_rejects_invalid_time(client_for, fields):
    """测试：离开早于到达或时间没有时区时拒绝。"""
    client = client_for(USER)
    _create_trip(client)
    assert _sync_visits(client, _visit(**fields)).status_code == 422


def test_visit_rejects_key_used_by_other_footprint(client_for):
    """测试：编号已用于 GPS 点时返回冲突，不把到访当成已保存。"""
    client = client_for(USER)
    _create_trip(client)
    sample = {"clientUuid": "visit-1", "latitude": 1.3, "longitude": 103.8, "recordedAt": "2026-09-28T10:00:00Z"}
    client.post(f"{FOOTPRINTS}/location-samples/sync", json={"tripUuid": TRIP, "samples": [sample]})
    response = _sync_visits(client, _visit())
    assert response.status_code == 409
    assert response.json()["code"] == "VISIT_EVENT_CONFLICT"


def test_delete_import_batch_only_removes_own_batch(client_for):
    """测试：撤销导入只删除当前用户该批次的三类足迹。"""
    client = client_for(USER)
    _create_trip(client)
    _sync_visits(client, _visit())
    samples = [
        {"clientUuid": "gps-old", "latitude": 1.31, "longitude": 103.81, "recordedAt": "2026-09-28T01:00:00Z"},
        {
            "clientUuid": "gps-new", "latitude": 1.32, "longitude": 103.82, "recordedAt": "2026-09-28T02:00:00Z",
            "dataSource": "DOTS_OF_LIFE", "importBatchUuid": BATCH,
        },
    ]
    client.post(f"{FOOTPRINTS}/location-samples/sync", json={"tripUuid": TRIP, "samples": samples})
    client.post(f"{FOOTPRINTS}/checkins/footprint", json={
        "tripUuid": TRIP, "locationName": "植物园", "latitude": 1.33, "longitude": 103.83, "importBatchUuid": BATCH,
    })

    assert client_for(OTHER_USER).delete(f"{FOOTPRINTS}/import-batches/{BATCH}").json()["data"] == 0
    assert client.delete(f"{FOOTPRINTS}/import-batches/{BATCH}").json()["data"] == 3
    assert client.delete(f"{FOOTPRINTS}/import-batches/{BATCH}").json()["data"] == 0
    remaining = client.get(f"{FOOTPRINTS}/trips/{TRIP}/footprints?includeVisits=true").json()["data"]
    assert [item["clientEventUuid"] for item in remaining] == ["gps-old"]


def _checkin(**fields: object) -> dict:
    """一次手动打卡。"""
    return {
        "tripUuid": TRIP, "clientEventUuid": "checkin-1", "locationName": "植物园",
        "latitude": 1.33, "longitude": 103.83, **fields,
    }


def test_delete_checkin_only_removes_own_checkin(client_for):
    """测试：只删除自己的这一条手动打卡，不删除他人的记录、GPS 点和到访；重复删除返回 0。"""
    client, other = client_for(USER), client_for(OTHER_USER)
    _create_trip(client)
    _create_trip(other, uuid="d" * 32)
    sample = {"clientUuid": "gps-1", "latitude": 1.31, "longitude": 103.81, "recordedAt": "2026-09-28T01:00:00Z"}
    client.post(f"{FOOTPRINTS}/location-samples/sync", json={"tripUuid": TRIP, "samples": [sample]})
    _sync_visits(client, _visit())
    client.post(f"{FOOTPRINTS}/checkins/footprint", json=_checkin())
    client.post(f"{FOOTPRINTS}/checkins/footprint", json=_checkin(clientEventUuid="checkin-2", latitude=1.34))
    # 两个用户的编号可以相同，不能删错。
    other.post(f"{FOOTPRINTS}/checkins/footprint", json=_checkin(tripUuid="d" * 32))

    url = f"{FOOTPRINTS}/checkins/client-events"
    assert other.delete(f"{url}/checkin-2").json()["data"] == 0
    for key in ("gps-1", "visit-1", "not-exist"):
        assert client.delete(f"{url}/{key}").json()["data"] == 0
    assert client.delete(f"{url}/checkin-1").json()["data"] == 1
    repeated = client.delete(f"{url}/checkin-1")
    assert (repeated.status_code, repeated.json()["data"]) == (200, 0)

    remaining = client.get(f"{FOOTPRINTS}/trips/{TRIP}/footprints?includeVisits=true").json()["data"]
    assert {item["clientEventUuid"] for item in remaining} == {"gps-1", "visit-1", "checkin-2"}
    assert len(other.get(f"{FOOTPRINTS}/trips/{'d' * 32}/checkins").json()["data"]) == 1


def test_delete_checkin_allows_new_checkin_nearby(client_for):
    """测试：行程已结束时也能删除打卡，删除后可以在 30 米内重新打卡。"""
    client = client_for(USER)
    _create_trip(client)
    client.post(f"{TRAVEL}/trips/{TRIP}/finish")
    url = f"{FOOTPRINTS}/checkins/footprint"
    client.post(url, json=_checkin())
    assert client.post(url, json=_checkin(clientEventUuid="checkin-2")).status_code == 409
    assert client.delete(f"{FOOTPRINTS}/checkins/client-events/checkin-1").json()["data"] == 1
    assert client.post(url, json=_checkin(clientEventUuid="checkin-2")).status_code == 200


def test_delete_checkin_after_trip_is_deleted(client_for):
    """测试：行程已在网页端删除时，仍能删除其中的打卡。"""
    client = client_for(USER)
    _create_trip(client)
    client.post(f"{FOOTPRINTS}/checkins/footprint", json=_checkin())
    client.delete(f"{TRAVEL}/trips/{TRIP}")
    assert client.delete(f"{FOOTPRINTS}/checkins/client-events/checkin-1").json()["data"] == 1


def test_transport_leg_save_update_and_restore(client_for):
    """测试：交通行程可重复提交、整条更新、删除，删除后重新提交会恢复。"""
    client = client_for(USER)
    _create_trip(client)
    first = client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg()).json()["data"]
    assert first["departureAt"] == "2026-09-26T15:30:00.000Z"
    assert first["price"] == "1280.50"
    assert (first["seatType"], first["aircraftType"]) == ("靠窗", "A350")

    updated = client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg(seatNumber=None, notes="延误")).json()["data"]
    assert (updated["seatNumber"], updated["notes"]) == (None, "延误")
    assert len(client.get(f"{TRAVEL}/transport-legs").json()["data"]) == 1

    assert client.delete(f"{TRAVEL}/transport-legs/{LEG}").status_code == 200
    assert client.delete(f"{TRAVEL}/transport-legs/{LEG}").status_code == 200
    assert client.get(f"{TRAVEL}/transport-legs").json()["data"] == []
    client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg())
    assert len(client.get(f"{TRAVEL}/transport-legs").json()["data"]) == 1


def test_transport_leg_allowed_on_ended_trip(client_for):
    """测试：已结束的行程仍可补录火车。"""
    client = client_for(USER)
    _create_trip(client)
    client.post(f"{TRAVEL}/trips/{TRIP}/finish")
    train = _leg(mode="TRAIN", departurePlace="上海虹桥", arrivalPlace="杭州东", aircraftType=None)
    assert client.put(f"{TRAVEL}/transport-legs/{LEG}", json=train).status_code == 200


@pytest.mark.parametrize("fields", [
    {"arrivalAt": "2026-09-26T23:30:00+08:00"},
    {"departureAt": "2026-09-26T23:30:00"},
    {"departureLongitude": None},
    {"currency": None},
    {"currency": "cny"},
    {"mode": "BUS"},
])
def test_transport_leg_rejects_invalid_fields(client_for, fields):
    """测试：时间、坐标、价格或交通方式不合法时拒绝。"""
    client = client_for(USER)
    _create_trip(client)
    assert client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg(**fields)).status_code == 422


def test_transport_leg_is_isolated_by_user(client_for):
    """测试：其他用户不能向这份行程写入，也看不到、删不掉交通行程。"""
    client, other = client_for(USER), client_for(OTHER_USER)
    _create_trip(client)
    client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg())
    assert other.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg()).status_code == 404
    assert other.get(f"{TRAVEL}/transport-legs").json()["data"] == []
    other.delete(f"{TRAVEL}/transport-legs/{LEG}")
    assert len(client.get(f"{TRAVEL}/transport-legs").json()["data"]) == 1


def test_deleted_trip_restored_only_when_requested(client_for):
    """测试：只有带 restoreDeleted 时才恢复自己删除的行程，他人不能借此取得行程。"""
    client = client_for(USER)
    _create_trip(client)
    client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg())
    client.delete(f"{TRAVEL}/trips/{TRIP}")
    assert client.get(f"{TRAVEL}/transport-legs").json()["data"] == []

    payload = {"uuid": TRIP, "title": "新加坡", "startDate": "2026-09-26", "endDate": "2026-10-05"}
    assert client.post(f"{TRAVEL}/trips", json=payload).status_code == 409
    restore = {**payload, "restoreDeleted": True}
    assert client_for(OTHER_USER).post(f"{TRAVEL}/trips", json=restore).status_code == 409
    assert client.post(f"{TRAVEL}/trips", json=restore).json()["data"]["uuid"] == TRIP
    assert len(client.get(f"{TRAVEL}/trips").json()["data"]) == 1
    assert len(client.get(f"{TRAVEL}/transport-legs").json()["data"]) == 1


def _clear(client: TestClient, *kinds: str):
    return client.post("/api/v1/travel-data/clear", json={"kinds": list(kinds)})


def test_clear_all_removes_ended_trip_and_keeps_other_users(client_for):
    """测试：清除行程时一并清除日程、足迹和交通，已结束的行程也清除；恢复同编号行程后旧内容不再出现。"""
    client, other = client_for(USER), client_for(OTHER_USER)
    _create_trip(client)
    _create_trip(other, uuid="d" * 32)
    client.put(f"{TRAVEL}/trips/{TRIP}/days/1", json={"notes": "旧备注", "spots": [{"name": "旧地点"}]})
    client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg())
    other.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg(tripUuid="d" * 32))
    _sync_visits(client, _visit())
    client.post(f"{TRAVEL}/trips/{TRIP}/finish")

    assert _clear(client, "TRIP").status_code == 200
    # 重复清除结果相同，客户端可以安全重试。
    assert _clear(client, "TRIP").status_code == 200
    assert client.get(f"{TRAVEL}/trips").json()["data"] == []
    assert len(other.get(f"{TRAVEL}/trips").json()["data"]) == 1
    assert len(other.get(f"{TRAVEL}/transport-legs").json()["data"]) == 1

    _create_trip(client, restoreDeleted=True)
    days = client.get(f"{TRAVEL}/trips/{TRIP}/days").json()["data"]
    assert len(days) == 10
    assert all(not day["notes"] and not day["spots"] for day in days)
    assert client.get(f"{TRAVEL}/transport-legs").json()["data"] == []
    footprints = client.get(f"{FOOTPRINTS}/trips/{TRIP}/footprints", params={"includeVisits": True})
    assert footprints.json()["data"] == []


def test_clear_only_selected_kinds(client_for):
    """测试：只清除指定类别，行程和其他记录保留；类别为空或不认识时拒绝。"""
    client = client_for(USER)
    _create_trip(client)
    client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg())
    client.put(f"{TRAVEL}/transport-legs/{'e' * 32}", json=_leg(mode="TRAIN"))
    _sync_visits(client, _visit())

    assert _clear(client, "FLIGHT").status_code == 200
    assert [leg["mode"] for leg in client.get(f"{TRAVEL}/transport-legs").json()["data"]] == ["TRAIN"]
    url = f"{FOOTPRINTS}/trips/{TRIP}/footprints"
    assert len(client.get(url, params={"includeVisits": True}).json()["data"]) == 1
    _clear(client, "VISIT")
    assert client.get(url, params={"includeVisits": True}).json()["data"] == []
    assert len(client.get(f"{TRAVEL}/trips").json()["data"]) == 1
    assert _clear(client).status_code == 422
    assert _clear(client, "PLAN").status_code == 422


def test_agent_and_memory_include_visits_and_transport(client_for, sessions):
    """测试：Agent 和回忆能读到到访与交通，但不包含坐标、座位和价格。"""
    client = client_for(USER)
    _create_trip(client)
    _sync_visits(client, _visit(endedAt="2026-09-28T11:08:05Z"))
    client.put(f"{TRAVEL}/transport-legs/{LEG}", json=_leg())
    client.post(f"{TRAVEL}/trips/{TRIP}/start")

    with sessions() as db:
        footprints = footprint_service.get_agent_footprints_by_date_range(
            db, USER, date(2026, 9, 28), date(2026, 9, 28),
        )
        departure_day = travel_service.get_agent_trip_itinerary_by_date(db, USER, TRIP, date(2026, 9, 26))
        later_day = travel_service.get_agent_trip_itinerary_by_date(db, USER, TRIP, date(2026, 9, 28))
    # 只有已结束的行程才能生成回忆。
    client.post(f"{TRAVEL}/trips/{TRIP}/finish")
    with sessions() as db:
        memory =memory_service.refresh_trip_memory(db, USER, TRIP)

    assert footprints["trips"][0]["importedVisits"] == [
        {"locationName": "食堂", "arrivedAt": "2026-09-28T10:26:36", "departedAt": "2026-09-28T11:08:05"},
    ]
    assert footprints["trips"][0]["checkins"] == []
    assert departure_day["transportLegs"] == [{
        "mode": "FLIGHT", "serviceNumber": "SQ833",
        "departurePlace": "PVG", "departureAt": "2026-09-26T23:30:00+08:00",
        "arrivalPlace": "SIN", "arrivalAt": "2026-09-27T05:00:00+08:00",
    }]
    assert later_day["transportLegs"] == []
    assert memory.facts.imported_visits[0].location_name == "食堂"
    assert memory.facts.transport_legs[0].service_number == "SQ833"
    assert memory.facts.checkins == []
