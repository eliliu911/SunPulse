[English](README.md) | **简体中文**

# SunPulse

SunPower PVS6 光伏网关的本地只读监控：一个原生 macOS App、一个带本地 API 的采集后台（`sunpulsed`）和一个存在你 Mac 上的 SQLite 数据库。数据不上云。

当前版本见 [`VERSION`](VERSION) 和 [`CHANGELOG.md`](CHANGELOG.md)（撰写时为 0.11.10）。

## 功能

- **实时监控。** 约每 10–20 秒更新一次光伏发电、家庭用电和电网购电 / 送电，并提供：
  - 能量流动画；
  - 自用率与自给率；
  - 今日电量和净购电；
  - 可以往回拖动的当日时间轴。
- **逐块面板。** 每个微逆的功率、铭牌占比、直流 / 交流电压和电流、温度、今日与累计电量，以及今天的曲线和所在阵列中位数的对比。面板可以分成阵列，并填写朝向和倾角。SunPulse 能根据一个晴天的功率曲线建议每块面板属于哪个阵列，但从不自动应用。
- **屋顶全息图。** 屋顶 3D 视图，面板在真实位置，并显示太阳轨迹。包括：
  - 按发电量着色的热力图；
  - **热成像**图层，显示微逆散热片温度；
  - **月亮轨迹**，以及月相、月出 / 中天 / 月落和月食，全部在本机计算；
  - 在时间轴上回放当天。
- **历史。** 日 / 周 / 月 / 年日历、每日堆叠柱、功率曲线和晴天预期。数据缺失按缺口显示，不会补造。
- **预警中心。** 规则覆盖：
  - 网关离线、重启、闪存将满；
  - 电表数据停滞；
  - 面板无数据、偏低或过热；
  - 发电偏低；
  - 夜间购电；
  - 后台服务停止。

  预警分三个级别（严重、警告、提示），流程为待定 → 活动 → 已确认 → 已恢复，可以静音。可以设置免打扰时段，每条规则的时长和阈值都能调整。历史保存一年，可筛选并导出 CSV。通知和菜单栏图标随预警级别变化。
- **网关健康记录。** 每小时记录 PVS6 的 CPU、内存、闪存占用和磨损、运行时间与重启次数，保存一年。页面还显示时钟偏差，以及两块电表的全部读数（分相、无功功率、功率因数、累计值）。
- **菜单栏。** 一眼看到发电和用电，点开有详情。关闭窗口后可以只留在菜单栏。
- **本地 API。** 监听 `127.0.0.1`、需要令牌的 JSON API，方便你自己的脚本和看板使用（见下文）。
- **Liquid Glass 外观。** macOS 26 起窗口半透明，卡片、提示条和按钮使用系统玻璃材质。弹出菜单和日期选择采用“系统设置”式的无边框样式。App 跟随系统的“减少透明度”（改用不透明外观）和“增强对比度”（边框更明显）设置。
- **语言。** 英文和简体中文。默认跟随系统，也可以在设置里选择。

## 截图

所有截图都来自虚构的演示站点（模拟数据、假序列号且已遮蔽、网关地址为 `pvs6.local`）。截图由 App 自己绘制，因此看不到窗口的 Liquid Glass 半透明效果。

| | |
| --- | --- |
| ![总览](docs/screenshots/overview-zh.png) | ![面板](docs/screenshots/panels-zh.png) |
| **总览**：实时功率、能量流、自用率与自给率，以及当日时间轴 | **面板**：每块面板的读数，以及单块面板的详情 |
| ![屋顶全息图](docs/screenshots/roof-zh.png) | ![预警](docs/screenshots/alerts-zh.png) |
| **屋顶全息图**：面板按实际位置排列、按发电着色，太阳轨迹、阵列汇总和月亮 | **预警**：当前预警、无边框菜单和日期的历史筛选、导出 CSV |
| ![网关与电表](docs/screenshots/gateway-zh.png) | ![设置](docs/screenshots/settings-zh.png) |
| **网关与电表**：PVS6 状态、闪存磨损、时钟偏差、每小时健康记录和两块电表 | **设置**：设备、采集间隔和本地 API，采用“系统设置”的样式 |

## 系统要求

- macOS 14 或更高。Liquid Glass 外观需要 macOS 26，更早的系统使用材质外观。
- 构建需要 Xcode 16 或更高（Swift 6 编译器）。首次构建时，Swift Package Manager 会下载 [GRDB.swift](https://github.com/groue/GRDB.swift) 和 [Hummingbird](https://github.com/hummingbird-project/hummingbird)。
- 一台在局域网内能从 Mac 访问到的 SunPower PVS6，以及它的本地登录用户名和密码。

## 安装

目前没有预编译的下载包，需要从源码构建并安装：

```sh
git clone https://github.com/eliliu911/SunPulse.git
cd SunPulse
swift test                      # 可选：运行单元测试
scripts/make-app.sh --install   # 构建 build/SunPulse.app 并安装到 /Applications（或 ~/Applications）
```

App 包里自带 `sunpulsed`（`SunPulse.app/Contents/Helpers/sunpulsed`）。App 会把它注册成登录项后台服务 `app.sunpulse.sunpulsed`。

**更新。** 安装好的 App 每 60 秒检查一次本地构建。默认位置是 `~/WorkSpace/SunPulse/build/SunPulse.app`，可在 设置 › 关于 修改。那里有更新的构建时，会出现提示条提供更新；App 闲置约 2 分钟后也会自动安装。新版本的后台服务正常运行之前，旧版本会一直保留；3 分钟内没有运行起来就换回旧版本。数据库、设置、令牌和密码都不受影响。

## 配置

首次启动时，设置向导会依次询问：

1. **网关**：地址（例如 `https://<pvs6-host>`）、用户名和密码。“测试连接”会只读地登录一次，显示型号、固件和序列号后 4 位，然后退出。
2. **额定功率**，并根据目前观测到的最高发电给出估算建议。
3. **位置**（可选）。可以离线搜索城市、使用一次当前位置（保留两位小数），或手动输入经纬度。位置只用来计算太阳和月亮的位置。

之后都可以在**设置**里修改：

- 设备和采集间隔；
- 后台服务（状态、启动 / 停止、日志）；
- 菜单栏；
- 预警通知、免打扰时段和预警规则；
- 位置和时区；
- 面板分组；
- 显示和语言。

站点设置存在本地数据库的 `setting` 表里，App 和 `sunpulsed` 共用。密钥从不写进数据库：网关密码是一个权限为 0600 的文件（`~/Library/Application Support/SunPulse/pvs-password`），或者存在钥匙串里；API 令牌是同一目录下的 `api-token`（0600）。

## 架构

| 部分 | 作用 |
| --- | --- |
| **SunPulse.app**（`SunPulseApp`，SwiftUI） | 窗口、菜单栏图标和设置。通过本地 API 和共享数据库读取数据。 |
| **sunpulsed**（`SunPulseDaemon`） | 以登录项运行的后台服务。轮询 PVS6，推算功率和电量，判断预警规则，并提供本地 API。同时只运行一个实例。 |
| **SunPulseKit** | PVS6 客户端（登录、`/vars` 查询、仅在网关拒绝会话时重新登录、证书指纹锁定），以及数据模型、varserver 解析、功率 / 电量推算、预警规则、日月位置和多语言文案。 |
| **SunPulseStore** | 基于 GRDB 7 的 SQLite：表结构迁移、写入、历史查询和保留策略。 |
| **sunpulse-probe** | 只读探测命令行工具（`swift run sunpulse-probe https://<pvs6-host> > probe.json`），输出里的序列号只保留后 4 位。 |
| **sunpulse-stress** | 用模拟 PVS6（不联网）做压力测试，也用来生成截图用的演示站点。 |

**采集。** 发往网关的请求逐个发出，共用一个登录会话。

- 实时数据和电表：每 10–20 秒。
- 设备：每 60 秒。
- 网关信息：每 5 分钟。
- 健康记录：每小时。

网关不响应时，SunPulse 停止常规轮询，改为一次只发一个轻量探测，间隔逐步加长，最长 5 分钟。

**数据。**

- 时间一律用 Mac 收到数据的时间（UTC 秒）。
- 电量只由累计计数器计算。
- 按 15 分钟和本地自然日汇总。
- 保留期限：实时样本 30 天；电表 / 逆变器 / 网关原始样本 7 天；电量汇总和预警长期保存；网关健康记录 1 年。

### 本地 API

基础地址 `http://127.0.0.1:8787/api/v1`。每个请求都要带 `Authorization: Bearer <令牌>`，令牌就是 `~/Library/Application Support/SunPulse/api-token` 文件的内容。响应格式为 `{"data": …}`，时间为 UTC epoch 秒，不含任何本地化文字：预警只给出代码和参数，由各客户端翻译。请求有限速。

| 路径 | 返回 |
| --- | --- |
| `GET /status` | 采集状态（各任务最近成功 / 失败、连接状态） |
| `POST /poll` | 让采集后台立即轮询 |
| `GET /live` | 最新实时样本（发电、电网、用电，单位 kW） |
| `GET /meters`、`GET /inverters`、`GET /gateway` | 电表、逆变器和网关的最新读数 |
| `GET /gateway/health?days=` | 网关每小时健康记录 |
| `GET /inverters/:serial/history` | 单块面板的历史 |
| `GET /history/power?from=&to=&step=` | 功率曲线 |
| `GET /history?period=&start=` | 历史页报告 |
| `GET /history/energy?period=day\|month\|year&from=&to=` | 电量汇总 |
| `GET /history/energy/slots`、`GET /history/energy/gaps` | 15 分钟电量和数据缺口 |
| `GET /history/inverter`、`GET /history/inverters/median` | 单块面板和中位数面板的曲线（含散热片温度） |
| `GET /panels/assignment` | 面板 → 阵列的建议分配及置信度 |
| `GET /alerts?open=&level=&code=&from=&to=&limit=` | 预警 |
| `POST /alerts/:id/ack`、`/mute`、`/unmute` | 确认或静音预警 |
| `GET /alerts/rules`、`PUT /alerts/rules/:id` | 预警规则及其设置 |
| `GET /diagnostics/inventory` | 只读的设备清单诊断（序列号已遮蔽） |

## 隐私

- **一切都留在你的 Mac 上。** 数据、设置和密钥都在本机，没有账号、云服务或遥测。日月位置、城市搜索和时区都离线完成。
- **对 PVS6 只读访问。** SunPulse 只做登录、读取（`/vars?match=…` 等 GET 请求）和退出，从不写入网关变量，也不改网关配置。
- **API 只监听 `127.0.0.1`**，并且需要令牌。
- **诊断和探测输出**中的序列号只保留后 4 位，从不包含密码或 Wi‑Fi 设置。

## 开发

```sh
swift build
swift test
scripts/make-app.sh --dev   # 在 build/dev 生成 “SunPulse Dev.app”（独立 bundle id，从不安装）
```

每个发布版本都要提高版本号（`scripts/bump-version.sh patch|minor`），并在 `CHANGELOG.md` 写一条带日期的中英文说明；没有说明时 `scripts/make-app.sh` 拒绝正式构建。App 在 设置 › 关于 显示最近几个版本的更新内容。

文案在 `Sources/SunPulseApp/Resources/Localizable.xcstrings` 和 `Sources/SunPulseKit/Resources` 里。源语言为简体中文，第二语言为英文。有测试检查每条预警在每种语言下都有翻译。

## 参考

- [pypvs LocalAPI.md](https://github.com/SunStrong-Management/pypvs/blob/main/doc/LocalAPI.md)
- [PVS6 varserver 变量表](https://github.com/SunStrong-Management/pypvs/blob/main/doc/varserver-variables-public-pvs6.csv)

## 许可

[MIT](LICENSE)。可以自由使用、修改和分发 SunPulse（包括商用），但所有副本或重要部分中都必须保留版权声明和许可文本。
