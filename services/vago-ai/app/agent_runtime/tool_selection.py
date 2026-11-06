from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any


CURRENT_ACTIVE_TRIP_REFERENCE = "$current_active_trip"
CURRENT_DATE_REFERENCE = "$current_date"


@dataclass(frozen=True)
class ToolCall:
    """一次只读领域工具调用及其经过校验的查询参数。"""

    name: str
    arguments: dict[str, Any] = field(default_factory=dict)


@dataclass(frozen=True)
class ToolSelectionPlan:
    """模型为本轮请求选择的只读工具、知识检索词和澄清问题。"""

    intent: str
    tool_calls: tuple[ToolCall, ...]
    allow_rag_search: bool
    clarification: str | None = None
    knowledge_query: str | None = None

    @property
    def tool_names(self) -> tuple[str, ...]:
        """返回计划中按执行顺序排列的工具名称。"""
        return tuple(call.name for call in self.tool_calls)
