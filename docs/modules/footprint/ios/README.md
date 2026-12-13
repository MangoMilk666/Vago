# iOS Footprint Module

本目录汇总 iOS Travel Map / Travel Tracking 的模块文档。

- [设计说明](design.md)：当前地图、定位、轨迹与打卡的稳定语义。
- [按天查看与“全部”](day-view.md)：日期控件、两种显示内容、线条粗细、后台读取和 `MKMapView` 绘制。
- [删除手动打卡](checkin-deletion.md)：操作步骤、本机与云端的处理、服务端接口和验证内容（设计完成，尚未实现）。
- [后续验收与实施计划](implementation-plan.md)：待做的真机、浏览器与性能验证，以及按证据触发的后续工作。
- [轨迹渲染检查与改进方案](track-rendering-review.md)：改动前的问题分析，停留识别、平滑、抽稀和样式的设计与参数（iOS 已实现，画面待检查），以及真实轨迹的试算结果。
- [历史快照](../../../archive/README.md)：旧 Phase 1–6 的完整过程和清理前的详细设计。

该模块收集 GPS、轨迹和手动打卡等真实旅行足迹数据。它们是 Personal Travel Context 的事实来源；iOS 不承载 Agent Runtime，也不负责推断或改写旅行事实。
