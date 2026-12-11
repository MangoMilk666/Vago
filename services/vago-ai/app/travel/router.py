"""Trip / Plan / Itinerary API 路由。"""

from fastapi import APIRouter, Depends, Path
from sqlalchemy.orm import Session

from app.core.database import get_db
from app.dependencies.auth import get_current_user_uuid
from app.shared.responses import ApiResponse, success
from app.travel import service, transport_service
from app.travel.models import ItineraryDay
from app.travel.schemas import (
    ItineraryDayResponse,
    ItineraryDayUpdateRequest,
    PlanCreateRequest,
    PlanResponse,
    PlanUpdateRequest,
    TransportLegRequest,
    TransportLegResponse,
    TripCreateRequest,
    TripDaysResponse,
    TripResponse,
    TripUpdateRequest,
)

router = APIRouter()


@router.post("/trips", response_model=ApiResponse[TripResponse])
def create_trip(
    payload: TripCreateRequest,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[TripResponse]:
    """创建正式行程。"""
    return success(service.create_trip(db, user_uuid, payload), "行程创建成功")


@router.get("/trips", response_model=ApiResponse[list[TripResponse]])
def list_trips(
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[list[TripResponse]]:
    """获取当前用户全部行程。"""
    return success(service.list_trips(db, user_uuid))


@router.get("/trips/history", response_model=ApiResponse[list[TripResponse]])
def list_history_trips(
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[list[TripResponse]]:
    """获取当前用户历史行程。"""
    return success(service.list_history_trips(db, user_uuid))


@router.get("/trips/{trip_uuid}", response_model=ApiResponse[TripResponse])
def get_trip_detail(
    trip_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[TripResponse]:
    """获取行程详情。"""
    return success(service.get_trip_detail(db, user_uuid, trip_uuid))


@router.put("/trips/{trip_uuid}", response_model=ApiResponse[TripResponse])
def update_trip(
    trip_uuid: str,
    payload: TripUpdateRequest,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[TripResponse]:
    """更新行程。"""
    return success(service.update_trip(db, user_uuid, trip_uuid, payload), "行程更新成功")


@router.post("/trips/{trip_uuid}/start", response_model=ApiResponse[TripResponse])
def start_trip(
    trip_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[TripResponse]:
    """开始正式行程。"""
    return success(service.start_trip(db, user_uuid, trip_uuid), "行程已开始")


@router.post("/trips/{trip_uuid}/switch", response_model=ApiResponse[TripResponse])
def switch_active_trip(
    trip_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[TripResponse]:
    """兼容旧客户端的切换入口；仅将目标行程设为进行中。"""
    return success(service.switch_active_trip(db, user_uuid, trip_uuid), "当前行程已切换")


@router.post("/trips/{trip_uuid}/finish", response_model=ApiResponse[TripResponse])
def finish_trip(
    trip_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[TripResponse]:
    """结束正式行程并归档至历史行程。"""
    return success(service.finish_trip(db, user_uuid, trip_uuid), "行程已结束")


@router.delete("/trips/{trip_uuid}", response_model=ApiResponse[None])
def delete_trip(
    trip_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[None]:
    """软删除行程。"""
    service.delete_trip(db, user_uuid, trip_uuid)
    return success(None, "行程删除成功")


@router.post("/plans", response_model=ApiResponse[PlanResponse])
def create_plan(
    payload: PlanCreateRequest,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[PlanResponse]:
    """创建旅行计划草稿。"""
    return success(service.create_plan(db, user_uuid, payload), "计划创建成功")


@router.get("/plans", response_model=ApiResponse[list[PlanResponse]])
def list_plans(
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[list[PlanResponse]]:
    """获取当前用户全部计划。"""
    return success(service.list_plans(db, user_uuid))


@router.get("/plans/{plan_uuid}", response_model=ApiResponse[PlanResponse])
def get_plan_detail(
    plan_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[PlanResponse]:
    """获取计划详情。"""
    return success(service.get_plan_detail(db, user_uuid, plan_uuid))


@router.put("/plans/{plan_uuid}", response_model=ApiResponse[PlanResponse])
def update_plan(
    plan_uuid: str,
    payload: PlanUpdateRequest,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[PlanResponse]:
    """更新计划。"""
    return success(service.update_plan(db, user_uuid, plan_uuid, payload), "计划更新成功")


@router.delete("/plans/{plan_uuid}", response_model=ApiResponse[None])
def delete_plan(
    plan_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[None]:
    """软删除计划。"""
    service.delete_plan(db, user_uuid, plan_uuid)
    return success(None, "计划删除成功")


@router.post("/plans/{plan_uuid}/convert", response_model=ApiResponse[TripResponse])
def convert_plan_to_trip(
    plan_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[TripResponse]:
    """将计划转为正式行程。"""
    return success(service.convert_plan_to_trip(db, user_uuid, plan_uuid), "计划已转为正式行程")


@router.get("/trip-days", response_model=ApiResponse[list[TripDaysResponse]])
def list_all_trip_days(
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[list[TripDaysResponse]]:
    """获取当前用户全部正式行程的每日安排。"""
    return success(service.list_all_trip_days(db, user_uuid))


@router.get("/trips/{trip_uuid}/days", response_model=ApiResponse[list[ItineraryDayResponse]])
def get_trip_days(
    trip_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[list[ItineraryDayResponse]]:
    """获取正式行程的每日安排。"""
    return success(service.get_itinerary_days(db, user_uuid, trip_uuid, ItineraryDay.REF_TYPE_TRIP))


@router.put("/trips/{trip_uuid}/days/{dayIndex}", response_model=ApiResponse[ItineraryDayResponse])
def update_trip_day(
    trip_uuid: str,
    dayIndex: int,
    payload: ItineraryDayUpdateRequest,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[ItineraryDayResponse]:
    """更新正式行程的单日安排。"""
    return success(
        service.update_itinerary_day(
            db,
            user_uuid,
            trip_uuid,
            ItineraryDay.REF_TYPE_TRIP,
            dayIndex,
            payload,
        ),
        "每日行程更新成功",
    )


@router.get("/transport-legs", response_model=ApiResponse[list[TransportLegResponse]])
def list_transport_legs(
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[list[TransportLegResponse]]:
    """获取当前用户全部飞行和火车行程。"""
    return success(transport_service.list_transport_legs(db, user_uuid))


@router.put("/transport-legs/{leg_uuid}", response_model=ApiResponse[TransportLegResponse])
def save_transport_leg(
    payload: TransportLegRequest,
    leg_uuid: str = Path(pattern=r"^[0-9a-f]{32}$"),
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[TransportLegResponse]:
    """创建或整条更新一段交通行程，编号由客户端生成。"""
    return success(transport_service.save_transport_leg(db, user_uuid, leg_uuid, payload), "交通行程已保存")


@router.delete("/transport-legs/{leg_uuid}", response_model=ApiResponse[None])
def delete_transport_leg(
    leg_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[None]:
    """删除一段交通行程。"""
    transport_service.delete_transport_leg(db, user_uuid, leg_uuid)
    return success(None, "交通行程已删除")


@router.get("/plans/{plan_uuid}/days", response_model=ApiResponse[list[ItineraryDayResponse]])
def get_plan_days(
    plan_uuid: str,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[list[ItineraryDayResponse]]:
    """获取旅行计划的每日安排。"""
    return success(service.get_itinerary_days(db, user_uuid, plan_uuid, ItineraryDay.REF_TYPE_PLAN))


@router.put("/plans/{plan_uuid}/days/{dayIndex}", response_model=ApiResponse[ItineraryDayResponse])
def update_plan_day(
    plan_uuid: str,
    dayIndex: int,
    payload: ItineraryDayUpdateRequest,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[ItineraryDayResponse]:
    """更新旅行计划的单日安排。"""
    return success(
        service.update_itinerary_day(
            db,
            user_uuid,
            plan_uuid,
            ItineraryDay.REF_TYPE_PLAN,
            dayIndex,
            payload,
        ),
        "每日行程更新成功",
    )
