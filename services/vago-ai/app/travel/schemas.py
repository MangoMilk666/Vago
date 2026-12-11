"""Trip / Plan / Itinerary 的请求与响应 schema。"""

from datetime import UTC, date, datetime
from decimal import Decimal
from typing import Annotated, Literal

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, field_serializer, model_validator
from pydantic_core import PydanticCustomError


class TripCreateRequest(BaseModel):
    """创建正式行程请求。"""

    # 客户端离线创建行程时自行生成的编号；未传时由服务端生成。重复提交同一编号不会创建第二份行程。
    uuid: str | None = Field(default=None, pattern=r"^[0-9a-f]{32}$")
    # 行程标题。
    title: str = Field(min_length=1, max_length=100)
    # 行程目的地。
    destination: str | None = Field(default=None, max_length=200)
    # 行程开始日期。
    start_date: date = Field(alias="startDate")
    # 行程结束日期。
    end_date: date = Field(alias="endDate")
    # 封面图对象存储 key。
    cover_image_key: str | None = Field(default=None, alias="coverImageKey")
    # 编号对应自己已删除的行程时恢复它；只有用户重新导入备份文件时才传 true。
    restore_deleted: bool = Field(default=False, alias="restoreDeleted")

    model_config = ConfigDict(populate_by_name=True)


class TripUpdateRequest(BaseModel):
    """更新正式行程请求；None 表示不更新该字段。"""

    # 新行程标题；未传表示不修改。
    title: str | None = Field(default=None, max_length=100)
    # 新行程目的地；未传表示不修改。
    destination: str | None = Field(default=None, max_length=200)
    # 新行程开始日期；未传表示不修改。
    start_date: date | None = Field(default=None, alias="startDate")
    # 新行程结束日期；未传表示不修改。
    end_date: date | None = Field(default=None, alias="endDate")
    # 新封面图对象存储 key；未传表示不修改。
    cover_image_key: str | None = Field(default=None, alias="coverImageKey")
    # 行程状态可独立切换；仅接受 1=未开始、2=进行中、3=已结束。
    status: int | None = Field(default=None, ge=1, le=3)
    model_config = ConfigDict(populate_by_name=True)


class TripResponse(BaseModel):
    """正式行程响应。"""

    # 行程业务 UUID。
    uuid: str
    # 行程标题。
    title: str
    # 行程目的地。
    destination: str | None = None
    # 封面图对象存储 key。
    cover_image_key: str | None = Field(default=None, alias="coverImageKey")
    # 行程开始日期。
    start_date: date = Field(alias="startDate")
    # 行程结束日期。
    end_date: date = Field(alias="endDate")
    # 行程状态。
    status: int
    # 行程创建时间。
    created_at: datetime = Field(alias="createdAt")
    # 行程最近更新时间。
    updated_at: datetime = Field(alias="updatedAt")
    # 允许字段名兼容；允许从整个对象的属性中取值
    model_config = ConfigDict(populate_by_name=True, from_attributes=True)


class PlanCreateRequest(BaseModel):
    """创建旅行计划草稿请求。"""

    # 计划标题。
    title: str = Field(min_length=1, max_length=100)
    # 计划目的地。
    destination: str | None = Field(default=None, max_length=200)
    # 计划开始日期；草稿阶段可为空。
    start_date: date | None = Field(default=None, alias="startDate")
    # 计划结束日期；草稿阶段可为空。
    end_date: date | None = Field(default=None, alias="endDate")
    # 计划总预算。
    budget: Decimal | None = Field(default=None, ge=0)
    # 预算货币代码；为空时服务端默认 CNY。
    budget_currency: str | None = Field(default=None, alias="budgetCurrency", max_length=3)
    # 计划备注。
    notes: str | None = Field(default=None, max_length=2000)

    model_config = ConfigDict(populate_by_name=True)


class PlanUpdateRequest(BaseModel):
    """更新旅行计划草稿请求。"""

    # 新计划标题；未传表示不修改。
    title: str | None = Field(default=None, max_length=100)
    # 新计划目的地；未传表示不修改。
    destination: str | None = Field(default=None, max_length=200)
    # 新计划开始日期；未传表示不修改。
    start_date: date | None = Field(default=None, alias="startDate")
    # 新计划结束日期；未传表示不修改。
    end_date: date | None = Field(default=None, alias="endDate")
    # 新计划总预算；未传表示不修改。
    budget: Decimal | None = Field(default=None, ge=0)
    # 新预算货币代码；未传表示不修改。
    budget_currency: str | None = Field(default=None, alias="budgetCurrency", max_length=3)
    # 新计划备注；未传表示不修改。
    notes: str | None = Field(default=None, max_length=2000)

    model_config = ConfigDict(populate_by_name=True)


class PlanResponse(BaseModel):
    """旅行计划草稿响应。"""

    # 计划业务 UUID。
    uuid: str
    # 计划标题。
    title: str
    # 计划目的地。
    destination: str | None = None
    # 计划开始日期。
    start_date: date | None = Field(default=None, alias="startDate")
    # 计划结束日期。
    end_date: date | None = Field(default=None, alias="endDate")
    # 计划总预算。
    budget: Decimal | None = None
    # 预算货币代码。
    budget_currency: str = Field(alias="budgetCurrency")
    # 计划备注。
    notes: str | None = None
    # 计划转换后的正式 Trip UUID。
    converted_trip_uuid: str | None = Field(default=None, alias="convertedTripUuid")
    # 计划状态。
    status: int
    # 计划创建时间。
    created_at: datetime = Field(alias="createdAt")
    # 计划最近更新时间。
    updated_at: datetime = Field(alias="updatedAt")

    model_config = ConfigDict(populate_by_name=True, from_attributes=True)


class ItinerarySpotRequest(BaseModel):
    """每日景点 / 打卡点请求。"""

    # 客户端传入的景点 UUID；当前替换策略下仅作兼容保留。
    uuid: str | None = None
    # 景点或活动名称。
    name: str = Field(min_length=1, max_length=100)
    # 景点或活动地址。
    address: str | None = Field(default=None, max_length=300)
    # 类型分类，0=景点，1=餐厅，2=购物，3=娱乐，4=中转，5=其他。
    category: int | None = Field(default=None, ge=0, le=5)
    # 客户端排序序号；服务端当前按列表顺序重建。
    sort_order: int | None = Field(default=None, alias="sortOrder")
    # 预计停留时长，单位为分钟。
    duration_minutes: int | None = Field(default=None, alias="durationMinutes", ge=0)
    # 景点或活动备注。
    notes: str | None = Field(default=None, max_length=500)

    model_config = ConfigDict(populate_by_name=True)


class ItineraryDayUpdateRequest(BaseModel):
    """更新单日行程请求。"""

    # 当日交通安排；未传表示不修改。
    transportation: str | None = Field(default=None, max_length=200)
    # 当日住宿安排；未传表示不修改。
    accommodation: str | None = Field(default=None, max_length=300)
    # 当日早餐安排；未传表示不修改。
    meal_breakfast: str | None = Field(default=None, alias="mealBreakfast", max_length=200)
    # 当日午餐安排；未传表示不修改。
    meal_lunch: str | None = Field(default=None, alias="mealLunch", max_length=200)
    # 当日晚餐安排；未传表示不修改。
    meal_dinner: str | None = Field(default=None, alias="mealDinner", max_length=200)
    # 当日预算；未传表示不修改。
    budget_day: Decimal | None = Field(default=None, alias="budgetDay", ge=0)
    # 当日备注；未传表示不修改。
    notes: str | None = Field(default=None, max_length=2000)
    # 当日景点列表；传入时全量替换，未传时保留原列表。
    spots: list[ItinerarySpotRequest] | None = None

    model_config = ConfigDict(populate_by_name=True)


class ItinerarySpotResponse(BaseModel):
    """每日景点 / 打卡点响应。"""

    # 景点/活动业务 UUID。
    uuid: str
    # 景点或活动名称。
    name: str
    # 景点或活动地址。
    address: str | None = None
    # 类型分类。
    category: int
    # 当日排序序号。
    sort_order: int = Field(alias="sortOrder")
    # 预计停留时长，单位为分钟。
    duration_minutes: int | None = Field(default=None, alias="durationMinutes")
    # 景点或活动备注。
    notes: str | None = None

    model_config = ConfigDict(populate_by_name=True, from_attributes=True)


class ItineraryDayResponse(BaseModel):
    """每日行程响应。"""

    # 每日行程业务 UUID。
    uuid: str
    # 当日日期。
    day_date: date = Field(alias="dayDate")
    # 第几天，1-based。
    day_index: int = Field(alias="dayIndex")
    # 当日交通安排。
    transportation: str | None = None
    # 当日住宿安排。
    accommodation: str | None = None
    # 当日早餐安排。
    meal_breakfast: str | None = Field(default=None, alias="mealBreakfast")
    # 当日午餐安排。
    meal_lunch: str | None = Field(default=None, alias="mealLunch")
    # 当日晚餐安排。
    meal_dinner: str | None = Field(default=None, alias="mealDinner")
    # 当日预算。
    budget_day: Decimal | None = Field(default=None, alias="budgetDay")
    # 当日备注。
    notes: str | None = None
    # 当日景点/活动列表。
    spots: list[ItinerarySpotResponse] = Field(default_factory=list)
    # 最近更新时间，供客户端判断本机修改和服务端内容哪个更新。
    updated_at: datetime = Field(alias="updatedAt")

    model_config = ConfigDict(populate_by_name=True, from_attributes=True)


class TransportLegRequest(BaseModel):
    """创建或整条更新交通行程；没有传的可选字段会被清空。"""

    trip_uuid: str = Field(alias="tripUuid", min_length=1, max_length=32)
    mode: Literal["FLIGHT", "TRAIN"]
    # 航空公司 ICAO 代码或铁路公司。
    carrier: str | None = Field(default=None, max_length=100)
    # 航班号或车次。
    service_number: str | None = Field(default=None, alias="serviceNumber", max_length=32)
    # 飞行填写机场三字码，火车填写车站名称。
    departure_place: str = Field(alias="departurePlace", min_length=1, max_length=200)
    departure_latitude: float | None = Field(default=None, alias="departureLatitude", ge=-90, le=90)
    departure_longitude: float | None = Field(default=None, alias="departureLongitude", ge=-180, le=180)
    departure_at: AwareDatetime = Field(alias="departureAt")
    departure_utc_offset_minutes: int = Field(alias="departureUtcOffsetMinutes", ge=-720, le=840)
    arrival_place: str = Field(alias="arrivalPlace", min_length=1, max_length=200)
    arrival_latitude: float | None = Field(default=None, alias="arrivalLatitude", ge=-90, le=90)
    arrival_longitude: float | None = Field(default=None, alias="arrivalLongitude", ge=-180, le=180)
    arrival_at: AwareDatetime = Field(alias="arrivalAt")
    arrival_utc_offset_minutes: int = Field(alias="arrivalUtcOffsetMinutes", ge=-720, le=840)
    # 舱位或席别。
    cabin_class: str | None = Field(default=None, alias="cabinClass", max_length=32)
    seat_number: str | None = Field(default=None, alias="seatNumber", max_length=16)
    seat_type: str | None = Field(default=None, alias="seatType", max_length=32)
    aircraft_type: str | None = Field(default=None, alias="aircraftType", max_length=64)
    price: Annotated[Decimal, Field(ge=0, max_digits=10, decimal_places=2)] | None = None
    currency: str | None = Field(default=None, pattern=r"^[A-Z]{3}$")
    notes: str | None = Field(default=None, max_length=2000)
    data_source: Literal["VAGO", "DOTS_OF_LIFE"] = Field(default="VAGO", alias="dataSource")
    import_batch_uuid: str | None = Field(default=None, alias="importBatchUuid", pattern=r"^[0-9a-f]{32}$")

    model_config = ConfigDict(populate_by_name=True)

    @model_validator(mode="after")
    def validate_leg(self) -> "TransportLegRequest":
        """检查起止时间、坐标和价格是否完整。"""
        if self.arrival_at <= self.departure_at:
            raise PydanticCustomError("transport_time_invalid", "到达时间必须晚于出发时间")
        # 如果只有经度或只有纬度，这个位置无法使用。
        if (self.departure_latitude is None) != (self.departure_longitude is None) or (
            self.arrival_latitude is None
        ) != (self.arrival_longitude is None):
            raise PydanticCustomError("transport_coordinate_invalid", "经度和纬度必须同时填写")
        if (self.price is None) != (self.currency is None):
            raise PydanticCustomError("transport_price_invalid", "价格和币种必须同时填写")
        return self


class TransportLegResponse(BaseModel):
    """一段飞行或火车行程。"""

    uuid: str
    trip_uuid: str = Field(alias="tripUuid")
    mode: Literal["FLIGHT", "TRAIN"]
    carrier: str | None = None
    service_number: str | None = Field(default=None, alias="serviceNumber")
    departure_place: str = Field(alias="departurePlace")
    departure_latitude: float | None = Field(default=None, alias="departureLatitude")
    departure_longitude: float | None = Field(default=None, alias="departureLongitude")
    departure_at: datetime = Field(alias="departureAt")
    departure_utc_offset_minutes: int = Field(alias="departureUtcOffsetMinutes")
    arrival_place: str = Field(alias="arrivalPlace")
    arrival_latitude: float | None = Field(default=None, alias="arrivalLatitude")
    arrival_longitude: float | None = Field(default=None, alias="arrivalLongitude")
    arrival_at: datetime = Field(alias="arrivalAt")
    arrival_utc_offset_minutes: int = Field(alias="arrivalUtcOffsetMinutes")
    cabin_class: str | None = Field(default=None, alias="cabinClass")
    seat_number: str | None = Field(default=None, alias="seatNumber")
    seat_type: str | None = Field(default=None, alias="seatType")
    aircraft_type: str | None = Field(default=None, alias="aircraftType")
    price: Decimal | None = None
    currency: str | None = None
    notes: str | None = None
    data_source: str = Field(alias="dataSource")
    import_batch_uuid: str | None = Field(default=None, alias="importBatchUuid")
    # 最近修改时间，供客户端判断本机和服务端哪一份更新。
    updated_at: datetime = Field(alias="updatedAt")

    model_config = ConfigDict(populate_by_name=True, from_attributes=True)

    @field_serializer("departure_at", "arrival_at", "updated_at")
    def serialize_utc(self, value: datetime) -> str:
        """数据库时间没有时区，返回时补上 UTC 标记 Z；固定写三位毫秒，与 iOS 的日期解析一致。"""
        return value.replace(tzinfo=UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")


class TripDaysResponse(BaseModel):
    """一份正式行程及其全部每日安排。"""

    # 行程业务 UUID。
    trip_uuid: str = Field(alias="tripUuid")
    # 按日期排列的每日安排。
    days: list[ItineraryDayResponse]

    model_config = ConfigDict(populate_by_name=True)
