import asyncio
import json
import os

import pytest

from app.agent_runtime.graph import PlanningAgentGraph
from app.agent_runtime.spec import AgentSpec, AgentSpecRegistry, planner_spec
from app.agent_runtime.context_acquisition import ContextAcquisition
from app.agent_conversations.service import get_messages
from app.core.database import SessionLocal
from app.main import app, lifespan
from app.models.schemas import ChatMessage


def test_planner_spec_rejects_unregistered_tools() -> None:
    """测试：配置了不存在的领域工具时，Agent 不能启动。"""
    tools = ContextAcquisition().registry
    spec = AgentSpec(role="planner", description="规划", allowed_tools=frozenset({"unknown_tool"}))
    with pytest.raises(ValueError, match="未注册工具"):
        AgentSpecRegistry([spec], tools)


def test_planner_spec_has_bounded_registered_tools() -> None:
    """测试：主 Agent 仅获得明确注册的只读工具与可选知识检索。"""
    tools = ContextAcquisition().registry
    spec = planner_spec(tools)
    assert spec.max_read_steps == 6
    assert spec.max_model_steps == 3
    assert spec.allowed_tools == tools.names | {"search_personal_knowledge"}


@pytest.mark.skipif(os.getenv("VAGO_LIVE_AGENT_TEST") != "1", reason="需要真实可用的 LLM 服务")
def test_graph_clarifies_ambiguous_travel_history_with_live_model() -> None:
    """测试：真实模型识别不明确的历史范围并返回带序号的澄清事件。"""
    async def collect() -> list[dict | str]:
        chunks = [
            chunk async for chunk in PlanningAgentGraph(None, "user-a").stream(
                messages=[ChatMessage(role="user", content="我以前在哪里打卡过？")],
                use_personal_context=True, use_rag=False, conversation_uuid=None,
            )
        ]
        return [json.loads(chunk[5:].strip()) if chunk.strip() != "data: [DONE]" else "[DONE]" for chunk in chunks]

    events = asyncio.run(collect())
    assert any(event.get("type") == "agent.clarification" for event in events if isinstance(event, dict))
    assert any(event.get("type") == "text" and "日期范围" in event["content"] for event in events if isinstance(event, dict))
    numbered = [event for event in events if isinstance(event, dict)]
    assert [event["sequence"] for event in numbered] == list(range(1, len(numbered) + 1))
    assert len({event["turnUuid"] for event in numbered}) == 1
    assert numbered[-1]["type"] == "agent.completed"
    assert events[-1] == "[DONE]"


def test_graph_rejects_tool_outside_agent_whitelist() -> None:
    """测试：用户请求未授权工具时，图在执行前停止并返回公开错误。"""
    async def collect() -> list[str]:
        spec = AgentSpec(role="planner", description="仅允许偏好", allowed_tools=frozenset({"get_user_preferences"}))
        return [
            chunk async for chunk in PlanningAgentGraph(None, "user-a", spec).stream(
                messages=[ChatMessage(role="user", content="我当前行程是什么？")],
                use_personal_context=True, use_rag=False, conversation_uuid=None,
            )
        ]

    events = asyncio.run(collect())
    assert any('"type": "error"' in event for event in events)
    assert events[-1].strip() == "data: [DONE]"


@pytest.mark.skipif(
    os.getenv("VAGO_LIVE_AGENT_TEST") != "1" or not os.getenv("VAGO_LIVE_AGENT_USER_UUID"),
    reason="需要真实模型、数据库及测试账号 UUID",
)
def test_live_knowledge_overview_uses_user_sources() -> None:
    """测试：真实用户问知识库范围时，图读取本人资料目录并给出可回放回答。"""
    user_uuid = os.environ["VAGO_LIVE_AGENT_USER_UUID"]

    async def collect() -> list[dict | str]:
        async with lifespan(app):
            with SessionLocal() as db:
                chunks = [
                    chunk async for chunk in PlanningAgentGraph(db, user_uuid).stream(
                        messages=[ChatMessage(role="user", content="你对我的知识库了解多少？")],
                        use_personal_context=True, use_rag=True, conversation_uuid=None,
                    )
                ]
        return [json.loads(chunk[5:].strip()) if chunk.strip() != "data: [DONE]" else "[DONE]" for chunk in chunks]

    events = asyncio.run(collect())
    assert any(event.get("type") == "tool.completed" and event.get("tool") == "get_knowledge_source_summary" for event in events if isinstance(event, dict))
    assert any(event.get("type") == "text" and event.get("content") for event in events if isinstance(event, dict))
    assert not any(event.get("type") == "tool.started" and event.get("tool") == "search_personal_knowledge" for event in events if isinstance(event, dict))
    assert events[-1] == "[DONE]"


@pytest.mark.skipif(
    os.getenv("VAGO_LIVE_AGENT_TEST") != "1" or not os.getenv("VAGO_LIVE_AGENT_USER_UUID"),
    reason="需要真实模型、数据库及测试账号 UUID",
)
@pytest.mark.parametrize("question, expected_tool", [
    ("我保存的德国旅游攻略里有什么建议？", "search_personal_knowledge"),
    ("什么是时差？", None),
])
def test_live_agent_selects_retrieval_only_when_needed(question: str, expected_tool: str | None) -> None:
    """测试：真实模型根据问题语义选择知识检索或直接回答。"""
    async def collect() -> list[dict]:
        async with lifespan(app):
            with SessionLocal() as db:
                chunks = [
                    chunk async for chunk in PlanningAgentGraph(db, os.environ["VAGO_LIVE_AGENT_USER_UUID"]).stream(
                        messages=[ChatMessage(role="user", content=question)],
                        use_personal_context=True, use_rag=True, conversation_uuid=None,
                    )
                ]
        return [json.loads(chunk[5:].strip()) for chunk in chunks if chunk.strip() != "data: [DONE]"]

    events = asyncio.run(collect())
    tools = [event.get("tool") for event in events if event.get("type") == "tool.started"]
    assert expected_tool in tools if expected_tool else not tools
    if expected_tool:
        assert any(event.get("type") == "tool.completed" and event.get("tool") == expected_tool for event in events)
        assert any(event.get("type") == "sources" and event.get("sources") for event in events)
    assert any(event.get("type") == "text" and event.get("content") for event in events)


@pytest.mark.skipif(
    os.getenv("VAGO_LIVE_AGENT_TEST") != "1" or not os.getenv("VAGO_LIVE_AGENT_USER_UUID")
    or not os.getenv("VAGO_LIVE_AGENT_CONVERSATION_UUID"),
    reason="需要真实模型、数据库及已有对话",
)
def test_live_follow_up_uses_retrieved_guide_content() -> None:
    """测试：沿用真实德国攻略会话追问时，回答依据检索正文提炼建议。"""
    async def collect() -> list[dict]:
        async with lifespan(app):
            with SessionLocal() as db:
                saved = get_messages(
                    db, os.environ["VAGO_LIVE_AGENT_USER_UUID"],
                    os.environ["VAGO_LIVE_AGENT_CONVERSATION_UUID"], limit=50,
                ).messages
                history = [ChatMessage(role=message.role, content=message.content) for message in saved[-4:-2]]
                history.append(ChatMessage(role="user", content="我知道，但是我需要你具体提炼其中的旅游建议"))
                chunks = [
                    chunk async for chunk in PlanningAgentGraph(db, os.environ["VAGO_LIVE_AGENT_USER_UUID"]).stream(
                        messages=history, use_personal_context=True, use_rag=True, conversation_uuid=None,
                    )
                ]
        return [json.loads(chunk[5:].strip()) for chunk in chunks if chunk.strip() != "data: [DONE]"]

    events = asyncio.run(collect())
    answer = "".join(event.get("content", "") for event in events if event.get("type") == "text")
    assert any(event.get("type") == "tool.completed" and event.get("tool") == "search_personal_knowledge" for event in events)
    assert any(event.get("type") == "sources" and event.get("sources") for event in events)
    assert "没有读取到" not in answer and "没有获取到" not in answer and "重新同步" not in answer
    assert "德国七天" in answer or "德国旅游攻略" in answer
    assert any(topic in answer for topic in ("交通", "住宿", "预算", "路线", "餐饮", "景点"))
    assert len(answer) > 100
