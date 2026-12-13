# Travel Map 后续验收与实施计划

**状态：待验收清单，2026-10-15 整理。** 旧 Phase 1–6 的实施过程与 Phase 7 的详细实验方案已移至[历史快照](../../../archive/footprint-ios-implementation-plan-pre-cleanup.md)。这些阶段曾标记“已完成”，本文件不把代码完成等同于真机或浏览器体验验收。产品与数据语义见[设计说明](design.md)。

## 已有基础

- iOS 已有“始终”权限下的持续记录、本机足迹数据库、默认关闭的足迹上传、MapKit 当前与历史行程地图、打卡详情及文本编辑。
- FastAPI 使用 `travel_footprints` 统一保存 `AUTO_GPS` 和 `MANUAL_CHECKIN`；`footprint_type` 区分来源，显式 `trackingSegmentUuid` 保存连续记录边界。兼容旧的 locations/checkins API。
- iOS 与 Web 已有多段轨迹、可信连接规则、双层描边和随缩放调整的自动点；同段打卡可作为轨迹顶点并保留独立标记。iOS 已有停留识别、坐标平滑和随缩放抽稀，Web 使用 Leaflet 折线简化。
- 这些描述是代码现状摘要；每次改动仍以当前代码及相关测试为准。

## 下一轮必须完成的验收

1. **共同数据样例：** 两端使用相同的步行、短暂停止与重启、弱信号、跨城市跳跃、无段 ID 历史、打卡位于可信段内的足迹数据。确认没有虚假长连线，打卡不会跨越段边界，地图不因劣质 GPS 缩远。
2. **视觉与交互：** iOS 真机及 Web 浏览器分别检查街道级与远景缩放下的点密度、双层线可读性、当前位置和打卡标记层级、急转与回头路线。开关自动点时，路线与打卡应保持不变。
3. **本机保存与上传：** 上传关闭时，记录和打卡后检查服务端没有新增足迹；打开后全部补传，地图不闪失、不重复。断网时同样可以记录，重启后数据仍在。历史浏览不改变当前 Trip 的写入归属，账号切换不混入前一账号的点。
4. **持续记录（真机）：** 选择“始终”后锁屏、切换应用、重启手机并解锁，检查足迹是否继续；在系统设置改为“使用 App 期间”或关闭 App 内开关后，确认立即停止。记录一整天的耗电比例。
5. **行程同步：** 断网创建行程并编辑日程，联网后在网页端核对；网页端修改后回到 App 前台，检查本机内容更新；两边都修改时，检查保留的是较晚的一份。
6. **耗时测量：** iOS 在两万个以上定位点的行程上检查首次打开、切换日期、拖动“全部”的流畅度和内存，单元测试中的耗时见[按天查看与“全部”](day-view.md)。Web 用约 100、1,000、5,000 个点测量，再决定是否缓存、分页或由服务端聚合。记录设备、系统、网络及测试数据范围。

自动验证入口：Web `npm run test:footprints`；iOS `VagoIOSTests/` 下的 `FootprintGeometryTests.swift`、`FootprintTrackTests.swift`、`FootprintDayViewTests.swift`、`LocalFootprintStoreTests.swift` 与 `LocalTripStoreTests.swift`；后端 `services/vago-ai/tests/` 下的 `test_footprints_service.py` 与 `test_travel_service.py`。测试通过不能替代真机和浏览器视觉验收；执行前检查本机是否具备可用的 iOS Simulator runtime。

## 按证据触发的后续工作

- 若真实步行转角质量不足，再比较 iOS 当前约 20 米 `distanceFilter` 的采样质量与耗电；不要仅为更密的点降低间距。
- 若大行程出现实测瓶颈，再增加缓存、增量更新、范围读取或几何简化，且不得修改服务端原始足迹事实。
- Web 自动刷新、路线生长动画、深色底图和复杂地图承载层属于单独的体验决策，不作为当前验收前提。
- **World Fog 暂不自动推进。** 仅在用户明确要求时，根据[历史实验方案](../../../archive/footprint-ios-implementation-plan-pre-cleanup.md)重新核对现行代码与数据范围后立项。

交付时记录测试数据、设备与浏览器、操作步骤、期望与实际结果；明确写出已通过、未验证和发现的问题。
