# 数据导入与导出设计

**状态：已实现（2026-12-12）。** 尚未完成的检查见第 9 节。参考数据是 `data/Dots-of-Life-sample/`（被 `.gitignore` 排除，只在本机）。

## 1. 范围

| 内容 | 导出 | 导入 Vago 文件 | 导入 Dots of Life 文件 |
| --- | --- | --- | --- |
| 行程、每日日程、地点安排 | 支持 | 支持 | 文件中没有 |
| 手动打卡 | 支持 | 支持 | 文件中没有 |
| GPS 轨迹点 | 支持，可选择不导出 | 支持 | 支持 |
| 到访记录（在某地停留的起止时间） | 支持 | 支持 | 支持 |
| 交通行程（飞行、火车） | 支持 | 支持，也可用表格批量填写 | 支持航班；样例中没有铁路文件 |

计划草稿、旅行回忆、偏好、Agent 对话和个人资料只保存在服务端，不在本设计范围内。行程封面是对象存储的地址，文件中不包含。

**在 iOS 上执行导入和导出。** 足迹默认只存在手机的 `LocalFootprintStore`，服务端可能一条也没有，只有手机能导出完整数据。导入也先写入手机，再按现有规则同步：行程、日程和交通行程自动同步到 Web；GPS、打卡和到访只在用户打开“上传足迹到云端”后上传。Web 负责显示同步后的结果。

## 2. 文件格式

沿用 Dots of Life 的分文件方式：有层级的数据用 JSON，行数多或适合用表格编辑的数据用 CSV。每条数据只出现在一个文件里。

| 文件 | 内容 | 采用该格式的原因 |
| --- | --- | --- |
| `Vago_261211_3tr_12ck_40vi.json` | 行程、日程、地点安排、打卡、到访 | 行程包含日程，日程包含地点；备注可能有换行 |
| `Vago_261211_28224pt.csv` | GPS 轨迹点 | 每行字段固定，数量可达数万行，JSON 会重复写字段名 |
| `Vago_261211_4fl.csv` | 飞行 | 用户可以在 Excel 或 Numbers 中批量填写 |
| `Vago_261211_2rl.csv` | 火车 | 同上 |

文件名中的数字依次是导出日期和记录数：`tr` 行程、`ck` 打卡、`vi` 到访、`pt` 轨迹点、`fl` 飞行、`rl` 火车。没有记录的 CSV 不生成。

共同约定：

- 编码为 UTF-8。CSV 开头写入 BOM，让 Excel 正确显示中文；读取时有无 BOM 都接受。
- 时间用 ISO 8601。足迹用 UTC，例如 `2026-09-28T05:10:20.000Z`；交通行程带当地时差，例如 `2026-10-23T08:30:00+08:00`。日期用 `yyyy-MM-dd`。
- 坐标为 WGS-84 十进制度，距离和精度用米，速度用米/秒。
- 缺失值在 JSON 中省略字段，在 CSV 中留空，不使用 `-1` 或 `"None"`。

### 2.1 JSON

```json
{
  "format": "vago-export",
  "version": 1,
  "exportedAt": "2026-12-11T15:30:00Z",
  "accountKey": "用户编号的 SHA-256",
  "files": [
    { "name": "Vago_261211_28224pt.csv", "kind": "trackPoints", "count": 28224 },
    { "name": "Vago_261211_4fl.csv", "kind": "flights", "count": 4 },
    { "name": "Vago_261211_2rl.csv", "kind": "trains", "count": 2 }
  ],
  "trips": [
    {
      "uuid": "32 位小写十六进制",
      "title": "新加坡",
      "destination": "新加坡",
      "startDate": "2026-09-26",
      "endDate": "2026-10-05",
      "status": "ENDED",
      "days": [
        {
          "date": "2026-09-28",
          "transportation": "地铁",
          "accommodation": "酒店名称",
          "mealBreakfast": "…", "mealLunch": "…", "mealDinner": "…",
          "budgetDay": "300.00",
          "notes": "…",
          "spots": [
            { "name": "植物园", "address": "…", "category": "SIGHT", "durationMinutes": 120, "notes": "…" }
          ]
        }
      ]
    }
  ],
  "checkins": [
    {
      "clientEventUuid": "…", "tripUuid": "…", "occurredAt": "2026-09-28T10:26:00.000Z",
      "latitude": 1.298579, "longitude": 103.775071,
      "locationName": "Central Square", "note": "…", "trackingSegmentUuid": "…", "dataSource": "VAGO"
    }
  ],
  "visits": [
    {
      "clientEventUuid": "…", "tripUuid": "…",
      "startedAt": "2026-09-28T10:26:36.000Z", "endedAt": "2026-09-28T11:08:05.000Z",
      "latitude": 1.298579, "longitude": 103.775071, "accuracyM": 77.2,
      "locationName": "Central Square Canteen",
      "address": "31 Lower Kent Ridge Rd | Singapore 119078 | Singapore",
      "dataSource": "DOTS_OF_LIFE"
    }
  ]
}
```

- `status`：`NOT_STARTED`、`IN_PROGRESS`、`ENDED`，对应数据库的 1、2、3。
- `category`：`SIGHT`、`RESTAURANT`、`SHOPPING`、`ENTERTAINMENT`、`TRANSIT`、`OTHER`，对应数据库的 0–5。
- 没有任何内容的日期不写入 `days`；`spots` 的顺序就是当天的排列顺序。
- `accountKey` 用来判断文件是否来自当前账号，文件中不写手机号、邮箱和用户编号。
- `files` 用来发现漏选的文件和被截断的文件。

### 2.2 轨迹点 CSV

| 列 | 必填 | 说明 |
| --- | --- | --- |
| `client_event_uuid` | 是 | 手机生成的足迹编号，用于去重 |
| `trip_uuid` | 是 | 所属行程 |
| `recorded_at` | 是 | 采集时间，保留毫秒 |
| `latitude`、`longitude` | 是 | 坐标 |
| `accuracy_m`、`speed_mps` | 否 | 水平精度、速度 |
| `tracking_segment_uuid` | 否 | 连续记录段；画线时据此断开 |
| `data_source` | 是 | `VAGO` 或 `DOTS_OF_LIFE` |

### 2.3 航班与火车 CSV

列名沿用 Dots of Life 航班样例，只保留旅行中用得到的列，另外增加 `currency` 和 Vago 自己的编号列。

| 航班列 | 火车列 | 必填 | 说明 |
| --- | --- | --- | --- |
| `departureTimestamp`、`arrivalTimestamp` | 相同 | 是 | 带时差的 ISO 8601 时间，也接受 Unix 秒；到达必须晚于出发 |
| `flightNumber` | `trainNumber` | 否 | 航班号、车次 |
| `airlineIcao` | `railwayCompany` | 否 | 航空公司、铁路公司 |
| `departureAirport`、`arrivalAirport` | `departureStation`、`arrivalStation` | 是 | 机场三字码、车站名称 |
| `price`、`currency` | 相同 | 否 | 票价最多两位小数；币种为三位代码，有票价而没有币种时在预览页选择 |
| `cabinClass`、`seatNumber`、`seatType` | 相同 | 否 | 舱位或席别、座位号、座位类型 |
| `aircraftType` | 没有此列 | 否 | 机型 |
| `notes` | 相同 | 否 | 备注 |
| 没有此列 | `departureLatitude`、`departureLongitude`、`arrivalLatitude`、`arrivalLongitude` | 否 | 车站坐标；缺少时只在列表中显示，不在地图上画线 |
| `tripUuid`、`legUuid`、`dataSource` | 相同 | 否 | 导出时写入；缺少时按日期选择行程，编号由内容算出 |

用 Unix 秒填写时，飞行按机场所在时区显示当地时间；火车和机场表中查不到的机场使用预览页选定的时区。

导入页提供“生成航班和火车表格模板”，分享 `Vago_航班模板.csv` 和 `Vago_火车模板.csv`。模板只有表头，不含 `tripUuid`、`legUuid` 和 `dataSource`。

## 3. 数据模型改动

### 3.1 到访记录

Dots of Life 的 `markers` 是 App 识别出的停留，有开始和结束时间，同一地点会重复出现（样例 12 次到访中，同一车站占 4 次）。它不能存成手动打卡：打卡代表用户当场确认，并且同一行程 30 米内只允许一次，重复到访会被拒绝。

因此在现有足迹表中增加一种类型 `VISIT`，表示“从其他 App 导入的到访”。Vago 自己在地图上推断的停留圆点仍只用于显示，不写入数据库。

`travel_footprints` 和 `LocalFootprintRecord` 增加：

| 字段 | 类型 | 用途 |
| --- | --- | --- |
| `ended_at` | `DATETIME NULL` | 到访的离开时间；`occurred_at` 是到达时间。导出时仍在原地则为空 |
| `address` | `VARCHAR(512) NULL` | 来源文件给出的地址原文 |
| `data_source` | `VARCHAR(24) NOT NULL DEFAULT 'VAGO'` | 记录来自哪个 App |
| `import_batch_uuid` | `VARCHAR(32) NULL` | 属于哪一次导入，用于撤销 |

服务端增加索引 `(user_uuid, import_batch_uuid)`。SwiftData 新字段在声明处写默认值或设为可选，已有数据库可自动升级。

### 3.2 交通行程

新表 `transport_legs`，由 Travel 领域服务管理。`itinerary_days.transportation` 继续保存用户手写的当日交通安排，两者互不覆盖。

| 字段 | 类型 |
| --- | --- |
| `id` | 自增主键 |
| `uuid` | `VARCHAR(32)`，由客户端生成；`(user_uuid, uuid)` 唯一 |
| `user_uuid`、`trip_uuid` | `VARCHAR(32) NOT NULL` |
| `mode` | `VARCHAR(16) NOT NULL`，`FLIGHT` 或 `TRAIN` |
| `carrier`、`service_number` | `VARCHAR(100) NULL`、`VARCHAR(32) NULL` |
| `departure_place`、`arrival_place` | `VARCHAR(200) NOT NULL`，机场三字码或车站名称 |
| 出发、到达的经纬度 | `DOUBLE NULL` |
| `departure_at`、`arrival_at` | `DATETIME NOT NULL`，UTC |
| `departure_utc_offset_minutes`、`arrival_utc_offset_minutes` | `SMALLINT NOT NULL`，用于显示当地时间 |
| `cabin_class`、`seat_number` | `VARCHAR(32) NULL`、`VARCHAR(16) NULL` |
| `seat_type`、`aircraft_type` | `VARCHAR(32) NULL`、`VARCHAR(64) NULL` |
| `price`、`currency` | `DECIMAL(10,2) NULL`、`VARCHAR(3) NULL` |
| `notes` | `TEXT NULL` |
| `data_source`、`import_batch_uuid` | 同 3.1 |
| `created_at`、`updated_at`、`deleted_at` | `DATETIME(3)`，删除时只写 `deleted_at` |

- 订座编号（PNR）能用来查询和修改订单，因此不保存、不导入、不导出。
- 交通行程和足迹一样是旅行事实，已结束的行程也可以补录、修改和删除。
- iOS 在 `LocalTripStore` 中增加 `LocalTransportLegRecord`，和行程一起同步，两边都改过时保留修改时间较晚的一份。删除时先在本机标记，服务端删除成功后再移除记录。
- iOS 行程详情页增加“交通”一栏，可添加、修改和删除。Web 行程页只显示。

### 3.3 iOS 保存每日预算

每日预算在网页端填写，iOS 保存它用于导出：

- `ItineraryDay` 的 `budgetDay: String?` 按接口返回的十进制文本保存。
- `mergeRemote` 在修改时间相同、服务端有预算而本机没有时也更新，让升级前保存的日程补上预算。
- 上传日程时，`budgetDay` 有值才写入请求。没有值时省略，避免清空服务端的预算。

## 4. 导出流程

入口：“我的 > 数据 > 导出数据”。

1. 选择全部行程或部分行程；选择是否包含 GPS 轨迹，默认包含。
2. 联网时先同步行程，再对选中的每份行程调用 `GET /footprints/trips/{tripUuid}/footprints` 补齐本机缺少的足迹。自动同步只下载当前记录行程的足迹，其他行程在打开地图时才下载；换过手机时，没打开过的行程可能不完整。
3. 如果某些行程读取失败，列出它们的名称，由用户选择重试或只导出本机已有的内容。
4. 在后台生成文件，通过 `ShareLink` 交给系统分享面板，可保存到“文件”或隔空投送。
5. 离开导出页后删除临时文件；App 启动时清理上次遗留的文件。临时文件使用 `completeFileProtection`。

导出页固定显示：“文件没有加密，包含你去过的地点和时间，可能暴露住址和工作地点。”

## 5. 导入流程

入口：“我的 > 数据 > 导入数据”。用 `fileImporter` 一次选择一个或多个 JSON、CSV 文件。

```mermaid
flowchart TD
    A["选择文件"] --> B["识别文件类型并检查全部内容"]
    B -- "有错误" --> X["显示文件名、第几条记录和原因<br/>不写入任何数据"]
    B -- "通过" --> C["联网时先同步行程<br/>并下载日期重叠行程的足迹"]
    C --> D["换算成统一的导入记录"]
    D --> E["找出重复记录，按日期匹配行程"]
    E --> F["预览，用户选择未匹配记录的去向"]
    F -- "用户确认" --> G["写入本机数据库"]
    G --> H["按现有规则同步和上传"]
```

### 5.1 识别与检查

| 条件 | 识别为 |
| --- | --- |
| JSON 的 `format` 为 `vago-export` | Vago 行程文件 |
| JSON 同时有 `visitPlaces` 和 `markers` | Dots of Life 到访文件 |
| CSV 表头有 `client_event_uuid` 和 `recorded_at` | Vago 轨迹文件 |
| CSV 表头有 `timestamp`、`longitude`、`latitude` | Dots of Life 轨迹文件 |
| CSV 表头有 `departureTimestamp` 和 `departureAirport` | 航班文件，Vago 与 Dots of Life 共用 |
| CSV 表头有 `departureTimestamp` 和 `departureStation` | 火车文件 |

- Vago 文件只接受 `version` 1，Dots of Life JSON 只接受 `version` 4；其他版本提示“暂不支持此版本”。
- 坐标、精度、速度和文字长度使用与服务端 schema 相同的范围，避免导入后无法上传。足迹时间不能晚于当前时间，交通行程可以是未来的。
- 任意一条记录有错误时整批不导入，页面列出前 20 处错误，并指出文件名和第几条记录。
- JSON 的 `files` 中有未选择的文件，或记录数与文件不一致时，在预览页提示，由用户决定是否继续。
- CSV 中所有单元格都为空的行会跳过，不计入记录数；错误提示中的行号仍按文件中的原位置计算。
- CSV 用系统的 `TabularData` 读写，JSON 用 `Codable`。

### 5.2 Dots of Life 字段对应

**轨迹 `*pt.csv` → `AUTO_GPS`**

| 来源 | Vago | 处理 |
| --- | --- | --- |
| `timestamp` | `occurredAt` | Unix 秒换算成 UTC 时间 |
| `longitude`、`latitude` | 同名 | 原样保存 |
| `accuracy` | `accuracyM` | 原样保存 |
| `speed` | `speedMps` | `-1` 换成空值 |
| 无 | `trackingSegmentUuid` | 留空，由现有的时间和距离规则断线 |
| `heading`、`course`、`altitude`、`verticalAccuracy`、`distance`、`param1`–`param3` | 不保存 | Vago 没有使用这些值的功能；`param` 的含义只是推测 |

**到访 `*pl.json` → `VISIT`**

| 来源 | Vago | 处理 |
| --- | --- | --- |
| `markers.timestamp` | `occurredAt` | 到达时间 |
| `markers.departureTimestamp` | `endedAt` | 缺少该键时为空 |
| `markers.latitude`、`longitude`、`horizontalAccuracy` | 坐标、`accuracyM` | 原样保存 |
| `markers.param1` | 用来查找 `visitPlaces.id` | 找不到对应地点时报错 |
| `markers.title`，为空时用 `visitPlaces.name` | `locationName` | 优先使用用户写的标题 |
| `markers.subtitle` | `note` | 空字符串换成空值 |
| `visitPlaces.address` | `address` | 保留原文，不拆分 |
| `isDeleted = 1` 的 marker | 不导入 | 用户已经删除 |
| `visitCategories`、`param4`、`visitCount` | 不保存 | 分类表没有和到访关联；次数可以重新计算 |
| `flashNotes` | 不导入 | 样例为空，结构未知。非空时在预览页显示未导入的条数 |

**航班 `*fl.csv` → 交通行程**

| 来源 | Vago | 处理 |
| --- | --- | --- |
| 无 | `mode` | 固定为 `FLIGHT` |
| `departureTimestamp`、`arrivalTimestamp` | 出发、到达时间 | 时差由机场时区和当天日期算出 |
| `departureAirport`、`arrivalAirport` | 地点和坐标 | 用三字码查机场表 |
| `flightNumber`、`airlineIcao` | `serviceNumber`、`carrier` | 空字符串换成空值 |
| `cabinClass`、`seatNumber`、`seatType`、`aircraftType`、`notes` | 同名 | 空字符串和 `"None"` 换成空值 |
| `price` | `price` | 文件没有币种；有价格时由用户在预览页选择 |
| `pnr` | 不保存 | 见 3.2 |
| `travelPurpose`、`tailNumber`、`param` 各列、`createdAt` | 不保存 | 旅行中用不到，或含义未知 |

机场表 `Resources/airports.csv` 随 App 打包，导入时不联网。数据来自 [mwgg/Airports](https://github.com/mwgg/Airports)（MIT 许可），只保留有三字码的 7917 个机场，三字码没有重复，时区和坐标都有效。查不到三字码时，时差按预览页选定的时区计算，这条记录没有坐标，不画线。

### 5.3 重复记录

每条记录都有固定编号，同一文件导入多次不会增加数据。

| 来源 | 编号 |
| --- | --- |
| Vago 足迹 | 文件中的 `client_event_uuid`。没有连字符的 UUID 补成标准格式；不是 UUID 时用原文生成 UUIDv5。现有打卡上传代码要求编号必须是 UUID，否则 App 会终止 |
| Vago 交通行程 | `legUuid`；留空时由 `mode`、出发时间、起止地点和班次生成 UUIDv5 |
| Dots of Life 轨迹 | 由 `dol:pt:<timestamp>` 生成 UUIDv5 |
| Dots of Life 到访 | 由 `dol:visit:<timestamp>` 生成 UUIDv5。不使用地点编号，因为合并地点后编号会改变 |
| Dots of Life 航班 | 由 `dol:flight:<出发时间>:<出发机场>:<到达机场>` 生成 UUIDv5 |

编号已存在时：

- GPS 点和坐标、时间保持本机内容。
- 到访原来没有离开时间、新文件中有时，补上离开时间。
- 行程、日程、打卡文字和交通行程默认保留本机内容。预览页显示有多少条内容不同，并提供“用文件内容覆盖”开关，默认关闭。

用户在 App 中单独删除过的打卡，再次导入时按新记录写入，表示恢复这条打卡。

另外两种情况按内容判断：

- **两个 App 同时记录过同一段路。** 两组点按时间交错后，线会反复断开。先把目标行程中来源不同的已有 GPS 点合并成时间段（相邻点间隔不超过 20 分钟算同一段），落在这些时间段内的导入点跳过。
- **打卡太近。** 导入的打卡与同一行程已有打卡相距不足 30 米时跳过，否则上传会一直被服务端拒绝。

### 5.4 行程编号

服务端的行程编号在所有用户之间唯一。

- `accountKey` 与当前账号相同：使用原编号。
- `accountKey` 不同：用当前用户编号和原行程编号生成 UUIDv5，再次导入时仍得到同一编号。
- 只选了 CSV、没有 JSON：依次查找原编号和换算后的编号，都找不到时按 5.5 选择行程。
- 行程曾在网页端删除：`POST /travel/trips` 的可选字段 `restoreDeleted` 为真，并且行程属于当前用户时，服务端恢复它；不带这个字段时返回 409。只有导入产生的上传请求带这个字段，确认页说明“已在网页端删除的行程会恢复”。

### 5.5 为没有行程的记录选择行程

每条足迹都必须属于一份行程，而 Dots of Life 没有行程概念。预览页先按日期自动匹配：

1. 用预览页选定的时区把时间换算成日期，默认手机当前时区，可以修改。到访按到达时间，交通行程按出发时间。
2. 日期只在一份行程的起止日期内时，归入该行程。
3. 日期同时在多份行程内时，由用户在这些行程中选择。
4. 日期不在任何行程内时，把连续日期合成一组，由用户选择归入已有行程、新建行程或不导入。新建时预填起止日期，用户填写名称；结束日期早于今天时状态为已结束。

所有分组都有选择后，才能点击“导入”。归入已有行程不会修改该行程的起止日期。

### 5.6 预览与写入

预览页按行程显示新增的轨迹点、打卡、到访和交通行程数量，以及重复、时间重叠和距离过近而跳过的数量。如果上传开关已打开，同时说明这些足迹会上传到云端。

- 写入前等待正在进行的同步结束，并在写入期间暂停同步。
- 使用后台 `ModelActor` 写入，一次读出已有编号再比较。现有 `saveLocal` 每条都查询一次数据库并占用主线程，不用于批量导入。
- 先写行程、日程和交通行程，再写足迹，每个数据库只在最后保存一次。两个数据库不能一起回滚；如果第二步失败，页面显示错误，用同一文件重新导入会补齐剩余内容，不会重复。
- 新记录标记为待上传，沿用现有的每批 100 条。

### 5.7 追加与全量替换

预览页提供两种导入方式，默认是“追加”。

| 方式 | 结果 |
| --- | --- |
| 追加 | 保留已有数据，按 5.3 的规则只增加新记录 |
| 全量替换 | 先删除旧数据，再写入文件内容，编号相同的记录也换成文件内容 |

替换范围由文件内容决定：

- 文件包含 Vago 行程 JSON：替换当前账号的全部行程、日程、足迹和交通行程。没有选齐同一次导出的文件，或文件记录数不足时，不能全量替换。
- 其他情况：只替换文件中有的类别（轨迹、打卡、到访、飞行、火车），行程和其他类别不变。例如只选航班文件时，只替换飞行记录。

预览页显示将删除的数量，点击“删除旧数据并导入”后还要再确认一次。计划草稿、旅行回忆、偏好和 Agent 对话不受影响。

执行顺序：

1. 调用 `POST /travel-data/clear`，服务端在一个事务中删除对应类别，因此全量替换必须联网。这一步失败时，本机内容不变。
2. 写入本机行程数据库，再写入足迹数据库；每个数据库的删除和新增在同一次保存中完成。
3. 恢复同步，行程按原编号上传；足迹只在“上传足迹到云端”打开时上传。

第 2 步失败时，用同一文件再次全量替换会得到正确结果。被删除的旧数据不能恢复，也不能通过撤销导入找回。

### 5.8 撤销

“我的 > 数据 > 导入记录”列出每次导入的时间、文件名和数量，可以撤销某一次导入。撤销会删除这次新增的 GPS、打卡、到访和交通行程。

- 如果其中有已上传的记录，先删除服务端副本，成功后再删除本机记录；此时需要联网。否则下次同步会把它们重新下载回来。
- 这次新建的行程、恢复的行程和被覆盖的文字不会撤销。“用文件内容覆盖”开关旁说明这一点。

## 6. 显示与 Agent

**到访**

- 显示为独立标记，点击查看名称、地址和每次到访的起止时间；相距 30 米内的多次到访合并成一个标记，地图缩小后图标会互相遮挡的也合并。按天显示和“全部”的规则见[按天查看与“全部”](../footprint/ios/day-view.md)。
- 构建路线前先排除 `VISIT`，避免路线折向地点中心。
- 与到访时间重叠、距离 35 米内的推断停留圆点不再显示。

**交通行程**

- 普通轨迹在速度超过 55 m/s 时断线，飞机巡航和高铁轨迹会变成大量孤立点。因此飞行和火车起止时间内的 GPS 点由该交通行程绘制：相邻点距离不超过 5 公里画实线，其余画虚线。
- 精度差于 1000 米的点不用于交通线。GPS 点距离机场或车站超过 5 公里时，用虚线连接。
- 起止时间内没有 GPS 点时，飞行画大圆弧虚线，火车画直虚线。缺少坐标时只在列表中显示。
- 没有对应交通行程、速度超过 55 m/s 的孤立点不显示。导入的文件中有 3 个以上这类点时，预览页建议同时导入航班或火车文件。
- 地图自动取景不包含飞行和火车，避免一段国际航班把城市地图缩得过小；当天只有飞行或火车时，使用机场或车站的位置。

**服务端使用方**

- 旅行回忆的事实快照增加到访和交通行程，与手动打卡分开列出。
- Agent 的日期范围足迹工具增加到访名称和起止时间，并注明“由其他 App 识别，未经用户当场确认”；行程工具增加交通方式、班次、起止地点和时间。不传递坐标、座位和价格。

## 7. 接口

| 方法与路径 | 改动 |
| --- | --- |
| `GET /travel/transport-legs` | 新增，读取自己的全部交通行程，不含已删除行程的记录 |
| `PUT /travel/transport-legs/{uuid}` | 新增，创建或整条更新，重复提交结果相同 |
| `DELETE /travel/transport-legs/{uuid}` | 新增，软删除 |
| `POST /travel/trips` | 增加可选 `restoreDeleted` |
| `POST /footprints/visits/sync` | 新增，每批最多 100 条，按 `clientEventUuid` 去重；已有记录缺少离开时间时补上 |
| `POST /footprints/location-samples/sync`、`POST /footprints/checkins/footprint` | 增加可选 `dataSource`、`importBatchUuid` |
| `GET /footprints/trips/{tripUuid}/footprints` | 增加查询参数 `includeVisits`，默认 `false`。旧版 iOS 遇到未知类型会解析失败，因此只对新客户端返回 `VISIT` |
| `DELETE /footprints/import-batches/{batchUuid}` | 新增，删除自己在该次导入中上传的足迹 |
| `POST /travel-data/clear` | 新增，按 `kinds` 清除自己的旅行数据，供全量替换使用。取值为 `TRIP`、`AUTO_GPS`、`MANUAL_CHECKIN`、`VISIT`、`FLIGHT`、`TRAIN`；包含 `TRIP` 时清除全部类别，已结束的行程也会清除 |

所有接口都从登录信息取得用户编号，并检查行程归属。文件内容、坐标和地点名称不写入日志。

## 8. 代码位置

| 内容 | 位置 |
| --- | --- |
| 数据库迁移、交通行程与到访接口、`restoreDeleted`、按导入批次删除 | `services/vago-ai/migrations/versions/20261212_01_add_data_transfer.py`、`app/travel/transport_service.py`、`app/footprints/`、`docs/database/db_schema.sql` |
| 全量替换前清除云端旧数据 | `services/vago-ai/app/travel_data/` |
| iOS 本机字段、每日预算、交通行程的存储与同步 | `Core/LocalFootprintStore.swift`、`Core/FootprintImportWorker.swift`、`Core/LocalTripStore.swift`、`Core/TransportLeg.swift`、`Core/CloudSyncStore.swift` |
| 文件读写、字段换算、去重和行程匹配；均为不依赖界面的函数 | `Core/DataTransfer/` |
| 导出、导入、预览和导入记录页面 | `Features/DataTransfer/`，入口在 `Features/Profile/ProfileView.swift` |
| iOS 交通一栏与地图 | `Features/Trips/TransportLegViews.swift`、`Features/Footprints/TransportRoute.swift`、`Features/Footprints/FootprintVisitMarker.swift` |
| Web 地图与日程页 | `apps/vago-web/src/utils/transportGeometry.js`、`src/components/TransportLegList.jsx`、`src/pages/FootprintPage.jsx`、`src/pages/ItineraryPage.jsx` |
| 旅行回忆与 Agent 工具 | `app/memory/`、`app/agent_runtime/` |

部署时先执行 `alembic upgrade head` 并更新服务端，再更新 iOS。

## 9. 验证

macOS 上的 `TabularData` 读取样例的结果：

| 检查 | 结果 |
| --- | --- |
| 读取 `footprints-sample.csv` | 112 行、13 列，首行坐标与原文一致 |
| 带 BOM 的文件 | 首列名正确，没有多余字符 |
| 只有表头的 `flights-sample.csv` | 0 行、21 列，不报错 |
| 整数列中出现文字 | 抛出错误，包含行号和内容 |
| 备注含逗号、引号和换行 | 写出后读回一致 |
| 13 万行、10 MB 轨迹 | 解析约 0.06 秒（Release 编译，未测手机） |

自动测试已通过：

| 测试 | 检查内容 |
| --- | --- |
| `VagoIOSTests/DataTransferTests.swift` | 导出后导入空数据库逐字段一致；同一文件导入两次第二次新增 0 条；样例轨迹 112 条、到访 12 条；有一条错误时不写入；换账号导入；撤销；时间重叠跳过；全部替换与按类别替换；2.8 万个轨迹点 |
| `VagoIOSTests/DataTransferLiveTests.swift` | 连接本机后端：导入并上传后另一台设备取得全部内容；已结束行程的日程和航班同步后状态不变；服务端删除行程后重新导入会恢复；撤销后两端的足迹都不再出现；全量替换后两端都只剩文件内容 |
| `services/vago-ai/tests/test_data_transfer_api.py` | 归属校验、重复提交、恢复行程、按批次删除、旧客户端不返回 `VISIT` |
| `apps/vago-web/src/utils/transportGeometry.test.js` | 交通线、到访合并、跨 180° 经线、当地时间 |

`DataTransferTests` 通过环境变量 `VAGO_DOL_SAMPLE_DIR` 读取样例目录；`DataTransferLiveTests` 另外需要 `VAGO_LIVE_PHONE` 和 `VAGO_LIVE_CODE`，验证码只能用一次，每次只运行一个测试。全量替换测试会清空账号数据，只能使用专门的测试账号。样例来自真实轨迹，不提交到 Git。

尚未完成的检查：

- 在真机上导入约 2.8 万个轨迹点，期间页面可以滚动，完成后地图正常显示。
- 航班样例只有表头，字段对应依据样例说明文档；需用含记录的 Dots of Life 航班文件核对。
- 在 iOS 界面上依次操作导入、导出、交通编辑和地图。
