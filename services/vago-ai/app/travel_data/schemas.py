from enum import StrEnum

from pydantic import BaseModel, Field


class TravelDataKind(StrEnum):
    """可以按类别清除的旅行数据。"""

    # 全部行程和日程；足迹和交通行程都属于某份行程，会一起清除。
    TRIP = "TRIP"
    AUTO_GPS = "AUTO_GPS"
    MANUAL_CHECKIN = "MANUAL_CHECKIN"
    VISIT = "VISIT"
    FLIGHT = "FLIGHT"
    TRAIN = "TRAIN"


class TravelDataClearRequest(BaseModel):
    """全量替换导入前，清除云端旧数据的请求。"""

    kinds: set[TravelDataKind] = Field(min_length=1)
