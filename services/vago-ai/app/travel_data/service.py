"""跨行程与足迹的数据清除，供 iOS 全量替换导入使用。"""

from sqlalchemy.orm import Session

from app.footprints.service import clear_footprints
from app.travel.service import clear_trips
from app.travel.transport_service import clear_transport_legs
from app.travel_data.schemas import TravelDataKind


def clear_travel_data(db: Session, user_uuid: str, kinds: set[TravelDataKind]) -> None:
    """清除当前用户指定类别的数据；全部成功才提交，重复调用结果相同。"""
    # 如果清除行程，属于行程的足迹和交通行程也不能保留。
    if TravelDataKind.TRIP in kinds:
        kinds = set(TravelDataKind)
        clear_trips(db, user_uuid)
    clear_transport_legs(db, user_uuid, kinds & {TravelDataKind.FLIGHT, TravelDataKind.TRAIN})
    clear_footprints(
        db, user_uuid, kinds & {TravelDataKind.AUTO_GPS, TravelDataKind.MANUAL_CHECKIN, TravelDataKind.VISIT}
    )
    db.commit()
