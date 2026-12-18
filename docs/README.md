# Vago 文档索引

从这里查找文档。**当前规范**描述现行契约或长期边界；**目标设计**描述尚待实现的能力；**历史记录**仅用于追溯；**待决提案**不代表已批准的需求。文档中的阶段和状态可能落后于代码，涉及现行行为时须核对代码与验证结果。

## 产品与架构

| 文档 | 状态 | 用途 |
| --- | --- | --- |
| [PRD](prd/PRD.md) | 当前产品目标，含未来能力 | 产品定位、领域需求及目标状态；具体完成度须核对代码 |
| [架构说明](architecture.md) | 当前原则与目标设计 | 系统边界、数据流和 Agent 演进方向；阶段表不是实时进度 |
| [Agent Runtime 设计](modules/agent/agent-runtime.md) | 当前实现与目标设计 | Agent 工具、事件、上下文和后续工作，文内区分已实现与目标 |
| [数据导入与导出设计](modules/data-transfer/README.md) | 当前实现设计 | 行程、足迹与交通行程的 CSV/JSON 格式、Dots of Life 字段对应、去重与撤销 |
| [iOS 交通路线界面设计](modules/transport/README.md) | 飞行、统计和火车子页面已实现，地点尚未开放 | 可旋转、可缩放的立体地球，飞行航线、统计、机票展示与增删改 |
| [iOS “火车”子页面设计](modules/transport/trains.md) | 已实现，单元测试和真机检查待运行；“优先显示记录过的车站”已设计，尚未实现 | 沿用飞行子页面的地球、统计和票据布局；贴地路线、车票增删改和联网查找车站；查找车站时优先列出自己记录过的车站 |
| [iOS 足迹统计页面设计](modules/transport/statistics.md) | 已实现，真机画面待检查 | 地球上到过的位置、距离与探索面积、等级、每日热力图和 30 分钟缓存 |
| [登录与身份认证设计](modules/authentication/README.md) | 当前实现设计 | 手机号与 OAuth 登录、JWT 会话、客户端凭据保存和用户身份校验 |

## 开发参考

| 文档 | 状态 | 用途 |
| --- | --- | --- |
| [API 索引](API/README.md) | 当前规范 | FastAPI 当前路由入口及各领域契约；字段细节以 schema / OpenAPI 为准 |
| [数据库使用说明](database/README.md) | 当前规范 | 区分全新数据库 DDL 与已有数据库的 Alembic 迁移；勿在有数据的库运行清表脚本 |
| [iOS 足迹模块](modules/footprint/ios/README.md) | 当前规范与待验收项 | 地图设计、足迹渲染与后续验收入口 |
| [删除手动打卡](modules/footprint/ios/checkin-deletion.md) | 已实现，真机待检查 | iOS 删除打卡的操作步骤、本机与云端的处理和删除接口 |
| [足迹测试数据工具](modules/footprint/test-data-tool.md) | 已实现 CLI，含目标设计 | 本地测试场景和清理方式；地图编辑器仍是提案 |

## 历史与提案

| 文档 | 状态 | 用途 |
| --- | --- | --- |
| [版本记录](CHANGELOG.md) | 历史记录 | 已记载版本的变更；不能代替当前代码状态 |
| [迁移盘点](evolution/remould-migration-inventory.md) | 历史记录 | 早期 Java 至 FastAPI 迁移过程；不作为当前架构说明 |
| [归档索引](archive/README.md) | 历史记录 | 旧数据库草案、迁移期 API 与足迹文档完整快照 |

根目录 [AGENTS.md](../AGENTS.md) 是仓库默认工作边界。产品目标以[产品需求文档](prd/PRD.md)为准，系统边界以[架构说明](architecture.md)为准，具体 Agent 行为参阅[Agent Runtime 设计](modules/agent/agent-runtime.md)。未纳入索引的工作草案应先确认状态，再决定是否成为正式文档。
