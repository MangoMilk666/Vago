# Vago iOS

Vago 的原生 iOS 基础客户端。它使用 **Swift + SwiftUI**，直接调用 FastAPI `/api/v1` API，不经过 React、Vite Proxy 或旧 Spring Boot 服务。

这份文档面向熟悉 Python FastAPI / Java Spring Boot、但刚开始接触 iOS 的开发者。当前项目刻意保持小而完整：已跑通登录、会话、当前行程、日程、个人资料与基础足迹采集；照片与旅行回忆属于后续能力。

## 当前能力

- 从 `Info.plist` 读取 API 地址；
- 手机号验证码发送与登录；
- Keychain 安全保存 access / refresh token；
- access token 返回 401 时自动刷新一次并重试原请求；
- 创建、查看和编辑正式行程及每日安排，先保存在本机，联网后与服务端自动双向同步；
- 展示基础个人资料和退出登录；
- 在“我的”页面选择经典靛蓝、海洋青蓝、森林绿或日落暖橘主题，选择保存在本机，应用背景、按钮与地图足迹配色同步切换；
- 在“我的”页面独立选择跟随系统、日间模式或夜间模式；外观选择保存在本机，与主题配色组合生效；
- GPS 足迹与手动打卡默认只保存在本机，用户可在“我的 > 足迹”中打开云端上传；
- 在“记录”页点击打卡标记查看详情，修改名称和备注，或删除这次打卡；删除立即在本机生效，云端副本在联网后删除，规则见[删除手动打卡](../../docs/modules/footprint/ios/checkin-deletion.md)；
- 在“我的 > 数据”中导出行程、足迹、飞行和火车记录，或导入 Vago 与 Dots of Life 的 JSON、CSV 文件，并可撤销某次导入；
- 在“记录”页点击飞机按钮打开交通路线界面，在可旋转、可缩放的立体地球上查看全部飞行航线，按年份筛选统计和机票，并添加、修改、删除航班，规则见[iOS 交通路线界面设计](../../docs/modules/transport/README.md)；
- 在交通路线界面的“统计”子页面按月、按年或按全部时间查看地球上到过的位置、距离、足迹点、探索面积、天数和每日热力图，并根据全部足迹计算等级，规则见[iOS 足迹统计页面设计](../../docs/modules/transport/statistics.md)；
- 足迹地图按天显示轨迹，用底部日期控件切换到其他有足迹的日期；选择“全部”时显示整份行程的定位点，不连线，历史行程地图相同，规则见[按天查看与“全部”](../../docs/modules/footprint/ios/day-view.md)；
- 足迹分为持续（自动）记录和手动记录两种模式：定位权限为“始终”且“我的 > 足迹”中的开关打开时自动记录，其他情况在地图页手动开始和停止；
- Agent 聊天页可用原生 MapKit 搜索地点、比较路线并查看可交互地图；点击地点搜索结果后会保持起终点已选状态，直到用户修改地点；选中路线可作为注明未经服务端核验的文字带入聊天输入框；在中国大陆也可填写日期与停留时间，由 FastAPI 重新查询对应的高德路线，保存到当前会话的候选版本并回读校验结果，成功后显示版本号和保存的路线摘要。地图上的 Apple 路线仍仅供设备预览；
- iOS 与 Web 使用 FastAPI 同一套领域 API 和 JWT 协议。

## 开始前准备

需要 macOS 和 Xcode 26（项目最低部署版本为 iOS 17）。不需要 CocoaPods。首次打开项目时，Xcode 会通过 Swift Package Manager 下载折线简化库 SwiftSimplify 1.1.1，需要能访问 GitHub。

1. 启动 FastAPI：进入 `services/vago-ai` 后，使用项目现有虚拟环境启动服务。
2. 确认 `GET http://127.0.0.1:8000/health` 可访问。
3. 在 Finder 双击 [VagoIOS.xcodeproj](/Users/henrysang/Documents/Vago/apps/vago-ios/VagoIOS.xcodeproj)，或在 Xcode 中选择 **File > Open**。
4. 顶部 Scheme 选择 `VagoIOS`，目标设备选择一个 iOS Simulator，按 `Cmd + R` 构建并运行。

首次真机运行前，需在 Xcode 的 **Signing & Capabilities** 选择自己的 Team，并将 `com.vago.ios` 改为唯一的 Bundle Identifier。

## 目录与职责

```text
apps/vago-ios/
├── VagoIOS.xcodeproj/       # Xcode 工程配置、Build Settings、运行目标
├── VagoIOS-Info.plist       # App 元数据与 API 地址配置
├── VagoIOS/
│   ├── App/                 # App 入口、全局会话注入、根导航
│   ├── Core/                # API、认证、Keychain、网络模型等跨页面基础能力
│   ├── Features/            # 业务页面，按 Auth / Trips / Profile 分组
│   └── Resources/           # 图片、字符串、本地资源；airports.csv 是机场表，land.usdz 是地球的陆地网格
├── Tools/                   # 生成资源文件的脚本，不编译进 App
└── README.md
```

与后端分层的大致对照：

| iOS 目录 | 类比 FastAPI / Spring Boot | 当前代码 |
|---|---|---|
| `App/` | 应用启动、依赖装配 | `VagoIOSApp`、`RootView` |
| `Core/Models.swift` | Pydantic schema / DTO | API 响应与行程模型 |
| `Core/APIClient.swift` | HTTP client + auth middleware | `APIClient`、`SessionStore` |
| `Core/KeychainStore.swift` | 安全凭证存储适配器 | Keychain 的 token 读写 |
| `Features/` | Controller 之后的页面层 | SwiftUI 页面与展示状态 |

SwiftUI 项目不像 Spring Boot 有固定的 controller/service/repository 三层。建议将可复用的网络、持久化和领域模型留在 `Core`，将特定业务 UI 放在 `Features/<Feature>`，避免所有代码堆进一个 View。

## 请求与认证链路

```text
LoginView
  -> SessionStore.login()
  -> APIClient POST /api/v1/auth/login/phone
  -> FastAPI 返回 accessToken / refreshToken / sessionId
  -> KeychainStore 写入 iOS Keychain

后续业务请求
  -> APIClient 自动添加 Authorization: Bearer <accessToken>
  -> 401 时 POST /api/v1/auth/token/refresh
  -> Keychain 替换新 token，并仅重试一次原请求
```

服务端的 refresh token 已按 `user_uuid + session_id` 存储。这意味着同一个账号的 iOS 与 Web 登录不会互相覆盖 refresh token。`session_id` 不等同于数据库设备表：当前是足够支撑双端并行登录的 Redis 会话标识，设备列表和全设备注销将后续按产品需求建设。

启动时先读取 Keychain 和与当前会话绑定的本地用户资料，已有资料会立即进入主界面，服务端验证随后进行。行程列表与记录页直接显示本机数据，同时在后台同步；资料读取超过 5 秒、同步读取超过 10 秒未响应即取消。服务端明确拒绝会话时退出登录。

## Swift / SwiftUI 快速入门

### 类型、结构体与协议

Swift 强类型且偏向使用 `struct` 表示数据。`Codable` 是 `Encodable` 和 `Decodable` 的组合，角色接近“可序列化 + 可反序列化的 Pydantic DTO”。

```swift
struct Trip: Decodable, Identifiable {
    let uuid: String
    let title: String
    let status: Int

    var id: String { uuid }
}
```

- `let`：不可重新赋值，类似 Python 中约定不可变的变量，但由编译器强制。
- `var`：可变属性。
- `String?`：可空值，类似 `str | None`。
- `Identifiable`：为 SwiftUI 列表提供稳定 `id`，对应 React `key` 的需求。

### 声明式 UI

SwiftUI 的 `View` 类似 React 函数组件：`body` 声明“状态在当前值下应展示什么”，而不是命令式创建和销毁控件。

```swift
@State private var isLoading = true

var body: some View {
    if isLoading {
        ProgressView()
    } else {
        Text("加载完成")
    }
}
```

- `@State`：当前 View 自己拥有的可变状态，类似 React `useState`。
- `@StateObject`：当前 View 创建并长期拥有的引用对象；本项目根节点用它创建唯一 `SessionStore`。
- `@EnvironmentObject`：从上层视图树注入的共享对象，类似 React Context / 依赖注入。
- `@Published`：`ObservableObject` 的可观察属性，值改变时依赖它的页面会重绘。

不要在 `body` 内进行网络请求或写入状态；`body` 会因为状态变化多次执行。当前页面在 `.task { await load() }` 中发起异步加载。

### async / await 与 Actor

Swift 的 `async/await` 与 Python 类似：

```swift
Task {
    let trips: [Trip] = try await client.request(path: "travel/trips")
}
```

- `Task {}`：从按钮点击等同步回调启动异步任务。
- `try await`：请求可能抛出错误且会挂起等待网络结果。
- `do / catch`：类似 Python `try / except`。
- `@MainActor`：要求对象状态只在 UI 主执行上下文访问。它解决 Swift 6 的并发数据竞争检查；`URLSession` 等待网络时不会卡住界面。

## API 配置与网络调试

API 根地址位于 [VagoIOS-Info.plist](/Users/henrysang/Documents/Vago/apps/vago-ios/VagoIOS-Info.plist) 的 `VAGO_API_BASE_URL`：

| 运行位置 | 推荐地址 |
|---|---|
| iOS Simulator 与 FastAPI 同机 | `http://127.0.0.1:8000/api/v1` |
| 真机与 FastAPI 同一 Wi-Fi | `http://<Mac局域网IP>:8000/api/v1` |
| 测试 / 生产 | `https://api.example.com/api/v1` |

真机里的 `127.0.0.1` 指向手机自身，绝不是开发 Mac。用 `ipconfig getifaddr en0` 获取 Mac 的 Wi-Fi IP；还需要让 FastAPI 监听 `0.0.0.0`、确认防火墙放行端口 8000。

当前 plist 允许本地网络 HTTP，目的是便于开发联调。生产环境必须使用 HTTPS，并移除对任意 HTTP 的放行；不要把 token、数据库密码或 API 密钥写入 plist 或提交到 Git。

Xcode 常用操作：

| 操作 | 快捷键 / 位置 | 用途 |
|---|---|---|
| 运行 | `Cmd + R` | 编译、安装并启动 App |
| 停止 | `Cmd + .` | 停止当前运行进程 |
| 打断点 | 点击代码行号左侧 | 暂停观察变量和调用栈 |
| 单步执行 | `F6` / `F7` / `F8` | Step Over / Into / Out |
| 控制台 | `Cmd + Shift + Y` | 查看 `print`、运行日志和错误 |
| 清理构建缓存 | `Cmd + Shift + K` | 解决偶发旧产物问题 |

建议第一次调试时在 `APIClient.perform` 的 `URLSession.shared.data(for:)` 后设断点，检查：请求 URL、`Authorization` 头、HTTP 状态码、FastAPI 返回的 `{code,message,data}`。

若 Xcode 报出 `missing or invalid CFBundleExecutable`，表示自定义 `Info.plist` 缺少 `CFBundleExecutable`。本项目已配置为 `$(EXECUTABLE_NAME)`；清理构建目录后重新运行即可。

## 命令行构建

不打开 Xcode 时，可在仓库根目录执行：

```bash
xcodebuild \
  -project apps/vago-ios/VagoIOS.xcodeproj \
  -scheme VagoIOS \
  -sdk iphonesimulator \
  -configuration Debug \
  -derivedDataPath /private/tmp/VagoIOSDerived \
  build CODE_SIGNING_ALLOWED=NO
```

`-derivedDataPath` 将 Xcode 缓存放到临时目录，便于 CI 或受限环境构建。实际安装到真机仍必须启用代码签名。

## 重新生成地球的陆地网格

`land.usdz` 已经随仓库提供，只有更换地图数据时才需要重新生成。数据来自 Natural Earth 1:50m 的 Land（`ne_50m_land.zip`）和 Lakes + Reservoirs（`ne_50m_lakes.zip`），属于公有领域。转换需要 GDAL 的 `ogr2ogr`。

先在 `apps/vago-ios/Tools` 建立虚拟环境并安装脚本使用的库：

```bash
python3 -m venv .venv
```

```bash
.venv/bin/pip install shapely mapbox-earcut usd-core
```

把两个压缩包放在同一个目录，在该目录中转换为 GeoJSON：

```bash
ogr2ogr -f GeoJSON -select "" land.geojson /vsizip/ne_50m_land.zip
```

```bash
ogr2ogr -f GeoJSON -select "" lakes.geojson /vsizip/ne_50m_lakes.zip
```

最后在仓库根目录生成网格，前两个参数换成上一步文件的路径：

```bash
apps/vago-ios/Tools/.venv/bin/python apps/vago-ios/Tools/build_land_mesh.py land.geojson lakes.geojson apps/vago-ios/VagoIOS/Resources/land.usdz
```

生成后运行 `TransportTests`，其中会检查网格的半径和三角形大小。

## 常见问题

**登录后立刻回到登录页**：检查 FastAPI `JWT_SECRET_KEY` 已配置、Redis 可用，以及 iOS 的 API 地址是否指向同一套 FastAPI 服务。

**验证码发送失败**：当前后端验证码状态保存在 Redis，确认 Redis 运行且没有触发 60 秒发送间隔限制；开发环境验证码会记录在 FastAPI 日志中。

**真机无法访问服务**：检查 Mac 与手机在同一网络、FastAPI 不是只绑定 `127.0.0.1`、使用的是 Mac 局域网 IP、系统防火墙没有拦截端口。

**日期解码失败**：`Models.swift` 的 `Date` 依赖服务端 ISO 8601 时间格式；若后端 contract 改为自定义格式，应同步调整 `APIClient` 的 `JSONDecoder.dateDecodingStrategy`。

**不要怎么做**：不要把 refresh token 放进 `UserDefaults`（等价于明文偏好存储）；不要绕开 `APIClient` 各页各自手写 Authorization；不要把 iOS 当作 Web 的缩小版来同步迁移全部页面。

## 本机数据、同步与后台记录

| 数据 | 本机保存位置 | 与服务端的关系 |
| --- | --- | --- |
| GPS 足迹、手动打卡、导入的到访 | `LocalFootprintStore`（SwiftData） | 默认不上传；打开“上传足迹到云端”后自动上传。服务端返回的内容只补充或更新本机 |
| 行程、每日安排、飞行和火车 | `LocalTripStore`（SwiftData） | 自动双向同步，两边都改过时保留修改时间较晚的一份 |
| 上传开关、持续记录开关、记录行程 | `UserDefaults` | 不上传 |

`CloudSyncStore` 在启动、回到前台、恢复网络、修改行程和手动刷新时同步；App 停留在前台期间，网页端的新修改要等下一次同步才会出现。请求失败后间隔 30 秒起重试，最长间隔 5 分钟。

定位权限为“始终”、已选定记录行程且“持续记录足迹”打开时，App 自动记录，约每移动 20 米生成一个点，切换应用或锁屏后不停止。系统结束 App 后，较大的位置变化会让系统在后台重新启动 App 并继续记录，中间的路程没有足迹。用户强制退出 App 后，iOS 不保证自动重新启动。完整规则见[足迹设计](../../docs/modules/footprint/ios/design.md)。

卸载 App 会删除只存在本机的数据。卸载前可在“我的 > 数据”中导出文件，之后重新导入，规则见[数据导入与导出设计](../../docs/modules/data-transfer/README.md)。反向地理编码、照片上传和删除全部云端数据暂未实现。

首次在模拟器测试时，在 Simulator 的 **Features > Location** 选择一个预设位置或 GPX 路线，先在行程详情中设置足迹记录行程，随后在 App 的“记录”页点击“开始记录”。真机需在系统弹窗中允许定位权限，选择“始终”后改为自动持续记录。API 数据库迁移请在 `services/vago-ai` 中执行：

```bash
.venv/bin/alembic upgrade head
```
