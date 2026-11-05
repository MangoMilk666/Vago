# Vago Agent Runtime 设计与开发参考

> 状态：流式聊天的 LangGraph 路径已改为 LLM 语义选择只读工具，选择结果受授权、白名单、参数及读取次数约束；非流式旧入口仍保留原有调用链。跨领域重规划、写操作审批与外部工具接入仍属后续能力。

## 定位

Vago 是 **AI-Native Personal Travel Intelligence / Personal Travel Agent System**。Agent 的价值不是生成一次行程文本，而是在用户保有意图、重要决定与批准权的前提下，降低资料、行程、实时旅行状态和外部信息之间的协调成本。

```text
Plan → Travel → Observe → Memory → Learn → Next Plan
                  ↕
        Personal Travel Context + Vago Agent
```

## 目标效果

第一条代表性工作流是 **Adaptive Day Planner**：用户提出“我有点累，重新安排接下来四小时，晚上八点前回酒店”，Agent 获取当前行程、近期足迹、打卡、明确偏好与必要外部信息，通过多轮 Tool Calling 获取 observation，检查时间、冲突和路线约束，并在违反约束或工具失败时调整方案；用户确认后才更新日程。

Agent 不拥有旅行决策权，也不伪造 GPS、打卡、照片、用户笔记等事实。

## 目标架构

```text
React Web / SwiftUI iOS
          │
       FastAPI
          │
     Agent Runtime
 think · execute · observe
 replan · approval · terminate
          │
      Tool Registry
       /        \
Vago Domain     External Tools / MCP
   Tools
     │
Domain Services
Travel · Footprint · Knowledge · Preferences · Memory
     │
MySQL · Redis · Qdrant · Object Storage

Agent Runtime
     │
     └── Agent Event Stream ──SSE──> Web / iOS
```

- **Agent Runtime**：维护 Agent loop，根据目标和 observation 决定下一步工具调用、重规划、批准或结束。
- **Tool Registry**：统一注册 Agent 可使用的工具及其 schema、权限和执行入口，避免在 Runtime 中硬编码工具分支。
- **Domain Services**：继续拥有业务规则、用户归属校验和持久化；Agent 不直接操作数据库。
- **Personal Travel Context**：按任务组合长期偏好与历史、当前行程、实时观察、个人知识和必要外部信息。
- **External Tools / MCP**：仅作为外部能力接入边界；内部能力优先使用 Domain Tools。
- **Agent Event Stream**：将工具调用、结果、错误、约束检查、审批和完成状态通过结构化事件实时提供给 Web / iOS。

## Agent Loop

Runtime 采用显式的 **Think / Decide → Execute → Observe** 循环：

```text
Goal + Conversation Context + Authorization
 ↓
Select Necessary Tools (may be none)
 ↓
Acquire Initial Observation
 ↓
Think / Decide
 ↓
Select Tool
 ↓
Execute
 ↓
Observation
 ↓
Think / Decide
 ├── call another tool
 ├── constraint check
 ├── replan
 ├── request approval
 └── complete
```

`Think / Decide` 表示模型根据当前 state 和 observation 决定下一步动作，不向客户端暴露模型内部 chain-of-thought。

每次 Tool 执行结果都作为新的 **Observation** 返回 Runtime，使 Agent 基于真实结果继续决策，而不是预先生成固定执行步骤。

### 授权不是执行指令

`usePersonalContext` 与 `useRag` 的语义是本轮**允许** Runtime 使用哪些资料，不能直接等同于“必须读取所有对应领域”。本轮可调用工具集合是授权上限；实际工具集合由用户目标、最近对话和已有 Observation 决定，且允许为空。

```text
Authorization Ceiling
        ↓
Prompt-aware Tool Selection
        ↓
Selected Tool Plan (0..N)
        ↓
Domain Tool / RAG Tool
        ↓
Task-scoped Personal Travel Context
```

例如，普通目的地知识问题可以不读取任何个人资料；“我今天有点累，接下来怎么安排”才可能需要当前行程、今日日程与近期旅行足迹点位。用户关闭个人资料授权时，选择器不得选择对应工具。

当前只读 Runtime 已由确定性选择策略生成工具计划；授权开关定义可读上限，不能单独触发读取。日期只从当前消息解析，短追问可以继承主题，但不继承上一轮的日期。

Runtime 必须具有明确终止条件：Goal 完成、等待 Approval、不可恢复错误、达到最大 Loop Step 或用户取消。禁止无上限循环或无限 Tool Retry。

## Tool Registry 与工具边界

Runtime 不应通过大量 `if tool_name == ...` 管理工具。工具统一注册到 Tool Registry，并至少描述：Tool name、description、input/output schema、read/write 属性、approval requirement 与 execution handler。

当前已注册的只读工具：

```text
Tool Registry
├── get_current_active_trip
├── get_trip_itinerary_by_date
├── get_recent_trips
├── get_recent_ended_trips
├── get_footprint_summary_by_trip
├── get_checkins_by_trip
├── get_recent_footprint_summaries
├── get_recent_checkins
├── get_checkins_by_date_range
├── get_footprints_by_date_range
├── get_user_preferences
└── get_travel_memories
```

`search_personal_knowledge` 由现有 RAG/LangChain 链路按需提供；约束检查、写操作提案与执行仍未实现。

| Context 类型       | 首选来源                     | 示例工具                                                     |
| ------------------ | ---------------------------- | ------------------------------------------------------------ |
| Long-term          | SQL / future Memory          | `get_recent_trips(limit)`、`get_recent_ended_trips(limit)`、`get_user_preferences` |
| Current trip       | Travel domain                | `get_current_active_trip`、`get_trip_itinerary_by_date`      |
| Live travel        | Footprint domain             | `get_footprint_summary_by_trip`、`get_checkins_by_trip`、`get_footprints_by_date_range` |
| Personal knowledge | Direct Context / 按需 Qdrant | `search_personal_knowledge`                                  |
| Constraint         | Deterministic service        | `check_itinerary_constraints`                                |
| Write action       | Travel domain                | `propose_itinerary_update`、`apply_approved_itinerary_update` |

Tool 使用结构化输入输出，内部完成 user ownership 校验并隐藏 SQL。不要向 Agent 暴露 `execute_sql`、`update_any_table` 等基础设施级工具。

历史足迹按用户归属和日期范围读取有限摘要。当前数据没有单条打卡的城市归属字段，因此城市条件只表达用户想查询的范围；结果是该日期内的候选打卡，必须标记城市未验证，不能把 Trip 标题或目的地当作实际到访证明，也不能因打卡名称不含城市词就认定没有记录。日期范围不明确时要求澄清，不将当前 Trip 或最近几条记录伪装成历史命中。GPS 仅提供采样数量，不能证明地点；Trip destination 只表示行程声明。若摘要达到上限，会标记结果截断并要求 Agent 说明不完整性。

如果用户询问“已结束的行程去了哪里”但没有说明哪次行程或时间范围，Runtime 暂停本轮领域读取并先澄清；单独的 Trip 列表或 GPS 数量不足以回答实际到访地点。

Qdrant 只用于非结构化个人资料语义检索；结构化旅行事实通过 Domain Service / MySQL 获取。

### 工具选择策略

选择器输入只包含当前用户目标、最近少量必要对话、授权范围与工具能力描述；它不会预先读取或注入用户旅行事实。输出应是受 allowlist 和最大步数约束的 `ToolSelectionPlan`：

```text
intent
selected_tools
max_steps
clarification
```

当前流式聊天先让 LLM 根据本轮问题和有限追问历史选择只读工具及知识检索词。Agent Runtime 验证授权、工具白名单、参数、当前行程依赖和读取次数，再执行领域读取；知识内容检索在同一张图中执行，结果作为资料交给回答节点。非流式旧入口仍使用原有调用链。LLM 不能直接读取数据库或绕过 Domain Service。

当前代码按职责分布：`agent_runtime/graph.py` 的 `PlanningAgentGraph` 负责单轮编排；`llm_tool_selection.py` 让模型选择工具，`tool_selection.py` 保存调用计划和确定性规则；`context_acquisition.py` 的 `ContextAcquisition` 执行领域只读工具；`services/personal_knowledge_retrieval.py` 检索知识正文；`services/agent_response.py` 生成回答并推送 SSE。`routers/chat.py` 是 HTTP 入口，非流式请求仍直接使用回答服务。

知识源概览用于回答资料数量、标题及索引状态；RAG 用于检索资料内容。选择器参考最近的用户与助手消息，处理“其中有哪些建议”等指代追问。检索命中时，资料正文片段与来源标题进入回答节点；回答应依据已读取内容提炼，不能声称没有读到正文。未检索、无相关命中、检索服务不可用分别记录，不能由其中任何一种状态推断用户没有上传资料。领域工具和 RAG 的实际执行结果共同进入本轮回答。

| 用户目标示例 | 预期初始工具 |
| --- | --- |
| “新加坡十月天气如何？” | 无个人工具 |
| “京都有哪些地方值得打卡？” | 无个人旅行事实工具；作为目的地建议回答 |
| “我当前行程还剩什么？” | `get_current_active_trip`、`get_trip_itinerary_by_date(date=今天)` |
| “结合我的旅行习惯推荐目的地” | `get_user_preferences`、`get_recent_trips`，必要时 `get_travel_memories` |
| “我今天累了，接下来四小时怎么安排？” | `get_current_active_trip`、`get_trip_itinerary_by_date(date=今天)` |
| “我保存的京都资料有什么建议？” | `search_personal_knowledge` |
| “那明天的日程呢？” | `get_current_active_trip`、`get_trip_itinerary_by_date(date=明天)` |
| “我上周在东京打卡了哪里？” | `get_checkins_by_date_range(日期范围)`；返回候选，需说明城市归属未验证 |
| “我昨天去了哪里？” | `get_footprints_by_date_range(日期范围)`；仅使用命名打卡回答具体地点 |

“请帮我安排一趟京都旅行”不会仅因“安排”触发当前行程读取。`useRag` 只表示可注册 `search_personal_knowledge`，不导致每轮固定读取知识库摘要或固定检索 Qdrant。

## Tool Failure 与 Replanning

Tool failure 是 Observation，不应默认直接终止整个 Agent。

```text
Tool Call
   ↓
 Success ───────→ Observation
   │
 Failure
   ↓
Error Observation
   ↓
Agent Decision
 ├── retry when justified
 ├── use alternative tool
 ├── replan
 ├── degrade gracefully
 └── terminate with explanation
```

Runtime 应区分可恢复与不可恢复错误，并限制 retry 次数。外部能力不可用时允许降级，但不得编造结果。

## Constraint Checking 与 Replanning

对于适合确定性验证的约束，例如 deadline、budget、itinerary conflict、route feasibility、duration 和 explicit restrictions，不依赖模型自行判断。

```text
Agent Proposal
      ↓
Constraint Check
   ↙         ↘
 PASS      VIOLATION
              ↓
         Observation
              ↓
            Replan
              ↓
       Constraint Check
```

Constraint Result 作为 Observation 返回 Agent。Probabilistic Agent Decision 与 Deterministic Business Rule 保持明确边界。

## Approval 与 Domain Action

读取当前 Trip、日程、足迹、打卡、偏好或个人知识通常可以自动执行。

重要持久化写操作必须先形成结构化 Proposal，并进入 `AWAITING_APPROVAL`。例如创建或修改 Trip / Itinerary、删除用户数据，以及未来 Booking / Payment。

用户批准后才调用真正的 Write Tool，并在执行后重新读取状态进行验证。

## Agent Event Stream

现有 SSE 不应只承担 LLM 文本 token streaming。Agent Runtime 应逐步提供结构化 **Agent Events**：

```text
agent.started
agent.status

tool.started
tool.completed
tool.failed

constraint.checked

approval.required
approval.resolved

response.delta

agent.completed
agent.failed
```

示例：

```json
{
  "type": "tool.started",
  "tool": "get_recent_footprint",
  "label": "正在查看今天的旅行足迹"
}
```

```json
{
  "type": "tool.completed",
  "tool": "get_recent_footprint",
  "summary": "已获取今天的旅行足迹"
}
```

前端可以据此展示用户可理解的执行轨迹，例如：

```text
✓ 获取当前行程
✓ 查看今天足迹
✓ 获取旅行偏好
✓ 搜索附近地点
✓ 计算返回路线
✓ 检查时间约束

正在重新规划...
```

客户端展示的是 **Execution / Action Trace**，而不是模型内部 reasoning 或 chain-of-thought；这样的设计有助于提升用户体验。

同一套 Event Model 应尽量同时服务 Web / iOS Agent Activity UI、Debugging、Tracing、Approval 与 Evaluation。事件不得泄露 chain-of-thought、敏感 Prompt、Access Token、原始 GPS 等不必要敏感数据或数据库内部信息。

## RAG 在 Agent 中的定位

RAG 是 Agent 可选择使用的 Personal Context Tool，而不是固定执行步骤。

```text
Agent
 ├── Current Trip → Domain Tool
 ├── Footprint → Domain Tool
 ├── Preferences → Domain Tool
 ├── Personal Knowledge → RAG Tool when needed
 └── External Context → External Tool when needed
```

只有任务需要跨大量非结构化个人资料检索时，才调用 `search_personal_knowledge`。

必须区分 confirmed facts、generated narrative 与 learned preference signals；learned signal 不得自动覆盖用户明确偏好。

## Runtime State

第一版保持简单状态：

```text
IDLE
 ↓
THINKING
 ↓
EXECUTING
 ↓
THINKING
 ↓
...
 ↓
AWAITING_APPROVAL
 ↓
EXECUTING
 ↓
DONE
```

任意执行阶段可以进入 `ERROR`。状态用于 Runtime 控制和客户端展示，不要求把每个内部步骤都建成复杂状态机。

## 分阶段开发

| 阶段 | 目标与最小交付 | 不做什么 |
| --- | --- | --- |
| Phase 9 | 进行中：Grounded Travel Memory、历史上下文、明确偏好与 Web Context 注入；signals 待真实数据验证 | 不把模型推断写成确认事实，不做复杂记忆系统 |
| Phase 10（基线，已实现） | 最小只读 Think-Execute-Observe Runtime、Tool Registry、内部 Domain Tools、SSE Agent Event、错误降级与步数上限 | 不直连数据库，不引入 Multi-Agent / Graph Runtime；该阶段固定预取仍是过渡实现 |
| Phase 10.1 | **Prompt-aware deterministic selection**：以当前 prompt、少量会话上下文和授权范围输出 0..N 个初始工具；把授权从执行指令改为权限上限 | 不增加一次 LLM 调用作为默认选择器；不读取未被本轮计划选中的领域数据 |
| Phase 10.2（已完成） | **工具粒度与受控 Observation 链**：已完成当前行程、今日日程、近期历史、GPS 足迹摘要与打卡摘要的初步拆分；后续工具可依赖前序当前 Trip Observation | 初版三次硬上限与 `recent` 命名语义留待 10.2.1 校正 |
| Phase 10.2.1（已完成） | **查询语义与续读预算校正**：已统一 `current` / `recent` / `by_trip` 工具命名；三次读取现为初始预算，并支持最多六次的有界续读 | 不扩大为任意 SQL 查询；不允许无上限循环或绕过 user / Trip 归属校验 |
| Phase 10.3 | **模糊请求的受限 selector 与可评估性**：仅对规则无法覆盖的复杂问题使用结构化 selector；补充 Trace、token / latency / tool-count 指标与 prompt-to-tools 回归集 | selector 不接触个人事实、不输出 chain-of-thought、不拥有写权限 |
| Phase 11 | **Adaptive Day Planner**：真实旅行 Context、确定性 Constraint Check、Replanning、Approval、Write Action 与 Verification | 不未经确认修改重要旅行状态；不以模型判断代替确定性领域约束 |
| Phase 12 | 为已验证 workflow 接入 POI、路线、天气、Calendar、Flights 等 External Tools / MCP | 不为展示 MCP 创造工作流 |

### Phase 10.1 — Prompt-aware deterministic selection

**实施状态：已完成。**

**目标：** 让“无工具”成为正常结果，且仅在用户问题确实涉及个人旅行状态时读取对应领域。

- Runtime 接收当前用户消息及最近少量必要会话上下文，而不是只接收授权开关。
- 新增纯函数式 `ToolSelectionPolicy`，输入为 prompt、会话指代信息、授权范围与可用工具；输出为 `ToolSelectionPlan`。
- 选择器首先处理明确意图：通用旅行知识、当前行程/日程、历史回顾、实时旅行进度、明确偏好、个人资料检索及需要澄清的问题。
- SSE 只发送真实执行的 `tool.started / completed / failed`；没有调用工具时只能显示通用准备或完成状态，不能伪造读取轨迹。
- 单元测试以“prompt → expected tools / no tool”为主，并覆盖关闭授权、跨账号与多轮指代。

### Phase 10.2 — 工具粒度与受控 Observation 链

**实施状态：已完成。**

**目标：** 避免一个粗粒度工具带入无关事实，同时允许后续读取建立在前一条真实 Observation 上。

- 将 `get_current_trip` 的“当前行程 + 近期历史”职责拆分为 `get_current_trip`、`get_today_itinerary`、`get_recent_travel_history`；按现有 Domain Service 逐步补齐最小读取接口。
- 将 `get_recent_footprint`、`get_checkins` 保持为行程归属明确后才能执行的后续工具，避免盲查无关或跨行程事实。
- 将个人知识改为真正按需的 `search_personal_knowledge`；`useRag` 只注册能力，不能固定读取 metadata 或强制向量检索。
- Runtime 将前一工具输出保存为 Observation；只有结果表明信息不足、存在进行中 Trip 或任务依赖成立时，才选择下一工具。
- 保持 Domain Service 的授权、隐私过滤与查询上限；初始默认上限为每轮 3 次只读工具调用，超限必须说明信息边界或请求澄清。

### Phase 10.2.1 — 查询语义与受控续读预算

**实施状态：已完成。**

**目标：** 修正初版工具命名与三次硬上限，使 Agent 能在明确、可审计的范围内继续读取必要事实，而不是因工具名含混或固定截断丢失上下文。

#### 查询语义

- `current` 只表示当前唯一的进行中 Trip，例如 `get_current_active_trip`；没有进行中 Trip 时返回空 Observation。
- `recent` 表示按工具定义的稳定排序取最近 `limit` 条，`limit` 是显式、受服务端上限保护的参数；它不能隐含“进行中 Trip”。`get_recent_trips(limit)` 按 `created_at DESC, uuid DESC` 读取；明确询问历史已结束行程时使用 `get_recent_ended_trips(limit)`，按 `end_date DESC, uuid DESC` 且仅限已结束状态读取；`get_recent_footprint_summaries(limit)` 与 `get_recent_checkins(limit)` 按 Observation 的 `occurred_at DESC, uuid DESC` 读取。
- `by_trip` 表示调用方显式提供 `tripUuid`，例如 `get_footprint_summary_by_trip(tripUuid)`、`get_checkins_by_trip(tripUuid, limit)`；Domain Service 必须执行 user ownership 校验。
- `get_current_trip_footprint_summary` 只能作为组合工具：先解析 `get_current_active_trip`，再调用 `get_footprint_summary_by_trip`，不再被错误命名为 `recent`。
- 日程工具采用 `get_trip_itinerary_by_date(tripUuid, date)` 等输入明确的名称；“今天”只是 Runtime 根据当前日期构造的参数，不是隐藏查询范围。

#### 预算与 Observation 链

- `3` 改为**初始读取预算**，用于普通问题的首次事实获取，不再是每轮成功只读调用的绝对上限。
- 只有前序 Observation 建立明确依赖、指出信息不足，或确定性约束检查需要额外事实时，Runtime 才可追加读取。
- 初始建议总只读预算为 `6` 次；最终值应配置化，并同时受 token、延迟、单工具 `limit` 与用户取消约束。
- 达到总预算前仍无法完成任务时，Agent 必须说明已知事实边界并请求澄清或给出保守建议；禁止静默扩大读取范围或无限重试。

#### 实施边界与验收

- 先重命名 Tool Registry、handler、SSE `tool` 字段与选择策略测试；不改数据库表、公开业务 API 或 Domain Service 的隐私边界。
- 保留 `recent` 的实际排序规则与 `limit` 参数在工具 schema、日志和测试中可见，避免同名工具在不同调用中产生不同含义。
- 增加 `prompt → initial tools → Observation → continuation tools` 回归集，覆盖无进行中 Trip、最近已结束 Trip、最近有足迹 Trip、达到初始预算后合法续读、达到总预算后澄清五类路径。

### Phase 10.3 — 模糊请求的受限 selector 与评估

**目标：** 在不为每轮增加不必要模型调用的前提下，处理规则难以识别的复杂、多意图或省略指代问题。

- 只在确定性 Policy 无法给出可靠计划时调用结构化 selector；它的输入不包含真实个人事实，只包含用户目标、允许工具的描述和授权范围。
- selector 输出必须是 allowlist 中的工具名、最大步数或 `no_tool`；Runtime 继续负责参数构造、Domain Service 调用和权限校验。
- 建立评估集与观测指标：工具选择准确率、误调用率、零工具比例、输入 token、P50/P95 延迟、RAG 命中率与任务完成质量。
- 将 selector 结论和实际执行轨迹分别记录，便于比较“计划工具”与“真实工具”，但不记录或向客户端展示模型 chain-of-thought。

### Phase 11 — Context-aware Coordination & Replanning

**目标：** 在 Phase 10 的按需读取能力之上实现 Adaptive Day Planner，而不是重新引入固定上下文预取。

```text
用户目标
  → 选择必要事实工具
  → Observation
  → 确定性约束检查
  → 方案 / 重规划
  → 用户确认
  → Domain Write Action
  → 再读取验证
```

初始场景以“我今天有点累，重新安排接下来四个小时，晚上八点前回酒店”为代表。Agent 只读取解决该问题所需的当前行程、剩余日程、近期旅行足迹点位和必要外部信息；重要 itinerary 更新必须在结构化 proposal 经用户确认后执行。

## 技术与验证

- 后端保持 **FastAPI Modular Monolith**；Runtime、Tool Registry、Domain Tools 与 Domain Services 保持清晰 Python 边界。
- Agent framework 暂不绑定；简单 Tool-calling Loop 足够时不引入 Graph Runtime。
- 复用现有 SSE，并从纯文本 streaming 扩展为 Agent Event Stream。
- Tool Result、Tool Error、Constraint Result 都作为 Observation 进入 Runtime。
- 记录 Tool Call、Context Source、Constraint Result、Approval Event、Failure 和 Final Outcome。
- 测试不仅验证回复文本，还覆盖 Tool Selection、User Isolation、Failure Recovery、最大步数、Constraint Replanning、Write Approval 和 Grounding。

## 完成标准

完成一个真实 Agent Workflow 时，应能证明：

1. Agent 根据 Goal 获取了正确的 Personal Travel Context；
2. Agent 可以执行多轮 `Decide → Tool → Observe`，而不是固定 Pipeline；
3. Tool 通过 Registry 和 Domain Boundary 执行，不直接访问数据库；
4. Tool Failure 可以成为 Observation，并触发合理 Retry / Replan / Fallback；
5. RAG 仅在需要 Personal Knowledge 时被选择；
6. Deterministic Constraint 被检查，Violation 能触发 Replanning；
7. 重要 Write Action 已获得用户 Approval；
8. 操作后的 Domain State 被再次验证；
9. Web / iOS 可以通过 Agent Event Stream 展示用户可理解的执行轨迹；
10. Runtime 有明确 Termination / Max Step 机制。

框架数量、MCP 数量、Tool 数量或“自主性”不是完成标准。
