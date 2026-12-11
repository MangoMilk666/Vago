"""旅行数据整体操作 HTTP API。"""

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from app.core.database import get_db
from app.dependencies.auth import get_current_user_uuid
from app.shared.responses import ApiResponse, success
from app.travel_data import service
from app.travel_data.schemas import TravelDataClearRequest

router = APIRouter()


@router.post("/clear", response_model=ApiResponse[None])
def clear_travel_data(
    payload: TravelDataClearRequest,
    db: Session = Depends(get_db),
    user_uuid: str = Depends(get_current_user_uuid),
) -> ApiResponse[None]:
    """清除自己指定类别的旅行数据，由用户在 iOS 确认全量替换后调用。"""
    service.clear_travel_data(db, user_uuid, payload.kinds)
    return success(None, "已清除旧数据")
