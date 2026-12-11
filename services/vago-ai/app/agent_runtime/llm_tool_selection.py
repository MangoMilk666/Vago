"""根据用户问题选择本轮需要读取的个人资料。"""

from __future__ import annotations

from datetime import date

from pydantic import BaseModel, Field

from app.agent_runtime.tool_selection import ToolCall, ToolSelectionPlan
from app.services.llm import get_chat_llm


class SelectedCall(BaseModel):
    name: str
    arguments: dict[str, str | int | None] = Field(default_factory=dict)


class SemanticDecision(BaseModel):
    calls: list[SelectedCall] = Field(default_factory=list)
    knowledge_query: str | None = None
    clarification: str | None = None


TOOL_GUIDANCE = """你只负责选择读取资料的方式，不回答用户，也不读取资料。
根据当前问题及最近对话的语义选择最少的必要工具；普通常识问题可以不选工具。
如果用户追问“其中的建议”“具体内容”，应从最近对话恢复所指资料并选择知识正文检索，不能把上轮目录摘要当作正文。
可用领域工具及参数：
- get_current_active_trip：正在进行的行程，无参数。
- get_trip_itinerary_by_date：某个行程中某日期的日程和航班、火车，tripUuid 可用 $current_active_trip，date 可用 $current_date 或 YYYY-MM-DD。
- get_recent_trips / get_recent_ended_trips：最近行程/已结束行程，limit 为 1～10。
- get_recent_footprint_summaries / get_recent_checkins：最近足迹/打卡，limit 为 1～10。
- get_footprint_summary_by_trip / get_checkins_by_trip：指定行程的足迹/打卡，tripUuid 必填，打卡可加 limit。
- get_footprints_by_date_range / get_checkins_by_date_range：日期范围足迹/打卡，startDate、endDate 必须为 YYYY-MM-DD，limit 为 1～20。
- get_user_preferences / get_travel_memories / get_knowledge_source_summary：明确偏好、旅行回忆、知识库资料目录，无参数。
知识库内容问题填写 knowledge_query 以搜索相关片段；询问知识库有多少、存了什么时调用 get_knowledge_source_summary。
用户资料和旅行事实可以同时选择。不得把知识库检索当成结构化日程的唯一来源。
当前进行中行程的日程或足迹，先选 get_current_active_trip，再以 $current_active_trip 调用后续工具。
过去旅行或打卡的查询若没有指定行程或时间范围，填写 clarification 询问范围；不能将最近几条记录当作全部历史。
其他范围不明确且不能安全查询的问题也填写 clarification，勿擅自改查当前行程。
只选择授权范围内的工具；不得猜测用户数据或具体行程 UUID。
只返回 JSON 对象：{"calls":[{"name":"工具名","arguments":{}}],"knowledge_query":null,"clarification":null}。"""

NO_ARGUMENTS = {
    "get_current_active_trip", "get_user_preferences", "get_travel_memories", "get_knowledge_source_summary",
}
LIMIT_ONLY = {
    "get_recent_trips", "get_recent_ended_trips", "get_recent_footprint_summaries", "get_recent_checkins",
}
BY_TRIP = {"get_footprint_summary_by_trip", "get_checkins_by_trip", "get_trip_itinerary_by_date"}
BY_DATE_RANGE = {"get_footprints_by_date_range", "get_checkins_by_date_range"}


def validate_selected_calls(calls: tuple[ToolCall, ...], allowed: frozenset[str], max_steps: int) -> None:
    """判断模型输出的工具名称、参数和前序依赖是否处于授权边界内。"""
    if len(calls) > max_steps:
        raise ValueError("本轮领域读取超过上限")
    seen_current_trip = False
    for call in calls:
        args = call.arguments
        # 如果模型选择了未授权工具，立即拒绝整份计划。
        if call.name not in allowed:
            raise ValueError(f"本轮不允许调用工具：{call.name}")
        if call.name in NO_ARGUMENTS:
            keys = set()
        elif call.name in LIMIT_ONLY:
            keys = {"limit"}
        elif call.name in BY_TRIP:
            keys = {"tripUuid"} | ({"date"} if call.name == "get_trip_itinerary_by_date" else {"limit"})
        elif call.name in BY_DATE_RANGE:
            keys = {"startDate", "endDate", "limit"} | ({"locationQuery"} if call.name == "get_checkins_by_date_range" else set())
        else:
            raise ValueError(f"未知工具：{call.name}")
        if set(args) - keys:
            raise ValueError(f"工具参数不受支持：{call.name}")
        # 如果依赖当前行程，必须先执行当前行程读取。
        if args.get("tripUuid") == "$current_active_trip" and not seen_current_trip:
            raise ValueError("当前行程依赖尚未读取")
        if call.name in BY_TRIP and not isinstance(args.get("tripUuid"), str):
            raise ValueError("缺少行程范围")
        if call.name == "get_trip_itinerary_by_date":
            value = args.get("date")
            if value != "$current_date":
                date.fromisoformat(str(value))
        if call.name in BY_DATE_RANGE:
            start = date.fromisoformat(str(args.get("startDate")))
            end = date.fromisoformat(str(args.get("endDate")))
            if start > end:
                raise ValueError("日期范围顺序错误")
        if "limit" in args and (type(args["limit"]) is not int or not 1 <= args["limit"] <= 20):
            raise ValueError("读取数量超出允许范围")
        if call.name == "get_current_active_trip":
            seen_current_trip = True


async def select_semantically(
    prompt: str, recent_user_messages: tuple[str, ...], *,
    use_personal_context: bool, use_rag: bool,
) -> ToolSelectionPlan:
    """让模型判断所需资料，程序再收紧授权和工具参数。"""
    raw_decision = await get_chat_llm(streaming=True).with_structured_output(SemanticDecision, method="json_mode").ainvoke([
        ("system", TOOL_GUIDANCE + f"\n结构化旅行资料授权：{use_personal_context}；知识内容检索授权：{use_rag}。"),
        ("human", f"最近对话：{list(recent_user_messages[-4:])}\n本轮问题：{prompt}"),
    ])
    decision = SemanticDecision.model_validate(raw_decision)
    # 如果关闭旅行上下文，只保留单独授权的个人知识目录读取。
    calls = tuple(
        ToolCall(name=call.name, arguments=call.arguments)
        for call in decision.calls
        if use_personal_context or (use_rag and call.name == "get_knowledge_source_summary")
    )
    # 如果未授权知识内容检索，丢弃模型建议的检索词。
    query = decision.knowledge_query.strip() if use_rag and decision.knowledge_query else None
    return ToolSelectionPlan(
        intent="semantic", tool_calls=calls, allow_rag_search=bool(query),
        clarification=decision.clarification, knowledge_query=query,
    )
