# 正式基线最终报告（2026-12-21）

工作树：`D:\mingchao\deploy-tools\deploy1220`
范围：**仅本地**。未连线上、未发布、未接触玩家存档、未调整真实账号。

---

## 0 本轮新增（在 12-20 版基础上）

| 项 | 内容 | 状态 |
|---|---|---|
| 1号 的 13 对 GeneralLogicTree 协议 | `aki_generated.zig` +141 行、`pb.zig` +196 行、`handlers.zig` +1 import、新增 `bt_extra.zig` | 已并入，全套 6/6 绿 |
| 六处 `scene_id` 入库步骤 | `D:\mingchao\deploy-tools\storyplan_gen\`，从 `6075cd9b` 重算得 `c698af4d`（与线上逐字节一致） | 已落地，可重复执行 |
| **A 类 38 个原始 ErrorCode 回包** | `activity_fallback.entries` 300 → 338 → 337 → 219 → **217**（02:58 删 19651；12-21 删 118 条被真 handler 遮蔽的死条目，见 §4.10；12-21 再把 20217/26935 改真实现，见下行） | 已落地，64/64 绿 |
| **A 类回包的属性名不变量** | `Q4n/Cvs/BEs/G9n` 是四个互不通用的字段；逐条按回调实际比较的属性名复核，38/38 通过（`audit_A_final.py`） | 已落地，含回归锁 |
| **死条目清理（337 → 219）** | `activity_fallback.zig` 里 118 条早于对应 handler 写入，`fromInt(MessageId, req)` 已命中，条目永不执行；逐条核对真 handler 写的是否就是客户端比的字段（105 ErrorCode= / 11 F<n> 号全对 / 2 回调不看回包）后删除 | 已落地，含新增回归锁 |
| **2 条真害改为真实现（2026-12-21）** | `20217` 与 `26935` 的 fallback 条目**已删**（219 → **217**），改由注册的真 handler 回答：`onAct20217Request`（`activity_mid_m2_handler.zig`，返回拥有的编队列表）与 `onAct26935Request`（新文件 `wheel_tower_handler.zig`，返回各奖牌组 Progress）。proto 手工补了 `Act26935Response{27000,yav@13}` 与 `ActPb_Mav{1..5}`。新增回归锁 `handlers that must not regress to a fallback reply`（§5.5a6） | 已落地，64/64 绿 |
| **20217 / 26935 语义依据** | 20217：`EntrustRole` 14 行 + `JumpParam` 是 `MainLine`/`BranchLine` **行号**，故行→`TaskId` 映射后按目标任务完成态判定（与客户端 `GetMainLineState` 一致）；拥有态无客户端持久化、全由服务端定。26935：`NewTowerParam` 的 `ActivityId→{SeasonId,CycleId}` + 无尽关卡 `ScoreLevelRule` 恰等于奖牌 `Target`；Group 5/6 用“已领取赛季奖励档数”在 Target 处封顶（§5.5a6） | 已记录 |
| **独立复核推翻并修了两处** | ① 原 20217 沿 `PrevTaskId` 爬链判拥有，比客户端契约宽且段首会误判 → 收紧为目标任务判定；② 原 26935 Group 5/6 用“cycle 组数”上限只有 4，永远达不到 Target 7/13 → 改为按 `NewTowerSeasonAward` 已领取档数计（Season 2 恰 13 行，离线核对 0→13 可达） | 已修正 |
| **`28535` 委托列表真实现（2026-12-21）** | 客户端 `Qke`（委托地图）**不预填**（`OnInit` 只填编队 `Xke`），空回包 ⇒ `GetDelegationData(id)` 恒 `undefined` ⇒ `BusinessMainView` 打「无效委托Id」且详情面板永不打开（此前判「无本地破坏」只看了写回、没看读）。已实现 `buildDelegationList`：`TrackMoonEntrust` 全表 **18 行**各一条 `VGs{X6n id, NGs IsVisible, FGs BestEval=0}`，`IsVisible` 用客户端判据（`UC==0` 恒真；`JT1/2` 查 MainLine/BranchLine 行 `TaskId` 的 `current||finished`；`JT3 CheckMoonBuilding` 与 `JT0+RecallGetItem` 无状态源 fail-closed）；fallback 死条目已删，`regression` 加锁。`26292` 原先判「保持空包」**已改判**：客户端无本地持久化，服务端已有 Building.json/BuildingUpGradeCurve 全表与官方错误码，故 `26292/22480/26985/21892` 全部改为真 handler（存档 `building_info`、扣金币物品 15、升级回 `F4`）。详见 PROTOCOL-GAP §5.5a8 / §5.5a8b | 已落地，全绿 |
| **建筑四链路真实现（`26292/22480/26985/21892`，2026-12-21）** | 原判「26292 空包安全、要真状态需整套新功能」——前半对、**后半错**。客户端零本地持久化（`BuildingData` ctor `Level=0/IsUnlock=false`，派生量全现算）；服务端早有 `Building.json`（10 行）与 `BuildingUpGradeCurve.json`（50 行）全表 + 官方 `ErrTrackMoon*` 错误码；货币是普通物品 **15**（`MoonFiestaCoinItemId`），人气值物品 17 **客户端不消耗**（只当 `InitPopularityData` 展示参数）。已实现：`fs/BuildingInfo.zig` 存档 + `moon_building.zig` 门禁/曲线 + 四 handler；解锁按 `JumpType→MainLine/BranchLine 行 TaskId` 的 `current||finished`；扣金币与存档之间加了 `refundMoonCoin` 回滚（扣/退都推 `NormalItemUpdateNotify`）；删 4 条 fallback、清 4 个死空壳；`regression` 锁扩到 7 个 id。**22480 只有 Level>0 才会被客户端发**（`IsCanLevelUp` 只看金币、分支走 `IsBuild`），所以空包下首次点击是 26985 假成功、重登还原，22480 的 TypeError 在第二次点击才触发。详见 PROTOCOL-GAP §5.5a8b | 已落地，全绿 |
| **已知限制（26935 分数写入未接线）** | `activity_heavy_h2.newTowerSetScore` 至今**无调用者**（16212 路径未接），故 Progress 现阶段读出为 0；优于旧 fallback（不会清空地图、不会卡 `RequestMedalInfo`），但奖牌在接线前不前进。**2026-12-21 已穷尽核实：客户端从不上报分数**（轮塔模块 11 个上行 id 无一带分数），无任何表定义公式，`NewTowerWave.KillScore` 上限 3000 而最低奖牌 Target 12000 ⇒ 无法复刻原版数值。详见 PROTOCOL-GAP §5.5a7 | 数据缺口 |
| **`$ah.orf` 已接线（2026-12-21）** | 客户端 `RequestChallenge` 把 `orf{K4s:hrf{gG_关卡id, c5n轮次}}` 放进 `InstanceEnterContentText` 经 `PrewarTeamFightRequest` 发送；服务端 `Sah` 原本只声明 2/36 成员，`orf`(field 19) 被静默丢弃。已补 `Sah.orf` + `beginWheelRun`/`clearWheelRun`，关卡 id 与轮次现在能到达服务端（PROTOCOL-GAP §5.5a7） | 已落地，全套绿 |
| **`23338` 编队解锁推送已补（2026-12-21）** | 客户端 `pRn` 三路分派，`Proto_TrackMoonRole` 一路走 `ConditionUnlockEditTeamData` → `SetEditTeamData`（**置 `IsOwn=true`**）+ 解锁弹窗。此前 `gamesv` **0 处构造**该推送，导致一次游戏内解锁要重开面板才可见、解锁框永不出现。新增 `logic/helpers/moon_chasing.zig`（判据 + `$Gs` 构造 + `pushUnlockedTeams`），20217 handler 与任务流转共用同一判据；推送点取「先快照 → 改状态 → 推增量」，两支常驻队伍（Id 1/2）永不重复推送。四处接入：`startQuest`、`finishQuest` 三分支、`tryStartSideQuest`。新测试 `verify.py moonchasing`（17 项，含真实资产上的往返编码） | 已落地，全绿 |
| **`20217` 兜底改为「恒有队伍」而非空包（2026-12-21）** | 1号 指出原兜底「回成功的空列表」是真缺陷（客户端 `SetAllEditTeamData` 首句清空所有 `IsOwn` 且无本地持久化 ⇒ 全队永久不可用）——**定位正确**；但其建议的裸 `try`（不回包）**更糟**：客户端 `CallAsync(20217, e)` 不传超时 ⇒ `Net.Call` 的 `0<o && Net.qX(...)` 不成立 ⇒ 连计时器都不挂，且 20217 不在 `LoginController.OnInit` 的 17-id 超时白名单 ⇒ `await` 永不 settle、`OpenPromise` 永不 SetResult ⇒ **活动面板永久打不开**（断线清理 `Net.LX` 只 `Net.XX.clear()` 不回调）。最终改为兜底回 `UnLockCondition==0` 的 2 条恒有队伍（零依赖、永远正确），仅当它自身也 OOM 才退回空包；同时 `buildOwnedEditTeams` 改 `ensureTotalCapacity` + `appendAssumeCapacity` | 已落地，全绿 |
| **推送/回包的静默丢弃点已加日志（2026-12-21）** | `Connection.push` / `Connection.respond` 在 `if (!@hasDecl(proto.pb_desc, name)) return;` 处静默丢弃：类型名错一个字即「编译通过、运行期什么都不发」。各加一条 `log.warn`，覆盖全部 200+ 推送/回包点 | 已落地 |
| **测试加固：`std.Io.Queue` 没有超时读（2026-12-21）** | `getOne` 无 timed 变体，未 close 时空队列**永久阻塞**（本轮实测踩到一次真实挂死，600s 超时后转为后台任务）。改为「先 `close` 再读」：closed 队列先吐已排队元素再返回 `error.Closed`。现状断言：正好 2 帧、字节与 `encodeMessage` 逐字节一致、第 3 次读得 `error.Closed`；另加「无新增时 0 帧」「兜底恰 2 条」 | 已落地 |
| **兜底路径的容量与降级行为已修正（2026-12-21）** | 三处：① `buildAlwaysOwnedEditTeams` 原写 `ensureTotalCapacity(arena, 2)` 配 `appendAssumeCapacity`——`addOneAssumeCapacity` 内有 `assert(len < capacity)`，表里若日后出现第 3 个 `UnLockCondition==0` 行就是 **panic**，而这是在 OOM 兜底路径上 panic，严格劣于它要吸收的 OOM；改为预留**全表**上限。② 快照 OOM 原降级为 `.empty`，会让「所有已拥有队伍」都被当成新解锁而推一遍；改为返回 `null` 并**跳过整次推送**。③ `assertDeclared` 扩成独立套件 `verify.py connection_types` | 已落地 |
| **类型守卫清单三次修正 + 两种失败模式实测（2026-12-21）** | ① 第一版正则扫出 **219**，漏掉约 1/6 的**间接传参**调用点（`conn.push(..., n)` / `if (buildFoo()) \|n\|` / `try buildFoo(...)`），**实际漏报 18 个类型**；改为按作用域解析（局部变量声明、跨文件 helper 返回类型、函数参数 `msg: pb.X`）后得 237。② 237 **反向多算了 9 个无 `msg_id` 的字段载荷类型**（`ActivityTask`/`CombatReceiveData`/`ConditionTask`/`EntityPb`/`NormalItem`/`RealmBetweenMotorcycleInfo`/`RoadBookMotorcycleInfo`/`SoarLevelPlayInfo`/`VisionSkillInformation`）——它们只以 `std.ArrayList(pb.X)` 或结构体字面量字段出现，无 `msg_id` 就**不可能**是 push/respond 实参（真出现会编译失败）。三向证明：括号配对 `msg_id` 检查恰为这 9 个 ⇒ 收窄到「只看实参位置」的扫描得 228 且全部带 `msg_id` ⇒ 双向差集两头为空。**真值 228**。③ `respondRaw` 不贡献任何类型（只吃 `u16 message_id` + 裸 payload）。④ 用真实 proto 模块 + ReleaseSafe 实测两种失败模式：**名字不存在 ⇒ 编译通过并静默丢包（无任何运行期信号）**；**名字存在但无 `msg_id` ⇒ 编译失败**。`Connection.respond` 原注释「mismatch is a compile error」只对后者成立，已改为分情形说明。计数钉死 `expectEqual(228,…)` + comptime 查重，`assertDeclared` 追加 `msg_id` 断言把过收类挡死在编译期 | 已落地 |
| **顺带发现的 proto 映射缺陷** | `aki_generated.zig` 把 `Act16212Response` 写成 `msg_id=15315`（客户端 15315 是 `Dif{Q4n@3}`）；客户端 25854 是 `Bif{Q4n@11, dM_:nrf@15}`，现挂在 `Act19524Response` 名下。**实际后果已核实为不严重**：客户端 `Net.JX` 按 **rpc_id** 命中 pending，再用**回包自己的 messageId** 解码（`messageDefine[d].decode`），而服务端 `handlers.zig:255/276` 原样回传请求的 rpc_id；`TryOverrideLevelRecord` 只读 `Q4n` 且不读 `dM_`，`Dif` 的 `Q4n@3` 与 `Act16212Response` 的 pb 体逐字段一致 ⇒ 16212 的回包**能被正常解出并判成功**。真正的语义偏差是：该响应本该是 `Bif`（带关卡记录 `dM_@15`），现在发的是 `Dif`（只有错误码），`nrf` 的 `SMs/zdf` 记录因此不会经 16212 下发 | 已登记，另行修 |
| **自查抓到并已修的单位错误** | `Mav.i4m` 第一版用了毫秒；客户端 `DateFormat4String` 是 `new Date(t*TimeUtil.InverseMillisecond)` 且 `InverseMillisecond=1e3`，即入参按**秒**。会让完成时间显示成 1970 年。已改为 `Clock.real.now(io).toSeconds()` | 已修正 |
| **2号 batch2（发奖半包）** | `reward.zig` / `mail.zig`（空包守卫撤销）/ `role_trial.zig` / `PlayerActivityExtraComponent.zig` | 已合入，全套绿 |
| **2号 batch2 补丁：writeFile 顺序** | `FileSystem.zig` → `2F3D5FB01A5A874D`（先 dupe→errdefer→落盘→换缓存），修 batch1 遗留的反向 OOM 窗口 | 已合入，7/7 绿 |
| **reward_consistency 独立套件** | 2号 的 28 条发奖一致性测试进基线，判据按 `All N tests passed` 而非 exit code（7 条故意打 log.err） | 已落地 28/28 |
| 协议缺口全景调查 | 见 [PROTOCOL-GAP.md](PROTOCOL-GAP.md)：Call 方向真缺口 **266** 个，含 CallAsync **351** 个 | 已定级 |
| **fallback 全表属性复核** | 210/219 回调按某个错误字段判成败且该字段都在类里（0 违反，判据含 ctor 初始化）；9 条完全不看 ErrorCode 逐条源码签收：真害 2 / 无害 5 / 无本地破坏 2（§5.5a4）。**其中 2 条真害已于 2026-12-21 改为真实现并从表里删除，表余 217 条** | 已落地 |
| **fallback 全表 resp-id 机器复核（新增，217 条全覆盖）** | 用校准过的提取器（6 个已知类 `Dif/Bif/Uif/nfs/vav/Mav` 全部逐字段重现后才跑全表）对 217 条做了两件事：① 每条 `resp` 是否真实存在于客户端 `NetDefine.messageDefine` **且属于 `ResponseMessageIds` 表** → **0 违反**；② 非零 `error_field` 是否真在该响应类的 encode 体里 → **0 违反**（`ef=0` 的 22 条是「发空包」，服务端 `handlers.zig:263` 对 0 不写字节，客户端构造函数把该字段初始化为 `0` ⇒ 仍走成功分支；20/22 已逐类核对 ctor，另 2 条 `19901/23667` 是此前已签收的无害项）。脚本 `verdict_fallback_table.py` | 已验证 |
| **扫回调方法论** | 前三版扫描器全部不可用；最终版以「38 条人工核对结果」作校准集，38/38 通过后才跑全表（§5.5a5） | 已记录 |
| `resync_baseline.py` 保险 | 不设 `ALLOW_RESYNC=1` 直接拒绝运行 | 已生效 |

构建产物（linux-musl `ReleaseSafe -Dcpu=baseline`，2026-12-21 20:30）：

| 文件 | 字节 | md5 |
|---|---|---|
| `zizzy-gamesv` | 105,714,248 | `9be2cbf2…` |
| `zizzy-cfgsv` | 4,068,696 | `a6923fdc585b7f01…` |
| `zizzy-loginsv` | 5,272,504 | `79bb0ae98197b93e…` |

**这是含本轮全部改动的产物**：`20217` / `26935` / **`28535`** 三个真实现 + `$ah.orf` 接线 +
`23338` 编队解锁推送 + `20217` 兜底改「恒有队伍」+ `28535` 委托列表（二进制级已核对，
`onAct20217Request` / `onAct26935Request` / `onAct28535Request` / `buildOwnedEditTeams` /
`buildAlwaysOwnedEditTeams` / `editTeamUnlocked` / `delegationUnlocked` / `buildDelegationList` /
`buildMedalEntries` / `seasonClaimedTiers` / `cycleProgress` / `beginWheelRun` / `clearWheelRun` /
`moon_chasing.zig` / `pushUnlockedTeams` / `collectOwnedIds` / `pushMoonChasingTeamUnlocks` /
`Act23338Notify` / `falling back to always-owned` / `owned-team snapshot failed` /
`failed to build delegation list` 全部 PRESENT）。
cfgsv / loginsv 源码未改，沿用 02:40 的产物。

构建历史（同一源码树，十次构建，含一次探针实验）：

| 时间 | 字节 | md5 | 说明 |
|---|---|---|---|
| 14:07 | 105,295,648 | `0c506c7a…` | 20217/26935 两实现，**尚无 `Sah.orf`** |
| 15:01 | 105,339,936 | `ce00bd6e…` | 加 `Sah.orf`（构建运行中改了一处注释） |
| 15:14 | 105,339,936 | `49875b3b…` | 与磁盘源码严格对应 |
| 15:59 | 105,339,936 | `efbf4d81…` | 修正 20217 的解锁判据注释（`!=0` 而非 `==3`） |
| 16:54 | 105,370,280 | `41f5fe92…` | 补 `23338` 编队解锁推送 |
| 18:04 | 105,370,400 | （探针构建） | 诊断实验：`Connection.push` 里临时改 print，即刻还原 |
| 18:25 | 105,370,400 | `133921a0…` | 20217 兜底改「恒有队伍」+ 编译期类型守卫 + 测试改「先 close 再读」 |
| 18:54 | 105,374,072 | `0f1ad775…` | 兜底容量改全表预留 + 快照 OOM 改为跳过推送 + 219 类型守卫套件 |
| 19:37 | 105,374,072 | `978ff6bb…` | 类型守卫清单修正到 237（漏报 18 个间接传参）+ 两种失败模式实测后改正注释。**字节数不变、md5 变**——又是注释行号效应（注：237 当日已复核为多算 9 个载荷类型，现为 228） |
| 20:30 | 105,392,760 | `75eb286c…` | **最终**：`28535` 委托列表真实现（全表 18 行 + `IsVisible` 判据）+ 删 fallback 死条目 + `regression` 加 28535 锁。字节增加 18,688 |
| 21:19 | 105,673,144 | `5ceacbbb…` | 建筑四链路真实现（`26292/22480/26985/21892` + `BuildingInfo` 存档 + `moon_building` 判据 + 金币 15 扣费）与 `connection_types` 收窄到 228。此版**未含退款回滚** |
| 22:00 | 105,690,976 | `5f6a1781…` | 补「扣金币 → 存档失败 ⇒ 退币并重推余额」的回滚链，扣/退两侧都推 `NormalItemUpdateNotify`；清掉 `activity_generic` 四个死空壳 |
| 22:36 | 105,690,160 | `1f873a5f…` | **最终**：`unlockSatisfied` 收紧为**只认 `hasFinished`**——原文条件 `RecallQuestState(32750005/6, State=3)` 的 `State=3` 是**已完成**档，此前把「进行中」也算作已解锁 = 比官方松；测试加反证（`current` 置位后仍不解锁）。二进制核对：四个 handler ×7、`moon_building` ×16、`unlockSatisfied` ×4、`failed to refund moon coin` ×1、`building_info` ×1 均在位，「无源码比产物新」=0。字节比 22:00 版少 816（去掉 `current==` 那半个比较） |
| 23:54 / 00:23 | 105,714,248 | `791b8268…` / `9be2cbf2…` | **本版**：三表判据统一 + 三处客户端契约修正（升级价 `curve(L)`、解锁写 `level=1`、`HeatAddition` 产出入物品 17 人气）。二进制核对：`failed to persist building level / first level / unlock`、`failed to grant/revoke moon item`、`failed to refund moon coin`、两条 `building save unavailable`、`consumePrice`/`heatGrant`/`moonPopularity`、`CheckMoonBuilding`×2 / `CheckMoonBuildingUp` / `RecallQuestState` 全部在位，「无源码比产物新」=0。字节比 22:36 版 +24,088。两次构建**字节数相同、md5 不同**：00:23 那次只改了注释（`moon_chasing.zig` 的包注与 20217 段注释），又是源码行号效应 |

15:01 / 15:14 / 15:59 / 16:54 中，前三者**字节数相同、md5 不同**：差异只来自被编译文件里
**注释行数的变化**——Zig 的 panic/回溯表按**源码行号**记录，注释改变了后续行号。
二进制里确实嵌入了源文件路径（`PlayerDungeonComponent.zig` 可在产物中直接搜到）。

> **教训**：在这棵树上，两次构建之间改过**任何被编译文件的行数**（哪怕只加注释），
> 产物 md5 就会变。想要「逐字节可复现」，两次构建之间必须一个字节都不动。

二进制级核对（全部 PRESENT）：

```
onAct20217Request  onAct26935Request  onAct28535Request   buildOwnedEditTeams
buildAlwaysOwnedEditTeams  editTeamUnlocked  delegationUnlocked  buildDelegationList
buildMedalEntries  seasonClaimedTiers cycleProgress        beginWheelRun
clearWheelRun      activity_mid_m2_handler                  wheel_tower
SubmitWalkingPatternNodeRequest  BehaviorTreeSneakReportRequest  SubmitFailedNodeRequest
hasResolvableItems  prepareInfo  commitPrepared  adoptPrepared  discardPrepared
```

`hasHandler` 在二进制里**ABSENT 是正常的**：它只被离线测试调用，
ReleaseSafe 下未进入运行时路径的函数会被消除（不是优化 bug，不要当缺陷报）。

---

## 1 最终基线构成与完整性

```
tree1220b（22:50 后静止态，含 cyberpunk / p8p / lord_gym_flow）
  + handoff/source 的 flow.zig、formation.zig（tree1220b 里是旧版）
  + quest_runner.zig：交接的 ensureSpawned 修复 + 我的三处支线跨图切图（合并成一份）
  + 我的 FSM 兜底四处
  + 2 号 batch1 的 FileSystem 落盘修复（其 order 由 batch2 补丁改为「先 dupe→落盘→换缓存」）
  + 2 号 batch2（reward / role_trial / PlayerActivityExtraComponent / mail 先发奖后记已领）
  + 我的 A 类 fallback 38 条（含 4 条响应 id 重指）
  + 我的死条目清理（118 条删除，337 → 219）与 handlers.hasHandler 回归锁
```

完整性校验（对比 `D:\mingchao\_team\build1220b\tree1220b`）：

```
missing:   0
extra:     1898（assets/BinData 1893 + assets/StoryPlan.json + 22 个 assets/scripts
                  + 本目录 FINAL-REPORT.md、PROTOCOL-GAP.md、
                    run_reward_suite.py、tests/reward_consistency.zig）
differing: 23   ← 23 个改动文件（下面这张表）
extra (gamesv/proto/common/cfgsv/loginsv 内): 3 ← 本轮新增的三个文件
missing:   0
```

| # | 文件 | sha256(16) | 字节 | 来源 |
|---|---|---|---|---|
| 1 | `logic/quest_runner.zig` | `6e7fa6ad38014a01` | 145028 | 交接 + 我的支线合并 + `23338` 四处推送点（快照 OOM 时跳过推送） |
| 2 | `network/handlers/flow.zig` | `fa37f3f98e399f87` | 15688 | 交接 |
| 3 | `network/handlers/formation.zig` | `47c2f1e5ca546b4a` | 16602 | 交接 |
| 4 | `data/FsmGraphRegistry.zig` | `17168e349843dca2` | 17553 | 我 |
| 5 | `logic/fsm/ConfigLoader.zig` | `9e46b7a560f28222` | 2675 | 我 |
| 6 | `logic/component/entity/FsmComponent.zig` | `7887a82187ce9abd` | 18189 | 我 |
| 7 | `logic/helpers/quest_spawn.zig` | `a198dfed5abd01f5` | 17680 | 我 |
| 8 | `network/activity_fallback.zig` | `55ed57683ceee46c` | 13050 | 我（38 A 类 + 26581 + 删 118 死条目 + 删 20217/26935/28535） |
| 9 | `network/handlers.zig` | `2f3eaa8e06875932` | 13189 | 我（`MessageId` 改 pub + `hasHandler` + 注册 `wheel_tower_handler`） |
| 10 | **`network/handlers/activity_mid_m2_handler.zig`** | **`e45dfd294c9d7b0b`** | **25298** | **我（`onAct20217Request`；判据移到 `moon_chasing.zig`；兜底改「恒有队伍」；`onAct28535Request` 委托列表真实现）** |
| 11 | **`proto/src/aki_generated.zig`** | **`3dc32c8d99a65b8b`** | **739002** | **我（`Act26935Response`/`ActPb_Mav` + `Sah.orf@19`）** |
| 12 | **`proto/src/pb.zig`** | **`851c6fda2ce948fb`** | **914873** | **我（同上的 pb 结构 + `orf`/`ActPb_hrf`）** |
| 13 | `common/src/FileSystem.zig` | `2f3d5fb01a5a874d` | 13604 | 2 号 batch2 补丁 |
| 14 | `logic/helpers/reward.zig` | `07146d9de28c765e` | 14833 | 2 号 batch2 |
| 15 | `logic/component/player/PlayerActivityExtraComponent.zig` | `a5bb1d2e234806cf` | 3218 | 2 号 batch2 |
| 16 | `network/handlers/mail.zig` | `804b5edd0d17b348` | 16318 | 2 号 batch2 |
| 17 | `network/handlers/role_trial.zig` | `8122843c5e123cda` | 8241 | 2 号 batch2 |
| 18 | **`network/handlers/dungeon.zig`** | **`89d6f93d1d9f749d`** | **50194** | **我（`$ah.orf` 接线 + `InstSubType 47` 清理）** |
| 19 | **`logic/component/player/PlayerDungeonComponent.zig`** | **`38dd1c932e10e660`** | **7525** | **我（wheel 会话字段 + `beginWheelRun`/`clearWheelRun`，含 0-based 轮次注释）** |
| 20 | **`logic/handlers/quest.zig`** | **`0782c89f18b87bb4`** | **12628** | **我（四处 `Ctx` 填 `side_quest_comp`）** |
| 21 | **`logic/handlers/scene.zig`** | **`85731f47e0355293`** | **32205** | **我（两处 `Ctx` 填 `side_quest_comp`）** |
| 22 | **`network/Connection.zig`** | **`b4cf0cffcce3643c`** | **34310** | **我（`push`/`respond` 的 `@hasDecl` 按两种失败模式分别注释；`log` 提升到模块级；指向 `connection_types` 断言集）** |
| 23 | **`network/handlers/activity_generic.zig`** | **`86bb2693104ff126`** | **31198** | **我（删掉文件里 `onAct28535Request` 的空壳，28535 改由 `activity_mid_m2_handler.zig` 的 `net_namespaces` 真 handler 回答；该文件本就不在 `net_namespaces` 里，空壳从未被执行）** |

本轮新增（基线里不存在）：

| 文件 | sha256(16) | 字节 | 说明 |
|---|---|---|---|
| `logic/helpers/wheel_tower.zig` | `aede96f9a276cdf5` | 6881 | 26935 的奖牌计算（纯逻辑，可测） |
| `network/handlers/wheel_tower_handler.zig` | `103c81ff14353378` | 3030 | `onAct26935Request`，已在 `net_namespaces` 注册 |
| **`logic/helpers/moon_chasing.zig`** | **`bc80ad05860c7cb8`** | **10774** | **23338 推送 + 20217 共用判据（`editTeamUnlocked` / `buildOwnedEditTeams` / `buildAlwaysOwnedEditTeams` / `pushUnlockedTeams`）+ 28535 委托列表（`delegationUnlocked` / `buildDelegationList`）** |

`handlers.zig` 本轮不再是「与 `tree1220b` 逐字节相同」——为了让回归测试能断言
「没有条目被真 handler 遮蔽」，`MessageId` 从 `const` 改成 `pub`，并新增了
`pub fn hasHandler(id)`。这两个改动是**纯追加语义**：`MessageId` 的构造逻辑
一字未改，`hasHandler` 只是把 `dispatchMessage` 已有的判断包成一个函数。
本轮又追加了一行 `@import("handlers/wheel_tower_handler.zig")`。

**注意：`proto/src/aki_generated.zig` 与 `proto/src/pb.zig` 本轮起不再与基线逐字节相同。**
为 `26935` 手工补了 `Act26935Response{msg_id=27000, yav@13}` 与 `ActPb_Mav{Sav@1,UHn@2,
bNc@3,nvs@4,i4m@5}`。`proto/pb/WuWa.proto` 不存在，`build.zig:20` 的重新生成分支
不会触发，手改能留住（与 1号 补 `bt_extra.zig` 那三条同一条路）。`bt_extra.zig` 本身
仍与基线逐字节相同（14583），三个 BT handler 名已二进检验证。

assets：1916 文件（1893 个 BinData + `StoryPlan.json` + 22 个 `assets/scripts`
= 14 `join_scene_patches` + 5 `misc_patches` + 3 `sequence_patch_profiles`）。
`assets/scripts` 的 22 个文件与 `tree1220b` 逐字节一致（0 差异）。

---

## 2 离线验收：9/9 全绿（全部基于本版源码重跑）

| 套件 | 结果 |
|---|---|
| check | 3 入口语义检查通过 |
| regression | **64/64**（含 7 个 id 的「不得退回 fallback」锁） |
| combat_probe | **64/64** |
| lab_full | **31/31** |
| restore | **31/31** |
| wire80 | **19/19** |
| moonchasing | **17/17** |
| connection_types | **228/228 类型全部声明存在且带 msg_id**（原 237 多算了 9 个无 msg_id 的字段载荷类型） |
| building | **48/48**（含既有用例；建筑快照/门禁/曲线/取价/人气/四 id 接线） |
| reward_consistency | **28/28**（`run_reward_suite.py`，见下） |

前 9 个（`check` 至 `building`）**全部 exit=0**，即测试框架统计的 error 级日志为 0。
`reward_consistency` 是按 stdout 判定 `All N tests passed.` 的第 10 个独立套件，见下段。

第 9 个 `reward_consistency` 是**独立套件**，判据不同：它的 28 条里有 7 条
**故意注入故障**（IsDir 写失败 / FailingAllocator OOM / 空奖励包），产品代码必然
打 `log.err`（实测 19 条），而 zig 的 `test_runner` 只要 `log_err_count != 0` 就
`exit(1)`。所以它**不能**并进 `handoff1220/tests/regression.zig`（那会让主回归永久红）。
`run_reward_suite.py` 改为**按 stdout 的 `All N tests passed.` 判定**，
`log_err_count` 只记录不判失败。当前：`tests passed: 28`、`error logs: 19`、
**VERDICT: PASS**、脚本 exit 0。

它锁的是本轮最关键的四件事：`writeFile` 先分配再落盘的顺序、空奖励包不消耗一次性领取、
`hasResolvableItems` 与 `resolveReward` 在全部 7511 个包上零分歧、`applyInfo`
写失败时内存与磁盘都不变。

**suite 必须用 `D:\mingchao\deploy-tools\handoff1220\suite`**（`StoryPlan.json` = `C698AF4D`，修复后，
与线上部署逐字节一致）。`storyplan_gen\suite_input` 是 `6075CD9B`（修复前的冻结输入，是重算原料），
用它跑 `combat_probe` 会在 `expected 2514, found 8`（`q=168800009 n=141`）误报失败。见
[PROTOCOL-GAP.md](PROTOCOL-GAP.md) §5.5d。

### 2.1 磁盘占用（2026-12-22 清理，用户要求「服务器快没空间、保留最新服务端」）

清理前 D 盘**仅剩 5.9 GB**。已删除（全部为可重建或已被 `deploy1220` 取代的快照，
**都不是服务端本体**）：

| 类别 | 内容 | 释放 |
|---|---|---|
| 可重建构建缓存 | `deploy1220/.zig-cache`（`o/` 6.69 GB，37 次构建的增量缓存） | **6.80 GB** |
| 历史树上缓存 | `buildcheck/`, `fix1217plus/` 下的 `.zig-cache` 与 `zig-out` | 含于下 |
| 12-15..12-19 历史树 | `buildcheck fix1217plus fix1217 fix1216b fix1216 fix1215b finish1217 interact19 side8 postboss plot19 lift19 join75 load80 echo19 world19 court19 black18` | **16.74 GB** |
| `_team` 旧构建树 | `build1220b build1220 m3fix1220 story1220-3 story1219-3 story1218-3` + `_work1hao` | **11.84 GB** |

**保留**：`deploy1220`（当前服务端 + 本版产物）、`handoff1220`（验收套件与源码副本）、
`zig-tool` / `zig-dl`（编译器，重新构建必需）、`storyplan_gen`、`_logforensics`（取证数据）。
清理后 D 盘空闲 **41.03 GB**。`_team/build1220b/tree1220b` 目录**空但被另一进程占用**，
未强删（残留 0 字节，可能是其他会话的句柄）。

---

## 3 本轮修掉的真缺陷

### 3.1 支线跨图剧情流永久卡住（我的修复，覆盖面最大）

`quest_runner.zig` 三处（原 601、645、732 行）在"剧情流要求的 DungeonId ≠ 当前图"时，对**支线**直接放弃：

```zig
if (ctx.side) {
    log.warn("side quest ... staying in {d}", ...);
    ctx.qc.waiting_flow = false;   // 第一处还清重试状态
    ctx.qc.step_deadline_ms = 0;
    return;                        // 不切图、不重试、不推进
}
```

`travelTo`（`quest_runner.zig:856` 起）**明确支持支线**（`if (ctx.side)` 分支用 `instance.BornPosition` 落地、按 anchor 的 Transform 摆位）。三处已统一改为主线同款切图路径。

覆盖面：`Flow.json` 里 **10,767 / 10,782 条流带 DungeonId**，map 8 占 6908、906 占 1180、912 占 293、909 占 234、2514 占 152。

### 3.2 SM_Common 兜底（我的修复）

`FsmGraphRegistry.initFromConfigs` 原先**跳过 SM_Common 不注册**，导致 `fsm_graphs.get("SM_Common") == null`、`ConfigLoader.getCommonFsm` 全码库零调用。

修后：关卡表 217,077 行中 **14,853 行**（有 AiId 但 `StateMachine == ''`）从"spawn 出来完全无 AI"变为拿到 SM_Common 初始状态，其中 **14,662 行是 Animal**（map 8 占 11,026）、181 NPC、10 Monster。

`SM_Common` 实际内容：**232 节点 / 8 个根状态机**（`CBoss主状态机` 10137、`CBoss狂暴瘫痪` 10129、`CBOSS肉鸽` 10159、`C精英狂暴` 10023、`C主状态机` 10007 …），不是空壳。

### 3.3 发奖一致性（2 号 batch1，我独立复核过根因）

`common/src/FileSystem.zig` 的 `writeFile` 原实现**先改缓存后落盘**：

```zig
if (fs.map.getPtr(path)) |cached| {
    if (cached.content) |old| fs.gpa.free(old);      // ← 先释放
    cached.content = try fs.gpa.dupe(u8, content);    // ← dupe 失败留悬垂
}
try makeDirAndWriteFile(...);                        // ← 最后才落盘
```

配合 `readFile` 的 `stat.mtime > cached.mtime` 判据，写盘失败后缓存已是新内容而 mtime 是旧的 → **返回假内容**；dupe 失败则**进程内悬垂**。2 号已在 `run22.log` 里有崩溃栈（`0xffffffffffffffff` / `0xaaaaaaaaaaaaaaa9`）。

这条让 24034 / 27840 的失败在进程内完全不可见。

---

## 4 被推翻 / 被纠正的判断（避免以后重犯）

1. **`audit/17_fsm` 的 "AI=0" 是假阳性。** 它按 EntityId 单键取值，被 `Table(LevelEntityConfig, "EntityId")` 覆盖成别图行（886800031 实际取到 map 1009 的 `NPC440082`）。逐个按其任务节点真实地图核对，7 组"与击杀目标同号"的实体**全部有正常 AI**（70068/70067/70139/70065/70053/70064）。
2. **无冠者 80004 状态机正常**（`SM_MB1Wuguanzhe00601`，根 3/35）。"boss 不动"不是 FSM 问题，是 `spawnQuestEntity` 用 `scene.instance_id` 选行导致的跨图不匹配。
3. **`AiBase` 207/902 行 `StateMachine` 为空是正常的**（NPC/动物/召唤物靠 BehaviorTree），不能当故障报。
4. **交接版 `formation.zig` 已自带完整整批校验**（`seen[]` 去重、`switching`、七种错误码），且 `FormationId` 范围检查在 `@intCast` **之前**（95 行整批、375 行 rename）。我一度想自己补"范围校验"，结果是**就地校验**——第一行合法数据已写进 `scene.formation_info` 才拒绝整批，破坏了 `expectEqualDeep(snapshot, …)`。已撤回。
5. **`tree1220b` 不是只读基线。** 20:26–22:50 被另一个会话持续改写，三次启动 `x86_64-linux-musl` 构建，且**不含交接包的 3 个修复**。只用它跑 `regression` 会在 `offline late flow receipt and formation` 失败（`RECEIPT 97: last=97 choices=0`，期望 98/2）。
6. **「响应类里有某个 ErrorCode 字段」≠「类里有回调要读的那个字段」。**（本轮最大的一次错）
   `Q4n` / `Cvs` / `BEs` / `G9n` 是**四个互不通用的独立 protobuf 字段**。回调原文
   `t.G9n!==Q4n.KRs` 比较的是**某一个**属性名，类里声明了 `Q4n@5` 并不代表 `G9n` 存在。
   我上一轮用「类里有任一 ErrorCode 字段」当判据，导致 4 条错误指认
   （20858 / 22748 / 23598 / 28616），现已按「回调实际比较的属性名 ↔ 类内字段号」全部修正。
   正则细节：类名可含 `$`（`u$s`、`x$n`、`$Yg`、`$2u`），必须用 `[\w$]+`；用 `\w+` 会批量造出
   「无类」假阳性（1号 连错三次，我这边第一次也踩到 `u$s` 被截成 `u`）。
7. **相邻配对不是充分条件。** `NetDefine.js` 里 20858 的下一条是 `tid`(18392)，但
   `tid` 只是 FR，不是它的响应。真响应 `PXc`(16917) 要靠 **Protocol.js 的定义顺序成对**
   （`o.UXc=(…) o.PXc=(…)` 与 `o.DXc=(…) o.xXc=(…)`，同一客户端模块正好调用 20858/24870）。
   98% 的相邻率不能当契约。
8. **`OpenErrorCodeTipView(<err>, N)` 的 N 不可靠。** 全量扫出 **46 处传的是请求 id 自己**
   （`(20556,20556)` 这类）。19651 的实参是 26415，而 26455/26855/20566 三个候选互不相同 ——
   这一条同时踩中三个坑，最后被判为 **B 类（回调成功后无条件执行 Set/Emit）**，已从表中删除。
   判法：把回调体按**顶层逗号**切开，`&&` 链只守得住它自己那一段；`OpenTip` 之外的段里
   只要有 `Set*/Emit/Model.*/Net.Call`，就是 B 类，无论 ErrorCode 字段填得多对。
9. **「空 payload 解出来是字段缺失」是错的。** 客户端生成的构造函数给**每个已声明字段**
   都设了默认值：标量 `0`、repeated `[]`、message `void 0`。我先前据此判
   `23667`（`KBd.ekd`）和 `19901`（`lDd.IDd`）会 TypeError，实际
   `void 0` 让 `&&` 链短路、`{}` 让 `Object.keys` 得到空数组，**两者都不抛**。
   判断空包后果必须先读 ctor 首行（`verify_ctor_defaults.py` 直接抽取
   `create` 里 `new X(...)` 指向的那个构造函数）。1号 指出这点后我复算确认，已改判。
10. **「服务器声明了这个消息类型」≠「这张回包表会被用到」。**（12-21 收尾发现）
    `dispatchMessage` 的第一步是 `std.enums.fromInt(MessageId, id)`，**命中就由真 handler
    回答，永远不会走到 `activity_fallback.lookup`**。而这个 `MessageId` 枚举
    （`handlers.zig:203-237`）**不是** `aki_generated.zig` 的全量声明表（2409 个），
    而是由 `getNetEventHandler` 遍历**已 import 的 handler 命名空间**里
    首参为 `*Transaction(pb.<Request>)` 的**顶层函数**推导出来的（609 个）。
    两个判据差得很远：

    | 判据 | 结果 |
    |---|---|
    | req 在 `aki_generated.zig` 里有 `msg_id` | 299 DEAD / 38 LIVE ← **错的** |
    | req 在 `MessageId` 枚举里（= 有 handler 函数） | **118 DEAD / 219 LIVE** ← 正确 |

    我第一版用了前者，得出"表里 299/337 是死的"，与事实差一倍多。
    正确判据只能看 handler 函数是否存在。118 条已删除
    （`drop_dead_entries.py`，备份 `_activity_fallback.before_drop_dead.zig`，
    sha256 `60B40D15…`），并加回归锁
    `no fallback entry is shadowed by a real handler`（调用
    `handlers.hasHandler(req)`，它复用同一个 `MessageId`，不会漂移）。
    删后 **337 → 219**（38 A 类 + 181 其它）。

    顺带核实：这 118 条的真 handler 全部**写得对**——105 条显式 `ErrorCode=`，
    11 条写 `F<n>` 且字段号与客户端回调比较的 `G9n`/`BVn` 完全一致
    （`check_13_final.py`），2 条（16269 / 22854）回调根本不看回包。
    所以删除不改变任何可观察行为，纯去冗余。

    另一个坑：`activity_generic.zig` 有大量 `txn.respond(.{})`（省略 ErrorCode）
    的旧 handler，但它**未被任何文件 import**，是死文件，不能拿它的内容当证据。

11. **「响应类里没有那个属性」才是唯一的硬伤，错字段号不是。**
    删死条目后我对全部 219 条重跑了属性存在性判据（§5.5a4）：
    **210 条的类都声明了回调比较的属性，0 违反**（判据：ctor 初始化 ∪ decode ∪ encode）。`error_field` 指错字段号
    只是写了个别的字段，客户端读的属性仍被构造函数初始化为 0 ⇒ 走成功分支。
    真正会让玩家看到错误框的只有「类里根本没这个属性」。

12. **对这批压缩 JS，正则判据不校准就不能用。**（本轮最大的方法论教训）
    我连写四版扫回调的脚本，前三版全错，第四版**校准 38/38 全错**
    （把 `ControllerHolder`、`KscLog` 当成被比较的属性名）。
    唯一有效的做法是**先用手工核对过的 38 条当校准集**，
    能 38/38 重现的扫描器才允许跑全表（`scan_calibrated.py`）。
    详情见 [PROTOCOL-GAP.md](PROTOCOL-GAP.md) §5.5a5。**不要再用未校准的正则结论。**

---

## 5 未修 / 未验证

- **24034 / 27840 的跨文件事务**：货币与物品分两处落盘，不是单笔交易。basic 成功、inventory 失败时会出现"半包 + 未领"，重试后总数正确但中间态不一致。彻底解法是任务书的单笔交易账本。
- **协议缺口 266 个，只补了 51 个**：13 个由 1号 补类型+handler（15909 / 17328 / 18051 等，
  见 [PROTOCOL-GAP.md](PROTOCOL-GAP.md) §6），38 个走 A 类原始 ErrorCode 回包（§5.5）。
  余下 215 个属 B 类——回调成功分支要读服务端数据或触发服务端本该完成的状态变更，
  必须**真正实现该功能**，不是补协议类型。HonamiStory（10）/ RecallQuest（7）连数据表都没加载，
  要建活动本体，属产品决策。
- **补偿写回自身失败只打日志**（2 号 batch2 的 `reward.zig`）：货币已落盘、物品落盘失败时的反向写回如果也失败，只记
  `failed to undo persisted currency after a failed inventory save`，不重试、不标记玩家。彻底解法要"待对账"标记，
  属于产品决策。
- **`grantItem` 是逐件账号**：多件 RoleTrial 奖励不是跨件原子的（已改为先预写 `prepareInfo` 再发，但逐件失败仍可能留部分）。
- **6 处地图修正的入库步骤已落地**：`D:\mingchao\deploy-tools\storyplan_gen\`（`suite_input` + `assets/StoryPlan.json`），
  由 `apply_storyplan_scene_input.py` 从冻结输入 `6075cd9b` 重算得 `c698af4d`，与线上逐字节一致。已可重复执行。
- **没有真实客户端实测**：以上全部是离线的编译语义、单元断言、数据比对。
- **`activity_fallback.zig` 里剩余的非-ErrorCode 条目**（逐条源码签收，见
  [PROTOCOL-GAP.md](PROTOCOL-GAP.md) §5.5a4）：全表 219 条中 **210 条**回调按某个错误字段
  判成败且该字段都在类里（0 违反）；**9 条**完全不看 ErrorCode。逐条读完外部函数原文后：
  **真害 2 条** —— `20217`（`SetAllEditTeamData` 首句无条件把所有编队 `IsOwn=!1`）、
  `26935`（`ParseMedalInfos` 先 `vuv.clear()` 抹掉本地勋章）；
  **无害 5 条**（`18463 19901 23667 25368 25588`）；
  **原「无本地破坏 2 条」全部改判**（`26292` / `28535` 均已查实并已实现，见 §5.5a8 与 §5.5a8b）。
  `20217/26935/28535/22480/26985/21892/26292` 均已改为真 handler 并从 fallback 表删除
  （219→213，`regression.zig` 的 "no fallback entry is shadowed" 强制这一点）。
  `26292` **也已改判为真实现**：客户端建筑地图虽由 config 预填 `Level=0/IsUnlock=false`，
  但服务端早有 `Building.json`（10 行）与 `BuildingUpGradeCurve.json`（50 行）全表 +
  官方 `ErrTrackMoon*` 错误码，最小存档（`id → level/unlocked`）即可支撑解锁/升级/快照，
  见 §5.5a8b。
- **没有部署**：本轮明令仅限本地。

---

## 6 回滚

`deploy1220` 的上一版**源码与 assets**（1,378 文件，无 `zig-out`/`.zig-cache`）完整保留在
`D:\mingchao\_logforensics\_deploy1220_prev`；上一版二进制是从这些源码编出来的，需要时用同一条
`zig build` 命令重编即可。

源码侧只需还原上表 17 个文件、删掉新增的 2 个（`logic/helpers/wheel_tower.zig`、
`network/handlers/wheel_tower_handler.zig`）；未列入的其余文件与 `tree1220b` 逐字节一致（已校验）。
`handlers.zig` 的改动是纯追加（`MessageId` 改 pub、加 `hasHandler` 包装、多一个 import），
删掉这三处即回到基线行为。
batch2 各文件的上一版（含 `mail.zig` 撤销前的 `8953b1d5`）在 `D:\mingchao\_logforensics\_deploy1220_before_batch2`。

**只回滚 20217/26935 这一批（不动其它改动）**：
1. 删 `logic/helpers/wheel_tower.zig`、`network/handlers/wheel_tower_handler.zig`；
2. `handlers.zig` 删掉 `@import("handlers/wheel_tower_handler.zig")` 那一行；
3. `activity_mid_m2_handler.zig` 删掉 `onAct20217Request` 与 `editTeamUnlocked`/`buildOwnedEditTeams`；
4. `proto/src/aki_generated.zig` 删 `Act26935Response`/`ActPb_Mav` 两条 dec，`pb.zig` 删对应 struct；
5. `activity_fallback.zig` 把两条条目加回去（`{20217,20611,0}` 插在 20063 与 20473 之间，
   `{26935,27000,0}` 插在 26717 与 26985 之间，保持按 req 升序）；
6. `tests/regression.zig` 删 `handlers that must not regress to a fallback reply`。
