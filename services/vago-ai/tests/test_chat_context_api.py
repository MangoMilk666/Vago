import asyncio
import os

import pytest

from app.core.database import SessionLocal
from app.models.schemas import ChatMessage, ChatRequest
from app.routers.chat import chat


@pytest.mark.skipif(
    os.getenv("VAGO_LIVE_AGENT_TEST") != "1" or not os.getenv("VAGO_LIVE_AGENT_USER_UUID"),
    reason="需要真实模型与已有用户数据库",
)
def test_non_stream_chat_selects_tools_with_llm() -> None:
    """测试：非流式入口使用模型选择工具后，仍能返回正常回答。"""
    async def run() -> str:
        with SessionLocal() as db:
            response = await chat(
                ChatRequest(
                    messages=[ChatMessage(role="user", content="我明确设置过哪些旅行偏好？")],
                    usePersonalContext=True,
                    useRag=False,
                ),
                db=db,
                user_uuid=os.environ["VAGO_LIVE_AGENT_USER_UUID"],
            )
        return response.answer

    assert asyncio.run(run()).strip()
