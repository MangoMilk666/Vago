# Travel Footprint API

**状态：当前 FastAPI 接口摘要。** 路由与 schema 分别在 `services/vago-ai/app/footprints/router.py` 和 `schemas.py`。所有路径以 `/api/v1/footprints` 开头，必须携带 Bearer token；服务端校验 Trip 属于已认证用户。成功响应使用 `{ code, message, data }`。

`TravelFootprint` 统一表示旅行足迹点位，用 `footprintType` 区分 `AUTO_GPS`、`MANUAL_CHECKIN` 与 `VISIT`（从其他 App 导入的到访，有起止时间，不参与画线）。同一可信连续段内，打卡可以是轨迹顶点，同时保留独立打卡标记；段边界与异常定位不得被打卡跨越。原始坐标不因显示层平滑而改变。为兼容旧客户端，响应暂时也返回旧字段 `observationType`；旧路径保留但不再出现在 OpenAPI 文档中。

## 自动 GPS

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| POST | `/location-samples/sync` | 将一个 Trip 的 1–100 条待传 GPS 样本幂等同步 |
| GET | `/trips/{tripUuid}/locations` | 兼容旧客户端的仅 GPS 列表 |

同步请求含 `tripUuid` 与 `samples`。每条样本有稳定的 `clientUuid`、`latitude`、`longitude`、`recordedAt`，可选 `accuracyM`、`speedMps`、`trackingSegmentUuid`。响应分别返回 `acceptedCount`、`duplicateCount`、`skippedCount`；请求成功后，客户端取消这批点的待上传标记，本机记录继续保留。任何状态的自有 Trip 都可以上传 GPS 和手动打卡。iOS 只在用户打开“上传足迹到云端”后调用写入接口，所以服务端足迹可能少于手机上的足迹，客户端不能根据服务端列表删除本机记录。

## 足迹点位与打卡

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| GET | `/trips/{tripUuid}/footprints` | 读取统一足迹点位流；`includeVisits=true` 时包含到访，默认不包含，避免旧版 iOS 解析失败 |
| GET | `/trips/{tripUuid}/checkins` | 兼容旧客户端的仅打卡列表 |
| POST | `/checkins/footprint` | 创建打卡并返回统一足迹点位 |
| PATCH | `/checkins/footprint/{footprintUuid}` | 只修改用户输入的地点名和备注 |
| DELETE | `/checkins/client-events/{clientEventUuid}` | 删除自己的一条手动打卡 |
| POST | `/checkins` | 兼容旧客户端的打卡创建入口 |

打卡创建请求含 `tripUuid`、`locationName`、`latitude`、`longitude`，可选 `note`、`checkedAt`、`trackingSegmentUuid` 与 `clientEventUuid`。新客户端应提供稳定的 `clientEventUuid` 以防重试重复创建。自动 GPS 与手动打卡均可绑定当前用户拥有的任意状态 Trip；iOS 前台只允许用户选定一个 Trip 作为实时记录目标。更新入口不能修改坐标、时间、类型或段标识。统一足迹响应包括 `uuid`、`clientEventUuid`、`tripUuid`、`footprintType`、坐标、可选的精度/速度/段标识/文本，`occurredAt`、到访的 `endedAt` 和 `address`，以及记录来源 `dataSource` 与导入批次 `importBatchUuid`。

删除打卡使用手机生成的 `clientEventUuid`，返回删除数量；没有找到、属于其他用户或不是手动打卡时返回 `0`，重复请求不报错。行程已结束或已删除时也可以调用，规则见[删除手动打卡](../modules/footprint/ios/checkin-deletion.md)。

## 导入的足迹

| 方法 | 路径 | 用途 |
| --- | --- | --- |
| POST | `/visits/sync` | 将一个 Trip 的 1–100 条到访幂等同步，响应与 GPS 同步相同；已有记录缺少离开时间时补上 |
| DELETE | `/import-batches/{batchUuid}` | 删除自己在某次导入中上传的 GPS、打卡和到访，返回删除数量 |

GPS 同步和打卡创建请求可带 `dataSource`（`VAGO` 或 `DOTS_OF_LIFE`，默认 `VAGO`）与 `importBatchUuid`。文件格式和去重规则见[数据导入与导出设计](../modules/data-transfer/README.md)。

地图分段、过滤和可见点密度属于显示层，详见 [足迹设计](../modules/footprint/ios/design.md)。
