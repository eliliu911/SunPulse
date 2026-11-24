# SunPulse

本地 SunPower PVS6 实时监控：macOS 原生 App、本地 API、SQLite。设计文档见项目里的《SunPulse 设计方案 v1》。

Local, read-only monitoring for a SunPower PVS6: a native macOS app, a background collector with a local API, and SQLite.

![SunPulse 总览（深色）/ Overview (dark)](docs/screenshots/overview-dark.png)

<sub>截图均为演示数据（虚构站点、序列号和地址）/ All screenshots show made-up demo data (site, serials and addresses).</sub>

| | |
| --- | --- |
| ![Overview (light)](docs/screenshots/overview-light.png) | ![Panels](docs/screenshots/panels.png) |
| **总览（浅色）** 实时功率、能量流、自用率与自给率 · **Overview (light)** — live power, energy flow, self-consumption and self-sufficiency | **面板** 按阵列分组的热力图和面板详情 · **Panels** — heat map grouped by array, with the panel inspector |
| ![History](docs/screenshots/history.png) | ![Gateway & meters](docs/screenshots/gateway.png) |
| **历史** 日 / 周 / 月 / 年日历浏览、每日堆叠柱、晴天预期 · **History** — day / week / month / year calendar, daily stacked bars, clear-sky expected | **网关与电表** PVS6 状态、闪存磨损、时钟偏差和两块电表的全部读数 · **Gateway & meters** — PVS6 health, flash wear, clock offset and every meter reading |

<p align="center"><img src="docs/screenshots/menubar.png" width="300" alt="Menu bar"><br><b>菜单栏</b> 一眼看到发电和用电 · <b>Menu bar</b> — production and use at a glance</p>

## 当前进度

| 模块 | 状态 |
| --- | --- |
| `SunPulseKit`：PVS6 客户端（登录、cache 查询、自动重登、证书指纹锁定）、数据模型、varserver 解析、功率推算与电量差分、钥匙串、告警代码与多语言文案 | 已完成，已在真机（PVS6，fw 2025.10.20）上只读验证 |
| `sunpulse-probe`：只读探测命令行工具 | 已完成 |
| `SunPulseStore`：SQLite（GRDB 7）表结构、写入、历史查询、保留策略 | 已完成 |
| `sunpulsed`：采集后台 + 本地 API（Hummingbird 2） | 已完成，尚未对真机长时间运行 |
| SwiftUI App 与菜单栏 | 已完成 |

## 版本与更新内容

每个发往正式环境的版本都要提高版本号（`VERSION` → `CFBundleShortVersionString`，构建号是时间戳），并在 `CHANGELOG.md` 写一条带日期的中英文说明。修复用 `scripts/bump-version.sh patch`，新功能用 `scripts/bump-version.sh minor`（更新 `VERSION` 并插入待填写的条目）。`scripts/make-app.sh` 在正式构建时会拒绝：`VERSION` 与最新的 `v*` 标签相同、`CHANGELOG.md` 没有该版本的条目、或条目仍是空的。发布后在对应提交上打本地附注标签 `vX.Y.Z`。App 在「设置 › 关于 › 更新内容」显示最近几个版本，更新安装后提示一次「已更新到 X.Y.Z · 查看更新内容」。

## 构建与测试

需要 macOS 14+ 和 Xcode 16+（GRDB 7 需要 Swift 6 编译器）。首次构建会由 SwiftPM 下载 GRDB.swift 和 Hummingbird 及其依赖。

```sh
swift build
swift test
```

## 只读探测

```sh
swift run sunpulse-probe https://<PVS 地址> > probe.json
```

密码依次从环境变量 `SUNPULSE_PVS_PASSWORD`、钥匙串（service `app.sunpulse`，account `pvs`）读取，都没有时会在终端提示输入。只发送 `/auth?login`、`/vars?match=…` 和 `/auth?logout`，不写入任何变量；输出里的序列号只保留后 4 位。`probe*.json` 已在 `.gitignore` 中。

## 采集后台 sunpulsed

安装版 App（`scripts/make-app.sh --install`）自带 sunpulsed（`SunPulse.app/Contents/Helpers/sunpulsed`），并把它注册成登录项后台服务 `app.sunpulse.sunpulsed`（优先 SMAppService，否则写 `~/Library/LaunchAgents`）。在首次运行引导或「设置 › 设备」填写网关地址和密码后后台自动启动；「设置 › 后台服务」可以查看状态、启动/停止/重启、打开日志（`~/Library/Logs/SunPulse/`）。密码保存在 `~/Library/Application Support/SunPulse/pvs-password`（0600）。缺少密码或网关地址时 sunpulsed 以 0 退出，不会被反复拉起；崩溃时 10 秒后自动重启。

### 站点设置（数据库 `setting` 表）

站点相关的配置不再写死在代码或 `config.json` 里，而是存在共享数据库的 `setting` 表（GRDB 迁移 `v4`）中，App 和 sunpulsed 都以它为唯一来源：网关地址、用户名、证书指纹、额定功率、经纬度、各采集间隔、API 端口、菜单栏/外观偏好、更新来源路径等。

- 代码里的默认值是中性的：没有网关地址、没有位置；额定功率未设置时按已观测到的最大光伏功率向上取整到 0.5 kW 估算（至少 1 kW），界面上标注为「估算」。
- 密钥不进数据库：设备密码仍在 `pvs-password`（0600）或钥匙串，API 令牌在 `api-token`（0600）；表里只记录「已设置」标志（`secret.passwordSet` / `secret.tokenSet`）。
- sunpulsed 启动时读取设置，之后每 5 秒检查一次修订号：采集间隔、额定功率、面板阈值等直接生效；网关地址、用户名、证书、端口、时区或密码改变时它以 75 退出，由 launchd 随后重新拉起。
- 旧安装首次运行新版时，`config.json` 和 App 偏好会被一次性导入（表中已有的键优先）；旧版默认的 6.0 kW 不会被当成用户设置导入。
- 首次运行：没有配置时 App 显示引导页——网关地址、用户名、密码、「测试连接」（只读：登录一次、读取型号/固件/序列号（只显示后 4 位）、退出），然后是额定功率（附估算建议）和可选的位置。之后都可以在「设置 › 设备」修改，同样带「测试连接」。

### 位置

日出日落、昼夜图标和面板判断只按太阳位置计算，从不根据发电曲线推断。「设置 › 位置」（也是引导页里可跳过的一步）提供：离线城市搜索（内置约 1,200 个城市的中英文名、经纬度和 IANA 时区，不联网地理编码；选城市同时设置坐标和时区）、时区选择（默认跟随系统）、「使用当前位置（一次）」（CoreLocation，只保留两位小数）、高级里的手动经纬度，以及今天日出日落的实时预览。都存在 `setting` 表（`site.latitude` / `site.longitude` / `site.timeZone` / `site.locationSource`）。未设置时按时区的代表城市估算，界面标注「按时区估算」，概览页顶部有一行提示。

站点资料文件：配置目录下的 `site-seed.json`（例如从安装图纸整理的位置、面板铭牌功率、阵列朝向/倾角/块数）由 App 和 sunpulsed 按 `id` 只导入一次，表中已有的设置优先、分组只在没有分组时创建、`secret.*` 永不导入。站点数据只在用户的数据库里，不进代码。

### 面板分组

分组是用户自定义的站点配置（`panel_group` 表：名称、可选朝向，以及阵列的方位角、倾角和块数），面板通过 `device.roof` 记录所属分组的 id。没有分组时所有面板显示为「未分组」。分组在「设置 › 面板分组」增删改名、填写方位/倾角/块数，面板归属可以在「面板」页的检查器里修改。旧版按序列号顺序拆成「南/西」两组的布局（不是真实朝向）会在迁移 `v5` 中删除一次，面板回到「未分组」。

方位建议：`GET /panels/assignment` 取最近 7 天里最新的一个完整晴天（数据从日出后 90 分钟内到日落前 1 小时，整体曲线与模型相关系数 ≥ 0.97），对每个阵列按其方位/倾角计算晴空斜面辐照曲线，把每块面板的功率曲线与之拟合，再在各阵列块数约束下用匈牙利算法求最优分配，给出每块面板的置信度（高/中/低）。同方位的阵列之间无法由曲线区分。「面板」页显示建议，用户可「接受建议」、逐个调整或忽略，从不自动应用。没有阵列朝向时退化为按上午/下午发电占比的聚类建议。数据不足一整天时显示「需要一整天数据，明天下午可给出建议」。

低发电告警（`panel.low_output`）只在太阳高度 ≥ 20° 且阵列功率 ≥ 额定 15% 时判断，持续至少 max(设置值, 60) 分钟才报告；分配到有方位角的阵列后只与同朝向的面板比较（同朝向至少 4 块，否则与整个阵列比较）。条件不满足时已打开的低发电告警自动关闭。表格里「铭牌%」列为当前功率占面板铭牌（`panels.nameplateW`）的比例。

面板清单：PVS6 夜间不列出微逆，sunpulsed 在白天第一次采集时把每块面板写入 `device` 表并永久保留，夜间显示为「休眠」并保留最后读数（有测试锁定这一行为）。

开发时也可以在终端直接运行：

```sh
swift run sunpulsed            # 读取数据库 setting 表；config.json 只是可选的引导文件
swift run sunpulsed my.json    # 或指定引导文件（databasePath / apiHost 等）
```

引导文件可选项：`databasePath`（默认配置目录下 `sunpulse.sqlite`）、`apiHost` (`127.0.0.1`)；其余键（`host`、`username`、`liveInterval` 等）只在首次导入时读取一次。默认值：`username` (`ssm_owner`)、`liveInterval` (10 秒)、`deviceInterval` (60 秒)、`gatewayInterval` (300 秒)、`requestTimeout` (30 秒)、`apiPort` (8787)、`certificateSHA256`（不填则首次信任，日志里会打印指纹）。

- 密码：依次读取环境变量 `SUNPULSE_PVS_PASSWORD`、App 设置里保存的 `pvs-password` 文件、钥匙串（service `app.sunpulse`，account `pvs`）。
- 采集：实时数据 + 电表每 10 秒（纯光伏站点的电网功率来自用电表），电表/逆变器样本每 60 秒（逆变器只在设备报文时间变化时入库），网关每 5 分钟；失败时按间隔 × 2ⁿ 退避，上限 5 分钟。
- 时间：一律用本机收到数据的时间（UTC 秒）。网关时钟可能偏差数小时，设备时间只用于判断逆变器是否有新报文。
- 电量：只用累计计数器相减（发电 `pv_en` 或发电表累计值；购电/送电取用电表 `posLtea`/`negLtea`），计数器回退超过 1 kWh 视为清零。按 15 分钟和本地日汇总。
- 保留：实时样本 30 天，电表/逆变器/网关原始样本 7 天；电量表和告警长期保存。
- 告警：网关连续 5 分钟无法读取 → `gateway.offline`（恢复后自动关闭）；闪存磨损 ≥ 80% → `gateway.flash_wear`。
- 单实例：启动时对 `~/Library/Application Support/SunPulse/sunpulsed.lock` 加 `flock` 并写入 pid；已有实例时打印「另一个 sunpulsed 正在运行（pid N）」并以 1 退出。API 端口被占用时也会直接报错退出。App 同样只允许一个实例（`app.lock` + `LSMultipleInstancesProhibited`），再次打开会激活已运行的窗口。
- 资源：发往网关的请求全局串行（同一时刻最多 1 个），不缓存、不存 Cookie；每小时执行保留策略，每天 `wal_checkpoint(TRUNCATE)`。API 限速 20 次/秒（突发 40，超出返回 429），历史区间最长 1 年，单条曲线最多 2000 个点（超出时自动加大步长）。

### 压力测试

```sh
swift build -c release --product sunpulse-stress
leaks --atExit -- .build/release/sunpulse-stress 5000 100
```

用 `URLProtocol` 模拟 PVS6（不联网），在 5000 轮×100 毫秒里混入超时、401（会话过期，重新登录）和 500，报告内存起止值和同时在途的最大请求数（必须 ≤ 1）。

### 截图演示站点（仅调试构建）

```sh
swift run sunpulse-stress --screenshot 18788
```

在 `~/Library/Application Support/SunPulse Demo` 新建一个虚构站点（悉尼、24 块面板、假序列号、`192.168.1.10`），用模拟 PVS6 回填 14 天数据后继续实时运行。用 `-SunPulseScreenshotDemo YES` 启动 Dev App 即读取这个站点并隐藏演示 / 更新横幅（发布版没有这个开关）。README 截图都来自这里。

### 本地 API

默认 `http://127.0.0.1:8787/api/v1`，需要 `Authorization: Bearer <令牌>`。令牌在首次运行时生成，保存在 `~/Library/Application Support/SunPulse/api-token`（目录 0700、文件 0600，原子写入）；旧版本存在钥匙串（account `api`）里的令牌会在首次启动时迁移过去一次，之后不再读取钥匙串。App 从同一个文件读取令牌。

```sh
cat ~/Library/Application\ Support/SunPulse/api-token
```

| 路径 | 内容 |
| --- | --- |
| `GET /status` | 采集状态（各任务最近成功/失败、是否在线） |
| `GET /live` | 最新实时样本（发电、电网、用电 kW 及来源） |
| `GET /meters` | 每个电表的最新样本 |
| `GET /inverters` | 每个逆变器的最新样本 |
| `GET /gateway` | 最新网关信息 |
| `GET /history/power?from=&to=&step=` | 功率曲线（epoch 秒；默认最近 24 小时、5 分钟一点） |
| `GET /history/energy?period=day\|month\|year&from=&to=` | 电量（`from`/`to` 为 `YYYY-MM-DD`） |
| `GET /history/energy/gaps?from=&to=` | 数据缺失时段及其间的电量（只给总量，不分摊到时段） |
| `GET /panels/assignment` | 面板 → 阵列的方位建议（状态、所用日期、拟合度、每块面板的置信度） |
| `GET /alerts?open=true&limit=` | 告警（代码 + 参数，由前端翻译） |

所有响应都是 `{"data": …}`，时间为 UTC epoch 秒，不含任何语言文字。

## App 内更新

正式版 App 每 60 秒查看一次 `~/WorkSpace/SunPulse/build/SunPulse.app`（路径可在 设置 › 关于 修改）。
那里的构建号比正在运行的大、bundle id 是 `app.sunpulse`、版本号不降时，窗口顶部出现蓝色横幅「立即更新」，
菜单栏弹窗里也有提示。点击后 App 把新包复制到临时目录并再校验一次，启动 `Contents/Resources/update.sh`
后退出；脚本等 App 退出，先装成 `SunPulse.app.new`，旧版改名 `.old`，再换上新版，重新登记，
重启 sunpulsed，最后重新打开 App。失败会恢复旧版，下次启动时提示原因（日志在
`~/Library/Application Support/SunPulse/update.log`）。数据库、设置、令牌和密码文件不受影响。

## 设备清单诊断

设置 › 后台服务 ›「诊断：读取设备清单」让 sunpulsed 用已有会话发几个只读 GET（各前缀的 `/vars?match=`、
`dl_cgi?Command=DeviceList`、`/devices/list`，配置了 `legacyHost` 时还会试旧地址），结果写到
`~/Library/Application Support/SunPulse/inventory.json`：序列号只留后 4 位，不含密码、Wi‑Fi 等字段。

## 多语言

源语言为简体中文，另有英文。文案放在 `Localizable.xcstrings`（String Catalog）。API 和数据库只保存告警代码与参数（如 `panel.silent`、`{"panel":"B6","minutes":"47"}`），由各前端翻译。

`AlertEvent.message(locale:)` 按传入的语言选文案（如 `Locale(identifier: "en")`），不支持的语言回落到简体中文；`AlertEvent.supportedLanguages` 列出已有语言。新增语言：在 `Localizable.xcstrings` 里为每条文案加一个语言即可，测试会检查每种语言的每条告警都已翻译。

## 接口参考

- [pypvs LocalAPI.md](https://github.com/SunStrong-Management/pypvs/blob/main/doc/LocalAPI.md)
- [PVS6 变量表](https://github.com/SunStrong-Management/pypvs/blob/main/doc/varserver-variables-public-pvs6.csv)

## 许可 / License

本项目采用 [MIT 许可](LICENSE)。可以自由使用、修改和分发（包括商用），但在使用、修改或分发本软件及其副本或重要部分时，必须保留原版权声明和许可文本。

This project is licensed under the [MIT License](LICENSE). You may use, modify and distribute it freely (including commercially), provided that the copyright notice and the license text are kept in all copies or substantial portions of the software, whether used, modified or redistributed.
