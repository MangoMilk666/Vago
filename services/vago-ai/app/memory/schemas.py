"""Travel Memory API schema。"""

from datetime import date, datetime

from pydantic import BaseModel, ConfigDict, Field


class MemoryCheckinFact(BaseModel):
    """由用户手动确认的打卡事实摘要。"""

    location_name: str = Field(alias="locationName")
    occurred_at: datetime = Field(alias="occurredAt")

    model_config = ConfigDict(populate_by_name=True)


class MemoryVisitFact(BaseModel):
    """从其他 App 导入的到访，未经用户当场确认，与打卡分开保存。"""

    location_name: str = Field(alias="locationName")
    arrived_at: datetime = Field(alias="arrivedAt")
    departed_at: datetime | None = Field(default=None, alias="departedAt")

    model_config = ConfigDict(populate_by_name=True)


class MemoryTransportFact(BaseModel):
    """一段飞行或火车；时间带当地时差。"""

    mode: str
    service_number: str | None = Field(default=None, alias="serviceNumber")
    departure_place: str = Field(alias="departurePlace")
    departure_at: datetime = Field(alias="departureAt")
    arrival_place: str = Field(alias="arrivalPlace")
    arrival_at: datetime = Field(alias="arrivalAt")

    model_config = ConfigDict(populate_by_name=True)


class TravelMemoryFacts(BaseModel):
    """可追溯且不可由 Agent 任意修改的旅行事实快照。"""

    trip_uuid: str = Field(alias="tripUuid")
    trip_title: str = Field(alias="tripTitle")
    destination: str | None = None
    start_date: date = Field(alias="startDate")
    end_date: date = Field(alias="endDate")
    itinerary_spot_names: list[str] = Field(default_factory=list, alias="itinerarySpotNames")
    automatic_sample_count: int = Field(alias="automaticSampleCount")
    checkins: list[MemoryCheckinFact] = Field(default_factory=list)
    # 以前保存的快照没有这两项，默认空列表。
    imported_visits: list[MemoryVisitFact] = Field(default_factory=list, alias="importedVisits")
    transport_legs: list[MemoryTransportFact] = Field(default_factory=list, alias="transportLegs")

    model_config = ConfigDict(populate_by_name=True)


class TravelMemoryResponse(BaseModel):
    """Travel Memory 对外响应，显式区分 facts 与 narrative。"""

    uuid: str
    trip_uuid: str = Field(alias="tripUuid")
    title: str
    facts: TravelMemoryFacts
    narrative: str | None = None
    facts_refreshed_at: datetime = Field(alias="factsRefreshedAt")
    created_at: datetime = Field(alias="createdAt")
    updated_at: datetime = Field(alias="updatedAt")

    model_config = ConfigDict(populate_by_name=True)


class TravelMemoryUpdateRequest(BaseModel):
    """只允许用户编辑标题和叙事，不开放事实字段写入。"""

    title: str | None = Field(default=None, min_length=1, max_length=100)
    narrative: str | None = Field(default=None, max_length=10_000)

    model_config = ConfigDict(populate_by_name=True)
