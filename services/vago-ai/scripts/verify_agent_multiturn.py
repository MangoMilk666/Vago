import asyncio
import argparse
import json
import os

from app.agent_runtime.graph import PlanningAgentGraph
from app.core.database import SessionLocal
from app.main import app, lifespan
from app.models.schemas import ChatMessage


PROMPTS = (
    "你是谁，你能做什么？",
    "你对我的知识库了解多少？",
    "我的知识库存储的德国旅行建议有哪些？",
    "我目前的足迹覆盖了哪些地方？",
    "2026-10-05到2026-10-06之间，我的足迹覆盖了哪些地方？",
    "我想在2026-11-20到2026-11-23这个时间段去伦敦玩，预算5000元，请给我生成一份旅行计划。",
    "请回顾本次对话开始时我问你的第一个问题，以及你当时怎样回答。",
)


async def main(turns: set[int] | None = None) -> None:
    user_uuid = os.environ["VAGO_LIVE_AGENT_USER_UUID"]
    history: list[ChatMessage] = []
    async with lifespan(app):
      with SessionLocal() as db:
        for index, prompt in enumerate(PROMPTS, start=1):
            if turns is not None and index not in turns:
                continue
            history.append(ChatMessage(role="user", content=prompt))
            events = []
            async for chunk in PlanningAgentGraph(db, user_uuid).stream(
                messages=history, use_personal_context=True,
                use_rag=True, conversation_uuid=None,
            ):
                if chunk.strip() != "data: [DONE]":
                    events.append(json.loads(chunk[5:].strip()))
            answer = "".join(event.get("content", "") for event in events if event.get("type") == "text")
            print(json.dumps({
                "turn": index, "prompt": prompt,
                "tools": [
                    {"type": event["type"], "tool": event.get("tool"), "label": event.get("label"), "debug": event.get("debug")}
                    for event in events if event.get("type", "").startswith("tool.")
                ],
                "sources": [source.get("title") for event in events if event.get("type") == "sources" for source in event.get("sources", [])],
                "status": [event.get("label") for event in events if event.get("type") in ("agent.status", "agent.clarification", "agent.failed")],
                "answer": answer[:1200],
                "answer_length": len(answer),
                "structured_plan": [
                    {"title": event.get("data", {}).get("title"), "days": len(event.get("data", {}).get("days", []))}
                    for event in events if event.get("type") == "structured_plan"
                ],
            }, ensure_ascii=False), flush=True)
            history.append(ChatMessage(role="assistant", content=answer))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--turns", type=int, nargs="+")
    args = parser.parse_args()
    asyncio.run(main(set(args.turns) if args.turns else None))
