# Changelog / 更新内容

Every release that ships gets a new version (`VERSION`) and an entry here, newest first:
`## [x.y.z] - YYYY-MM-DD` (local release date), then a `### 简体中文` and an `### English` list.
`scripts/bump-version.sh patch|minor` adds the stub; `scripts/make-app.sh` refuses a release build
without one. The app shows the latest entries in Settings › About.

## [0.11.35] - 2026-12-24

### 简体中文
- 一条预警规则出错时，不再让所有预警一起停掉。以前只要有一条规则读不到数据（例如屋顶布局损坏），连“网关离线”都不会报，而且没有任何提示。现在每条规则各自运行，出错的规则不影响其他规则，它自己未结束的预警保持原样。
- 某条规则持续出错 10 分钟，会发出“规则出错”预警，写明是哪几条规则和原因；恢复后自动结束。
- 预警完全无法读取或记录时，告警页会直接说明，不再显示“没有告警”。

### English
- One alert rule that fails no longer stops all alerts. When a single rule could not read its data (a damaged roof layout, for example), not even "gateway offline" was raised, and nothing said so. Every rule now runs on its own: a failing one does not affect the others, and its own open alerts stay as they are.
- A rule that keeps failing for 10 minutes raises a "Rule failure" alert, which names the rules and the reason and ends by itself once they work again.
- When alerts cannot be read or recorded at all, the Alerts page says so instead of showing "No alerts".

## [0.11.34] - 2026-12-24

### 简体中文
- 修复应用连续运行多天后内存越占越多的问题。总览的图表以前每次刷新都会重画，即使数据没变、窗口已经关闭，而系统的图表组件每次重画都会留下一点不释放的内存。现在只在数据变化时重画，并且隔一段时间重建图表，把留下的内存释放掉。面板详情里的图表也一样。

### English
- The app's memory no longer keeps growing when it runs for many days. The overview charts were redrawn with every refresh, even when nothing had changed and the window was closed, and the system's chart component keeps a little memory after every redraw. They are now redrawn only when their data changes, and built anew from time to time, which frees that memory. The charts in the panel details do the same.

## [0.11.33] - 2026-12-24

### 简体中文
- 应用更新或重新打开后，还没结束的预警不再重复通知。以前应用刚启动、后台服务还没应答的几秒里，会忘掉已经通知过哪些预警。
- 已经确认过的预警不会再作为新预警通知；如果它升级为紧急，仍会通知。

### English
- Open alerts are no longer notified again after the app is updated or reopened. In the first seconds after the start, before the background service answered, the app forgot which alerts it had already notified.
- An alert you have acknowledged is not notified as new again. If it becomes critical, it still is.

## [0.11.32] - 2026-12-24

### 简体中文
- 坏掉的面板现在只报一次警，直到真正恢复。以前每天傍晚会自动“恢复”，第二天早上又报一次，所以“静音直到恢复”最多只管一天。
- 夜间、阴天、面板没有报文等无法判断的时候，未结束的预警保持原样，不再算作恢复。面板重新报数，或同样条件下读数恢复正常，才算恢复；面板过热要在不低于当时的出力下温度正常才算。
- 网关离线期间后台服务重启，不再误报“已恢复”、过一会儿又重报。电表停更预警在重启后或夜里同样保持。
- 网关离线期间出现的预警，如果在网关恢复后仍然存在，会单独列出并提醒，以前会一直藏在已结束的离线预警下面。
- 较长的时间改用小时和天显示，例如“已 3 天 4 小时没有报文”。

### English
- A broken panel now raises one alert that lasts until it really recovers. It used to "recover" every evening and be raised again every morning, so "Mute until it recovers" lasted a day at most.
- When a rule cannot be judged (at night, under clouds, while a panel does not report), an open alert stays as it is instead of counting as recovered. It ends when the panel reports again or its readings are normal under the same conditions; a hot panel has to be cool at no less output than it was hot at.
- Restarting the background service while the gateway is offline no longer reports a recovery and then the same outage again. A stale-meter alert is kept through a restart or a night in the same way.
- An alert that appeared while the gateway was offline and is still there afterwards is now listed and notified on its own. It used to stay hidden under the outage that had ended.
- Longer times are shown in hours and days, for example "has not reported for 3 d 4 h".

## [0.11.31] - 2026-12-24

### 简体中文
- “较昨日同时”现在两边都算到同一分钟。以前昨天那边最多会多算 15 分钟，所以今天总显得略少。
- 昨天有断线时，断线期间的发电量也会计入对比，不再出现“+15674%”这样的数字。如果那个时刻昨天正好断线、无法得知发电量，就不显示百分比。
- 总览回放时也会显示与昨日同一时刻的对比，以前总是写“昨日同时无数据”。日出前显示“昨日同时 0.0 kWh”。
- 历史页的较上日 / 上周 / 上月 / 上年用同一套规则。上一个周期没有完整记录时不再显示百分比（例如 11 月 22 日才开始记录，12 月却显示“+1282%”）。

### English
- "vs. yesterday" now counts both days up to the same minute. Yesterday used to include up to 15 minutes more, so today always looked slightly worse.
- Solar energy made during an outage yesterday is now part of the comparison, so figures like "+15674%" are gone. If yesterday was in the middle of an outage at that time, its energy is not known and no percentage is shown.
- The overview also compares with yesterday while replaying; it used to say "No data for yesterday". Before sunrise it shows yesterday's 0.0 kWh.
- The History page uses the same rule for the previous day, week, month and year. No percentage is shown when the previous period was not recorded in full (records began on November 22, and December showed "+1282%").

## [0.11.30] - 2026-12-24

### 简体中文
- 总览回放：能量流的流向线现在与旁边的电网、家庭用电读数一致。以前回放时用的是另一时刻的光伏值，云层变化快时会对不上（例如电网送出 1.19 kW，流向线却是 1.86 kW）。家庭用电的“光伏占比”也随之更准。实时画面和电量统计不受影响。
- 回放时，能量流卡片也会标出电网 / 用电数据是多少分钟前读的，和实时一样。

### English
- Overview replay: the energy flow lines now match the grid and home figures beside them. The replay used the solar power of another moment, so they disagreed when clouds moved fast (for example 1.19 kW to the grid, but 1.86 kW on the line). The solar share of home use is more accurate for the same reason. The live view and the energy totals were not affected.
- In the replay the energy flow card also says how many minutes old the grid / home data was, as it does live.

## [0.11.29] - 2026-12-24

### 简体中文
- 总览回放：面板热力图现在跟着时间轴走，显示每块面板在所选时刻的功率（夜间为到那时的电量），各朝向的中位数、在线数量和偏低 / 离线标记也按那一刻判定。以前回放时它一直显示现在的数值。卡片标题旁会标出回放时刻。

### English
- Overview replay: the panel heatmap now follows the timeline. It shows each panel's power at the chosen moment (at night its energy up to then), and the medians per facing, the number online and the low / offline marks are judged for that moment. It used to keep showing the figures of now. The card names the replayed moment.

## [0.11.28] - 2026-12-24

### 简体中文
- 总览回放：“今日能量流向”按所选时刻各阵列、各面板已发的电量分摊。以前回放时用的是现在的占比，例如晚上回放上午 10 点，西面会显示占 43%，实际只有 18%。卡片说明会写明截止时刻。

### English
- Overview replay: "Today's energy flow" now shares the solar total by what each array and panel had made by the chosen moment. It used to apply the shares of now: replaying 10 am in the evening showed 43% for the west array instead of 18%. The note on the card names the moment.

## [0.11.27] - 2026-12-24

### 简体中文
- 几块面板同一时刻停报（3 块以上，最后一次报文相差不超过 10 分钟）时，只发一条告警并列出是哪几块；以前少于一半时会每块各发一条（12-09 有 10 条，12-14 有 5 条）。先后各自停报的面板仍单独告警。
- 这条告警会一直保留到其中每块都重新报文，陆续恢复时不会再为最后几块另发告警。
- “已停报多少分钟”不再因为中途云遮、出力短暂下降而跳变。
- 总览回放：“今日”电量只算到所选时刻。以前会把那一整个小时都算进去，最多偏大约 3.8 kWh；已结束的断线期间的电量现在也计入。

### English
- When panels go silent at the same moment (3 or more, last reports within 10 minutes), there is now one alert that names them. With fewer than half of the panels it used to be one alert per panel (10 on 9 Dec, 5 on 14 Dec). Panels that go silent at different times still get their own alerts.
- That alert stays until each of its panels reports again, so a recovery in steps no longer raises new alerts for the last ones.
- The minutes of silence no longer jump when the site's output dips for a moment.
- Overview replay: "today" energy now stops at the chosen moment. It used to include the whole hour, up to about 3.8 kWh too much. Energy from an outage that has ended is now counted too.

## [0.11.26] - 2026-12-24

### 简体中文
- 购电和售电不再漏记。网关有时会对电表查询返回空结果（多在半夜或刚重启后），以前这几分钟的购电、售电会永久丢失，电网和家庭用电也会空白约 5 分钟；现在保留上一次读数，等电表恢复后把电量补上。连续 3 次以上为空时，电网功率才显示为未知。
- 断线期间的购电、售电归到那次断线，不再全部堆到恢复后的那 15 分钟里，也不会记到第二天。
- 面板停报超过 1 小时后，补报的电量会计入它的 15 分钟曲线，“多日对比”不再把这样的面板显示成偏低。
- 升级时自动修正已有数据：用保留的 30 天电表读数重新核对购电和售电，用每日电量补齐逐块的 15 分钟电量。修正前会自动备份数据库。
- 历史页：跨午夜的断线会列出期间的光伏、购电和售电电量，并说明没有计入当日合计（以前误写为“已计入合计”，而且不显示购电和售电）。

### English
- Import and export are no longer lost. The gateway sometimes answers the meter query with nothing (mostly around midnight or just after a restart). The import and export of those minutes used to be lost for good, and grid and home power went blank for about 5 minutes. The last reading is now kept, and the energy is added when the meters answer again. Grid power is shown as unknown only after more than 3 empty answers in a row.
- Import and export during an outage now belong to that outage. They no longer pile up in the 15 minutes after it, or on the next day.
- When a panel has been silent for more than an hour, the energy it reports afterwards now counts in its 15-minute data, so "Compare days" no longer shows such a panel as weak.
- Existing data is corrected during the update: import and export are checked again against the 30 days of meter readings on disk, and per-panel 15-minute energy is filled up to the daily totals. The database is backed up first.
- History: an outage across midnight now lists its solar, import and export energy and says that it is not in the day's total (it used to say "counted in totals" and left out import and export).

## [0.11.25] - 2026-12-04

### 简体中文
- 减少“面板无数据”告警的噪音。12 月 4 日早上网关一度只送来 1 块面板的数据，结果一次冒出 23 条告警，10 分钟后自动解除，一小时后又冒出 23 条。现在：
  - 一半以上的面板（至少 3 块）同时没有报文时，只发一条全站告警“24 块面板中 23 块已 40 分钟没有报文（网关数据缺口）”，不再逐块报。只有少数几块不报时，仍按块提醒。
  - 早上的等待时间从当天开始发电算起，不再从前一天傍晚最后一次报文算（以前会显示“915 分钟”）。
  - 告警一旦发出，要等面板真的重新报文才解除；云层让发电短暂变弱时不会先解除、再重新告警。

### English
- Less noise from "panel not reporting" alerts. On the morning of 4 December the gateway sent data for only 1 panel for a while, which raised 23 alerts at once; they cleared 10 minutes later and 23 came back an hour after that. Now:
  - When half or more of the panels (at least 3) stop reporting together, there is one site alert, "23 of 24 panels have not reported for 40 min (gateway data gap)", instead of one per panel. A few silent panels are still reported one by one.
  - In the morning, the wait counts from when production started today, not from the last report the evening before (which used to show "915 min").
  - Once raised, the alert stays until the panels actually report again; a cloud briefly weakening output no longer clears it and raises it again.

## [0.11.24] - 2026-11-29

### 简体中文
- 面板页新增“阵列网格”显示方式：在原来“屋顶全息方位图”标题的位置切换（全息方位图 / 阵列网格），会记住你的选择。网格把 24 块面板按阵列分组，像 CPU 核心监控那样一块一块排开，每读一次数据就刷新。
- 每块磁贴显示：大号数值（可切换 实时功率 / 今日电量 / 温度 / 相对同伴）、底色高度表示占铭牌功率的比例、最近 1 小时的小曲线（日落后显示全天）、散热片温度和今日电量。颜色：绿色正常，琥珀色比同朝向同伴低 10% 以上，红色低 25% 以上或离线，灰色是夜间休眠。点一块磁贴打开右侧的面板详情。
- 总览新增“今日能量流向”桑基图：各阵列 → 光伏 → 送入电网 / 家庭，以及电网购电 → 家庭，色带宽度就是今天到现在的电量。右上角可切换“面板”，24 块面板逐块展开。光伏总量取发电电表，各阵列和面板按自己计数器的占比分摊，所以每一列加起来一致；鼠标移到色带或节点上显示电量和占比。
- 电网图标从闪电改成通用的输电铁塔（总览的“电网”卡片、能量流图和菜单栏小图）。

### English
- New "Panel grid" display on the Panels page: switch where the roof hologram's title was (Roof hologram / Panel grid); the choice is remembered. The grid lays out the 24 panels by array, like a CPU-core monitor, refreshed with every reading.
- Each tile shows a large figure (Power now / Today / Temperature / vs. peers), a fill as high as the share of the nameplate, the last hour's curve (the whole day after sunset), heat-sink temperature and today's energy. Green is normal, amber more than 10 % below its same-facing peers, red more than 25 % below or offline, grey asleep at night. Click a tile to open the panel inspector.
- New "Where today's energy went" Sankey on the Overview: arrays → solar → to the grid / home, plus from the grid → home, each band as wide as its energy so far today. "Panels" in the corner expands all 24 panels. The solar total is the production meter's; arrays and panels share it by their own counters, so every column adds up. Hover over a band or node for its energy and share.
- The grid icon is now the usual transmission tower instead of a lightning bolt (the Overview "Grid" card, the energy flow diagram and the menu bar mini view).

## [0.11.23] - 2026-11-27

### 简体中文
- 面板详情里新增“多日对比”：在“今日曲线 vs 中位数”旁边点开，可以把这块面板最近 3 / 7 / 14 / 30 天每天的 15 分钟功率曲线叠在一起看，按当地钟点对齐，今天用金色、越早的日子颜色越淡；缺数据的时段留空，不会连成直线。
- “相对同伴”模式：每个时段用这块面板的功率除以同朝向其他面板同一时段的中位数，100% 表示和同伴一样。天天偏低多半是遮挡或故障，只在某天偏低多半是临时遮挡；比如 P13 这几天 10:45 和 12:15 的单次骤降，在图上一眼就能看出来。天色暗的时段（同伴不到当天最高值的 25%）不比较，免得黎明黄昏几瓦对几瓦的比值乱跳；同朝向其他面板不足 2 块时会说明无法比较。
- 下方列出每天的发电量、同伴中位数和相对同伴的百分比；点某一天可以单独高亮。
- 数据来自 0.11.22 开始保存的逐块面板 15 分钟曲线，所以目前最早到 11 月 23 日。

### English
- New "Compare days" in the panel details, next to "Today vs. median": overlays this panel's 15-minute power curves of the last 3 / 7 / 14 / 30 days, aligned by local clock time, today in gold and older days fainter. Missing slots stay as gaps instead of being bridged.
- "vs. peers" mode: each slot is this panel's power divided by the median of the other panels with the same facing, so 100 % means on par. Low every day points to shade or a fault; low on one day only, to something passing. The one-report dips of P13 at 10:45 and 12:15 on recent days, for example, stand out at a glance. Dark slots (peers below 25 % of their best slot that day) aren't compared, so a few watts against a few watts at dawn and dusk don't swing the line; with fewer than 2 other panels on the same facing the sheet says there is nothing to compare against.
- Below the chart, each day's energy, the peer median and the difference in percent; tap a day to highlight it.
- Built on the per-panel 15-minute curves kept since 0.11.22, so the history currently starts on November 23.

## [0.11.22] - 2026-11-27

### 简体中文
- 逐块面板的 15 分钟曲线开始长期保存：每块面板每 15 分钟的平均和最高功率、电量（来自累计电量计数器）、平均和最高散热片温度，以及读数次数。之前逐块面板的原始数据只保留 7 天，以后的多日曲线对比、面板变化趋势和损失估算都以它为基础。
- 后台每小时整理一次；升级后第一次整理会把磁盘上还有的最近 7 天原始数据补进去。原始数据只有在整理进 15 分钟曲线之后才会按 7 天期限清理，整理失败时不会丢。
- 数据量很小：24 块面板一年约 30 万行。
- 本地 API 新增 `GET /history/inverters/slots?from=&to=&serial=`（`serial` 可选、可用逗号分隔多块）。
- 数据库结构升级到 v12；升级前会照常自动备份。

### English
- Per-panel 15-minute curves are now kept long term: for each panel and 15-minute slot, mean and highest power, energy (from the lifetime counter), mean and highest heat-sink temperature, and the number of reports. Raw per-panel data was kept for only 7 days; multi-day curve comparisons, panel trends and loss estimates will build on this.
- The background service summarizes hourly; the first run after the upgrade backfills the last 7 days of raw data still on disk. Raw data is removed after 7 days only once it has been summarized, so a failed run loses nothing.
- Small: about 300,000 rows a year for 24 panels.
- New local API endpoint `GET /history/inverters/slots?from=&to=&serial=` (`serial` optional, comma-separated for several panels).
- Database schema v12; the usual backup is made before the upgrade.

## [0.11.21] - 2026-11-27

### 简体中文
- “面板过热”预警不再被短暂的发电骤降误触发。分析最近 5 天的 6 条过热预警，全部是同一种情况：某块面板在一次读数里发电突然掉到同组的 3–50%，散热片同时比同朝向中位数高 15–22 °C，下一次读数发电就恢复了，温度再用 15–20 分钟慢慢降下来；预警是在温度回落的这段时间里触发的，那时发电早已正常。
- 现在散热片要连续 30 分钟高于阈值才预警（之前是连续 3 次读数，约 15 分钟）。持续时间可以在 预警 › 规则 里调整。用新规则回看这 5 天的数据，6 条都不会再出现；持续发热的面板仍会预警。
- 屋顶热成像仍按每次读数实时标出热点，不受影响。

### English
- The panel hot-spot alert no longer fires after brief output dips. All 6 hot-spot alerts of the last 5 days looked the same: in one report a panel's output fell to 3–50 % of its group while its heat sink read 15–22 °C above the median of its facing; by the next report the output was back, and the temperature took 15–20 minutes to settle. The alert fired during that cool-down, when the panel was already producing normally.
- The heat sink now has to stay above the threshold for 30 minutes (before: 3 readings in a row, about 15 minutes). The duration can be changed in Alerts › Rules. Replayed on these 5 days, none of the 6 alerts would fire; a panel that stays hot still raises one.
- The roof thermal view still marks hot spots per report, as before.

## [0.11.20] - 2026-11-27

### 简体中文
- 面板颜色统一按设置里的单板额定功率（本站 327 W）：面板热力图、总览屋顶平面图和屋顶全息图的颜色满格、图例和电流动画速度都用这个值。之前全息图写死 327 W，热力图写死 320 W。没有填写时按 320 W。
- 数据库升级前的备份更安全：先完整写好新备份再删旧的，备份失败时旧备份保留，不会一份都没有。
- 站点种子导入改为一次完成：App 和后台服务同时启动时，不会把面板分组建两遍。
- 设置没有实际变化时不再通知后台服务重新加载。
- 面板确认时按阵列名找分组更严格：“AR-1”不会误匹配到“AR-10”。

### English
- Panel colours follow the per-panel nameplate from Settings (327 W at this site): the full scale, legends and current-flow speed of the panel heat map, the Overview roof plan and the roof hologram. Before, the hologram used a fixed 327 W and the heat map a fixed 320 W. Without a nameplate, 320 W.
- Safer backup before a database upgrade: the new copy is written completely before the old one is removed, so a failed backup leaves the old copy in place.
- The site seed is imported in one transaction, so the app and the background service starting together cannot create the panel groups twice.
- A settings write that changes nothing no longer makes the background service reload.
- Confirming a panel finds its array's group on a word boundary: "AR-1" no longer matches "AR-10".

## [0.11.19] - 2026-11-27

### 简体中文
- 自动更新的健康检查更严格：后台服务现在会报告它所在 App 的构建号，新版本安装后要等到“同一个构建号”的后台服务跑起来才算成功。之前只比较版本号，同一版本重新构建时，旧的后台服务也能通过检查。
- 安装更新时复制新版本改在后台进行，复制期间窗口不再卡住。
- 设置 › 关于 里的后台版本后面显示构建号；本地 API 的 `/status` 新增 `build` 字段。

### English
- Stricter health check after an automatic update: the background service now reports the build number of the app it runs from, and an update counts as healthy only once the service of that exact build is running. Before, only the version was compared, so after a rebuild with the same version the old service could pass.
- Copying the new version during an update happens in the background, so the window no longer stalls meanwhile.
- Settings › About shows the background service's build after its version; the local API's `/status` has a new `build` field.

## [0.11.18] - 2026-11-27

### 简体中文
- 时间统一按站点时区显示：设置 › 位置 里的时区（选城市时会自动设置）现在用于 App 里所有的日期分界和时刻，包括总览的今日电量、功率曲线和逐时柱、面板曲线、屋顶回放、预警时间和日期选择。之前一部分用站点时区、一部分用这台 Mac 的时区，两者不同时，日期和小时会错开，“今日”的数值也可能对不上后台按站点时区统计的那一天。站点时区和 Mac 相同时，显示不变。
- 夏令时切换的那一天（23 或 25 小时）的功率曲线、时间轴和逐时柱按实际时长绘制，不再按固定 24 小时。
- 免打扰时段也按站点时区判断，与后台一致。

### English
- Times follow the site's time zone: the zone in Settings › Location (set automatically when you pick a city) now drives every day boundary and clock time in the app: today's energy, power curve and hourly bars on Overview, panel curves, roof replay, alert times and date pickers. Before, some parts used the site's zone and others this Mac's, so with different zones days and hours were shifted and "today" could disagree with the day sunpulsed counts in the site's zone. When the site and the Mac share a zone, nothing changes.
- On a daylight-saving change (a 23- or 25-hour day) the power curve, timeline and hourly bars use the real day length instead of a fixed 24 hours.
- Quiet hours are judged in the site's zone too, as sunpulsed does.

## [0.11.17] - 2026-11-27

### 简体中文
- 热点阈值只保留一份：设置 › 面板 里的“热点阈值”和 预警 › 规则 里“面板过热”的阈值现在是同一个值，改任意一处，屋顶热成像和过热预警都跟着变。之前两处分开保存，在预警规则里改过阈值后，热成像上标的热点和实际的预警可能对不上。
- “热点阈值”滑块范围改为 2–30 °C，与预警规则一致；说明文字更正为“与同朝向面板比较”。
- “恢复默认规则”现在也会让热点阈值回到默认的 8 °C。

### English
- One hot-spot threshold: "Hot-spot threshold" in Settings › Panels and the panel hot-spot threshold in Alerts › Rules are now the same value; changing either updates both the roof thermal view and the alert. They used to be stored separately, so after changing the rule the hot spots on the thermal view and the alerts could disagree.
- The slider now spans 2–30 °C like the rule, and its note says panels are compared with those facing the same way.
- Resetting the alert rules also puts the hot-spot threshold back to the default 8 °C.

## [0.11.16] - 2026-11-27

### 简体中文
- 修复“今日发电 / 用电”偶尔闪成 0.00 kWh：之前 App 向后台请求今日电量只要失败一次（例如后台正忙或刚重启），就把今日数值换成 0。现在请求失败时保留已显示的数值，只有换到新的一天才从 0 开始。
- 今日功率曲线、数据缺口标注和面板归属建议同样在请求失败时保留，不再变空；归属建议下一分钟自动再试。
- 修复两处可能导致 App 崩溃的地方：月食数据缺少结束时间时的屋顶月亮绘制，以及面板列表出现重复序列号时的归属建议卡片。

### English
- Fixed "Today" energy sometimes flashing to 0.00 kWh: one failed request for today's energy (for example while the background service was busy or restarting) replaced the figures with zero. A failed request now keeps what is shown; only a new day starts from zero.
- Today's power curve, the data-gap marks and the panel assignment suggestion are kept the same way instead of going blank; the suggestion is retried a minute later.
- Fixed two possible crashes: drawing the moon on the roof when an eclipse has no end time, and the assignment card when the panel list holds a duplicate serial.

## [0.11.15] - 2026-11-27

### 简体中文
- 夜里少登录：天黑后面板（逆变器）不发电，网关对面板查询回答 400。之前后台每 15 分钟把它当成会话失效重新登录一次，而且面板的两种查询各登录一次，一夜大约 100 次。现在天黑后面板查询每小时才再试一次（离日出不到 1 小时时只等到日出，最少 15 分钟），白天仍是 15 分钟。
- 刚重新登录过、重试仍是 400 时，紧接着的另一种面板查询直接当作“暂无数据”，不再登录第二次。
- 电表不受影响：电网和家庭用电照常每 5 分钟读一次，实时功率照常每 20 秒一次，夜间用电记录完整。

### English
- Fewer logins at night. After dark the panels (microinverters) are asleep and the gateway answers 400 to the panel query. sunpulsed used to treat that as a dropped session every 15 minutes and log in again, once for each of the two panel queries: about 100 logins a night. After dark the panel query is now tried once an hour (only until sunrise when that is less than an hour away, at least 15 minutes); by day it stays 15 minutes.
- Right after a re-login whose retry still got 400, the other panel query is taken as "no data yet" without a second login.
- Meters are unaffected: grid and home use are still read every 5 minutes and live power every 20 seconds, so the night-time usage record stays complete.

## [0.11.14] - 2026-11-26

### 简体中文
- 修复屋顶回放时间轴：播放时切回“今天”后，黄色时间线会跑到左侧按钮上，今天的功率曲线变暗、今日发电显示 0.00 kWh，状态还停在“回看 HH:MM”。原因是已取消的播放任务又写入了一次前一天的时间。现在切换日期会立即停止播放，超出所选日期的回看时间会被丢弃或收回到当天范围内。
- 时间线、拖动、点击跳转和悬停读数统一用同一套时间↔位置换算，时间线始终画在轨道内，与“回看 HH:MM”一致。

### English
- Fixed the roof replay timeline: switching back to “Today” during playback could draw the yellow playhead over the buttons on the left, dim today's power curve, show 0.00 kWh for today and leave the status on “Replay HH:MM”. A cancelled playback task wrote one more time from the previous day; changing the day now stops playback at once, and a replay time outside the chosen day is dropped or clamped into it.
- The playhead, dragging, click-to-seek and the hover readout now share one time↔position mapping, so the playhead always stays inside the track and matches “Replay HH:MM”.

## [0.11.13] - 2026-11-26

### 简体中文
- 屋顶全息图可以回放以前的某一天：回放栏左侧新增日期控件（“‹ 11月24日 周二 ⌃⌄ ›”），点日期打开日历，‹ › 切换到前一天 / 后一天有数据的日子。选中后，功率曲线、逐块面板的功率和散热片温度（热力图、热成像）、日出日落，以及当天的太阳位置和月亮轨迹都换成那一天，播放和拖动时间轴与今天一样。
- 日历只能选今天和有逐块面板数据的日子（数据保留 7 天），没有数据的日子和未来的日子是灰色的。每天的数据在后台按需加载，最近几天会缓存，切换时界面不卡。
- 点“回到实时”或离开这个页面，回到今天的实时画面。
- 屋顶页右侧的卡片（电路、阵列汇总、月亮、操作）可以折叠：点卡片标题收起或展开，右侧箭头随之转动，高度平滑过渡（“减弱动态效果”打开时不做动画）。收起时标题旁显示简短摘要，例如月亮“亏凸月 90%”、阵列汇总“24/24”。每张卡片的状态会记住。

### English
- The roof hologram can replay an earlier day. A date control at the left of the replay bar ("‹ Tue, Nov 24 ⌃⌄ ›") opens a calendar, and ‹ › step to the previous or next day with data. For the chosen day, the power curve, every panel's power and heat-sink temperature (heat map and thermal view), sunrise and sunset, and that day's sun position and moon track all switch to that day. Play and scrubbing work as they do for today.
- Only today and days with per-panel data (kept for 7 days) can be chosen; days without data and future days are grey. Each day loads in the background when needed and the last few are cached, so switching days does not stall the window.
- "Back to live", or leaving the page, returns to today's live view.
- The cards on the right of the roof page (circuits, arrays, moon, actions) can be collapsed: click a card's title to fold or unfold it; the chevron turns and the height animates (no animation with Reduce Motion). Collapsed, the title shows a short summary, such as "Waning gibbous 90%" for the moon or "24/24" for arrays. Each card remembers its state.

## [0.11.12] - 2026-11-26

### 简体中文
- 屋顶全息图上外墙设备的说明卡片（主配电盘、交流断开开关、光伏子配电盘、PVS6 监控网关）默认隐藏，不再挡住屋顶。鼠标移到某个设备上时，它的卡片淡入显示；移到卡片上也不会消失。
- 新增“设备说明”开关，在“热成像”“月轨”旁边：打开后所有卡片一直显示（以前的样子）。设置会记住。
- 设备方块和电缆走向始终显示，只有文字卡片会隐藏。

### English
- On the roof hologram, the wall equipment cards (main panel, AC disconnect, PV sub-panel, PVS6 monitoring gateway) are hidden by default, so they no longer cover the roof. Hover over a device to fade its card in; moving onto the card keeps it shown.
- New **Device labels** switch next to Thermal and Moon: on, all cards always show (the previous look). The setting is remembered.
- The device boxes and the cable route always show; only the text cards hide.

## [0.11.11] - 2026-11-26

### 简体中文
- 屋顶页面板详情新增“确认槽位”：面板已在某个阵列的槽位上、但槽位还是推测时可以点。点后会弹出确认，确认后只改这一块面板：槽位标为“已确认”，朝向和阵列也一并确认，并记下“用户确认”和时间。
- 已确认槽位的面板显示“撤销槽位确认”：槽位改回推测（保留原来的推测依据），朝向和阵列仍是已确认。
- 这两个按钮单独一行，不会把“确认朝向”和“改到”挤窄。

### English
- The panel details on the roof page have a new **Confirm slot** action. It shows when a panel sits in a slot of an array but the slot is only inferred. After you confirm in the alert, only that panel changes: its slot is marked confirmed, its facing and array are confirmed too, and the change is recorded as "user confirmed" with the time.
- Panels with a confirmed slot show **Unconfirm slot**. It puts the slot back to inferred (keeping what the inference was based on); the facing and array stay confirmed.
- These actions have their own row, so "Confirm facing" and "Move to" keep their full width.

## [0.11.10] - 2026-11-26

### 简体中文
- macOS 26 起采用 Liquid Glass 外观：窗口半透明，能隐约看到后面的桌面；卡片、顶部提示条、工具栏标签和按钮改为玻璃材质。侧栏、图表、能量流、屋顶全息图和热力图不变。
- 预警页的历史筛选、预警设置和规则，以及其他设置里的弹出菜单和日期/时间选择，改为和“系统设置”一样的无边框样式（显示当前值和 ⌃⌄）；日期点开是日历，时间点开是输入框。“导出 CSV”等次要按钮改为玻璃按钮。
- 拖动窗口更流畅：去掉了卡片的模糊阴影，背景合成一层，同一页的玻璃一次绘制，拖动或缩放窗口时暂停动画。概览页拖动从约 44 帧/秒提高到约 120 帧/秒。
- 跟随系统设置：打开“减少透明度”时恢复不透明的原外观；打开“增强对比度”时卡片边框更明显。改动系统设置后立即生效。macOS 26 以前的系统保持原来的材质外观。

### English
- Liquid Glass look on macOS 26 and later: the window is translucent, so the desktop shows faintly behind it, and cards, top banners, toolbar chips and buttons are glass. The sidebar, charts, energy flow, roof hologram and heat map are unchanged.
- Pop-up menus and date / time choices use the borderless System Settings style (the value with ⌃⌄) in the alerts history filters, alert settings and rules, and the other settings. Dates open a calendar; times open a field. Secondary buttons such as "Export CSV" are glass buttons.
- Smoother window dragging: no blurred card shadows, a single-layer background, one glass pass per page, and animations pause while the window moves or resizes. Dragging on Overview went from about 44 to about 120 frames per second.
- Follows the system settings: with Reduce Transparency on, the app uses its opaque pre-glass look; with Increase Contrast on, card borders are stronger. Changes apply immediately. Systems before macOS 26 keep the existing material look.

## [0.11.9] - 2026-11-26

### 简体中文
- 所有文本输入框改为和“系统设置”一样的无边框样式：没有方框、底色和聚焦外框，和所在行融为一体，编辑时只显示光标；占位文字为灰色。
- 设置各分组、首次设置向导、位置设置、更新设置、面板搜索和分组编辑中的输入框（包括密码框）全部统一。
- 表单里的输入框靠右对齐，并占满标签右侧的剩余宽度，点击范围更大。

### English
- Every text field now uses the borderless System Settings look: no box, no fill and no focus ring, so the field blends into its row and only the caret shows while you type. Prompts are grey.
- This covers the settings sections, first-run setup, location, updates, panel search and group editing, including password fields.
- In forms, fields are right-aligned and fill the width beside their label, for a larger click target.

## [0.11.8] - 2026-11-26

### 简体中文
- 设置读取更稳妥：App 重新读取设置、面板分组或屋顶布局时，如果有一项读不出来，就保留之前的状态，下次再试，不会变成空白。保存失败也不会再被悄悄忽略，窗口顶部会出现橙色提示。
- 每小时的数据整理如果失败，原因会显示在 设置 › 服务 里（未汇总的数据会保留，下个小时自动重试）。
- 证书指纹：没有固定证书时，后台服务每分钟检查一次网关证书并记下来。之前只在启动后检查一次，网关那时正好离线就会漏记。
- 数据库结构升级前，会先自动备份一份（`sunpulse.sqlite.pre-<版本>.bak`，只保留最新一份）。
- 更新失败时的提示文字更清楚。
- 屋顶回放里的功率插值、电量累计和温度取值移到独立模块，并补上了单元测试。行为不变。

### English
- Sturdier settings reads: when the app re-reads settings, panel groups or the roof layout and any of them fails, it keeps the previous state and tries again later instead of going blank. Failed saves are no longer silently ignored; an orange banner appears at the top of the window.
- If the hourly data housekeeping fails, the reason shows in Settings › Service (unsummarized data is kept and retried next hour).
- Certificate fingerprint: without a pin, the background service checks the gateway certificate every minute and records it. Before, it checked once after start-up and missed it if the gateway was offline then.
- Before a database schema upgrade, a backup is made first (`sunpulse.sqlite.pre-<version>.bak`; only the newest is kept).
- Clearer message when an update fails.
- The roof replay's power interpolation, energy sum and temperature lookup moved into their own module with unit tests. No change in behaviour.

## [0.11.7] - 2026-11-26

### 简体中文
- 数据更可靠：每次实时采样和它带来的电量统计现在一起写入数据库，要么都成功要么都不写。之前两步之间出错时，可能漏算或重复计算一小段电量。
- 每日汇总如果没写成，那一天的实时数据不会被定期清理删掉，等汇总补上后再清理。
- 更新更稳妥：安装新版本后，旧版本先保留着，等新版本的后台服务正常运行后才删除。如果新版本 3 分钟内没有跑起来，会自动换回旧版本，并且不再自动安装这个出问题的版本（仍可手动安装）。这个保护从下一次更新开始生效。
- 后台服务读取设置时，修订号和设置值改为一次读出，不会拿到不配套的两份。
- “额定功率估算”用到的近 90 天最高功率，现在也算上 30 天前的每日峰值（之前只看到最近 30 天）。

### English
- Safer data: each live sample and the energy it adds are now written in one database transaction, so both are stored or neither is. Before, an error between the two steps could miss or double-count a little energy.
- If a day's summary could not be written, that day's live samples are no longer deleted by the regular clean-up; they go once the summary exists.
- Safer updates: after a new version is installed, the old one is kept until the new version's background service is running. If it is not running within 3 minutes, the old version is put back and the failed build is not installed automatically again (you can still install it by hand). This protection starts with the next update.
- The background service now reads the settings revision and values in one go, so it never pairs values with the wrong revision.
- The 90-day peak behind the rated-power estimate now includes daily peaks older than 30 days (before, only the last 30 days counted).

## [0.11.6] - 2026-11-26

### 简体中文
- 全息屋顶图按无人机照片和西墙设备照片更新屋面走线：线管从北坡往南接到右侧南坡组，再到东坡，沿水平线向西经过中下南坡组，最后到西坡下沿、向北接到西坡屋脊列最南端。
- 接线盒改到西坡西檐、檐口列第 4 排南边；西坡支路从檐口列单块面板的北端向北接入接线盒。接线盒到西墙的线管沿屋檐走到子配电盘上方再竖直下来。
- 西墙设备顺序更正为（北→南）：主配电盘、交流断开开关、光伏子配电盘、PVS6。之前中间两个顺序反了。交流断开开关上方另有一根从屋顶下来的线管，也画了出来（不带电流动画，用途图上没写）。
- 名称更新：“交流断路器”改为“交流断开开关”，“子配电盘”改为“光伏子配电盘（快速关断）”；详情注明“按设计图推断，箱内为 2×20A + 15A 断路器”。
- PVS6 的说明加上断电重启方法：关掉中间灰色光伏子配电盘里给 PVS6 的 15A 断路器（按设计图推断）。
- 屋顶布局由新的布局种子更新，只应用一次；已确认的支路分组保留不变。

### English
- The roof hologram's conduits follow the drone photo and the west-wall photo: from the north slope south to the right-hand south group, on to the east slope, west along one line past the lower-middle south group, and finally to the bottom of the west slope and north into the southern end of its ridge-side column.
- The junction box moves to the west eave of the west slope, south of eave-side row 4. The west string enters it from the north end of the lone eave-side panel. The conduit to the west wall runs along the eave to above the sub-panel and then straight down.
- West-wall order corrected (north → south): main panel, AC disconnect, PV sub-panel, PVS6. The middle two were swapped before. A second conduit comes down from the roof into the AC disconnect; it is drawn too, without a current animation (the drawings do not say what it carries).
- New names: "AC disconnect" (Chinese wording now 交流断开开关) and "PV sub-panel (rapid shutdown)". The details say the breakers inside (2×20 A + 15 A) are inferred from the drawings.
- The PVS6 callout explains how to power-cycle it: switch off the 15 A breaker for the PVS6 in the grey PV sub-panel in the middle (from the drawings).
- The roof layout is updated by a new layout seed, applied once; confirmed string membership is kept.

## [0.11.5] - 2026-11-25

### 简体中文
- 西坡 12 块面板按新的遮挡分析重新排列。遮挡来自正西的邻居房屋：下午太阳在西南，北段面板的视线先落在邻居房屋上，阴影由北向南推进，靠檐口一列先于靠屋脊一列。
- 新排列由光线追踪的邻居房屋模型拟合三天的被遮时刻和一张旧照片得出。上一版“阴影由南向北”的假设在这个几何下不可能成立，已弃用。
- 这 12 块的槽位全部标为“推测 · 依据邻居遮挡几何与阴影时刻”，包括之前标为已确认的两块；朝向和所属阵列仍为已确认。
- 改动按面板序列号只应用一次；之后在 App 里手动调整的位置不会被覆盖。

### English
- The 12 west-slope panels are rearranged after a new shading analysis. The shade comes from the neighbouring house to the west: with the afternoon sun in the south-west, the northern panels' view of the sun hits that house first, so the shadow moves from north to south, and the eave-side column is shaded before the ridge-side column.
- The new order comes from a ray-traced model of the neighbouring house fitted to three days of shading times and an older photo. The previous "south to north" assumption is impossible in this geometry and has been dropped.
- All 12 slots are now marked "Inferred · from neighbour-shading geometry and shadow times", including two that were marked confirmed before. Their facing and array stay confirmed.
- The change is applied once, by panel serial; positions adjusted in the app afterwards are kept.

## [0.11.4] - 2026-11-25

### 简体中文
- 减轻 PVS6 网关的负担，降低它卡死的机会。SunStrong 的 pypvs 文档提醒，过于频繁的查询会压垮 PVS6 的 CPU；主流 Home Assistant 集成默认每 5 分钟才读一次。
- 新的默认间隔：实时功率每 20 秒一次（可选 15、20、30、60 秒，不再提供 10 秒）；每次只读一个请求，电网功率和购电/送电累计取自最近一次电表读数。
- 面板（逆变器）和电表数据每 5 分钟一次（可选 5、10、15 分钟）。PVS6 自己大约每 5 分钟才更新一次电表数据，读得更勤只会加重负担。
- 系统信息（固件、型号等）每小时一次。
- 以前保存过更快的间隔会自动改回新的默认值，更慢的保留不变。
- 总请求量从每分钟约 14 次降到约 3.4 次。
- 请求方式更温和：所有请求排队逐个发送，同一时刻最多 1 个；整个过程只用一个登录会话，网关拒绝会话时才重新登录（不再每 20 分钟主动重登）；启动时几个轮询同时需要登录也只登录一次；只接受 gzip 压缩，不再请求 br。
- 网关断线时，探测间隔改为 2 分钟起步、逐步到 5 分钟上限（±10% 抖动，上限可设 2–5 分钟），只发最轻量的只读请求，断线期间不登录。恢复后的处理不变：读到真实数据即在线，告警立即结束。手动“重试”仍限每分钟 1 次。
- 新增网关健康记录：每小时记录一次运行时间、CPU、内存、闪存占用和闪存磨损，保存一年（升级时先导入最近 7 天已有的记录）。“网关与电表”页显示最近 7 天的趋势、最新值和期间重启次数，下次网关卡死时可以看到卡死前 CPU、内存是否异常。网关没有提供的字段留空。
- 网关重启次数按“运行时间是否短于上次记录加上经过的时间”来判断，每小时读一次也不会漏掉重启。
- 顶部“实时”标签显示实际的数据更新间隔（20 秒）。

### English
- Less load on the PVS6 gateway, so it is less likely to hang. SunStrong's pypvs documentation warns that frequent queries overload the PVS6 CPU, and the main Home Assistant integration polls every 5 minutes by default.
- New default intervals: live power every 20 s (choices 15, 20, 30, 60 s; 10 s is gone). Each live poll is one request; grid power and the import / export counters come from the latest meter reading.
- Panel (inverter) and meter data every 5 minutes (choices 5, 10, 15 min). The PVS6 itself refreshes meter data only about every 5 minutes, so reading more often only adds load.
- System info (firmware, model and so on) hourly.
- A stored interval faster than the new default goes back to the default; slower ones are kept.
- Total requests drop from about 14 to about 3.4 a minute.
- Gentler requests. They queue and go out one at a time (never two at once), and one login session serves them all. SunPulse logs in again only when the gateway rejects the session (no more re-login every 20 minutes). When several polls need a login at startup, it logs in once. Responses are accepted gzip-compressed only (no br).
- While the gateway is down, probes start at 2 minutes and grow to a 5-minute cap (±10 % jitter, cap settable 2–5 min). They are the lightest read-only request, and nothing logs in during the outage. Recovery is unchanged: real data means online and the alert ends at once. Manual Retry is still limited to once a minute.
- New gateway health record. Every hour it stores uptime, CPU, memory, flash use and flash wear, and keeps them for a year (the last 7 days of existing readings are imported on upgrade). The Gateway & Meters page shows the 7-day trend, the latest values and the restarts in that time, so after a hang you can see whether CPU or memory looked unusual before it. Fields the gateway does not provide stay empty.
- Gateway restarts are counted from uptime being shorter than the previous record plus the time since. Hourly readings no longer miss a restart.
- The "Live" chip shows the real update interval (20 s).

## [0.11.3] - 2026-11-25

### 简体中文
- 修复：sunpulsed 恢复后，“后台服务停止”告警和顶部红条还会多挂约 5 分钟（0.11.2 安装后出现，红条写着“已 11 分钟无响应，自 11:33 起”）。现在 App 一连上服务 API 就当场结束该告警，结束时间记为恢复的那一刻，红条随即收起；之后服务再停，会开一条新的告警，重新计时。
- 顶部红条不再显示条件已经消失、正在确认恢复的告警（例如“仪表数据过期”在数据回来后的观察期），这些告警仍在告警列表里显示为“恢复中”。
- 网关断线告警在读到真实数据后立即结束（0.11.1 起），并补充了单元测试。

### English
- Fixed: after sunpulsed came back, the "background service stopped" alert and the red banner stayed for about 5 more minutes (seen after 0.11.2 installed, reading "unresponsive for 11 minutes, since 11:33"). The alert now ends as soon as the app reaches the service API again, dated at that moment, and the banner goes away. A later outage opens a new alert and starts counting again.
- The red banner no longer shows alerts whose condition has already stopped and whose recovery is being confirmed (for example "meter data stale" once data is back). These alerts still appear in the alert list as recovering.
- The gateway-offline alert ends as soon as real data arrives (since 0.11.1). Unit tests added.

## [0.11.2] - 2026-11-25

### 简体中文
- 修复：自动更新后后台服务 sunpulsed 有时没有重新启动（0.11.1 安装时出现）。原因是安装脚本停掉旧服务后立刻重新打开 App，系统那时还列着正在退出的旧服务，App 以为服务还在就没有重新注册，随后旧服务消失，后台就一直没在运行。现在安装脚本会等系统真正移除旧服务再打开 App；App 启动后也会在 10、20、30 秒再检查一次，发现服务不在就自动重新注册并启动。

### English
- Fixed: after an automatic update the sunpulsed background service sometimes did not start again (seen when 0.11.1 installed). The install script reopened the app right after stopping the old service; launchd still listed the old job while it shut down, so the app saw it as present and did not register the new one, and then it was gone. The script now waits until launchd has dropped the old job, and the app checks again 10, 20 and 30 seconds after launch and registers and starts the service if it is missing.

## [0.11.1] - 2026-11-25

### 简体中文
- 网关断线后只要重新读到一次真实数据，就立刻算作在线：断线告警当场结束（结束时间记为数据回来的那一刻），不再等 5 分钟的恢复观察；恢复观察从“登录后连续 2 轮成功”改为“登录后第一轮读到数据即在线”。
- 网关恢复后又很快断开时，会开一条新的断线告警，从新的最后一次通信算起，不再沿用早上那条告警，把“已断线 N 分钟”算成从早上开始。
- 网关断线时，顶部横幅写明“最后一次读到数据的时间（几分钟前），页面上的数值停在那一刻，不是实时值”；总览“能量流”的“更新于”在断线时改为橙色的“最后数据”，避免把旧数值看成实时。
- sunpulsed 日志记录网关连接状态的每次切换（在线 → 探测 → 恢复观察 → 在线）和已探测次数，方便事后核对。

### English
- After an outage, the first real data from the gateway counts as back online: the offline alert ends at once (dated when the data came back) instead of after a 5-minute recovery hold, and recovery needs one successful data round after the login instead of two.
- If the gateway comes back and drops again soon after, that is a new offline alert counted from the new last contact, rather than the morning's alert carrying on (“offline for N minutes since this morning”).
- While the gateway is offline the banner says when the last reading was (and how long ago), and that the figures on the page stop there and are not live; on Overview the energy flow's “Updated” turns into an orange “Last reading”.
- sunpulsed logs every change of the gateway link state (online → probing → recovering → online) with the probe count, for checking afterwards.

## [0.11.0] - 2026-11-24

### 简体中文
- 全息屋顶图加入月亮：按站点经纬度和时区在本机计算（Meeus《Astronomical Algorithms》第 47 章月球位置，含视差和大气折射），不联网。当天月轨用银蓝色虚线弧画在太阳轨迹同一天球上，地平线以下的部分隐藏；当前月亮按真实方位和高度显示，并按月相画出明暗，亮边朝向和天空中看到的一致。
- 夜间月亮是主角（较大、带光晕和指向月亮方位的地面线）；白天月亮在天上时也显示，但淡一些。标题栏新增“月轨”开关，可单独关闭月亮图层，选择会被记住。
- 侧栏新增“月亮”卡片：月相名和照明百分比、月龄、当前方位和高度、当天月升 / 中天 / 月落（没有月升或月落的日子会注明），以及下一次满月、新月的时间。
- 月食：按 Meeus 第 54 章的判据，用地影几何（Danjon 规则，与 NASA 一致）推算下一次月食的类型（半影 / 偏食 / 全食）、全程、本影或全食时段、食甚时刻，并注明本站是否可见；月食进行中时信息栏和月亮卡片显示醒目的“月食中”，月亮在本影内画成古铜色。
- 时间轴回放时月亮位置、月相和月食状态随回放时间同步。
- 精度（单元测试对照 JPL Horizons 和 NASA 月食资料）：方位 / 高度误差约 0.002°，月升月落和中天在 1 分钟内，满月时刻和月食各接触时刻在 1 分钟内。

### English
- The roof hologram now shows the moon, computed on this Mac from the site's location and time zone (Meeus, *Astronomical Algorithms*, ch. 47 lunar position, with parallax and refraction); nothing goes online. The day's moon path is a dashed silver-blue arc on the same sky as the sun's path, hidden below the horizon; the moon itself sits at its real azimuth and altitude and is drawn in its current phase, lit limb turned as you would see it in the sky.
- At night the moon leads (larger, with a glow and a ground line toward it); by day it is shown fainter while it is up. A new “Moon” switch in the header turns the layer off on its own, and is remembered.
- New “Moon” card in the side column: phase name and percent lit, age, current azimuth and altitude, today's moonrise / transit / moonset (days without a rise or set say so), and the next full and new moon.
- Lunar eclipses: Meeus's ch. 54 criterion, worked out from the Earth's shadow (Danjon's rule, as NASA uses) — the next eclipse's type (penumbral / partial / total), whole span, umbral or total phase, greatest eclipse and whether it is visible from the site. While one is under way the info bar and the card show a prominent “Eclipse now” and the moon turns copper inside the umbra.
- Replaying the day on the timeline moves the moon, its phase and any eclipse with the replay time.
- Accuracy (unit tests against JPL Horizons and NASA eclipse data): azimuth / altitude within about 0.002°, rise, set and transit within a minute, full moon and eclipse contacts within a minute.

## [0.10.0] - 2026-11-24

### 简体中文
- 操作控件改为 macOS 原生控件：按钮、带双箭头的下拉菜单、文本框、开关、日期选择器、分段控件，以及可点列头排序的表格（预警历史）。macOS 26 及以上按钮和浮动控件（全息图的视图切换、热力开关、时间回放）使用系统 Liquid Glass，跟随“降低透明度”“增强对比度”等辅助功能设置；旧系统回退为材质。
- 卡片、页面背景、侧栏和所有图表（全息屋顶、热力图、能量流、曲线）保留 SunPulse 原有的科技风主题。设置页和预警页的每个分组是一张 SunPulse 卡片：标签在左、控件在右，行间细分隔线，说明文字在卡片下方。
- 设置页改为和预警页一样左右铺满内容区宽度；轮询间隔、探测上限、预警规则的时长和阈值改为弹出菜单。
- 首次安装向导、菜单栏弹窗、连接横幅、历史页的日期切换、面板页的分组筛选也换成原生控件。
- 修复：App 外观设为浅色而系统为深色（或反之）时，下拉框文字几乎看不见；修复：设置页“查看更新内容”等跳转定位失效。

### English
- Controls are now native macOS controls: buttons, pop-up menus, text fields, switches, date pickers, segmented controls and a table with sortable columns (alert history). On macOS 26 and later, buttons and floating controls (hologram view switch, thermal switch, time replay) use the system's Liquid Glass, which follows Reduce Transparency and Increase Contrast; older systems fall back to a material.
- Cards, page backgrounds, the sidebar and every chart (roof hologram, heat map, energy flow, curves) keep SunPulse's own look. Each group in Settings and Alerts is a SunPulse card: label on the left, control on the right, thin separators between rows, notes below the card.
- Settings now fills the content width like the Alerts page; polling intervals, the probe cap and alert rule durations and thresholds are pop-up menus.
- First-run setup, the menu bar popover, the connection banner, the History period buttons and the Panels group filter use native controls too.
- Fixed: pop-up menu titles were nearly invisible when the app's appearance differed from the system's; fixed: jumping to a section of Settings (e.g. “What's new”) stopped working.

## [0.9.1] - 2026-11-24

### 简体中文
- 网关无响应时不再按原节奏轮询：连续 2 轮实时读取失败（或 1 次超时）后，sunpulsed 停止实时、设备、网关的全部常规轮询，只发一个最轻的探测请求（一次 /vars 查询，不登录、不并发），间隔 30 秒 → 1 分钟 → 2 分钟 → 3 分钟封顶，每次 ±10% 随机抖动，避免网关重启时被大量请求和反复登录拖垮。
- 探测到网关有回应后进入“恢复观察”：先等 60 秒让网关把服务起完，再登录一次，然后隔 30 秒连续成功读取 2 轮，才恢复每 10 秒的正常轮询；中途失败就回到探测，从 1 分钟间隔重新开始。
- 断线时手动“重试”（或 POST /api/v1/poll）只触发一次探测，每分钟最多一次，不会打乱退避；在线时照旧立即全部轮询。
- 网关离线预警照旧从最后一次成功读到数据算起（5 分钟待定、15 分钟紧急），恢复时间记为探测成功的那一刻；恢复发现最多晚约 3 分钟，断线期间照旧记为数据缺口。
- 设置 › 设备新增“断线时探测间隔上限”（1–5 分钟，默认 3 分钟）。连接横幅和网关页显示当前状态，例如“网关无响应 · 下次探测 1:42 后”“网关已响应 · 恢复观察中（1/2 轮）”。
- 系统通知权限：预警页顶部和设置 › 预警通知显示当前状态。“未请求”时可点“开启系统通知”（打开预警页时也会自动请求一次，由你在 macOS 弹窗里选择）；“已拒绝”时说明原因并可一键打开系统设置里 SunPulse 的通知页；已允许时可“发送测试通知”。附按 macOS 版本的手动设置步骤。以前只在第一次真正要发通知时才申请权限，所以只有提示级预警时从未弹出询问。
- 预警历史列表重排：行高随内容自适应，不再被截断；左侧为级别图标、标题和规则名，右侧两行右对齐显示起止时间和“时长 + 状态”标签；筛选条按“标签 + 控件”成组对齐，窗口窄时自动换行；条目多时列表在卡片内滚动，“导出 CSV”按钮固定在标题行。
- 整站正午低产、今日偏低和每日摘要顺延到 0.9.2（设置里仍为灰色）。

### English
- No more full-rate polling of a gateway that does not answer: after 2 failed live rounds in a row (or one timeout), sunpulsed stops all regular polling (live, devices, gateway) and sends one light probe at a time (a single /vars query, no login, nothing in parallel) at 30 s → 1 min → 2 min → 3 min (cap), each ±10 % jitter, so a rebooting gateway is not swamped by requests and repeated logins.
- Once a probe is answered, recovery is confirmed first: 60 s for the gateway to finish starting, one login, then 2 good live rounds 30 s apart before the normal 10-second polling resumes. A failure on the way goes back to probing, starting at 1 min.
- Retry (or POST /api/v1/poll) while the gateway is down triggers a single probe, at most once a minute, and does not reset the backoff; while online it still polls everything at once.
- The gateway-offline alert is still timed from the last successful reading (5 min pending, 15 min critical); the recovery time is the moment a probe was answered. Recovery may be noticed up to ~3 min later; the outage is still recorded as a data gap.
- Settings › Device: new “Probe interval cap while offline” (1–5 min, default 3). The connection banner and the Gateway page show the state, e.g. “Gateway not responding · next probe in 1:42” or “Gateway answered · confirming recovery (1/2 rounds)”.
- Notification permission: the alerts page and Settings › Alert notifications show the current state. “Not requested”: a “Turn On Notifications” button (opening the alerts page also asks once; you choose in the macOS prompt). “Turned off”: why, and a button to SunPulse's page in System Settings › Notifications. Allowed: “Send Test Notification”. Step-by-step instructions per macOS version are included. Previously permission was only requested when the first notification was due, so with only info alerts the prompt never appeared.
- Alert history list redone: rows grow with their content instead of being clipped; level icon, title and rule on the left; start → end and “duration + status” chip as two right-aligned lines on the right; filters grouped as label + control, aligned and wrapping in narrow windows; long lists scroll inside the card with “Export CSV” fixed in the title row.
- Site low at midday, today low and the daily summary move to 0.9.2 (still greyed out in Settings).

## [0.9.0] - 2026-11-24

### 简体中文
- 新的预警中心，在原有告警上扩展：分紧急、警告、提示三级。紧急时菜单栏图标闪红，确认后常红（开启“减弱动态效果”时不闪、直接常红），并弹系统通知，App 顶部出现红条，预警页置顶；警告在菜单栏图标右下显示黄点，系统通知不响铃，勿扰时段不弹；提示只记在预警页。
- 规则由 sunpulsed 判断并记入数据库，App 没开也照样记录：网关离线 5 分钟先显示黄点（不通知），15 分钟升为紧急（夜间也照样提醒）；App 连不上 sunpulsed 2 分钟为“服务停止”（由 App 判断）；电表读数 20 分钟不变；白天面板 30 分钟无报文；面板低于同朝向中位数 70% 持续 30 分钟；散热片比同朝向中位数高 8 °C 连续 3 次读数；网关 24 小时重启 3 次；闪存超过 90%；夜间取电超过 3 kW 持续 30 分钟（默认关）。面板类规则只在本地算出的日出后 1 小时到日落前 1 小时判断。
- 生命周期：待定 → 活动 → 已确认 → 已恢复。条件要持续满足设定时长才触发，恢复要稳定 5 分钟才算恢复，中间反复不会刷出新预警。可静音 1 小时、到今天结束或直到恢复，静音期间照常记录。未确认的紧急预警每 30 分钟再提醒一次；紧急预警恢复后通知“已恢复，共 X 分钟”。网关离线期间，面板离线、电表停更等不单独提醒，合并在网关离线预警下面。
- 预警页：当前预警（紧急置顶、合并项缩进在下）可直接确认、静音；历史保留一年，可按级别、规则和日期筛选，导出 CSV。断线期间的电量照旧记入“历史”页的数据缺口。
- 设置新增“预警通知”“勿扰时段”“预警规则”三节：每条规则可单独开关、改时长和阈值；通知可分别开关菜单栏图标、系统通知、紧急提示音（默认关）、30 分钟重复提醒、恢复通知；勿扰默认 22:00–07:00，紧急预警在勿扰时仍弹出（可关），菜单栏图标不受勿扰影响。邮件/短信“暂不开通”，Webhook 预留。
- 原“面板偏低”滑块并入预警规则（默认改为低于同朝向中位数 70%，即比中位数低 30%）。
- 0.9.1 再做（已顺延到 0.9.2）：整站正午低产、今日偏低、每日摘要（设置里已列出，暂为灰色）。

### English
- A new alert centre, built on the existing alerts, with three levels. Critical: the menu bar icon flashes red and turns solid red once acknowledged (solid straight away with Reduce Motion), a notification, a red bar at the top of the app and the alert pinned on the alerts page. Warning: a yellow dot at the bottom right of the menu bar icon and a silent notification, none during quiet hours. Info: listed on the alerts page only.
- sunpulsed judges the rules and records alerts in the database, so they are kept even when the app is closed: gateway offline for 5 min shows the yellow dot (no notification) and becomes critical at 15 min (also at night); the app unable to reach sunpulsed for 2 min is “service stopped” (judged by the app); meter readings unchanged for 20 min; a panel silent for 30 min in daytime; a panel below 70 % of its facing's median for 30 min; a heat sink 8 °C above its facing's median for 3 readings in a row; 3 gateway reboots in 24 h; flash storage above 90 %; night-time grid import above 3 kW for 30 min (off by default). Panel rules are judged from 1 h after sunrise to 1 h before sunset, computed locally.
- Lifecycle: pending → active → acknowledged → resolved. A condition must hold for its set time before it alerts, and recovery must hold for 5 min; flapping in between does not create new alerts. Alerts can be muted for 1 hour, until the end of today or until they recover; muted alerts are still recorded. An unacknowledged critical alert reminds again every 30 min, and a recovered critical alert notifies “recovered after X min”. While the gateway is offline, panel-offline, stale-meter and similar alerts are grouped under it instead of notifying on their own.
- Alerts page: current alerts (critical first, grouped ones indented below) can be acknowledged and muted in place; the history is kept for a year, filtered by level, rule and date, and exported as CSV. Energy during an outage is still recorded as a data gap on the History page.
- Settings gains “Alert notifications”, “Quiet hours” and “Alert rules”: every rule can be switched off and its duration and threshold changed; the menu bar icon, notifications, the critical sound (off by default), the 30-minute reminder and recovery notices each have a switch; quiet hours default to 22:00–07:00, critical alerts still notify during them (can be turned off), and the menu bar icon ignores them. Email/SMS is “not available yet”, Webhook is reserved.
- The old “panel low” slider moved into the alert rules (default now below 70 % of the facing's median, i.e. 30 % under it).
- Coming in 0.9.1: site low at midday, today low and the daily summary (listed in Settings, greyed out for now).

## [0.8.6] - 2026-11-24

### 简体中文
- 关闭主窗口后，SunPulse 只留在菜单栏，程序坞图标消失；从菜单栏“打开 SunPulse”、启动台或访达再次打开时，图标回来，窗口放到最前。关于面板等其他窗口打开时同样显示程序坞图标。⌘Q 仍然完全退出；后台服务 sunpulsed 不受影响。
- 开机作为登录项自动启动时，如果上次是关着窗口的，就直接只在菜单栏运行，不弹窗口；自动更新后的重启也一样。手动打开 App 总是显示窗口。
- 设置 › 菜单栏新增开关“关闭窗口后隐藏程序坞图标”，默认开启；关闭后恢复以前的行为。不显示菜单栏图标时，程序坞图标始终保留。
- 面板分组（用户 2026-11-25 同意按两天分析的结果）：南向 AR-02 = P03、P05、P07，AR-01 = P01、P02、P10、P22，所属阵列标为已确认，阵列内槽位仍是占位（P01、P02 已确认的槽位不变）。西坡按下午阴影推进的顺序排槽位：P06/P16 → P14 → P12 → P21 → P11 相邻，下午不被遮的 6 块在另一侧；这些槽位显示为“占位 · 依据阴影顺序推断”。调整写在本机的调整文件里，只应用一次。
- 检查器新增“所属阵列”一行：同朝向有两个阵列时，显示是否已确认属于哪一个。

### English
- Closing the main window leaves SunPulse in the menu bar only, without a Dock icon; opening it again from the menu bar (“Open SunPulse”), Launchpad or Finder brings the icon back and the window to the front. Other windows, such as the About panel, also bring the Dock icon back. ⌘Q still quits; the background service sunpulsed is not affected.
- When SunPulse starts as a login item and its window was closed last time, it starts in the menu bar only, with no window; so does the relaunch after an automatic update. Opening the app by hand always shows the window.
- New switch in Settings › Menu bar: “Hide the Dock icon when the window is closed”, on by default; turning it off restores the old behaviour. Without the menu bar icon the Dock icon always stays.
- Panel grouping (agreed by the user on 2026-11-25 from the two-day analysis): south AR-02 = P03, P05, P07 and AR-01 = P01, P02, P10, P22, with the array marked confirmed and the slots within it still placeholders (P01's and P02's confirmed slots are unchanged). On the west slope the slots follow the order in which the afternoon shadow arrives: P06/P16 → P14 → P12 → P21 → P11 next to each other, the six panels never shaded in the afternoon on the other side; these slots read “Placeholder · inferred from the shadow order”. The changes live in the local corrections file and apply once.
- The inspector gains an “Array” row: where two arrays share a facing, it shows whether the panel's array is confirmed.

## [0.8.5] - 2026-11-24

### 简体中文
- 总览页的“面板热力图”改成屋顶俯视图（北朝上，正投影）：24 块面板按屋顶布局里的真实槽位摆放，横竖按朝向，随房屋旋转角一起转；屋顶轮廓和屋脊用淡线画出。每块仍显示编号和功率，0–320 W 着色、图例、偏低/离线红点、顶部统计（在线 · 中位数 · σ）和夜间按今日电量着色都保留，点击面板打开面板页的详情。每个阵列旁标出编号和朝向。
- 宽窗口里俯视图右边列出各朝向的块数和中位数（夜间为今日电量）；窄窗口里改为上下排列并整体缩小。高度按屋顶比例自适应，没有大片空白。不在屋顶布局里的面板单独列在下方。
- 修复：“偏低”改为只和同朝向的面板比较，和热点判定同一套规则。以前没有分组的面板拿整个阵列的中位数比，下午东向、北向的面板（如 P04、P23、P08、P09、P24）总被标成偏低。现在朝向取自屋顶布局里面板所在阵列；同朝向少于 3 块（东向 2 块）时不判偏低，只判离线。告警和面板检查器的“相对中位数”也改用同朝向中位数。

### English
- The Overview's panel heatmap is now a top-down plan of the roof (north up, orthographic): the 24 panels sit in their real slots from the roof layout, landscape or portrait by facing, turned by the house rotation, with a faint roof outline and ridges. Each panel still shows its label and watts; the 0–320 W colours and legend, the red low / offline dots, the stats line (online · median · σ) and the night view coloured by today's energy all stay, and clicking a panel opens its details on the Panels page. Each array is labelled with its name and facing.
- In a wide window a column beside the plan lists each facing's panel count and median (today's energy at night); in a narrow window they stack and the plan scales down. The height follows the roof's proportions, so there is no large empty area. Panels not on the roof layout are listed below.
- Fix: “Low” now compares a panel only with panels of the same facing, the same rule as hot spots. Panels without a group used to be compared with the whole array's median, so in the afternoon the east and north panels (e.g. P04, P23, P08, P09, P24) were always flagged low. The facing now comes from the panel's array in the roof layout; a facing with fewer than 3 panels (the 2 east panels) is never judged low, only offline. Alerts and the inspector's “vs. median” use the same-facing median as well.

## [0.8.4] - 2026-11-24

### 简体中文
- 全息图的百分比改名为“朝向信度”：它是面板朝向（南/西/东/北）的概率，发电曲线能分辨。检查器里新增“阵列内位置”一行，单独显示槽位是“已确认”还是“占位 · 需阴影线索”——同朝向的两个阵列、同一坡上的先后顺序，太阳照起来一样，只能靠阴影线索或用户确认。
- 确认朝向（包括“确认全部高信度朝向”和“移到…”）只确认阵列，不再顺带把占位的槽位当作已确认；用户在调整文件里确认过的具体位置算作槽位已确认（数据库升级时自动补记）。
- 面板朝向概率改用两天（11-23 下午 + 11-24 上午）的离线评估：按日电量比、上下午比和达峰时间计算，北向三块不再只有 60% 左右。

### English
- The roof view's percentage is now called “facing confidence”: the probability of the panel's facing (S / W / E / N), which the power curve can tell. The inspector gains a separate “Position in array” row — “Confirmed” or “Placeholder · needs shading clues” — because arrays facing the same way, and the order on one slope, look alike to the sun; only shading clues or the user can settle them.
- Confirming a facing (including “Confirm all high-confidence facings” and “Move to…”) confirms the array only and no longer treats the placeholder slot as confirmed; exact placements the user confirmed in the corrections file count as slot-confirmed (backfilled by the database upgrade).
- Facing probabilities now come from the two-day offline assessment (11-23 afternoon + 11-24 morning), from day energy, morning / afternoon balance and peak time, so the three north panels no longer sit around 60%.

## [0.8.3] - 2026-11-24

### 简体中文
- 按开发商设计图重新核对屋顶全息图走线：支路 2 从 AR-01 顶部那块往西，先接到 AR-03 最南端，再沿西坡往北到 J-Box（原来是沿西墙檐口直接往北）；其余屋面线管、J-Box → 子配电盘 → 交流断路器 → 主配电盘 → 电网/家用的电流方向与设计图一致。墙上设备的排列顺序和电气顺序不同，连线按电气顺序画。
- PVS6 只从子配电盘取电并监控：到子配电盘画成一条细实线（15A 供电/通信），到主配电盘的互感器是细虚线，没有发电电流流经它。
- 墙上设备说明加上设计图里的额定值：子配电盘 125A 主接线柱、PV 20A×2、监控 15A，AC.1 线缆；交流断路器 60A 无熔断、AC.2 线缆；主配电盘 225A 母排、200A 主断、PV 40A。额定值写在本机布局文件里，不在代码中。
- 站点位置改为卫星图量得的屋顶中心（数据库保留 4 位小数，设置页仍显示 2 位），并新增“房屋旋转角”设置：全息图整体按它旋转，阵列实际方位角 = 设计方位 + 旋转角，用于太阳位置、日出日落、晴天发电估算和面板归属分析。本次量得旋转角约 0°。
- 修复：App 每次启动都会把站点坐标四舍五入回 2 位小数；现在保留 4 位。站点种子文件新增 `overrides`，用于写入用户确认的测量值（同一 id 只应用一次，可以覆盖已有设置）。

### English
- Rechecked the roof view's wiring against the plan set: string 2 now runs west from AR-01's top panel to the south end of AR-03 and then north along the west slope to the J-Box (it used to run straight up the west eave). The other roof conduits and the current direction J-Box → sub-panel → AC disconnect → main panel → grid / house already matched. Wall boxes are wired in electrical order, not in the order they hang on the wall.
- The PVS6 only takes power from the sub-panel and monitors: a thin solid line to the sub-panel (15 A supply / comms) and a thin dashed line to the main panel's CTs; no generated current flows through it.
- Wall-box callouts show the ratings from the drawings: sub-panel 125 A main lugs, PV 20 A ×2, monitor 15 A, AC.1 run; AC disconnect 60 A non-fused, AC.2 run; main panel 225 A bus, 200 A main, PV 40 A. The ratings live in the local layout file, not in code.
- The site location is now the roof centre measured on satellite imagery (stored to 4 decimals; Settings still shows 2), and a new house-rotation setting turns the whole roof view; each array's real azimuth = drawn azimuth + rotation, used for the sun position, sunrise / sunset, the clear-day estimate and the panel assignment analysis. The rotation measured this time is about 0°.
- Fixed: the app rounded the site coordinates back to 2 decimals on every launch; they now keep 4. The site seed file gains `overrides` for values the user confirmed (applied once per id, even over existing settings).

## [0.8.2] - 2026-11-24

### 简体中文
- 根据两天发电曲线评估并经用户确认，调整 4 块面板的位置与朝向：两块实际朝南的面板从西坡移到南向阵列，两块实际朝西的面板从南向阵列移到西坡，并标为已确认。热点判定、热成像和电流连线都按新的归属计算，原先因和西向面板比较而误报的两块南向面板不再算热点。
- 用户确认的面板调整写在支持文件夹的 panel-corrections.json 里，按序列号定位，启动时在一个事务中应用一次并记录来源；之后在 App 里再移动面板不会被覆盖。序列号对不上、槽位不存在或会和其他面板重叠时整条调整不应用。
- 修正：面板方位种子文件不再在每次启动时重复导入；更新概率时只改未确认的面板，已确认面板的来源记录保持不变。

### English
- Moved 4 panels to their real place and facing, as assessed from two days of power curves and confirmed by the user: two south-facing panels move from the west slope to a south array and two west-facing panels the other way, all marked confirmed. Hot spots, the thermal view and the current lines follow the new assignment, so the two south panels that were flagged for being compared with west panels are no longer hot spots.
- User-confirmed panel changes live in panel-corrections.json in the support folder, located by serial and applied once at launch in one transaction with their source recorded; moving a panel in the app afterwards is not undone. A change whose serial, slot or target overlap does not check out is not applied at all.
- Fixed: the panel orientation seed is no longer re-imported on every launch, and refreshing probabilities only touches unconfirmed panels, so confirmed panels keep their recorded source.

## [0.8.1] - 2026-11-24

### 简体中文
- 热点改为和同朝向的面板比较：每块面板和同一时刻、同一朝向（按当前归属，南向两个阵列合在一起）其他面板的中位数比，高出“热点阈值”（默认 8°C）才算热点，不再因为朝阳和背阴的差别误报。某个朝向在该时刻有读数的面板少于 3 块时不判定，图例里会注明。热点文字改为“热点 P07 比同朝向高 10°”，检查器里也会显示。

### English
- Hot spots now compare panels facing the same way: each panel against the median of the other panels with the same facing at the same moment (by current assignment; both south arrays together), so sun-facing panels are no longer flagged just for facing the sun. A facing with fewer than 3 readings at that moment is not judged, and the legend says so. Hot-spot text reads "Hot spot P07: 10° above its facing", in the inspector too.

## [0.8.0] - 2026-11-24

### 简体中文
- 屋顶全息图新增“热成像”开关：按每块面板的微逆散热片温度着色（铁红色带，范围按当前最低、最高温自动调整），越热的面板越不透明，下方有柔和的热晕；面板上显示温度，没有读数的面板画成灰色斜纹并标“无数据”。开关独立于三种着色模式，状态会记住。
- 回看时间轴时取各面板在该时刻最近的温度（超过 15 分钟视为无数据）；夜间没有温度数据时会提示拖动时间轴回看白天。
- 热点：比同一时刻所有面板中位数高出阈值（默认 8°C，可在设置里调整）的面板外圈红色脉动描边，图例列出热点面板和高出的度数。图例还显示色带范围、均温和最热的面板，并注明这是微逆散热片温度，不是电池片表面温度。
- 检查器的方位卡片里，当日曲线叠加了温度（右轴）。
- “重试”按钮现在会让后台立即读一次 PVS6，不用等到下一次自动重试。
- 接口：`/api/v1/history/inverter` 返回每个时段的散热片温度 `heatsinkC`；新增 `POST /api/v1/poll`（需要令牌），让后台立即轮询一次。

### English
- New Thermal switch on the roof view: panels are coloured by their microinverter's heat-sink temperature (an iron ramp fitted to the current coolest and hottest panel); hotter panels are more opaque with a soft heat glow beneath, each shows its temperature, and panels without a reading are grey-hatched and marked "No data". The switch is independent of the three colour modes and is remembered.
- When replaying the timeline, each panel uses the temperature recorded nearest that moment (older than 15 minutes counts as no data); at night, when there are no readings, a note suggests dragging the timeline back to the day.
- Hot spots: a panel at least the threshold (8 °C by default, adjustable in Settings) above the median of all panels at the same moment gets a pulsing red outline, and the legend lists them with how much hotter they are. The legend also shows the ramp's range, the mean and the hottest panel, and notes that this is heat-sink temperature, not cell surface temperature.
- The Orientation card in the inspector overlays today's temperature on its curve (right axis).
- Retry now makes the background service read the PVS6 right away instead of waiting for the next automatic retry.
- API: `/api/v1/history/inverter` returns the heat-sink temperature `heatsinkC` per interval; new `POST /api/v1/poll` (token required) asks the background service to poll at once.

## [0.7.2] - 2026-11-24

### 简体中文
- 修复扫描环卡顿；电流线恢复虚线流动动画（浅色模式也清晰）。动画有了自己的时钟：只要窗口看得见就一直走，不再因为 SunPulse 不是当前 App 或没有操作而停下；窗口被遮挡、隐藏或开启“减少动态效果”时才暂停。
- 修复同时出现多个主窗口。主窗口改为单窗口：点 Dock 图标、菜单栏“打开 SunPulse”、更新后重启都只会把已有窗口拿到前面（最小化的会还原），没有窗口时才新建；去掉了“新建窗口”（⌘N）。窗口位置和大小仍会记住。
- 屋顶全息图右侧栏与顶部控件应用统一样式：电路、阵列汇总、操作分成三张小卡片；阵列表格带朝向色点、功率单位和“已确认 x/y”；视图和着色模式改为胶囊分段控件；顶部统计改为小卡。检查器的“方位”部分加了功率、今日、达峰、温度四格和当日曲线。
- 电流点划线、扫描环、状态灯和太阳光晕改由 Core Animation 图层播放，在系统合成器里按 20–30 帧运行，App 自身不再逐帧重画，空闲时占用很低。

### English
- Fixed the scan ring stalling; the current lines flow as dot-dashes again (clearly in light mode too). The animation has its own clock: it runs whenever the window can be seen, no longer stopping when SunPulse isn't the frontmost app or nobody is interacting; it pauses only when the window is covered or hidden, or with Reduce Motion.
- Fixed several main windows appearing at once. The main window is now a single window: the Dock icon, the menu bar's Open SunPulse and the relaunch after an update bring the existing window to the front (restoring it if minimised) and only create one when there is none; New Window (⌘N) is gone. The window's position and size are still remembered.
- The roof view's side column and header controls use the app's styling: circuits, array summary and actions as three small cards; the array table shows facing colour dots, power with its unit and "confirmed x/y"; view and colour mode are capsule segmented controls; the header figures are small stat cards. The inspector's Orientation section adds power, today, peak and temperature tiles and today's curve.
- The current dot-dashes, scan ring, status light and sun halo now run as Core Animation layers in the window server at 20–30 fps; the app no longer redraws every frame, so it stays light when idle.

## [0.7.1] - 2026-11-23

### 简体中文
- 屋顶全息图不再像卡片里又套了一个框：去掉了画布自己的边框和深色底，只在中心留一层淡淡的光晕；图例和时间标签改用和卡片同色系的半透明小牌，配细描边。
- 底部时间轴换成时间刷：背景是今天总功率的面积曲线（已播放的部分亮显，之后的部分变暗），标出夜间、日出日落时刻和每小时刻度。播放头上方显示时刻和总功率；鼠标悬停只显示读数（时间、kW、太阳高度），点击才跳转；“现在”有绿色标记。
- 左侧有播放/暂停、1×/4×/16× 速度（1× 约 60 秒放完一天）和前后 15 分钟按钮；键盘：空格播放或暂停，←/→ 走 5 分钟，按住 Shift 走 1 小时。回看时右侧显示“回看 hh:mm”和“回到实时”。
- 旋转改为抓取式，画布上下半部拖动方向一致：指针下的屋面跟着指针绕中心转；往下拖视角更接近俯视。按住触控板拖动按同样规则旋转。
- 滚轮只用于缩放：鼠标滚轮和触控板双指滚动都只缩放（以画布中心为基准），指针在图上时页面不跟着滚动；触控板捏合也能缩放。
- 西墙设备按实际顺序排列（从北到南：主配电盘、子配电盘、交流断路器、PVS6），主干按实际走线；设备标签改为引线标注，排成一列，避免重叠。已有的屋顶布局会按新版种子文件自动更新。

### English
- The roof hologram no longer looks like a box inside the card: the canvas lost its own border and dark fill and keeps only a faint glow at the centre; the legend and time label sit on small translucent plates in the card's colours with a hairline border.
- The timeline is now a scrubber: today's total power as an area (bright up to the playhead, dimmed after it), night bands, sunrise and sunset times and hour ticks. A bubble above the playhead shows the time and total power; hovering shows a read-out (time, kW, sun elevation) without moving it, and a click jumps; "now" has a green mark.
- On the left: play / pause, 1× / 4× / 16× speed (1× plays a day in about 60 s) and ±15 min buttons. Keyboard: Space plays or pauses, ←/→ step 5 min, with Shift 1 h. While reviewing, the right side shows "Reviewing hh:mm" and "Back to live".
- Rotation is now grab-style, so dragging feels the same in the upper and lower half of the view: the roof under the pointer follows it around the centre; drag down for a more top-down view. Click-dragging on the trackpad follows the same rule.
- The scroll wheel only zooms: mouse wheel and two-finger trackpad scrolling zoom about the centre of the view (never rotate), and the page does not scroll while the pointer is over it; pinch zooms too.
- West-wall equipment is in its real order (north to south: main panel, sub-panel, AC disconnect, PVS6) and the trunk follows the real wiring; equipment labels are now leader-line callouts in one column, so they never overlap. Existing roof layouts are updated from the newer seed file.

## [0.7.0] - 2026-11-23

### 简体中文
- 面板页新增“屋顶全息方位图”，取代原来的热力图：屋顶、面板、地面罗盘和今天的太阳轨迹都画成 3D。可以拖动旋转、滚轮或双指缩放，有俯视、2.5D、环绕三个视角；颜色可按实时功率、今日电量或归属信度显示。
- 电流线按安装设计图的真实接线画：两条支路汇到屋顶接线盒，再沿西墙经过子配电盘、交流断路器进入主配电盘。线越接近接线盒越粗越亮，流速随功率变化。PVS6 只画监控连线，发电电流不经过它。
- 新增“电路”卡片：每条支路的阵列、块数、功率和估算电流，并注明哪些来自设计图、哪些是推断。
- 每块面板显示推断的朝向和信度。可以在检查器里“确认”或“改到”别的阵列，也可以一次接受全部高信度建议；确认结果存进数据库，并同步到面板分组。
- 时间轴可以拖到今天任意时刻，用记录下来的数据回放，也能自动播放。
- 屋顶布局和初始朝向从支持文件夹里的本地文件导入一次，站点数据不写在代码里。
- 遵循“减弱动态效果”。静止时整幅图只在数据变化时重画，只有电流和状态灯低频刷新；夜间、窗口在后台或开启减弱动态时不做流动动画。

### English
- The Panels page has a roof hologram in place of the heat map: roof, panels, a ground compass and today's sun path in 3D. Drag to rotate, scroll or pinch to zoom, with Top, 2.5D and Orbit views; colour by live power, today's energy or assignment confidence.
- Current lines follow the installation drawings: two strings meet at the roof junction box, then run down the west wall through the sub-panel and the AC disconnect into the main panel. Lines grow thicker and brighter toward the junction box and flow faster with more power. The PVS6 is drawn as a monitor only; production current does not pass through it.
- New Circuits card: each string's arrays, panel count, power and estimated amps, marking what comes from the drawings and what is inferred.
- Each panel shows its inferred orientation and confidence. Confirm it or move it to another array in the inspector, or accept all high-confidence suggestions at once; confirmations are stored in the database and applied to the panel groups.
- The timeline can be dragged to any time today and replays the recorded data, or plays it back.
- The roof layout and the starting orientations are imported once from local files in the support folder; no site data lives in the code.
- Respects Reduce Motion. When idle the scene is redrawn only when data changes and just the current flow and status light tick slowly; no flow animation at night, with the window in the background or with Reduce Motion.

## [0.6.1] - 2026-11-23

### 简体中文
- 历史页的晴天预期只显示有数据以来到今天的日子，不再出现在未来日期和开始记录之前。
- 网关时钟卡只在时钟相差 30 秒以上时提示“不一致”，否则显示一致。

### English
- History's clear-sky expected values only cover days from the first data through today — no more dots on future days or before recording began.
- The gateway clock card only says the clocks disagree when they differ by 30 s or more.

## [0.6.0] - 2026-11-23

### 简体中文
- 历史页改为日历式浏览：日 / 周 / 月 / 年切换，日期按钮弹出对应的日历（按日、整周选择、月份网格、年份列表），带前后翻页和“今天 / 本周 / 本月 / 今年”；日历上实心点表示有数据、空心点表示部分数据，没有数据的日子和未来日期不可选。上次选择的周期会被记住。
- 指标卡：发电、用电、购电、售电、净值、自给率、峰值发电功率（及时间），周 / 月 / 年另有最佳一天，并与上一周期同期比较（如“比上周 +12%”）。
- 日视图：5 分钟功率曲线（光伏、家庭、电网），夜间和数据缺失时段加底色，悬停显示数值；逐时电量；按阵列分组的各面板发电量。
- 周 / 月视图：每日堆叠柱（光伏→家庭、光伏→电网、电网→家庭）和净值线；设置了阵列朝向和倾角且有完整日可校准时，显示晴天预期发电量。年视图：每月柱和累计发电量。
- 明细表随所选周期变化；部分数据和数据缺失照实标注。
- 后台按天汇总峰值和数据覆盖情况并增加索引，历史查询更快；新增 `/api/v1/history` 接口。

### English
- History is now a calendar: Day / Week / Month / Year, a date button with the matching picker (days, whole weeks, a month grid, a year list), previous / next and Today / This week / This month / This year. Filled dots mark days with data, hollow dots partial days; days without data and future days can't be picked. The last period type is remembered.
- Summary cards: solar, home, imported, exported, net, self-sufficiency, peak solar power (and when), the best day for week / month / year, and a comparison with the same span of the previous period (e.g. "vs. last week +12%").
- Day view: a 5-minute power curve (solar, home, grid) with night and missing-data shading and a hover readout, hourly energy, and energy per panel grouped by array.
- Week / month view: daily stacked bars (solar → home, solar → grid, grid → home) with a net line, plus clear-sky expected energy once arrays have orientation and tilt and a complete day to calibrate against. Year view: monthly bars and cumulative solar.
- The detail table follows the selection; partial and missing data are marked as such.
- The background service keeps a per-day summary (peak, data coverage) and new indexes for faster history; new `/api/v1/history` endpoint.

## [0.5.2] - 2026-11-23

### 简体中文
- 网关与电表页改为统一网格：CPU、闪存磨损、时钟偏差三张卡等宽等高，时钟偏差卡与其他卡结构一致（含读取延迟曲线）；两张电表卡等高并与上方对齐。
- 固件版本完整显示（窗口窄时略缩小，悬停可看全文）。
- 电表卡显示网关提供的全部电表数据：有功功率、视在功率（kVA）、无功功率（kvar）、功率因数，L1 / L2 的功率、相电压和电流，线电压、频率，累计购入 / 送出 / 净值，标题中显示电表类型和 CT 比例系数。
- PVS6 卡显示型号、序列号（仅末 4 位）、固件、硬件版本、运行时间、CPU、内存，以及闪存、最近通信时间和轮询状态。
- 面板详情显示完整序列号（可选中、可拷贝）；面板表格新增可选的“序列号”列（在表头菜单中打开），搜索可匹配完整序列号。
- 面板“最近 7 天发电量”固定显示 7 天，柱宽固定，没有数据的日子显示占位。

### English
- Gateway & Meters uses one grid: CPU, flash wear and clock offset cards share width and height, the clock card matches the others (with the latency sparkline), and the two meter cards line up with them at equal height.
- The firmware version is shown in full (slightly smaller in a narrow window; full text on hover).
- Meter cards show everything the gateway reports: real, apparent (kVA) and reactive (kvar) power, power factor, L1 / L2 power, voltage to neutral and current, line voltage, frequency, lifetime import / export / net, with the meter type and CT scale factor in the header.
- The PVS6 card shows model, serial (last 4 only), firmware, hardware revision, uptime, CPU, memory, plus flash, last contact time and polling health.
- The panel inspector shows the full serial (selectable, with a copy button); the panel table has an optional Serial column (column menu) and search matches the full serial.
- A panel's "last 7 days" chart always shows 7 days with a fixed bar width; days without data get a placeholder.

## [0.5.1] - 2026-11-23

### 简体中文
- 修复更新后“已更新到 x.y.z · 查看更新内容”提示不显示的问题。

### English
- Fixed the one-time “Updated to x.y.z · What’s new” note not appearing after an update.

## [0.5.0] - 2026-11-23

First shipped as build 202611231610 (shown as 0.3.0); re-released as 0.5.0.

### 简体中文
- 日出日落只按位置计算：新增离线城市搜索（中英文）、时区选择、“使用当前位置（一次）”和手动经纬度，并实时预览今天的日出日落；未设置时按时区估算并提示。
- 每小时和历史电量正确处理数据缺失：缺失时段标为“数据缺失”、断档电量单独列出，不完整的日期标“部分数据”，自给率只按完整日计算。
- 能量流使用同一时刻的电表读数，并显示电网读数的时间。
- 按安装图纸建立阵列（朝向、倾角、块数），面板页根据晴天曲线给出面板归属建议，由你确认后才会应用。
- 低发电告警只在太阳够高、阵列正常发电时判断，并只与同朝向面板比较，减少误报。
- 面板表格显示当前功率占铭牌功率的比例。
- 设置 › 关于显示更新内容；更新安装后提示一次。
- 修复面板页分组筛选样式错位：改为“全部 | 需关注”加分组标签（含块数和“未分组”）。

### English
- Sunrise and sunset come from your location only: offline city search, time zone, “use current location (once)” and manual coordinates, with a live preview; estimated from the time zone (and flagged) until set.
- Hourly and history energy handle missing data: missing hours are marked, gap energy is listed separately, partial days are flagged and self-sufficiency uses complete days only.
- The energy flow uses one consistent meter snapshot and shows how old the grid reading is.
- Arrays from the installation drawings (orientation, tilt, panel count); the Panels page suggests which panel belongs where from a clear day’s curves — applied only when you accept.
- Low-output alerts only with a high sun and a working array, compared within the same orientation — far fewer false alarms.
- The panel table shows output as a share of the panel nameplate.
- Settings › About shows what’s new; a one-time note after an update.
- Fixed the misaligned group filter on the Panels page: “All | Attention” plus group chips with panel counts (and “Unassigned”).

## [0.4.2] - 2026-11-23

Build 202611231105 (shown as 0.3.0 at the time).

### 简体中文
- 证书固定不再因一次偶发的指纹不符而一直失败，网关恢复后自动重连。
- 证书不符时发出告警。
- 有未处理告警时菜单栏图标显示小红点。

### English
- A one-off certificate mismatch no longer blocks the pinned connection for good; it reconnects once the gateway is back.
- Alert when the gateway certificate does not match.
- Red dot on the menu bar icon while alerts are open.

## [0.4.1] - 2026-11-22

Build 202611222334 (shown as 0.3.0 at the time).

### 简体中文
- 设置 › 设备中始终显示证书一行（固定 / 更换证书）。

### English
- Settings › Device always shows the certificate row (pin / replace).

## [0.4.0] - 2026-11-22

Build 202611222320 (shown as 0.3.0 at the time).

### 简体中文
- 站点设置统一存进数据库，App 和后台共用；首次运行有引导页。
- 外观菜单（自动 / 浅色 / 深色），统一的窗口样式。
- 菜单栏显示内容预设。
- 侧边栏可切换为紧凑模式。
- 额定功率设为 7.848 kW。
- 新版本可在 App 空闲时自动安装。
- 夜间月亮图标、App 内更新、后台服务开机自动运行、只读设备清单诊断。

### English
- Site settings live in the database, shared by the app and the background service; first-run onboarding.
- Appearance menu (auto / light / dark) and one consistent window style.
- Menu bar content presets.
- Compact sidebar.
- Rated power set to 7.848 kW.
- New builds can install themselves while the app is idle.
- Night moon icon, in-app update, background service at login, read-only device inventory diagnostic.

## [0.3.0] - 2026-11-22

### 简体中文
- 首个版本：后台采集 sunpulsed（PVS6 只读）、本地 API、总览 / 面板 / 历史 / 告警页面和菜单栏。

### English
- First release: the sunpulsed collector (read-only PVS6), local API, Overview / Panels / History / Alerts and the menu bar.
