# Travel Core API

**状态：当前 FastAPI 接口摘要。** 路由在 `services/vago-ai/app/travel/router.py`，请求和响应字段在同目录 `schemas.py`。所有路径以 `/api/v1/travel` 开头，需 `Authorization: Bearer <accessToken>`；业务记录按认证用户隔离。成功响应使用 `{ code, message, data }`。

## Trip

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| POST / GET | `/trips` | 创建正式行程 / 列出自己的行程 |
| GET | `/trips/history` | 列出历史行程 |
| GET / PUT / DELETE | `/trips/{tripUuid}` | 详情 / 修改 / 软删除 |
| POST | `/trips/{tripUuid}/start` | 将指定行程状态设为进行中（兼容旧客户端） |
| POST | `/trips/{tripUuid}/switch` | 兼容旧客户端；只更新目标行程，不联动其他行程 |
| POST | `/trips/{tripUuid}/finish` | 将指定行程状态设为已结束（兼容旧客户端） |
| GET | `/trip-days` | 一次读取自己全部正式行程的每日安排，供 iOS 更新本机副本 |
| GET | `/trips/{tripUuid}/days` | 读取正式行程每日安排 |
| PUT | `/trips/{tripUuid}/days/{dayIndex}` | 修改指定日期安排 |

`PUT /trips/{tripUuid}` 可通过 `status` 直接设置 `1=未开始`、`2=进行中` 或 `3=已结束`，每个 Trip 独立变更，允许多个行程同时处于进行中。已结束行程仍不能修改标题、日期等其他资料，除非先将状态切回未结束状态。iOS 前台的唯一足迹记录目标由用户单独选择，不由 Trip 状态推断；服务端写入足迹时校验用户归属，不限制 Trip 状态。

`POST /trips` 可选传 `uuid`（32 位小写十六进制），用于 iOS 离线创建行程。同一用户用相同编号重复提交时返回已创建的行程；编号属于他人或对应行程已删除时返回 409 `TRIP_UUID_UNAVAILABLE`。导入文件产生的请求带 `restoreDeleted: true`，此时恢复自己已删除的行程。

Trip 与每日安排都返回 `updatedAt`，表示内容最后一次修改的时间，iOS 用它判断本机和服务端哪一份更新。行程起止日期改变后，每日安排仍留在原来的日期，`dayIndex` 重新计算，`updatedAt` 不变；`PUT .../days/{dayIndex}` 修改的是当前起止日期内的第几天。

## 交通行程

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| GET | `/transport-legs` | 读取自己全部的飞行和火车，不含已删除行程的记录 |
| PUT | `/transport-legs/{legUuid}` | 创建或整条更新，编号由客户端生成，重复提交结果相同 |
| DELETE | `/transport-legs/{legUuid}` | 软删除 |

`mode` 为 `FLIGHT` 或 `TRAIN`。时间为 UTC，`departureUtcOffsetMinutes` 和 `arrivalUtcOffsetMinutes` 用于显示当地时间；到达必须晚于出发。`price` 为十进制文本，与 `currency` 同时填写或同时留空。已结束的行程也可以添加、修改和删除交通行程。iOS 负责录入和导入，Web 只显示。

## 清除旅行数据

`POST /api/v1/travel-data/clear` 供 iOS 在用户确认全量替换导入后调用，按 `kinds` 清除自己的数据，重复调用结果相同。取值为 `TRIP`、`AUTO_GPS`、`MANUAL_CHECKIN`、`VISIT`、`FLIGHT`、`TRAIN`；包含 `TRIP` 时清除全部行程、日程、足迹和交通行程。路由在 `services/vago-ai/app/travel_data/`，规则见[数据导入与导出设计](../modules/data-transfer/README.md)。

## Plan

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| POST / GET | `/plans` | 创建草稿 / 列出草稿 |
| GET / PUT / DELETE | `/plans/{planUuid}` | 详情 / 修改 / 软删除 |
| POST | `/plans/{planUuid}/convert` | 将计划转换为正式行程 |
| GET | `/plans/{planUuid}/days` | 读取计划每日安排 |
| PUT | `/plans/{planUuid}/days/{dayIndex}` | 修改指定日期安排 |

`/api/v1/ai/plans/save-draft` 和 `/api/v1/ai/plans/save-trip` 是 AI 结构化计划的保存入口，路由在 `app/routers/ai.py`，持久化通过 Travel domain。它们不等于 Agent 已具备自主创建或修改正式行程的审批闭环。

旧文档中的“部分 Travel API 仍在 Spring Boot”是迁移期状态；当前仓库的 Travel Core 由 FastAPI 承载。
