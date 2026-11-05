"""验证模型工具计划在执行前受到授权、参数和依赖检查。"""

import pytest

from app.agent_runtime.llm_tool_selection import validate_selected_calls
from app.agent_runtime.tool_selection import ToolCall


ALLOWED = frozenset({"get_current_active_trip", "get_trip_itinerary_by_date", "get_knowledge_source_summary"})


def test_semantic_plan_accepts_current_trip_dependency() -> None:
    """测试：当前行程先读取后，才允许按该行程查询日程。"""
    calls = (
        ToolCall("get_current_active_trip"),
        ToolCall("get_trip_itinerary_by_date", {"tripUuid": "$current_active_trip", "date": "$current_date"}),
    )
    validate_selected_calls(calls, ALLOWED, 3)


@pytest.mark.parametrize("calls", [
    (ToolCall("delete_trip"),),
    (ToolCall("get_knowledge_source_summary", {"userUuid": "another-user"}),),
    (ToolCall("get_trip_itinerary_by_date", {"tripUuid": "$current_active_trip", "date": "$current_date"}),),
    (ToolCall("get_current_active_trip"), ToolCall("get_current_active_trip")),
])
def test_semantic_plan_rejects_unauthorized_or_invalid_calls(calls: tuple[ToolCall, ...]) -> None:
    """测试：未授权工具、隐藏参数、缺失依赖和超额读取均在执行前失败。"""
    with pytest.raises(ValueError):
        validate_selected_calls(calls, ALLOWED, 1)
