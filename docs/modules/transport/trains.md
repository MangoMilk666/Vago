# iOS “火车”子页面设计

**状态：已实现（2026-12-17），已通过编译；单元测试和第 5 节的真机检查尚未运行。** 对应交通路线界面底部的“火车”子页面。入口、地球组件和“飞行”子页面见[iOS 交通路线界面设计](README.md)，火车距离的算法见[足迹统计页面设计](statistics.md)。

布局和增删改沿用“飞行”子页面：从上到下是年份筛选、地球、统计面板和车票列表。下文只写与“飞行”不同的地方，没有提到的内容与“飞行”相同。

## 1. 范围

| 内容 | 本次 |
| --- | --- |
| 地球上显示乘车路线和车站，可旋转、缩放、点选 | 包含 |
| 按年份筛选、统计面板、车票列表 | 包含 |
| 添加、编辑、删除火车行程，离线可用，沿用自动同步 | 包含 |
| 查找车站，自动填入名称、坐标和时区 | 包含，需要联网 |
| 核对车次、时刻、车站是否真实存在 | 不包含，用户填写什么就保存什么 |
| 沿实际铁路线画路线、列车动态、检票口和站台 | 不包含，现有数据中没有这些内容 |

数据使用现有的交通行程（`TransportLeg`，`mode = TRAIN`），服务端接口、数据表、导入导出和 Web 端都不需要修改。显示当前账号**全部行程**中的火车记录。

## 2. 界面

```mermaid
flowchart TB
    Header["标题“我的火车”、添加按钮"] --> Filter["全部 / 各年份"]
    Filter --> Globe["地球：乘车路线和车站"]
    Globe --> Panel["可拖动的面板，三个停靠位置与“飞行”相同"]
    Panel --> Stats["统计：次数、距离、时长、车站数"]
    Stats --> Tickets["车票列表，按年份分组，最近的在前"]
    Tickets -- 点击车票 --> Globe
    Globe -- 点击路线 --> Tickets
```

`TransportHubView` 中“火车”不再显示“尚未开放”，改为 `TrainsView`。默认打开的仍是“飞行”。切到其他子页面、面板展开或 App 进入后台时，同样暂停地球。

### 2.1 地球

火车贴着地面行驶，单程通常只有几十到几百公里，因此画法与航线不同：

| 内容 | 飞行 | 火车 |
| --- | --- | --- |
| 路线形状 | 离开地面的弧线 | 贴近地面的线：两站之间沿地球表面的最短路线，高度固定为 `GlobeArc.groundRadius` |
| 路线含义 | 两端机场的最短航线 | 两站之间的直线连接，不是实际铁路线；统计面板的说明文字中注明 |
| 端点 | 机场，三字码文字 | 车站，名称文字；超过 6 个字时显示前 6 个字和“…” |
| 最小离地高度 | 0.08，约 510 km | 0.02，约 130 km，画面较短一边约覆盖 90 km，能看清城市之间的路线 |
| 转到某条路线时的最低高度 | 0.25 | 0.06，约 380 km，很短的路线也保留周围的海岸线作为参照 |
| 合并相同路线 | 两端三字码 | 两端车站名称，去掉首尾空格后比较 |

- 放大到 0.02 时，Natural Earth 1:50,000,000 的海岸线会显得粗糙。火车页面以路线为主，陆地只用来辨认大致位置，不更换地图数据。
- 同一车站名称在不同记录中的坐标可能略有不同，地球上的车站圆点使用最近一次出发记录中的坐标。
- 线宽、透明度、选中效果、沿路线移动的亮点、点选距离、面板遮挡时的缩放规则都与航线相同。
- 首次打开时对准最近一段已出发、有两端坐标的火车行程；没有时按当前时区估计经度，不请求定位。
- 缺少任一端坐标的行程不画线，车票照常显示，并注明“缺少车站坐标，地球上不显示”。

乘车期间的 GPS 点仍只显示在行程地图上，地球上不画。

### 2.2 统计

只计算已经出发的火车，未来的写“另有 N 段未出发”。

| 项目 | 计算方法 |
| --- | --- |
| 乘车 | 火车行程的数量，往返算两次 |
| 距离 | 与“统计”子页面相同，使用 `TransportDistance`：乘车期间有 GPS 点时按行程地图的交通线计算，没有时按两站直线距离计算；两端缺少坐标时不计入 |
| 乘车时长 | 到达时刻减去出发时刻，再求和 |
| 车站 | 不重复的车站名称数量 |

- 距离使用同一个计算方法，保证与“统计”子页面中的火车距离一致。GPS 点从本机足迹中按乘车的起止时间读取，在后台计算；算完之前，或刚保存的行程还没算出距离时，显示“计算中”。打开本页面和火车行程有变化时重新计算；计算失败时距离显示“-”，说明文字写明原因。
- 说明文字：“地球上的路线为两站直线连接，不是实际铁路线。距离在有乘车期间的 GPS 时按轨迹计算，否则按两站直线距离估算。”有缺少坐标的行程时，再写“N 段缺少车站坐标，未计入距离”。

**没有火车记录时**，面板显示“还没有火车记录”、“添加火车行程”按钮，以及在“我的 > 数据”中导入的说明。

## 3. 车票与增删改

### 3.1 车票卡片

样式参考 Dots of Life 的车票：白色票面，没有色带和票根，从上到下四行。

| 行 | 内容 | 字段 |
| --- | --- | --- |
| 1 | 居中的“火车票”，右上角是“…”菜单 | |
| 2 | 出发站在左、到达站在右，中间是主题色箭头；站名最多两行，过长时缩小字号 | `departurePlace`、`arrivalPlace` |
| 3 | 出发地当地日期和两端当地时间，例如“12月15日  10:00 开  13:00 到”；到达日期不同时在到达时间后标注 `+1` | 时刻与 `UtcOffsetMinutes` |
| 4 | 左侧是主题色的铁路公司和车次，右侧是席别和座位；没有填写的显示“--” | `carrier`、`serviceNumber`、`cabinClass`、`seatNumber` |

- 车站名称可能很长（例如“Frankfurt (Main) Hbf”），所以不像三字码那样固定一行。
- 票面固定为白色、文字固定为深色，不随深浅模式变化；日间模式加细边框，与白色面板分开。年份写在列表的分组标题上，卡片上只写月和日。
- 座位号最多 16 个字，例如“05车12F”。座位位置、票价和备注不放在卡片上，在编辑页查看。
- 缺少任一端坐标时，卡片底部写“缺少车站坐标，地球上不显示”。
- 使用辅助功能字号时，两站和第 4 行改为上下排列。
- 点击车票在地球上选中路线；右上角“…”菜单提供“编辑”和“删除”。旁白朗读日期、“出发站 开往 到达站”、两端当地时间、铁路公司、车次、席别和座位。

### 3.2 添加和编辑

复用 `TransportLegForm`，从本页面打开时传入 `fixedMode: .train`。所属行程的推荐与新建规则与“飞行”相同，新行程名称默认为“上海虹桥 → 北京南”。

表单改动：

1. 标题为“添加火车行程”或“编辑火车行程”。
2. 车站输入框下增加“查找车站”，打开 `StationSearchView`：
   - 用 MapKit 的 `MKLocalSearchCompleter` 边输入边给出候选，选中后用 `MKLocalSearch` 取得地点详情，只搜索地点（`resultTypes = .pointOfInterest`），并只保留公共交通类地点（`MKPointOfInterestCategory.publicTransport`）。
   - 结果显示名称和地址。选中后填入车站名称、纬度、经度；地点带有时区时同时改为该时区，当地时间保持不变；没有时区时保持原时区。
   - 搜索请求只包含用户输入的文字，不附带用户的位置。输入内容和结果不写入日志。
   - 没有网络或搜索失败时，页面显示“需要联网才能查找车站，也可以直接填写车站名称”；选中的候选取不到位置时，显示“没有找到这个车站的位置，可以直接填写车站名称”。都不影响保存。
3. 纬度和经度输入框保留，可以手动填写或修改查找结果。输入框下的说明改为：坐标可以用“查找车站”填入，也可以手动填写；填写两端坐标后，地球才会画出这段路线，行程地图在没有 GPS 记录时也会画出。

不核对车次是否存在、时刻是否与时刻表一致、所选地点是否真的是火车站。“查找车站”只用于填写坐标和时区，不是必填项。

保存后车票列表、地球和统计立即更新。没有网络时也能增删改。

### 3.3 删除

确认框标题为“删除这段火车行程？”，内容写明日期、“出发站 → 到达站”和“会同时从云端删除，所属行程不受影响”。确认后调用 `TripContextStore.deleteLeg`。

## 4. 代码结构

飞行和火车共用地球、面板布局、年份筛选和统计逻辑，页面和车票卡片分开写，因为两者显示的字段不同。

```mermaid
flowchart LR
    Hub["TransportHubView"] --> Trains["TrainsView"]
    Hub --> Flights["FlightsView"]
    Trains --> Summary["TransportSummary(mode: .train)"]
    Flights --> Summary
    Trains --> Card["TrainTicketCard"]
    Trains --> Globe["GlobeView"]
    Trains --> Form["TransportLegForm(fixedMode: .train)"]
    Form --> Search["StationSearchView"]
    Trains --> Distance["TransportDistance：与统计子页面相同"]
```

代码在 `apps/vago-ios/VagoIOS/`。

| 文件 | 改动 |
| --- | --- |
| `Features/Transport/TrainsView.swift` | 新增：年份、统计、车票列表、选中状态和火车距离的后台计算 |
| `Features/Transport/TrainTicketCard.swift` | 新增：车票卡片和菜单 |
| `Features/Transport/StationSearchView.swift` | 新增：查找车站 |
| `Features/Transport/TransportStatisticsCard.swift` | 新增：从 `FlightsView` 中移出统计面板，按交通方式显示不同的标题和说明 |
| `Features/Transport/TransportText.swift` | 新增：从 `FlightsView` 和 `FlightTicketCard` 中移出距离、时长、当地时间和 `+1` 的文字格式 |
| `Features/Transport/TransportSummary.swift` | 由 `FlightSummary.swift` 改名，改为 `TransportSummary(legs:mode:year:trainDistances:)`。`FlightRoute`、`FlightAirport`、`FlightStatistics` 改为 `GlobeRoute`、`GlobeStop`、`TransportStatistics`，以去掉首尾空格的名称为键，适用于机场和车站；火车的距离使用传入的 `TransportDistance`，没有传入时为“计算中” |
| `Features/Transport/TransportHubView.swift` | “火车”使用 `TrainsView` |
| `Features/Transport/FlightsView.swift`、`FlightTicketCard.swift` | 改用上面共用的类型、统计面板和文字格式，显示不变 |
| `Features/Transport/Globe/GlobeArc.swift` | 增加 `isGrounded`：为 true 时高度为 0，只沿地面最短路线取点 |
| `Features/Transport/Globe/GlobeCamera.swift` | 增加 `GlobeZoom`：`.standard`（飞行和统计，最低 0.08，转到路线时最低 0.25）和 `.ground`（火车，最低 0.02，转到路线时最低 0.06） |
| `Features/Transport/Globe/GlobeView.swift`、`GlobeSceneView.swift`、`GlobeModels.swift` | 接收 `GlobeRoute`、`GlobeStop` 和 `GlobeZoom`；点选结果的机场改为 `.stop`；旁白按交通方式读作“航线、机场”或“路线、车站” |
| `Core/LocalFootprintStore.swift` | 增加 `transportDistances`，调用“统计”页面已有的 `FootprintStatisticsWorker.transportDistances` |
| `Features/Trips/TransportLegViews.swift` | 火车的标题、“查找车站”和坐标说明 |

`Footprints/TransportRoute.swift` 已有同名概念，指行程地图上的交通线，因此地球上的路线命名为 `GlobeRoute`，不使用 `TransportRoute`。

## 5. 测试与验收

单元测试（`TransportTests`，已编写，尚未运行）：

- `testTrainSummary`：只包含火车；往返合并为一条贴地路线；车站名称前后有空格时视为同一车站；缺少坐标和两端相同的行程不画线；车站圆点使用最近一次记录的坐标；过长的站名截短。
- `testGroundedRouteStaysOnGround`：贴地路线的每个点都在 `groundRadius` 上。
- `testTrainDistanceMatchesStatistics`：未出发、缺少坐标的处理；距离与“统计”子页面 `FootprintStatistics` 的火车距离相同；没有算出距离时为“计算中”。有 GPS 点时的距离由 `FootprintStatisticsTests.testTrainDistance` 覆盖。
- `testGroundZoom`：火车页面可以放大到 0.02，飞行页面仍限制在 0.08；转到很短的路线时分别不低于 0.06 和 0.25。
- `testTrainDayOffset`：跨零点到达标注 `+1`。
- “飞行”子页面的现有测试改用新的类型名称，断言不变。

真机检查：

- 30 km 和 1,000 km 的路线都能看清并点选；车站名称较长时文字不重叠。
- 查找车站能填入名称、坐标和时区；断网时可以直接填写名称并保存。
- 添加、编辑、删除后，地球、统计、列表和“统计”子页面的火车距离一致，并已同步到服务端。
- 最大字体和旁白下车票内容完整。
