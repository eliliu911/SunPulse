# SunPulse

本地 SunPower PVS6 实时监控：macOS 原生 App、本地 API、SQLite。设计文档见项目里的《SunPulse 设计方案 v1》。

## 当前进度

| 模块 | 状态 |
| --- | --- |
| `SunPulseKit`：PVS6 客户端（登录、cache 查询、自动重登、证书指纹锁定）、数据模型、varserver 解析、功率推算与电量差分、钥匙串、告警代码与多语言文案 | 已完成，已在真机（PVS6，fw 2025.10.20）上只读验证 |
| `sunpulse-probe`：只读探测命令行工具 | 已完成 |
| `SunPulseStore`：SQLite（GRDB 7）表结构、写入、历史查询、保留策略 | 已完成 |
| `sunpulsed`：采集后台 + 本地 API（Hummingbird 2） | 已完成，尚未对真机长时间运行 |
| SwiftUI App 与菜单栏 | 之后 |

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

安装版 App（`scripts/make-app.sh --install`）自带 sunpulsed（`SunPulse.app/Contents/Helpers/sunpulsed`），并把它注册成登录项后台服务 `app.sunpulse.sunpulsed`（优先 SMAppService，否则写 `~/Library/LaunchAgents`）。在「设置 › 连接」填写设备密码后后台自动启动；「设置 › 后台服务」可以查看状态、启动/停止/重启、打开日志（`~/Library/Logs/SunPulse/`）。密码保存在 `~/Library/Application Support/SunPulse/pvs-password`（0600）。缺少密码或地址时 sunpulsed 以 0 退出，不会被反复拉起；崩溃时 10 秒后自动重启。

开发时也可以在终端直接运行：

```sh
swift run sunpulsed            # 读取 ~/Library/Application Support/SunPulse/config.json
swift run sunpulsed my.json    # 或指定配置文件
```

最小配置：`{"host": "https://192.168.1.10"}`。可选项及默认值：`username` (`ssm_owner`)、`liveInterval` (10 秒)、`deviceInterval` (60 秒)、`gatewayInterval` (300 秒)、`requestTimeout` (30 秒)、`apiHost` (`127.0.0.1`)、`apiPort` (8787)、`certificateSHA256`（不填则首次信任，日志里会打印指纹）、`databasePath`（默认配置目录下 `sunpulse.sqlite`）、`timeZone`（默认本机时区）。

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
