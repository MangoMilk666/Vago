from __future__ import annotations

import logging

from langchain_core.tools import StructuredTool
from pydantic import BaseModel, Field

from app.config import settings
from app.models.schemas import SourceCitation
from app.services.embedder import embed_query
from app.services.vector_store import search_by_user

logger = logging.getLogger(__name__)


class _SearchInput(BaseModel):
    """个人知识正文检索的查询参数。"""

    query: str = Field(
        ...,
        description="旅行相关检索关键词，如「京都三日游推荐景点」「泰国清迈住宿攻略」",
    )


def _sync_stub(query: str) -> str:
    """检索仅支持异步调用；同步入口用于满足 LangChain 工具接口。"""
    raise NotImplementedError("search_personal_knowledge 仅支持异步调用")


def make_search_tool(
    user_uuid: str,
    results_store: list[SourceCitation],
    retrieval_events: list[dict[str, str]],
) -> StructuredTool:
    """创建限定在当前用户资料内的检索工具，并记录来源和执行结果。"""
    retrieval_unavailable = False

    async def _search(query: str) -> str:
        """向量检索资料正文，返回带来源标题的片段供回答节点使用。"""
        nonlocal retrieval_unavailable
        logger.info("[personal_knowledge_retrieval] Tool 调用 user=%s query='%s'", user_uuid, query[:60])

        # 如果本轮已确认依赖不可用，避免重复请求同一条失败的检索链路。
        if retrieval_unavailable:
            fallback = "个人资料检索本轮不可用，请勿再次调用此工具，直接基于通用旅行知识回答。"
            retrieval_events.append(_retrieval_event("tool.completed", "个人资料检索本轮已降级为通用知识回答"))
            return fallback

        try:
            query_embedding = await embed_query(query)
            results = await search_by_user(
                user_uuid=user_uuid,
                query_embedding=query_embedding,
                top_k=settings.rag_top_k,
                score_threshold=settings.rag_score_threshold,
            )
        except Exception as exc:
            retrieval_unavailable = True
            logger.error("[personal_knowledge_retrieval] 检索失败 error=%s", exc, exc_info=True)
            retrieval_events.append(_retrieval_event(
                "tool.failed",
                "个人资料检索暂时不可用，已降级为通用知识回答",
                debug=_safe_retrieval_debug(exc),
            ))
            return "个人资料检索暂时不可用，请勿再次调用此工具，直接基于通用旅行知识回答。"

        # 如果向量检索没有命中，向回答节点明确交付空结果。
        if not results:
            retrieval_events.append(_retrieval_event(
                "tool.completed", "个人资料中未找到相关内容，已转用通用旅行知识"
            ))
            return "个人资料中暂无与此问题相关的内容，请基于通用旅行知识回答。"

        results_store.clear()
        results_store.extend([
            SourceCitation(
                source_uuid=result.article_id,
                title=result.title,
                chunk_text=result.chunk_text[:300],
                score=result.score,
            )
            for result in results
        ])
        retrieval_events.append(_retrieval_event("tool.completed", "已读取相关个人资料"))

        parts = [
            f"【来源：{result.title} · 相关度 {result.score:.0%}】\n{result.chunk_text}"
            for result in results
        ]
        return "\n\n---\n\n".join(parts)

    return StructuredTool.from_function(
        func=_sync_stub,
        coroutine=_search,
        name="search_personal_knowledge",
        description=(
            "从用户个人旅行资料中检索相关内容。"
            "仅当问题需要用户自己的旅行经验、偏好或已导入资料时使用。"
            "输入检索关键词（query），返回最相关的资料文本片段。"
        ),
        args_schema=_SearchInput,
    )


async def retrieve_personal_knowledge(user_uuid: str, query: str) -> tuple[str, list[SourceCitation], list[dict[str, str]]]:
    """供图节点按已选定的关键词检索正文，并回传来源和执行事件。"""
    sources: list[SourceCitation] = []
    events: list[dict[str, str]] = []
    result = await make_search_tool(user_uuid, sources, events).ainvoke({"query": query})
    return result, sources, events


def _retrieval_event(event_type: str, label: str, debug: str | None = None) -> dict[str, str]:
    """构造不含个人资料正文的公开检索事件。"""
    event = {"type": event_type, "tool": "search_personal_knowledge", "label": label}
    # 如果检索发生异常，附加受限长度的诊断信息供客户端调试。
    if debug:
        event["debug"] = debug
    return event


def _safe_retrieval_debug(exc: Exception) -> str:
    """返回异常摘要；完整堆栈仍留在服务端日志。"""
    return f"{type(exc).__name__}: {str(exc)}"[:300]
