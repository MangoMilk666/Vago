"""交通行程（飞行、火车）领域服务。

交通行程和足迹一样是旅行事实，已结束的行程也可以补录、修改和删除。
"""

from datetime import UTC, date, datetime, timedelta, timezone

from sqlalchemy import select, update
from sqlalchemy.orm import Session

from app.core.exceptions import AppException
from app.travel.models import TransportLeg, Trip, utc_now_naive
from app.travel.schemas import TransportLegRequest, TransportLegResponse

AGENT_MAX_TRANSPORT_LEGS = 20


def list_transport_legs(db: Session, user_uuid: str) -> list[TransportLegResponse]:
    """列出当前用户的全部交通行程，不含已删除行程的记录。"""
    legs = db.scalars(
        select(TransportLeg)
        .join(Trip, Trip.uuid == TransportLeg.trip_uuid)
        .where(
            TransportLeg.user_uuid == user_uuid,
            TransportLeg.deleted_at.is_(None),
            Trip.user_uuid == user_uuid,
            Trip.deleted_at.is_(None),
        )
        .order_by(TransportLeg.departure_at.asc(), TransportLeg.uuid.asc())
    ).all()
    return [TransportLegResponse.model_validate(leg) for leg in legs]


def save_transport_leg(
    db: Session,
    user_uuid: str,
    leg_uuid: str,
    payload: TransportLegRequest,
) -> TransportLegResponse:
    """创建或整条更新交通行程；重复提交相同内容的结果不变。"""
    trip_uuid = db.scalar(
        select(Trip.uuid).where(
            Trip.uuid == payload.trip_uuid,
            Trip.user_uuid == user_uuid,
            Trip.deleted_at.is_(None),
        )
    )
    # 如果行程不存在、已删除或不属于当前用户，统一不说明具体原因。
    if trip_uuid is None:
        raise AppException("行程不存在或无权访问", status_code=404, code="TRIP_NOT_FOUND")

    leg = _find_leg(db, user_uuid, leg_uuid)
    if leg is None:
        leg = TransportLeg(uuid=leg_uuid, user_uuid=user_uuid)
        db.add(leg)
    for field_name, value in payload.model_dump(by_alias=False).items():
        # 数据库统一保存不带时区的 UTC 时间。
        if isinstance(value, datetime):
            value = value.astimezone(UTC).replace(tzinfo=None)
        setattr(leg, field_name, value)
    leg.updated_at = utc_now_naive()
    # 如果这条记录删除过，重新提交表示用户再次导入了它。
    leg.deleted_at = None
    db.commit()
    db.refresh(leg)
    return TransportLegResponse.model_validate(leg)


def delete_transport_leg(db: Session, user_uuid: str, leg_uuid: str) -> None:
    """删除交通行程；记录不存在或已经删除时同样视为成功，客户端可以安全重试。"""
    leg = _find_leg(db, user_uuid, leg_uuid)
    if leg is None or leg.deleted_at is not None:
        return
    leg.deleted_at = utc_now_naive()
    leg.updated_at = leg.deleted_at
    db.commit()


def clear_transport_legs(db: Session, user_uuid: str, modes: set[str]) -> None:
    """删除当前用户指定方式的全部交通行程，由调用方提交事务。"""
    now = utc_now_naive()
    db.execute(
        update(TransportLeg)
        .where(
            TransportLeg.user_uuid == user_uuid,
            TransportLeg.mode.in_(modes),
            TransportLeg.deleted_at.is_(None),
        )
        .values(deleted_at=now, updated_at=now)
    )


def get_agent_transport_legs(db: Session, trip: Trip, day_date: date | None = None) -> list[dict]:
    """读取一份行程的交通摘要，供 Agent 和旅行回忆使用；不包含坐标、座位和价格。"""
    legs = db.scalars(
        select(TransportLeg)
        .where(
            TransportLeg.user_uuid == trip.user_uuid,
            TransportLeg.trip_uuid == trip.uuid,
            TransportLeg.deleted_at.is_(None),
        )
        .order_by(TransportLeg.departure_at.asc(), TransportLeg.uuid.asc())
    ).all()
    summaries = [
        {
            "mode": leg.mode,
            "serviceNumber": leg.service_number,
            "departurePlace": leg.departure_place,
            "departureAt": _local_time(leg.departure_at, leg.departure_utc_offset_minutes),
            "arrivalPlace": leg.arrival_place,
            "arrivalAt": _local_time(leg.arrival_at, leg.arrival_utc_offset_minutes),
        }
        for leg in legs
    ]
    # 如果指定了日期，保留当地日期内出发、到达或整天都在途中的交通。
    if day_date is not None:
        day = day_date.isoformat()
        summaries = [item for item in summaries if item["departureAt"][:10] <= day <= item["arrivalAt"][:10]]
    return summaries[:AGENT_MAX_TRANSPORT_LEGS]


def _find_leg(db: Session, user_uuid: str, leg_uuid: str) -> TransportLeg | None:
    """按用户和客户端编号查找交通行程，包含已删除的记录。"""
    return db.scalar(select(TransportLeg).where(TransportLeg.user_uuid == user_uuid, TransportLeg.uuid == leg_uuid))


def _local_time(value: datetime, offset_minutes: int) -> str:
    """把数据库中的 UTC 时间换成带时差的当地时间文本。"""
    return value.replace(tzinfo=UTC).astimezone(timezone(timedelta(minutes=offset_minutes))).isoformat()
