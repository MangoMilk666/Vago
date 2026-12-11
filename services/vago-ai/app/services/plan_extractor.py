"""
结构化行程计划提取模块。

在 AI 文本回答生成完成后，使用独立的 LLM 调用对回答内容进行结构化提取。
仅当用户消息包含行程规划相关关键词时才触发提取，以节省 token 开销。

提取策略："两步法"
  1. 第一步：正常流式/非流式生成文本回答（由 agent_response 完成）；
  2. 第二步：本模块使用 JSON mode 对文本回答做结构化提取。
"""

from __future__ import annotations

import logging
from typing import Optional

from pydantic import BaseModel, Field

from app.models.schemas import StructuredDay, StructuredPlan, StructuredSpot
from app.services.llm import get_chat_llm

logger = logging.getLogger(__name__)

# ─── 行程规划关键词（用户消息命中任一则触发结构化提取）───────────────────────

PLANNING_KEYWORDS: list[str] = [
    "规划", "计划", "行程", "安排", "攻略",
    "plan", "itinerary", "schedule", "trip",
    "几日游", "天游", "日游", "自由行", "旅行",
]


def _should_extract(user_message: str) -> bool:
    """
    判断用户消息是否包含行程规划相关关键词。

    仅当定位到行程规划关键词时才触发后续的结构化提取 LLM 调用，
    避免对闲聊类问题浪费 token。
    """
    text = user_message.lower()
    return any(kw in text for kw in PLANNING_KEYWORDS)


# ─── 提取用 Wrapper Schema ─────────────────────────────────────────────────────

class _CompactDay(BaseModel):
    """提取阶段只保留日期和地点，减少模型需要生成的字段。"""

    day_index: int
    day_date: str | None = None
    spots: list[str]


class _CompactPlan(BaseModel):
    """与完整计划相比只保留能从正文确定的必要字段。"""

    title: str
    destination: str
    start_date: str | None = None
    end_date: str | None = None
    budget: float | None = None
    days: list[_CompactDay]


class _ExtractionResult(BaseModel):
    """提取结果包装器，允许 LLM 返回 null 表示无行程内容。"""
    plan: Optional[_CompactPlan] = Field(
        None,
        description=(
            "从文本中提取的结构化旅行计划。"
            "如果文本不包含具体的多日行程规划内容，返回 null。"
        ),
    )


# ─── 提取 Prompt ───────────────────────────────────────────────────────────────

EXTRACTION_PROMPT = """你是一个结构化数据提取助手。请从以下 AI 旅行助手的回答文本中提取结构化行程计划。
只返回合法 JSON 对象，顶层字段为 plan；没有具体多日行程时返回 {{"plan": null}}。

提取规则：
1. 如果文本包含具体的多日行程规划（如 "第1天"、"Day 1" 等按天安排），则提取为结构化计划。
2. 如果文本只是一般性建议、单个景点推荐、或非行程规划内容，plan 字段返回 null。
3. title：根据内容生成简洁的行程标题（如"东京5日游"、"京都文化之旅"）。
4. destination：提取主要目的地。
5. start_date / end_date：仅当文本中有明确日期时填写（YYYY-MM-DD 格式），否则为 null。
6. budget / budget_currency：仅当文本中提到具体预算金额时填写，否则为 null。budget_currency 默认 "CNY"。
7. days：按天提取 day_index、day_date 和 spots。spots 仅写地点名称，每天最多 5 个，按正文顺序。
8. 不补充正文没有提到的地点或日期。

--- 以下是 AI 旅行助手的回答文本 ---

{answer_text}
"""


# ─── 公开接口 ──────────────────────────────────────────────────────────────────

async def extract_structured_plan(
    answer_text: str,
    user_message: str,
) -> Optional[StructuredPlan]:
    """
    尝试从 AI 回答文本中提取结构化行程计划。

    提取流程：
      1. 关键词检测：user_message 不含规划关键词 → 直接返回 None；
      2. LLM 结构化提取：先提取必要字段，再组装完整的 StructuredPlan；
      3. 空值处理：LLM 判断文本不含行程 → 返回 None。

    参数:
        answer_text:  完整的 AI 回答文本。
        user_message: 触发本轮对话的用户消息（用于关键词检测）。

    返回:
        StructuredPlan 实例（提取成功）或 None（不含行程 / 提取失败）。
    """
    # 1. 关键词预检
    if not _should_extract(user_message):
        logger.debug("[plan_extractor] 用户消息不含规划关键词，跳过结构化提取")
        return None

    # 2. 文本过短，不太可能包含完整行程
    if len(answer_text.strip()) < 100:
        logger.debug("[plan_extractor] 回答文本过短（%d 字），跳过提取", len(answer_text))
        return None

    logger.info("[plan_extractor] 开始结构化提取，回答长度=%d", len(answer_text))

    try:
        # 使用与工具选择相同的流式 JSON 请求；ainvoke 仍会等待完整 JSON 后再解析。
        llm = get_chat_llm(streaming=True)
        # 约束llm的输出结构
        # 当前百炼模型开启思考时不接受强制 tool_choice；使用 JSON mode 输出同一结构。
        structured_llm = llm.with_structured_output(_ExtractionResult, method="json_mode")

        # 使用 await 和 ainvoke 进行异步非阻塞调用。
        # 在等待大模型提取的 2-3 秒期间，Python 服务的事件循环（Event Loop）会被释放，去处理其他的并发网络请求，保持服务的高吞吐
        result = await structured_llm.ainvoke(
            EXTRACTION_PROMPT.format(answer_text=answer_text)
        )

        compact_plan = None
        if isinstance(result, dict):
            plan_data = result.get("plan")
            if plan_data:
                compact_plan = _CompactPlan.model_validate(plan_data)
        elif result is not None and hasattr(result, "plan"):
            compact_plan = result.plan

        if compact_plan:
            # 地点顺序由模型提取，完整 DTO 的默认字段在这里补齐，不让模型重复生成空字段。
            plan = StructuredPlan(
                title=compact_plan.title,
                destination=compact_plan.destination,
                start_date=compact_plan.start_date,
                end_date=compact_plan.end_date,
                budget=compact_plan.budget,
                days=[
                    StructuredDay(
                        day_index=day.day_index,
                        day_date=day.day_date,
                        spots=[StructuredSpot(name=name, sort_order=index) for index, name in enumerate(day.spots)],
                    )
                    for day in compact_plan.days
                ],
            )
            logger.info(
                "[plan_extractor] 提取成功: title='%s' destination='%s' days=%d",
                plan.title, plan.destination, len(plan.days),
            )
            return plan

        logger.info("[plan_extractor] LLM 判断文本不含行程规划内容")
        return None

    except Exception as exc:
        logger.error("[plan_extractor] 结构化提取失败: %s", exc, exc_info=True)
        # 如果模型拒绝结构化请求，必须把错误传给本轮 Agent，不能当成“没有计划”。
        raise
