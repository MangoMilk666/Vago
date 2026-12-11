from datetime import date, datetime
from decimal import Decimal

import pytest
from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.core.exceptions import AppException
from app.models.schemas import StructuredDay, StructuredPlan, StructuredSpot
from app.travel import service
from app.travel.models import ItineraryDay, ItinerarySpot, Plan, Trip
from app.travel.schemas import (
    ItineraryDayUpdateRequest,
    ItinerarySpotRequest,
    PlanCreateRequest,
    TripCreateRequest,
    TripUpdateRequest,
)


@pytest.fixture()
def db_session() -> Session:
    """用内存 SQLite 验证 travel 领域服务，不依赖本地 MySQL。"""
    from app.core.database import Base
    from app.travel import models as _models  # noqa: F401

    engine = create_engine(
        "sqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
        future=True,
    )
    Base.metadata.create_all(engine)
    SessionLocal = sessionmaker(bind=engine, expire_on_commit=False, class_=Session)

    with SessionLocal() as session:
        yield session


def test_trip_crud_is_scoped_by_current_user(db_session: Session):
    """测试：Trip CRUD 必须按当前用户隔离。"""
    trip = service.create_trip(
        db_session,
        "user-a",
        TripCreateRequest(
            title="东京行",
            destination="Tokyo",
            startDate=date(2026, 9, 1),
            endDate=date(2026, 9, 3),
        ),
    )

    updated = service.update_trip(
        db_session,
        "user-a",
        trip.uuid,
        TripUpdateRequest(title="东京秋日行"),
    )

    assert updated.title == "东京秋日行"
    assert updated.status == service.TRIP_STATUS_NOT_STARTED

    with pytest.raises(AppException) as exc_info:
        service.get_trip_detail(db_session, "user-b", trip.uuid)

    assert exc_info.value.code == "FORBIDDEN"


def test_client_created_trip_is_not_duplicated_on_retry(db_session: Session):
    """测试：iOS 用同一个编号重试时只保留一份行程，且不能占用他人或已删除的编号。"""
    payload = TripCreateRequest(
        uuid="0123456789abcdef0123456789abcdef",
        title="离线创建",
        startDate=date(2026, 12, 20),
        endDate=date(2026, 12, 21),
    )

    first = service.create_trip(db_session, "user-a", payload)
    retried = service.create_trip(db_session, "user-a", payload)

    assert first.uuid == retried.uuid == payload.uuid
    assert len(service.list_trips(db_session, "user-a")) == 1
    with pytest.raises(AppException) as other_user:
        service.create_trip(db_session, "user-b", payload)
    assert other_user.value.code == "TRIP_UUID_UNAVAILABLE"

    service.delete_trip(db_session, "user-a", first.uuid)
    with pytest.raises(AppException) as deleted:
        service.create_trip(db_session, "user-a", payload)
    assert deleted.value.code == "TRIP_UUID_UNAVAILABLE"


def test_all_trip_days_only_include_own_trips(db_session: Session):
    """测试：一次读取全部日程时只返回当前用户的行程，并带有更新时间。"""
    for user_uuid in ("user-a", "user-b"):
        service.create_trip(
            db_session,
            user_uuid,
            TripCreateRequest(title=user_uuid, startDate=date(2026, 12, 20), endDate=date(2026, 12, 21)),
        )
    own_trip = service.list_trips(db_session, "user-a")[0]
    service.update_itinerary_day(
        db_session, "user-a", own_trip.uuid, ItineraryDay.REF_TYPE_TRIP, 2,
        ItineraryDayUpdateRequest(notes="看海"),
    )

    result = service.list_all_trip_days(db_session, "user-a")

    assert [item.trip_uuid for item in result] == [own_trip.uuid]
    assert [day.notes for day in result[0].days] == [None, "看海"]
    assert all(day.updated_at is not None for day in result[0].days)


def test_shifted_trip_dates_keep_day_content_and_edit_time(db_session: Session):
    """测试：行程整体后移一天后，日程仍留在原日期，修改时间不变，编辑也写到正确的日期。"""
    trip = service.create_trip(
        db_session,
        "user-a",
        TripCreateRequest(title="改期", startDate=date(2026, 12, 20), endDate=date(2026, 12, 22)),
    )
    edited = service.update_itinerary_day(
        db_session, "user-a", trip.uuid, ItineraryDay.REF_TYPE_TRIP, 2, ItineraryDayUpdateRequest(notes="看海"),
    )
    service.update_trip(
        db_session, "user-a", trip.uuid,
        TripUpdateRequest(startDate=date(2026, 12, 21), endDate=date(2026, 12, 23)),
    )

    db_session.expire_all()
    days = service.get_itinerary_days(db_session, "user-a", trip.uuid, ItineraryDay.REF_TYPE_TRIP)
    db_session.expire_all()
    reread = service.get_itinerary_days(db_session, "user-a", trip.uuid, ItineraryDay.REF_TYPE_TRIP)

    assert [(day.day_index, day.day_date.day, day.notes) for day in days] == [
        (1, 21, "看海"), (2, 22, None), (3, 23, None),
    ]
    assert reread[0].updated_at == edited.updated_at

    updated = service.update_itinerary_day(
        db_session, "user-a", trip.uuid, ItineraryDay.REF_TYPE_TRIP, 1, ItineraryDayUpdateRequest(notes="改去爬山"),
    )
    assert updated.day_date == date(2026, 12, 21)


def test_create_trip_initializes_empty_itinerary_days(db_session: Session):
    """测试：新建正式行程时会在同一事务预创建全部空日程。"""
    trip = service.create_trip(
        db_session,
        "user-a",
        TripCreateRequest(
            title="预初始化日程",
            startDate=date(2026, 9, 26),
            endDate=date(2026, 9, 28),
        ),
    )

    days = db_session.scalars(
        select(ItineraryDay)
        .where(
            ItineraryDay.ref_uuid == trip.uuid,
            ItineraryDay.ref_type == ItineraryDay.REF_TYPE_TRIP,
        )
        .order_by(ItineraryDay.day_index.asc())
    ).all()

    assert [(day.day_date, day.day_index) for day in days] == [
        (date(2026, 9, 26), 1),
        (date(2026, 9, 27), 2),
        (date(2026, 9, 28), 3),
    ]


def test_agent_travel_reads_keep_current_and_history_boundaries(db_session: Session):
    """测试：Agent 当前行程与历史读取只返回各自最小摘要，不隐式加载日程。"""
    current_trip = Trip(
        uuid="current-trip", user_uuid="user-a", title="当前新加坡行", destination="Singapore",
        start_date=date.today(), end_date=date.today(), status=service.TRIP_STATUS_IN_PROGRESS,
        created_at=datetime(2026, 9, 27, 9, 0, 0), updated_at=datetime(2026, 9, 27, 9, 0, 0),
    )
    history_trip = Trip(
        uuid="history-trip", user_uuid="user-a", title="东京旧行", destination="Tokyo",
        start_date=date(2026, 4, 1), end_date=date(2026, 4, 3), status=service.TRIP_STATUS_ENDED,
        created_at=datetime(2026, 4, 1, 9, 0, 0), updated_at=datetime(2026, 4, 3, 9, 0, 0),
    )
    db_session.add_all([current_trip, history_trip])
    db_session.add(ItineraryDay(
        uuid="today-day", ref_uuid=current_trip.uuid, ref_type=ItineraryDay.REF_TYPE_TRIP,
        day_date=date.today(), day_index=1,
    ))
    db_session.add(ItinerarySpot(uuid="today-spot", day_uuid="today-day", name="滨海湾花园", sort_order=0))
    db_session.commit()

    current = service.get_agent_current_active_trip(db_session, "user-a")
    today = service.get_agent_trip_itinerary_by_date(db_session, "user-a", current_trip.uuid, date.today())
    history = service.get_agent_recent_trips(db_session, "user-a")
    ended_history = service.get_agent_recent_ended_trips(db_session, "user-a")

    assert current == {
        "uuid": "current-trip", "title": "当前新加坡行", "destination": "Singapore",
        "startDate": date.today().isoformat(), "endDate": date.today().isoformat(),
        "status": service.TRIP_STATUS_IN_PROGRESS,
    }
    assert today["spots"] == ["滨海湾花园"]
    assert history == [{
        "uuid": "current-trip", "title": "当前新加坡行", "destination": "Singapore",
        "startDate": date.today().isoformat(), "endDate": date.today().isoformat(),
        "status": service.TRIP_STATUS_IN_PROGRESS,
    }, {
        "uuid": "history-trip", "title": "东京旧行", "destination": "Tokyo",
        "startDate": "2026-04-01", "endDate": "2026-04-03", "status": service.TRIP_STATUS_ENDED,
    }]
    assert ended_history == [{
        "uuid": "history-trip", "title": "东京旧行", "destination": "Tokyo",
        "startDate": "2026-04-01", "endDate": "2026-04-03", "status": service.TRIP_STATUS_ENDED,
    }]


def test_trip_status_can_change_independently_and_history_can_be_reopened(db_session: Session):
    """测试：多个行程可独立切换状态，已结束行程可恢复为可编辑状态。"""
    first_trip = service.create_trip(
        db_session,
        "user-a",
        TripCreateRequest(title="东京行", startDate=date(2026, 9, 1), endDate=date(2026, 9, 3)),
    )
    second_trip = service.create_trip(
        db_session,
        "user-a",
        TripCreateRequest(title="大阪行", startDate=date(2026, 10, 1), endDate=date(2026, 10, 3)),
    )

    started = service.start_trip(db_session, "user-a", first_trip.uuid)
    assert started.status == service.TRIP_STATUS_IN_PROGRESS

    also_started = service.start_trip(db_session, "user-a", second_trip.uuid)
    assert also_started.status == service.TRIP_STATUS_IN_PROGRESS
    assert service.get_agent_current_active_trip(db_session, "user-a")["uuid"] == second_trip.uuid

    ended = service.finish_trip(db_session, "user-a", first_trip.uuid)
    assert ended.status == service.TRIP_STATUS_ENDED
    assert service.list_history_trips(db_session, "user-a")[0].uuid == first_trip.uuid

    with pytest.raises(AppException) as update_exc:
        service.update_trip(db_session, "user-a", first_trip.uuid, TripUpdateRequest(title="不应更新"))
    assert update_exc.value.code == "TRIP_ENDED"

    reopened = service.update_trip(
        db_session, "user-a", first_trip.uuid, TripUpdateRequest(status=service.TRIP_STATUS_NOT_STARTED)
    )
    assert reopened.status == service.TRIP_STATUS_NOT_STARTED
    assert service.update_trip(db_session, "user-a", first_trip.uuid, TripUpdateRequest(title="重新编辑")).title == "重新编辑"


def test_legacy_switch_endpoint_does_not_change_other_trip_status(db_session: Session):
    """测试：兼容旧切换入口时只修改目标 Trip，不联动结束其他 Trip。"""
    first_trip = service.create_trip(
        db_session,
        "user-a",
        TripCreateRequest(title="东京行", startDate=date(2026, 9, 1), endDate=date(2026, 9, 3)),
    )
    next_trip = service.create_trip(
        db_session,
        "user-a",
        TripCreateRequest(title="大阪行", startDate=date(2026, 10, 1), endDate=date(2026, 10, 3)),
    )
    service.start_trip(db_session, "user-a", first_trip.uuid)

    switched = service.switch_active_trip(db_session, "user-a", next_trip.uuid)

    assert switched.uuid == next_trip.uuid
    assert switched.status == service.TRIP_STATUS_IN_PROGRESS
    previous = service.get_trip_detail(db_session, "user-a", first_trip.uuid)
    assert previous.status == service.TRIP_STATUS_IN_PROGRESS
    assert service.switch_active_trip(db_session, "user-a", first_trip.uuid).status == service.TRIP_STATUS_IN_PROGRESS


def test_itinerary_initialization_supports_a_trip_longer_than_127_days(db_session: Session):
    """测试：日期范围跨 128 天时，懒初始化仍可创建完整的每日行程序号。"""
    trip = service.create_trip(
        db_session,
        "user-a",
        TripCreateRequest(title="长期旅行", startDate=date(2026, 1, 1), endDate=date(2026, 5, 8)),
    )

    days = service.get_itinerary_days(db_session, "user-a", trip.uuid, ItineraryDay.REF_TYPE_TRIP)

    assert len(days) == 128
    assert days[-1].day_index == 128


def test_plan_convert_copies_itinerary_days_and_spots(db_session: Session):
    """测试：计划转正式行程时应复制每日安排和景点。"""
    plan = service.create_plan(
        db_session,
        "user-a",
        PlanCreateRequest(
            title="京都草稿",
            destination="Kyoto",
            startDate=date(2026, 10, 1),
            endDate=date(2026, 10, 2),
            budget=Decimal("3000.00"),
        ),
    )
    service.update_itinerary_day(
        db_session,
        "user-a",
        plan.uuid,
        ItineraryDay.REF_TYPE_PLAN,
        1,
        ItineraryDayUpdateRequest(
            transportation="JR",
            spots=[
                ItinerarySpotRequest(name="清水寺", category=0, durationMinutes=120),
                ItinerarySpotRequest(name="祇园晚餐", category=1),
            ],
        ),
    )

    trip = service.convert_plan_to_trip(db_session, "user-a", plan.uuid)
    plan_row = db_session.query(Plan).filter(Plan.uuid == plan.uuid).one()
    trip_days = service.get_itinerary_days(
        db_session,
        "user-a",
        trip.uuid,
        ItineraryDay.REF_TYPE_TRIP,
    )

    assert plan_row.status == 1
    assert plan_row.converted_trip_uuid == trip.uuid
    assert len(trip_days) == 2
    assert trip_days[0].transportation == "JR"
    assert [spot.name for spot in trip_days[0].spots] == ["清水寺", "祇园晚餐"]


def test_get_itinerary_days_lazy_initializes_missing_dates(db_session: Session):
    """测试：读取每日行程时应为缺失日期懒初始化空 day。"""
    trip = Trip(
        id=1,
        uuid="trip-uuid",
        user_uuid="user-a",
        title="首尔行",
        start_date=date(2026, 11, 1),
        end_date=date(2026, 11, 3),
        status=1,
        created_at=datetime(2026, 8, 31, 9, 0, 0),
        updated_at=datetime(2026, 8, 31, 9, 0, 0),
    )
    existing_day = ItineraryDay(
        id=1,
        uuid="day-uuid",
        ref_uuid="trip-uuid",
        ref_type=ItineraryDay.REF_TYPE_TRIP,
        day_date=date(2026, 11, 2),
        day_index=99,
        created_at=datetime(2026, 8, 31, 9, 0, 0),
        updated_at=datetime(2026, 8, 31, 9, 0, 0),
    )
    db_session.add_all([trip, existing_day])
    db_session.add(
        ItinerarySpot(
            id=1,
            uuid="spot-uuid",
            day_uuid="day-uuid",
            name="景福宫",
            sort_order=0,
            category=0,
            created_at=datetime(2026, 8, 31, 9, 0, 0),
            updated_at=datetime(2026, 8, 31, 9, 0, 0),
        )
    )
    db_session.commit()

    days = service.get_itinerary_days(db_session, "user-a", "trip-uuid", ItineraryDay.REF_TYPE_TRIP)

    assert [item.day_index for item in days] == [1, 2, 3]
    assert days[1].uuid == "day-uuid"
    assert days[1].spots[0].name == "景福宫"

    # 分支条件：重复读取同一日期范围时，唯一约束与懒初始化逻辑都不能重复创建日程。
    reread_days = service.get_itinerary_days(db_session, "user-a", "trip-uuid", ItineraryDay.REF_TYPE_TRIP)
    assert [item.uuid for item in reread_days] == [item.uuid for item in days]


def test_ai_structured_plan_save_uses_travel_domain(db_session: Session):
    """测试：AI 结构化行程应能直接保存到 FastAPI travel domain。"""
    structured_plan = StructuredPlan(
        title="AI 京都三日",
        destination="Kyoto",
        start_date="2026-10-01",
        end_date="2026-10-03",
        budget=3600,
        days=[
            StructuredDay(
                day_index=1,
                transportation="JR",
                spots=[
                    StructuredSpot(name="清水寺", category=0, duration_minutes=120),
                    StructuredSpot(name="祇园晚餐", category=1),
                ],
            ),
            StructuredDay(day_index=2, day_date="2026-10-02", spots=[]),
        ],
    )

    saved = service.save_structured_plan_as_draft(db_session, "user-ai", structured_plan)
    days = service.get_itinerary_days(db_session, "user-ai", saved.uuid, ItineraryDay.REF_TYPE_PLAN)

    assert saved.type == "plan"
    assert [day.day_index for day in days] == [1, 2, 3]
    assert days[0].day_date == date(2026, 10, 1)
    assert [spot.name for spot in days[0].spots] == ["清水寺", "祇园晚餐"]
