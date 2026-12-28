# 客户端调用缺口（2026-12-21，仅本地调查）

本文件记录**已独立验证**的协议缺口规模与分级，用于后续排期。数字口径都写清了怎么数出来的，任何人可以复算。

## 1 方法（可复算）

| 输入 | 说明 |
|---|---|
| `handoff1220/audit/06_client.csv` | 1275 行，`消息号 / 调用方法(Call·Send·CallAsync) / Game下路径 / 字符偏移` |
| `handoff1220/audit/07_rpc.csv` | 1304 行，含 `分类=客户端待核` |
| `deploy1220/proto/src/aki_generated.zig` | 服务器声明的 `msg_id` 类型：**2409** 个 |

判定：一个 id「有缺口」= 客户端以 `Call`/`CallAsync` 调用，且服务器 `aki_generated.zig` 里**没有**该 `msg_id` 声明。

脚本：

```
python -I D:\mingchao\_logforensics\crosscheck_client_ids.py      # 待核口径（含 Send）
python -I D:\mingchao\_logforensics\call_direction_split.py        # 只 Call 口径
python -I D:\mingchao\_logforensics\gap_priority.py                # 按用户抱怨链分级
python -I D:\mingchao\_logforensics\story_gap_probe.py             # 剧情链路单独核对
python -I D:\mingchao\_logforensics\diff_w1_callsets.py            # 与 1号 CSV 逐项 diff
python -I D:\mingchao\_logforensics\verify_85_callasync.py         # CallAsync 差集
python -I D:\mingchao\_logforensics\main_story_deps.py             # 主线真实依赖
python -I D:\mingchao\_logforensics\gen_gap_proto.py               # 生成类型对（需白名单）
```

## 2 三个口径的差别（别混用）

| 口径 | 数量 | 含义 |
|---|---|---|
| `07_rpc.分类=客户端待核` 且服务器无类型 | **376** | 含 Send 单向镜像，偏大 |
| `06_client.调用方法=Call` 且服务器无类型 | **266** | 真等回包，**这是真缺口** |
| 1号 口头报告的 `GeneralLogicTree` 子树 | **13** | 是 266 的子集（4.9%） |

**1号 的 13 不是全部，只是它的扫描范围只覆盖了 `GeneralLogicTree` 一棵子树。**

## 3 按用户抱怨链分级（266 个 Call 缺口）

| 链路 | 数量 | 代表模块 |
|---|---|---|
| 剧情/任务 | **35** | HonamiStory 17、RecallQuest 9、Advice 4、LevelFlow 3、Plot 2 |
| 副本/挑战 | **54** | InstanceDungeon 6、Roguelike 10、RogueBattle 3、WeeklyRogue 7 … |
| 养成 | **28** | Manufacture 7、Inventory 6、Cook 6、GachaAccumulate 3、Formation 2 … |
| 战斗/AI | **19** | KuroSimpleCombat 6、DeadRevive 2、AI 2、GreatSword 2 … |
| 其余 | 130 | NewWorld 机关/交互、Online、World、Friend、Map 等 |

## 4 最贴用户抱怨的一项：剧情链路 35 个

`story_gap_probe.py` 的输出证明它们**不是别名或遗留 id**：

```
Module/HonamiStory/HonamiStoryController.js
   declared  : [20790]
   undeclared: [16084,16688,17260,17346,19759,19853,19973,21590,
                23316,24974,25409,26265,26293,27262,27298,27581,29239]
```

同一个客户端文件既调已声明的 `20790`，又调这 17 个未声明的 id。同名协议不会出现这种并存，
所以它们是**独立协议、服务器侧完全没有**。服务器声明表里 `Story / Honami / Recall / Advice / Plot` 关键字命中 **0 个类型**。

## 5 为什么没有在本轮修（已更新：前置条件已满足）

任务书《协议与故障测试》第 39 行写死的前置条件：

> 双向字段号须从对应版本的实际编码器、解码器与授权测试包核对。压缩 JS 属性名只是线索，不等于字段号。

**本轮之前我以为本机没有客户端 JS 解码权限。核实后这条前提不成立：**

| 文件 | 大小 | 作用 | 可访问 |
|---|---|---|---|
| `analysis/js38/Core/Define/Net/NetDefine.js` | 125 KB | **id → proto.类型名**（3879 对，含 `17328:proto.aC_`） | ✅ |
| `analysis/js38/Core/Define/Net/Protocol.js` | 4.36 MB | **类型 → 字段名/字段号/wire 类型**（5620 个 `create=function`） | ✅ |

实际编码器原文（`aC_` = 17328 SubmitWalkingPattern）：

```js
kD.encode=function r(t,e){ return e=e||$Writer.create(),
   t.b5n&&e.uint32(24).int32(t.b5n),
   t.d9n&&e.uint32(72).int32(t.d9n),
   t.C9n&&e.uint32(112).int64(t.C9n),
   t.Eps&&e.uint32(...) ... }
```

`uint32(N).方法(t.字段)` 直接给出字段号与 wire 类型；`fork()/ldelim()` 表示 repeated。
**这是任务书要求的那份证据，不是从压缩属性名猜。**

### 5.1 自动提取结果（可复算）

```
python -I D:\mingchao\_logforensics\derive_wire_schema_all.py     # 290 schemas
python -I D:\mingchao\_logforensics\fix_wire_numbers.py           # tag -> field_number
python -I D:\mingchao\_logforensics\resolve_len_fields.py         # wire=2 -> real type
python -I D:\mingchao\_logforensics\emit_inventory_fixed.py       # 人可读清单
python -I D:\mingchao\_logforensics\verify_w1_schemas.py          # 反向验证已合并的 13 个
```

输出 `gap_wire_resolved.json`（290 个类型，**未解析 = 0**）：

| zig 类型 | 数量 | 来源 |
|---|---|---|
| `i32` / `i64` / `bool`（wire 0） | 232 个字段主体 | `e.uint32(tag).int32(...)` |
| `string` | 24 | `decode` 的 `t.string()` |
| `packed_i32` / `packed_i64` | 40 | `decode` 的 `push(t.int32())` |
| `f32` | 1 | `27510 yis` 的 `wKn`，`decode` 的 `t.float()` |
| **内嵌消息** | **0** | 这 290 个里没有嵌套 |

**关键教训（写下来避免重犯）**：`Protocol.js` 里 `e.uint32(N)` 的 **N 是 protobuf tag，不是字段号**。
`字段号 = N >> 3`，`wire type = N & 7`。我第一版清单直接用了 tag，导致 17328 推出 `24/72/112/120` 而非 `3/9/14/15`。
修正后与 `decode` 的 `i>>>3==N` 逐项交叉：**107 个可双路对照的类型全部一致，0 差异**。

反向验证 1号 已并入的 13 个（字段号，不是字段名）：

```
15909 [5,7,11,14]  17328 [3,9,14,15]  18051 [8,11,13]  19327 [1,2,6,10,11,12]
23225 [1,3,4]      23769 [5,6,14]     24936 [3,5,6]    25189 [3]
26812 [6,10,12,14,15]  27089 [11,13]  27495 [3,4,7,8]  28680 [2,10,15]  29936 [4,11,14]
agree=13 differ=0
```

### 5.2 **可达性才是真正的门槛**（1号 提出，已独立核实）

「表在资产目录」**不等于**「可达」。核实的反例：

| 检查 | 结果 |
|---|---|
| `DataTables.zig` 加载 `honami_story_activity` | ❌ 全文只有 `honami_story_effect`（`155/1134/3045`） |
| `onInitHonamiActivityRequest` | ❌ 空壳：`activity.zig:289` 直接回 `HonamiStoryActivityData = .{}` |
| `DataTables.zig` 加载 `recall_config` / `recall_mark` | ❌ grep `recall` **0 命中**（整条链服务器侧未建模） |

所以在 HonamiStory（10 个 REAL_GATE）/ RecallQuest（7 个）/ DollGrabMachine / RollBlock / PhoneMessage / VillageInfr
这些模块上，**补 handler 不会让玩家走到那个界面**——客户端从 `onInitHonamiActivityRequest` 拿到的是空数据。

**是否要做这些活动本体，是产品决策，需要用户定。**

### 5.3 分类与规模（1号 修正正则后）

```
Net.Call / Net.CallAsync 客户端 id : 1129
服务器无消息类型                   : 351
  REAL_GATE 245 / TIP_ONLY 5 / NO_STALL 38 / UNKNOWN 63
REAL_GATE 前列: Roguelike 20、SceneItem 20、InstanceDungeon 12、HonamiStory 10、Online 10
```

我这边独立数字：严格 `Call` = 266、含 `CallAsync` = **351**，与 1号 一致。

### 5.4 1号 的正则缺陷（已由它确认并修复）

`(\d+)` 截断科学记数法：`NetDefine.js` 里 6 处 `17e3/21e3/22e3/23e3/27e3/29e3`。
`23e3` 被读成 `23`（服务器已声明 `23000`），这是它 CSV 里唯一的假阳性。
修正：`\d+(?:e\d+)?` + `int(float(x))` + 同时收 `Net.CallAsync(`。

### 5.5 A 类：38 个只回 ErrorCode 的缺口（已落地）

**判据（必须逐条人读，机器分类三版全被推翻，1号 也确认做不到）**：

一个 id 属于 A，当且仅当它的客户端回调
1. 只读**它自己的 ErrorCode 字段**；
2. **成功分支不产生任何可观察动作** —— 不 `Emit`、不 `push`、不 `SetCurrent*`、
   不写 `ModelManager`、不发后续请求、不播特效。

满足这两条时回 `ErrorCode = Success` 就是客户端**明确期待**的行为，不属于假成功。
第 2 条不满足的（如 `15812` DollGrab 会 Emit + PlayGrabEffect，`18032` 会
`SetCurrentRecallId` 并拿 `e.php` 发下一个请求）一律**不加**——回 Success 会让
客户端带着 `undefined` 继续走，那才是假成功。

**第 1 条必须精确到属性名，这是 2026-12-21 修掉的错误。**
`Q4n` / `Cvs` / `BEs` / `G9n` 是四个**互不通用**的 protobuf 字段，不是同一个
ErrorCode 的别名。回调原文 `t.G9n!==Protocol_1.Aki.Protocol.Q4n.KRs` 比较的永远是
**某一个**属性名。此前把「响应类里存在任一 ErrorCode 字段」当成「类里有回调要读的
那个字段」，导致 4 条错误指认。

**响应 id 的权威来源按此顺序**：

1. **客户端 Protocol.js 定义顺序的成对结构**：`o.<请求>=(...) o.<响应>=(...)`。
   例：`o.UXc=(...) o.PXc=(...)` 与 `o.DXc=(...) o.xXc=(...)`，同一客户端模块
   `MechanismTimelineController` 正好调用 20858/24870 两个请求、各读一个 `Cvs` 响应，
   四个类两两成对。这条是 1号 单靠 NetDefine 相邻配对会漏的。
2. **调用点的 `OpenErrorCodeTipView(<err>, N)` 第二参数**——它是作者写下的提示
   显示号，多数地方与响应号一致，但全量扫出 46 处传的是请求 id 自己（`(20556,20556)`
   这类），所以只能作线索。
3. `NetDefine.js` 相邻条目，**仅当类名与回调属性名都能复核上**才用。

**校验不变量**（`audit_A_final.py` 逐条跑）：

```
对每个 req：  cmp = 回调实际比较的属性名
              cls = messageDefine[该条目的 resp]
              必须  classBody(cls).decodeProps[cmp] == 条目.error_field
```

38 条全部满足，0 例外，0 撞号（0 个 response id 被多条共用）。

已落地的 38 个（写进 `activity_fallback.entries`，回包只含 ErrorCode）：

```
15008 15955 16568 16648 16714 17369 18437 19269 19966 20858
21179 21668 21857 22419 22425 22474 22748 22933 23598 23922
24452 24506 24870 25942 26210 26212 26392 26604 27061 27510
27563 27678 28616 28770 28969 28999 29045 29926
```

其中 4 条在 2026-12-21 被重指为正确的响应类（原值括号内）：

| req | 原 resp | 改为 | 类 | 字段 | 依据 |
|---|---|---|---|---|---|
| 20858 | 18392 `tid` | **16917 `PXc`** | Cvs@1 | 同模块 24870↔xXc 成对，UXc↔PXc 成对 |
| 22748 | 21630 `Sts` | **22664 `gC_`** | Q4n@15 | NetDefine 紧随 CC_(22748) 之后 |
| 23598 | 24551 `Lds` | **22601 `ezn`** | G9n@8 | NetDefine 紧随 ZJn(23598) 之后 |
| 28616 | 26282 `aas` | **17547 `xCs`** | G9n@15 | NetDefine 紧随 wCs(28616) 之后 |

回归锁：`handoff1220/tests/regression.zig` 的
- `raw ErrorCode fallback table stays sorted and answerable`
- `the confirmed A-class calls stay answered`
- `the A-class replies use a field the client class actually declares`（4 条重指 + 字段号）

**回滚**：`_logforensics/_activity_fallback.before_A.zig`（加这 38 条之前的原文件）。

### 5.5a2 外部会话改动被否决的两处（2026-12-21 02:58）

有另一个窗口在 02:58 直接改了 `activity_fallback.zig` 的两行（`394D4E5C` → `B537662D`）：

| req | 改成 | 判定 |
|---|---|---|
| 26581 | `27437 / 10` | **采纳**。回调原文 `t.Q4n!==KRs … OpenErrorCodeTipView(t.Q4n,27437)`，`Fm_` = `Q4n@10`，与 tip 参数一致。 |
| 19651 | `20566 / 8` | **否决并删除该条**。回调原文的 tip 参数是 **26415**（`h0_` = `Q4n@11`），不是 20566（`t0_`）。更要紧的是 19651 的回调在成功后**无条件**执行 `ActivityModel.GetActivityById(t).SetInsDifficult(n,r)` 和 `Emit(OnRefreshInstancedRecommendLevel)` —— 属于 §5.5 第 2 条判据明确排除的 B 类。留着它（无论填哪个字段）都是假成功。 |

删除 19651 后、删死条目前的状态是 **337 条**，38 条 A 类 `audit_A_final.py` 全 OK，
表仍严格升序。（此后又删了 118 条死条目 → **219 条**；2026-12-21 又随真 handler 落地
删去 `20217/26935/28535/22480/26985/21892/26292` 等 → **212 条**，见 §5.5a3。）
（`27437` 被 16068 与 26581 共用是合法的：两者是 `ActivityMowingRiskController`
`RequestRiskHarvestInstRewardRequest` / `RequestRiskHarvestScoreRewardRequest`
两个请求，共用同一响应类 `Fm_`。）

### 5.5a3 死条目清理：337 → 219（2026-12-21 收尾）

**判据搞错了一次，代价是数量差一倍多。** 原先我用「`req` 在 `aki_generated.zig` 里有没有
`msg_id` 声明」判断条目死活，得出 299 DEAD / 38 LIVE。这是错的。

`dispatchMessage` 的第一句是：

```zig
const message_id = std.enums.fromInt(MessageId, message.header.getMessageId()) orelse { ...fallback... };
```

命中 `MessageId` 就直接走真 handler，**根本到不了 `activity_fallback.lookup`**。
关键在 `MessageId` 是怎么建的（`handlers.zig:203-237`）：

```
inline for (net_namespaces) |namespace|          ← 只扫「已 import 的 handler 文件」
  inline for (std.meta.declarations(namespace))  ← 只看顶层声明
    首参必须是 *Transaction(pb.<Request>)       ← 必须是 handler 函数
```

所以 `MessageId` = **609 个**（有 handler 的），不是 `aki_generated.zig` 的全量声明
**2409 个**。两个数量级完全不同。

| 判据 | DEAD | LIVE |
|---|---|---|
| 在 `aki_generated.zig` 有 msg_id | 299 | 38 |
| 在 `MessageId` 枚举里（有 handler 函数） | **118** | **219** |

已按正确判据删除 118 条。删除前逐条核实真 handler **确实写对了**：

| 类别 | 数量 | 核对 |
|---|---|---|
| `txn.respond(.{ .ErrorCode = … })` | 105 | 客户端比的属性 ↔ 服务器字段号一致 |
| `txn.respond(.{ .F<n> = @intFromEnum(code) … })` | 11 | 字段号与客户端 `G9n`/`BVn` 全对 |
| `txn.respond(.{})` 且回调不看回包 | 2（16269 / 22854） | 回包内容无关 |

11 条的实测对照（`check_13_final.py`，客户端回调原文取自 `sites_13.py`）：

```
15066 J3y  G9n@12 == F12      15544 rxf  G9n@15 == F15
16858 nxf  G9n@9  == F9       18010 IRp  G9n@13 == F13
18268 wZg  G9n@10 == F10      19998 buv  G9n@15 == F15
21322 n8p  G9n@7  == F7       25007 BlC  G9n@12 == F12
28256 _8p  G9n@15 == F15      28427 a8p  G9n@5  == F5
21304 O7s  回调读 BVn（= field 3，packed int32）== F3，且不比较 ErrorCode
```

**另一个坑：`activity_generic.zig` 是死文件。** 它里面有一大片
`txn.respond(.{})`（省略 ErrorCode），看着像缺陷，但它**未被任何文件 import**
（`grep activity_generic gamesv/src` 零命中，也不在 `net_namespaces`）。
拿它的内容当证据会得出完全错误的结论。

新增回归锁（`handoff1220/tests/regression.zig`）：

```zig
test "no fallback entry is shadowed by a real handler" {
    for(Fallback.entries)|e| try expect(!handlers.hasHandler(e.req));
}
```

`handlers.hasHandler` 直接复用同一个 `MessageId`（已从 `const` 改成 `pub`），
所以以后任何新条目只要会被真 handler 遮蔽，测试立即失败——不需要再手工扫一遍。

备份：`_logforensics/_activity_fallback.before_drop_dead.zig`（sha256 `60B40D15…`，337 条）。

### 5.5a4 全表属性存在性复核（219→212 条，2026-12-21）

删掉死条目后，把 A 类用过的「属性名不变量」推到**整张表**：

```
对每个条目:  cmp = 客户端回调实际比较的属性名（Q4n/Cvs/BEs/G9n 之一）
              cls = messageDefine[resp] 的类
              必须 cmp ∈ classBody(cls).decodeProps
```

**结果：210 条调用方按 ErrorCode 判成败，0 条属性未声明；9 条完全不看 ErrorCode。**

| 类别 | 数量 | 判据 |
|---|---|---|
| 回调比较某个错误字段，且该字段在类里已声明 | **210** | `declared_fields_full.py`（ctor ∪ decode ∪ encode），0 违反 |
| 回调完全不比较 ErrorCode（直接读业务数据） | **9** | 逐条读源码签收，见下表 |

「比较 ErrorCode」不等于「比较 `Q4n`」：另有一批条目比较的是非 `Q4n` 命名字段
（`G9n` / `Cvs` / `BEs` / `fMs`），**全部已声明**。
1号 与我曾各数得 33 / 34，差异已定位为 **`26399` 的 `)?.` 写法**：
它写成 `(e = await Net.CallAsync(26399,e))?.Q4n===…KRs`，`?.` 前面是**右括号**而不是标识符，
形如 `([\w$]+)\??\.` 的正则匹配不到。修正后双方均为 **34**（`check_33_nonq4n.py`）。

`error_field` 指向的字段号与属性声明号不一致的条目**不是缺陷**（错字段号无害：
生成的构造函数把每个声明字段初始化为 0，读出来 `0 == Q4n.KRs` 走成功分支）。

**9 条完全不比较 ErrorCode 的逐条签收（2026-12-21，全部读源码原文）**：

| req | 响应类/字段 | 空包后果 | 裁决 |
|---|---|---|---|
| **20217** | `nfs` `eOs` | `SetAllEditTeamData` 首句 `for(const t of this.Xke.values())t.IsOwn=!1` **在循环之前无条件执行**，空包再补回 0 条 | **真害：所有编队变成未拥有** |
| **26935** | `vav` `yav` | `ParseMedalInfos` 里 `this.vuv.clear()` **无条件执行**，空包再补回 0 条 | **真害：本地勋章映射被清空** |
| 18463 | `Dtp` `{"$nC"=[]}` | ctor 已初始化 `$nC=[]` ⇒ `UpdateSeasonTaskList([])` ⇒ `forEach` 零次 | 无害 |
| 19901 | `lDd` `{IDd={}}` | ctor 是 `this.IDd={}` ⇒ 空包得 `{}`，`Object.keys({})` 为空，循环不跑 | 无害 |
| 23667 | `KBd` `{ekd=void 0}` | `r.ekd` 未声明 ⇒ `undefined` ⇒ `r&&(r=r.ekd)&&(…)` 第二个 `&&` 短路 | 无害 |
| 25368 | `WOf` `{Q4n@11,jOf@13}` | 回调无参数，只 Emit 一次 UI 刷新，不看回包 | 无害 |
| 25588 | `k0c` `{mnc=[]}` | `OnSelfRankInfoUpdate` 里 `if(0!==s.mnc.length){…}` ⇒ 空数组整块跳过；开头两次 `clc()` 是刷新不是清空 | 无害 |
| 26292 | `lfs` `tOs=[]` | `SetAllBuildingData` 只对**每个元素**做 `JOe.get(e.W6n)` 赋值 ⇒ `[]` 零次循环，`JOe` 不动，仅一次 UI Emit | **无本地破坏**（1号 曾改判「清空」，已撤回） |
| 28535 | `rfs` `ZGs=[]` | `SetAllDelegationData` 只对每个元素 `Qke.set(…)` ⇒ `[]` 零次循环，连 Emit 都没有 | **无本地破坏**（同上） |

`26399` 比较 `Q4n@3`，属 **210 条比较类**，不是这 9 条之一。

`16151` 也不在这 9 条里：它写 `e.fMs!==Protocol.Q4n.KRs`，是**标准比较形态**，
只是该响应类 `MG1` 的错误码字段叫 `fMs@1` 而非 `Q4n`；`ef=1` 正好对上 `fMs` 的字段号。

**结论：2 条真害（`20217 26935`）、5 条无害（`18463 19901 23667 25368 25588`）、
2 条无本地破坏（`26292 28535`）；210 条比较类 + 9 条不比较类 = 219。**

### §5.5a6 两条真害已改为真实现（2026-12-21）

`20217` 与 `26935` 的 fallback 条目**已删除**，改由注册进 `net_namespaces` 的真 handler 回答。
两者都用 `tests/regression.zig` 的新锁 `handlers that must not regress to a fallback reply`
钉死（`hasHandler(id)` 必须为真且 `Fallback.lookup(id)` 必须为 null）。栈：

| RPC | 实现位置 | 回复内容 |
|---|---|---|
| `20217` | `network/handlers/activity_mid_m2_handler.zig` `onAct20217Request` | `Act20217Response{F7=[ActPb_DGs{F1=teamId, F2=ActPb_KGs{F1=teamId..F5}}]}` |
| `26935` | `network/handlers/wheel_tower_handler.zig` `onAct26935Request`（新文件） | `Act26935Response{yav=[ActPb_Mav{Sav=GroupId,UHn=SeasonId,bNc=CycleId,nvs=Progress,i4m=CompleteTime}]}` |

`26935` 的响应类型在 proto 里**原本完全不存在**（`aki_generated.zig` 无 27000），
按既有先例（`bt_extra.zig` 的 15909/17328/18051）手工补了三条 dec：
`Act26935Response{msg_id=27000, yav@13}`、`ActPb_Mav{1..5}` 及其 `pb.zig` 结构。
注意 `proto/pb/WuWa.proto` 不存在，`build.zig:20` 的重新生成分支不会触发，手改能留住。

字段名取 `bNc` 而非客户端 wire 名 `bN_`：`aki` 里字段号宏由「字段名 + `_field_number`」
拼出，`bN_` 会得到非法的 `bN__field_number`；wire 号仍是客户端原值 3。

**20217 的语义**：客户端 `SetAllEditTeamData` → `SetEditTeamData` → `Xke.get(e.BGs.Q6n)`，
`Xke` 由客户端配置 `GetEntrustRoleAll()` 构建且 `IsOwn` 初值 false，**没有任何客户端本地
持久化**（`SaveRoleIdUnlockFlag` 只是红点 NewFlag），所以拥有态**完全由服务端决定**。
实现按 `EntrustRole.json` 14 行 + 官方条件组判定：`UnLockCondition==0` 直接拥有；
其余 12 行全部是 `ConditionGroup` → `RecallQuestState{RecallQuestId, State=3}`，
经 `moon_gate.conditionGate` → `condition_eval` 求值，即**只认任务已完成**。
（早先版本按 `JumpType` 解析 `JumpParam` 并认 `current`/`hasFinished`：`JumpParam` 存的是
主/支线表行号而非任务号，必须做行 → `TaskId` 映射；这两个字段路径与条件组在
**12/12 行上解析到同一个 TaskId**（`verify_jump_vs_uc.py`），所以换成条件组不改变任何一行的
解锁结果，只是把「进行中」这一更宽的判定收敛到官方的 `State=3`。）

**为什么不做「沿 `PrevTaskId` 爬到更早任务也算拥有」**：独立复核指出这比客户端契约更宽。
客户端 `GetTeamDataUnLockState` 只用目标节点这一条
（`MoonChasingTaskModel.GetMainLineState(JumpParam)` → 该行 `TaskId` 的 quest state），
拿更早节点判拥有会在 UI 仍画成「未解锁」时把它解出来；且 `PrevTaskId==0`（段首）会因
「当前任务=段首」而误判。已收紧为目标节点判定，与客户端逐一相同。
离线交叉核对（`sim_20217b.py`）：12 个受任务门控的角色全部解析到 `QuestData` 里真实存在的任务，
主线 `PreQuest=32750005` 与 `PrevTaskId=32750005` 完全吻合，0 处不匹配。

`ActPb_KGs` 的 `F2..F5` 经复核是「编队三个角色槽位的**等级** + 队伍等级」
（客户端 `SetCharacterDataList` 把它们写进 `CharacterDataList[0..2].CurrentValue` 与 `jGi`），
不是战力。实现填 `0/0/0/1` 是**占位初值**（与客户端 `EditTeamData` 构造时 `jGi=1` 一致，
表示「拥有但尚未编辑」）；要显示真实等级需另读玩家角色数据，属后续增强，填占位值不会出错。

**TODO（功能不完整，不是缺陷）**：`0/0/0/1` 恰好等于客户端「未收到数据」时的默认态，
所以不会显示错误数字；但「战力 / 等级」列会恒为 0/1，队伍的排序只能靠 `Id` 决胜
（客户端 `Xke` 比较器用 `Level` 与 `GetAllCharacterValue()`）。接战力/角色等级后应改为真实值。

**`23338`（`Act23338Notify`）—— 2026-12-21 已补。**
客户端 `MoonChasingController.pRn` 是三路分派（逐字核实）：

```
e.iOs === Proto_TrackMoonEntrust ? ConditionUnlockDelegationData(e.rOs.VGs)
: e.iOs === Proto_TrackMoonRole   ? ConditionUnlockEditTeamData(e.rOs.$Gs)
: e.iOs === Proto_TrackMoonBuild  ? ConditionUnlockBuildingData(e.rOs.HGs)
```

`ConditionUnlockEditTeamData(e)` 做三件事：`SetEditTeamData(e)`（**置 `IsOwn=true`**）、
`this.rha.push(e.BGs.Q6n)`、`SaveRoleIdUnlockFlag(e.BGs.Q6n)`，再 `Emit(ConditionUnlockRole)`；
`fRn` 监听该事件 → `UiManager.OpenView("MoonChasingUnlockRoleView")`，就是玩家看到的解锁弹窗。

**更正我此前写下的错误结论**：这里原先写「只影响红点、不影响能否使用」。实测该 handler
同样置拥有态。准确的说法是分工：20217 是「打开面板时的一次性全量快照」，23338 是
「停留在本局/面板中解锁瞬间」的增量。缺 23338 不会让队伍永久不可用，但一次游戏内解锁
要等到重开面板才可见，解锁弹窗永不出现。

**它不是协议缺口**：`Connection.push` 用 `.push` header 经 `enqueue` 直接出站，
**完全不经过 `dispatchMessage`**；即便按入站理解，`dispatchMessage:259` 的 fallback 分支
也有 `if (message.header == .request)` 前置，Notify 永远进不去。所以
「`activity_fallback` 里没有 23338」是**正常**的。

**实现（`logic/helpers/moon_chasing.zig`）**：解锁判据、`$Gs` 构造、`pushUnlockedTeams`
集中在该文件；20217 的 handler 与任务流转共用同一份判据，避免两处漂移。
推送点取「先取 before 快照 → 改任务状态 → 推新增项」，因此只发**增量**：
两支 `UnLockCondition==0` 的常驻队伍（Id 1/2）永不重复推送，否则每次任务流转都会弹一次解锁框。
推送点共四处：`startQuest`、`finishQuest`（侧线分支 / 主线下一任务 / 主线结束）、
`tryStartSideQuest` 自动接取。

**已验证的线格式**（`tests/moonchasing.zig`，跑在真实资产上）：
`Sfs{rOs@1, iOs@4}` ↔ `Act23338Notify{F1:?ActPb_rOs, F4:i32}`；
`rOs{VGs@1, $Gs@2, HGs@3}` ↔ `ActPb_rOs{F1,F2,F3}`；
`$Gs{F6n@1, BGs@2}` ↔ `ActPb_DGs{F1,F2}`；`KGs{Q6n@1..F6n@5}` ↔ `ActPb_KGs{F1..F5}`。
`iOs = Proto_TrackMoonRole = 1`，每队一条消息（客户端 handler 按单队处理，`rOs` 只装一个 `$Gs`）。
判据一并测过：进行中（`current == TaskId`）即解锁、完成也解锁、侧线走 `branch_line`。

**注意 `iOs` 的三种取值对应不同嵌套字段**（`Proto_TrackMoonEntrust`→`VGs`、
`Proto_TrackMoonRole`→`$Gs`、`Proto_TrackMoonBuild`→`HGs`），不能一律发 `$Gs`。
本实现只发了 Role 一路，因为服务端目前**只有编队与建筑**有可复用的解锁判据
（建筑见 5.5a8b）；委托（`VGs`）已在 5.5a8 实现。

#### 5.5a7x `20217` 的错误兜底：为什么「回空包」和「不回包」都不行

`onAct20217Request` 曾有一个兜底：构队失败时 `break :blk std.ArrayList(...).empty`，
然后照常 `txn.respond(.{ .F7 = teams })`，即**回一个成功的空列表**。1号 指出这是真缺陷，
并建议改成裸 `try`（让请求失败、不回包）。逐条核实后：**他的问题定位对，但修法是反效果**。

客户端两条不可逆的约束（都逐字核过）：

1. **回空包 = 全部队伍永久不可用。** `MoonChasingBusinessModel.SetAllEditTeamData(e)` 的
   第一句就是 `for (t of this.Xke.values()) t.IsOwn = !1`，之后只用回包里的条目逐个
   `SetEditTeamData`。而 `IsOwn` **没有任何客户端本地持久化**（`SaveRoleIdUnlockFlag`
   只写红点）。所以一个空的成功回包会清空所有拥有态且无法自恢复。
2. **不回包 = 活动面板永久打不开（比空包更糟）。** 客户端是
   `_2e(){ await Net.CallAsync(20217, e) }`；`CallAsync(e,t,o=0)` 把 `o=0` 传下去，
   而 `Net.Call` 里是 `0 < o && Net.qX(o, t.Element)` —— **`qX` 根本没被调用**，
   连「该协议未配置可超时」那条错误都不会打（这条日志本身就在 `qX` 内）。
   即便走了 `qX`，也还要 `Net.MX.has(o)` 才会挂计时器，而 `Net.MX` 只由
   `LoginController.OnInit` 的 17 个 id 填充（111/103/1650/101/105/107/15203/15365/
   19630/24178/24072/20643/21126/18368/16155/22639/20965），**20217 不在其中**。
   所以这个 `await` **永不 settle**：`OpenPromise` 永不 SetResult，`OpenViewAsync`
   永不 resolve，面板永远显示不出来。而 `Net.LX()`（断线清理）只做 `Net.XX.clear()`
   —— **删除 pending 条目而不回调**，不会把 promise reject。
   推断性但已具名的次生后果：若该视图在 Normal 栈，`UiViewStackContainer` 的锁
   `pjt` 不会被清除，后续 Normal 视图全部被缓存、`ClearAsync` 可能阻塞整个
   `Game.ClearSceneAsync`（该条依赖 UiViewConfig 的层配置，标注为条件成立）。

**因此最终修法是第三条路：兜底回「恒有队伍」的最小可用包。**
`EntrustRole` 14 行里有 2 行 `UnLockCondition == 0`（Id 1/2，玩家性别占位），
它们不查任何任务表、构造时零依赖，永远正确。新增
`moon_chasing.buildAlwaysOwnedEditTeams()`，兜底先试它、只在其自身也 OOM 时
才退回空包。这样：
- 正常路径：回全部已拥有队伍（实测新号最少 2 条，不可能是空）；
- 极端 OOM：回 2 条恒有队伍，客户端不会清空（比空包安全）；
- 永不走到「不回包」，所以面板不会被卡死。

同时把 `buildOwnedEditTeams` 改成「先 `ensureTotalCapacity` 一次、再
`appendAssumeCapacity`」，让正常路径的分配失败面收到单次预留，进一步降低兜底触发率。

**顺带修的静默点**（`Connection.zig`）：`push`/`respond` 原本在
`if (!@hasDecl(proto.pb_desc, name)) return;` 处**静默丢弃**——类型名写错一个字就
「编译通过、运行期什么都不发」。已各加一条 `log.warn`，覆盖全部 200+ 推送/回包点。

**测试已加固**（`tests/moonchasing.zig`）：读帧改为「先 `close` 再读」，
因为 `std.Io.Queue.getOne` **没有超时变体**，未 close 时空队列会**永久阻塞**
（这正是本轮实测踩到的一次真实挂死）。现在断言：正好 2 帧、字节与
`encodeMessage` 逐字节相同、第 3 次读取得到 `error.Closed`（证明没有多余帧）；
另加「无新增时 0 帧」与「兜底恰好 2 条恒有队伍」两条断言。

**兜底路径自身的两个隐患（已修）**：

1. `buildAlwaysOwnedEditTeams` 原本 `ensureTotalCapacity(arena, 2)` 配
   `appendAssumeCapacity`。`addOneAssumeCapacity` 的实现里是
   `assert(self.items.len < self.capacity)` —— **ReleaseSafe 下是 panic**。
   当前表恰好 2 行 `UnLockCondition == 0` 所以安全，但**策划日后加第 3 行就是 panic**，
   而 panic 发生在「OOM 兜底路径」上，严格劣于它本要吸收的 OOM。已改为预留**全表**上限。
2. 快照 OOM 原本降级为 `.empty`，于是 `pushUnlockedTeams` 会把**所有已拥有队伍**
   都当作「新解锁」推一遍（红点狂闪）。已改为返回 `null` 并**跳过整次推送**——
   这才是真正的「什么都不做」；20217 下次开面板仍报真实集合，只丢一次本局通知。

**类型名守卫已扩成全表**：`verify.py connection_types`（新套件）对 **228 个**
push/respond pb 类型逐个做 comptime `@hasDecl` 断言（类型名存在 **且带 `msg_id`**），
结果是 **228/228 全部通过**。

> **口径修正（2026-12-21，237 → 228）**：早先的 237 里混进了 **9 个字段载荷类型**
> （`ActivityTask` / `CombatReceiveData` / `ConditionTask` / `EntityPb` / `NormalItem` /
> `RealmBetweenMotorcycleInfo` / `RoadBookMotorcycleInfo` / `SoarLevelPlayInfo` /
> `VisionSkillInformation`）。它们都**没有 `msg_id`**，因此在客观上**不可能**出现在
> `conn.push` / `conn.respond` 的实参位置——真出现就是编译错误。它们只以
> `std.ArrayList(pb.X)` 或结构体字面量字段的形式存在。
>
> 三条独立证据互相对上：① 对 `aki_generated.zig` 做括号配对的 `msg_id` 检查 ⇒ 恰好这 9 个
> 缺失；② 只看 `Connection.push/respond` 实参位置的作用域感知扫描 ⇒ 228 个，且**全部带
> `msg_id`**；③ 集合双向差集 ⇒ `守卫 − 推导` 恰为这 9 个、`推导 − 守卫` 为**空**。
> `assertDeclared` 现在同时断言 `@hasDecl(@field(proto.pb_desc,name),"msg_id")`，
> 这个类别的过收会在编译期直接失败，不会再悄悄复发。

### 5.5a8 `28535` 委托列表：从「空包无害」改判为「真缺陷」并已实现（2026-12-21）

早先按「`SetAllDelegationData([])` 零次循环」把 28535 判成「无本地破坏」。这个判定
**只看了写回那一步，没看读**。真正的链是：

```js
// MoonChasingBusinessModel.OnInit()  —— 只预填 Xke（编队），Qke 保持空 Map
// SetAllDelegationData(e) { for (t of e) this.SetDelegationData(t) }   // e 为空 → Qke 仍空
// BusinessMainView.Npa(e)
//   { t = GetDelegationData(e); if (void 0 === t) Log.Error("无效委托Id"); else …ShowAsync() }
```

所以回空包 ⇒ `GetDelegationData(id)` **恒 undefined** ⇒ 委托详情面板永远打不开
（不是崩，是功能永久不可用）。这与 20217 的 `Xke` 被 `SetAllEditTeamData` 清空
是同一类「客户端地图由回包唯一供给」的结构，只是表现更隐蔽。

**实现**（`logic/helpers/moon_chasing.zig` + `handlers/activity_mid_m2_handler.zig`）：

- `buildDelegationList()`：对 `TrackMoonEntrust` **全表 18 行**各出一条 `VGs`
  （`X6n@1 id / NGs@2 IsVisible / FGs@3 BestEvaluateLevel=0`），wire 标签已对
  客户端 `Protocol.js` 里的 `rfs{ZGs@5}`、`x9r.encode`（8/16/24）逐字节核对。
- `IsVisible` **与 20217、建筑共用同一个求值器**（`moon_gate.conditionGate` →
  `condition_eval.evaluateGroup`）。这是 2026-12-21 复核后的收敛：
  三张表的 `UnlockCondition` 都是 `ConditionGroup`，展开后只有三类条件——
  `UnlockCondition == 0` 恒可见（Id 1/4/10 三行）；
  `RecallQuestState{RecallQuestId, State=3}`（**已完成**，状态阶梯 0/2/3；
  原实现把「进行中」也算解锁，比官方条件更松，已收紧）；
  `CheckMoonBuilding{Id, Count}`（该栋 `Level > 0`，与客户端
  `LevelConditionCheckSystemState` 的 `t.IsBuilt === data.IsBuild` 同义）。
  尚未求值的是 `TrackMoonEntrust` Id 15/18 两行的 `RecallGetItem`
  （`RecallId 112000 / ItemId 17 / NeedNum 20000`，即回忆关卡 112000 内的
  20000 人气）——没有回忆进度源，`condition_eval` 对该类型 fail closed，故这两行仍隐藏。
  **更正**：上一版此处写「`CheckMoonBuilding` 没有状态源、委托不复用
  `editTeamUnlocked`」。状态源就是新落地的 `building_info` 建筑存档，
  而 `condition_eval` 只看条件 id、不读表里的 `JumpType/JumpParam`，
  所以两张表共用它不会混判据——两者本来就是同一批条件组。
- `BestEvaluateLevel` 起 0：没有委托结果存档，且 0 恰是客户端「无最佳评价」
  （`HasBestEvaluate(){ 0 < Vke }`）。
- fallback 条目 `28535 → 19470 error_field=0` **已删除**（有真 handler 后它是不可达死条目，
  `regression.zig` 的 "no fallback entry is shadowed" 会强制失败）；并加入
  "handlers that must not regress to a fallback reply" 锁。

**建筑（`22480/26985/21892/26292`）——已从「保持空包」改判为「真实现」（2026-12-21）**

早先的判定是「26292 保持空包，因为要与全行未解锁逐字段相同；要真状态需整套存档，
属新功能」。前半句正确，**后半句错了**。逐条核验后：

1. **客户端没有任何本地持久化。** `new BuildingData(t){this.Id=t,this.Level=0,this.IsUnlock=!1}`
   —— 全部派生结果（`IsBuild{0<Level}`、`IsMax`、`IsAvailableLevelUp`、`IsCanLevelUp`）
   都从这两个字段现算。服务端是唯一状态源，因此最小实现只需 `id → (level, unlocked)`。
2. **服务端早就有一切所需数据。** `assets/BinData/Building.json`（10 行：`UnLockPrice /
   UnlockCondition / JumpType / JumpParam / UpGradeCurve / FlowListName / FlowId / StateId /
   TriggerEntityId`）与 `BuildingUpGradeCurve.json`（50 行、曲线组 101–110、每组 1–5 级）
   都已注册为 `assets.tables.building` / `building_up_grade_curve`；`ErrorCode` 枚举里
   官方 TrackMoon 建筑错误码齐全（`ErrTrackMoonBuildLocked=200360`、`ErrTrackMoonBuildEntity`
   =200361、`ErrMoonBuildingCfg=1900064`、`ErrMoonBuildingCurve`、`ErrMoonMoneyNotEnough`=1900099）。
3. **金币就是普通物品 15。** `CommonParam.MoonFiestaCoinItemId = 15`，客户端
   `GetConsumeCount()`/`IsCanLevelUp` 只比较这个物品的数量；`activity_mid_m4_logic.consumeItem`
   已是现成的「查余额→扣→存档→推 NormalItemUpdateNotify」范式。
4. **人气值物品（17）客户端根本不消耗。** `BuildingLevelUpRequest` 把
   `GetPopularityValue()` 当成 `n` 只传进 `InitPopularityData(n, XL_)`，仅用于
   「人气等级提升」弹窗的文案选择（`GetPopularityConfigByValue` + `NpcDialog/NpcDialogGirl`）。
   所以旧注释里「只发 Role 一路」的判断正确，**升级要扣的是金币，不是人气**。

**客户端后果（三条都核实到源码级）**：

| RPC | 空白包（旧 fallback）时客户端发生什么 |
|---|---|
| 22480 | `Xgs` ctor 是 `this.HGs=void 0`；服务端 `Act22480Response{F4:?ActPb_HGs=null}` 编码时整段省略 ⇒ `HGs` 保持 `void 0` ⇒ 成功分支 `LevelUpBuildingData(undefined,...)` ⇒ `SetBuildingData` 的 `this.JOe.get(e.W6n)` 抛 **TypeError**，每次点升级都炸 |
| 26985 | 回 `Success` 但什么都没解锁；客户端成功分支 `UnlockBuildingData(id,...)` 本地置 `IsUnlock=!0,Level=1` ⇒ **当次看着成功、重登还原** |
| 21892 | 只读 `Q4n`；旧的回包 `ErrorCode: null` ⇒ 客户端 `undefined !== KRs` ⇒ 走失败分支，`n(false)`，建房流程静默中止 |
| 26292 | 空 body ⇒ 客户端保留 ctor 的 `Level=0/IsUnlock=false` ⇒ 与「全行未解锁」逐字段相同，**旧行为确实无害**；但一旦有存档就必须下发，否则状态丢失 |

**`UnlockCondition` 不是不可解的黑盒**（2026-12-21 复核）：把这两个条件组展开后就
拿到了原文——`12908603 → Condition{Type=RecallQuestState, RecallQuestId=32750005, State=3}`、
`12908604 → 32750006, State=3`；而 `32750005/32750006` **正是** `MainLine` 行 3/4 的
`TaskId`，也就是 `JumpType=1, JumpParam=3/4` 会解析到的同一个目标。两半描述的是**同一个
谓词**，`JumpType` 只是少一层 Recall 映射。`State=3` 是**已完成**档（客户端
`LevelConditionQuestState` 里 `case 3: n=!0`，0/1/2 均非真），所以判据必须是
`hasFinished(TaskId)`——把「进行中」算进来会比官方条件**更松**，已改为严格版。
另外核实：MoonChasing 全目录**没有任何一处**用 `CheckCondition(UnlockCondition)` 做门禁；
`s.UnlockCondition` 只喂 `GetConditionGroupHintText(...)` 生成**提示文案**，
`GetBuildingAll` 也只出现在 `BuildingConfig`/`MoonChasingBuildingModel`。真正的门禁就是
服务端下发的 `HGs.F3(IsUnlock)`。

**实现**（新增 `fs/BuildingInfo.zig` + `logic/helpers/moon_building.zig`，handler 在
`activity_mid_m2_handler.zig`）：

- 存档 `player/{id}/building_info`，`entries: []{id, level, unlocked}`；未出现的行即
  `Level=0/locked`——与客户端 ctor 同构。
- `26292` → `F14 = 全表 `Building.json` 快照`（`F1=Id, F2=Level, F3=IsUnlock`，与客户端
  `HGs{W6n@1,F6n@2,K6n@3}` 一一对应）。
- `26985` 解锁：`UnlockCondition==0` 直接可见；否则走 `moon_gate.conditionGate`
  （见 §5.5a8b），即官方 `ConditionGroup` 求值，**只认 `RecallQuestState State=3`（已完成）**。
  扣 `UnLockPrice` 金币，并**同时写入 `level=1`**（见下）。
- `22480` 升级：`level==0` ⇒ `ErrTrackMoonBuildingLock`；到 `maxLevel` ⇒
  `ErrTrackMoonBuildingCurve`；否则扣 **`curveRow(level).UpGradePrice`** 金币并写存档，
  回 `F4{Id, Level+1, IsUnlock=true}` + `F15=新人气总量`（见下）。
- `21892`：校验 `Id` 存在后回显式 `.ErrorCode = .Success`（**不能省略** Optional，
  省略即客户端 `undefined !== KRs` 判失败）。建设动画是原生侧，服务端只需确认。
- 三条 fallback 条目（`22480→26925 field=12`、`26985→28422 field=8`、`21892→22345 field=8`）
  已删除；`26292→15600 field=0` 也删除（真 handler 接管）。`regression.zig` 的锁
  扩到 `{20217,26935,28535,22480,26985,21892,26292}`。
- 扣金币与存档之间做了**回滚**：`consumeMoonCoin` 成功但 `setLevel/setUnlocked` 或
  `saveInfo` 失败时调用 `refundMoonCoin`（退回物品 15 并重存库存），否则玩家会「金币被扣、
  建筑没升」。客户端按自身物品计数渲染可负担性，所以扣与退都必须落盘。
- `activity_generic.zig` 里四个同名死空壳一并删除（该文件本就不在 `net_namespaces`，
  留着只会让人以为它们是实现）。
- `handler` 返回 `txn.respond(.{})`（真空 body）仅在**快照构建失败**时作为降级：此时
  「无行」与「全行未解锁」逐字段相同，不会伪造任何进度。

**2026-12-21 复核后追加的三处契约修正**（读客户端原文后确认，均为原实现的真缺陷）：

1. **升级价取 `curve(Level)` 而非 `curve(Level+1)`。**
   `BuildingData.GetConsumeCount()` 原文是
   `return 0===this.Level ? t.UnLockPrice
      : GetBuildingUpGradeCurveByGroupIdAndLevel(t.UpGradeCurve, this.Level).UpGradePrice`
   ——用的是**当前等级那一行**。`BuildingTipsInfoView.RefreshBottom` 把这个值传给
   `CostItem.UpdateItem(coinId, e.GetConsumeCount())` 显示价格，`get IsCanLevelUp` 也拿它
   比金币数。原实现扣 `curve(L+1)`：表 101/104 下 L=1 应为 80000/120000，原实现扣
   150000/400000，**多收 1.875–3.3 倍**，且与界面显示的价格不一致。已新增
   `moon_building.consumePrice(assets,row,level)` 统一取价。
2. **解锁必须同时写 `level=1`。** 客户端 `26985` 成功分支在本地跑
   `UnlockBuildingData(id)`，原文 `e.IsUnlock=!0, e.Level=1`。也就是说官方把
   「解锁」与「首个等级」合成一步，`IsBuild`（`0<Level`）在解锁瞬间就为真，
   `GetBuiltBuildingCount()` 立刻计入该建筑，21892 的进度条只是演出。
   原实现只置 `unlocked=true`、`level` 留 0：`26292` 快照回 `F2=0/F3=true`，
   客户端停在「已解锁未建成」态，与官方不一致、且升级永远打不开（`level==0` 被
   `ErrTrackMoonBuildingLock` 拦住）。已改为解锁时 `setLevel(first_level=1)`。
3. **人气（`HeatAddition`）与回包的 `XL_`/`F12`。**
   客户端的「人气」就是物品 17 的数量（`MoonChasingModel.GetPopularityValue()` =
   `GetItemCountByConfigId(GetPopularityItemId())`，CommonParam 该键 = 17），**不是**
   服务端自行加的字段。曲线表每级有 `HeatAddition`（200/200/300/1000/1000），
   客户端只把它当 `Moonfiesta_UP6` 的提示文案显示，真正的产出端在服务端。
   回包 `Xgs.XL_@15` / `ufs.XL_@12` 被客户端直接传进
   `InitPopularityData(last, XL_)`，用来做「旧值 → 新值」的涨条动画。
   原实现既不产出人气也不回该字段 ⇒ 玩家永远停在 0 人气、
   `Popularity.json` 的 1–6 档永远不开。现已在每次加级时
   `grantMoonItem(物品17, 该级 HeatAddition)`（写库存 + 推 `NormalItemUpdateNotify`），
   并在回包里填新的人气总量；失败路径用 `revokeMoonItem` 撤回。

**`CheckMoonBuilding` / `CheckMoonBuildingUp` 已实现**（`condition_eval`）：
前者对应客户端 `LevelConditionCheckSystemState` 的
`case TrackMoonBuilding: return t.IsBuilt === data.IsBuild`，即 `Level>0`；
带 `Id` 判单栋、不带 `Id` 用 `NeedNum`/`Count` 判已建栋数。
后者只在**无 Id** 的 6 行出现（`NeedNum` 5/10 + `Level` 5），按「至少 N 栋达到该等级」求值。
带 `Id` 的 4 行（`Level` 2–5）按「该栋达到该等级」求值（现已无表引用，仍按此语义实现）。
`ctx.building_info` 可选：没有存档时这两类**fail closed**（判为未建成），不会误开。

**跨表统一**：`TrackMoonEntrust`（28535）里有 9 行 `CheckMoonBuilding`，
长度为 18 的列表原来把这 9 行永远判成隐藏。现在三张表（EntrustRole / TrackMoonEntrust /
Building）**共用同一个 `moon_gate.conditionGate` → `condition_eval`**，判据不再各写一套。
`28535` 与 `20217` 现在都会先加载 `player/{id}/building_info` 再求值。

**测试**（`tests/building.zig`，48/48 含全部既有用例）：快照行数=10 且 `F1` 按表序、
初始全 `0/false`；`Id 3/8/10` 的 `UnlockCondition==0`；`Id 1` 的门随主线行 3 完成而开
（进行中不解锁）；`setLevel` 后快照回读到 `F2=2/F3=true`；`maxLevel==5` 且
`curveRow(...,6)==null`；**`consumePrice` 在 `level=0` 取 `UnLockPrice`、在 `L>=1` 取
`curve(L)` 且与 `curve(L+1)` 不等**；**`heatGrant` 等于该级 `HeatAddition` 且 >0**；
`first_level==1`；四个 id 都被 `hasHandler` 且不在 fallback；`Response` 字段用
`std.meta.fields` 校验（**`@hasDecl` 只看声明不看字段**，这一点我先用探针踩过一次）。

**测试**（`tests/moonchasing.zig`，17/17 通过）：18 条全列；干净存档下恰好 3 条可见；
全表逐行 `F1/F3` 对齐；**进行中不解锁 `RecallQuestState State=3` 行、完成后才解锁**；
**Id 16（`CheckMoonBuilding{Id=1}`）在 `setLevel(1,1)` 后由隐藏变可见，同表 Id 2
（要建筑 3）仍隐藏**；同一条 `RecallQuestState` 同时打开建筑 1（`unlockSatisfied`）
即验证三表共用同一求值器；`Act28535Response` 编解码往返逐字段一致 + `msg_id == 19470`。
这里踩过一次**测试状态污染**：前面的用例 `addFinished` 的 TaskId 正是
`TrackMoonEntrust` Id 8 的门，导致可见数变成 4——已改为本段独立新建
`quest2/side2`，断言不再依赖用例顺序。

**wire 字节说明**：本仓 `proto/src/root.zig` 的 `encodeMessage` **不跳过默认值**——
`shouldEncodeField`（root.zig:72）存在但从未被调用，`encodeField` 对标量一律写。
所以 `NGs=false` 会真实编成 `0x10 0x00`（2 字节），而客户端 `x9r.encode` 是
`t.NGs && e.uint32(16).bool(t.NGs)`，`false` 时不写。两边语义一致（解码都得 `false`），
只是本仓多 2 字节/条；18 条约多 36 字节，可接受。若日后要逐字节对齐客户端编码，
需要给 `encodeMessage` 接上 `shouldEncodeField`——但那是全局改动，牵动所有消息，
**不要**为了单条消息改。

⚠️ **这张清单我前后错了两次，口径记录在此**：
- 第一版用朴素 `pb\.\w+` 正则扫出 **219** —— 漏掉了约 1/6 的**间接传参**调用点
  （`const n: pb.X = ...; conn.push(..., n)`、`if (buildFoo()) |n| { conn.push(..., n) }`、
  `conn.push(..., try buildFoo(...))`），**实际漏报 18 个类型**。
  这几类调用点的实参区里根本没有 `pb.` 字样，正则必然扫不到。
- 修正后的扫描器必须**按作用域**解析：局部变量的类型声明、helper 的返回类型
  （跨文件查 `fn` 签名）、函数参数类型（`msg: pb.X`）。这样才能到 228。
- 第三版（=237）**反向错**：作用域扫描器为了不漏报，把结构体字面量**内部**
  的 `pb.X` 字段载荷也算了进来，多收 9 个**无 `msg_id`** 的载荷类型。
  终版把「实参位置的类型」和「字面量内部的载荷」分开，得到 **228**，
  并用 `assertDeclared` 的 `msg_id` 断言把这一类永久挡死。
- **`respondRaw` 不贡献任何类型**：签名是
  `respondRaw(conn, gpa, io, rpc_id: u16, message_id: u16, payload: []const u8)`，
  只吃消息号 + 裸 payload，不经过 `@typeName`、不碰 `pb_desc`；全仓仅 1 个调用
  （`handlers.zig:276` 的 fallback 路径）。我曾说过「219 因为加了 respondRaw」，是错的。

**两种失败模式都用真实 proto 模块 + ReleaseSafe 实测过**（这决定了守卫该建在哪一层）：

| 情形 | 结果 |
|---|---|
| 类型名在 `pb_desc` 里**不存在** | **编译通过**，运行期静默 return、无日志、不发帧 ⇒ **完全没有运行期信号** |
| 名字存在但该类型**没有 `msg_id`**（如嵌套体 `ActPb_DGs`） | **编译失败**（`@field(...).msg_id` 处报 `has no member named 'msg_id'`） |

所以 `Connection.respond` 里原来那句「mismatch is a compile error at the call site」
**只对第二种成立**，对第一种是错的——已改成按两种情形分别说明的注释。
第一种只能靠本套件的 comptime 清单兜住。

计数**钉死**为 `expectEqual(228, pushed_types.len)` 并加 comptime 查重，
两个方向都实测过：注入拼错的名字 ⇒ **编译失败**；删掉一条 ⇒ `expected 228, found 227` 失败。
新加条目的 `msg_id` 断言同样实测过：这 9 个载荷类型只要有一个还留在清单里，**编译即失败**。

`@typeName(pb.X)[3..]` 的偏移也实测过：真实 `proto.pb` 里得到 `pb.Act23338Notify`，
`[3..]` 正确剥成 `Act23338Notify`（模块名恰好 3 字符含点）。换成别的导入名就会剥错——
这也是「运行期静默丢包」之所以可能的前提。

**2026-12-21 与 1号 交叉复核的结论**（三方独立验证，见下）：

| 1号 的说法 | 我的实测 | 判定 |
|---|---|---|
| `PrevTaskId` 存 TaskId 不存行 Id | 7/7 在 TaskId 集、0/7 在 Id 集 | **成立**（我的代码已不用它，无影响） |
| `JumpParam` 用 `getDataById` 是行 Id | 12/12 全部可解析到对应表行 | **成立** |
| 「12 个里 9 个在 MainLine、3 个在 BranchLine」 | 实为 **1 个 JT1(MainLine) + 11 个 JT2(BranchLine)** | **不成立**（按表分派后各自全命中） |
| `bN_` 会拼出非法宏名，故须改名 `bNc` | `aki` 里**已有 41 个**以 `_` 结尾的字段（`Db__field_number` 等）且在编译 | **不成立**；`bNc` 是保守做法，保留不改 |
| `16212`/`19524` 响应体对调是必须上游修的真缺陷 | 见 §5.5a7「16212 的响应 id 不致命」一节的独立验证 | **部分成立**：语义确实对调，但当前**无可观察影响**（见该节） |

**任务状态枚举（`Protocol.hTs`，逐字核实）**：
`{Proto_InActive:0, CTs:1(Ready), nvs:2(Progress), a3_:3(Finish), Proto_Delete:4}`。

`QuestModel.GetQuestState(e){ t=this.GetQuest(e); return t ? t.Status : (this.ino.get(e)?3 : (this.tno.get(e)?1 : 0)) }`
——`ino` 是「已完成的本地集合」、`tno` 是「可接取的本地集合」。
客户端自己的 `CheckQuestFinished(e){ return 3 === this.GetQuestState(e) }` 用 `===3`；
而**编队解锁判据用的是 `!=0`**（`GetTeamDataUnLockState`），所以 `Ready(1)` 也算解锁。

逐态对照本实现的**旧**判据（`current == TaskId or hasFinished(TaskId)`）。该判据已于
2026-12-21 收敛为条件组里的 `RecallQuestState(State=3)`，即只认 **Finish(3)**；
下表保留是为了说明「Ready(1) 为什么本来就不可观察」，以及收紧前后的差异：

| 客户端状态 | 客户端 `!=0` 判解锁？ | **旧**实现判拥有？ | **现行**（`State=3`） | 一致？ |
|---|---|---|---|---|
| 0 InActive（未接） | 否 | 否 | 否 | ✓ |
| 1 Ready（可接未接） | **是** | 否 | 否 | 差异，但服务端无此可观察窗口：服务端 `current` 在接取时就写入（`quest_runner.zig` 多处 `info.current = quest.id`） |
| 2 Progress（进行中） | 是 | 是（`current == TaskId`） | **否**（`questState` 返回 2，`State=3` 不满足） | 旧实现比官方宽；现行与条件组原文一致 |
| 3 Finish（完成） | 是 | 是（`hasFinished`） | 是 | ✓ |
| 4 Delete | 是 | 仅当仍在 `finished` 里 | 仅当仍在 `finished` 里 | ✓（进 `finished` 的前置是 3） |


**26935 的语义**：客户端用 `Muv` 把 `Target<=Progress` 的最大 `Target` 当当前奖牌，奖牌列表
也用同一比较标完成，故服务端只需给**原始 Progress**。`NewTowerParam` 把
`ActivityId→{SeasonId,CycleId}`；每个 cycle 两条 `NewTowerLevel`（`Diff=0` 试炼、`Diff=1` 无尽），
而 `NewTowerMedal` 的 `Target` 恰等于**无尽行**的 `ScoreLevelRule` 值（`12000..58000`），
所以 cycle 组的 Progress = 该无尽关卡最高分（`grp_nt_score`，按 `NewTowerLevel.Id` 存）。

**Group 5/6（`CycleId=0`）的语义（独立复核推翻了我最初的做法）**：这两组是赛季级奖牌，
Target 是 **7 和 13**。我最初按「本季有多少个 cycle 组达到顶级」计，但 Season 2 只有
4 个 cycle 组，Progress 永远到不了 7/13 —— 复核者指出这会让赛季奖牌长期显示未达成。
查 `NewTowerSeasonAward` 发现 `(SeasonId=2, CycleId=0)` 恰好 **13 行**，`Index` 为 4..16
（是全局奖励索引，不是从 1 起的档位），且该表**没有 Score 字段**，所以无法从分数推出档位。
因此实现改为：Progress = **按 Index 升序已领取的档数**（`grp_nt_task` 以 award `Id` 为键），
在奖牌 Target 处封顶。离线核对（`sim_26935c.py`）：领取前 0/1/3/7/12/13 档分别得到
0/1/3/7/12/13，Group 5 在 7 封顶、Group 6 在 13 封顶，与 Target 语义一致。
Season 1 虽也有 9 行 `CycleId=0`，但没有奖牌组对应 `(season1, cycle0)`，属未使用配置。

**其余刻意选择**：若某奖牌的 `(SeasonId, CycleId)` 在 `NewTowerParam` 里找不到对应
`ActivityId`，该组 Progress **直接给 0，不回退到「任一 `NewTowerClimbing` 活动」**——否则会用
别的活动的进度键读出串数据。表缺行本身就是配置缺口，给 0 是诚实的。

**`Mav.i4m` 的单位是秒，不是毫秒**（自查时发现并已修）。客户端 `WheelTowerMedalDetailView`
把 `i4m` 交给 `TimeUtil.DateFormat4String`，其实现是
`new Date(t * TimeUtil.InverseMillisecond)`，而 `TimeUtil.InverseMillisecond = 1e3`，
即入参按秒乘 1000 得毫秒。第一版实现误用 `Clock.real.now(io).toMilliseconds()`，
会让完成时间显示成 1970 年；已改为 `.toSeconds()`。

**已知限制（不掩盖）**：`26935` 的分数来源 `activity_heavy_h2.newTowerSetScore` **至今没有
调用者**——即 16212 `TryOverrideLevelRecord` 的写入路径尚未接线。所以现阶段 Progress 读出
为 0：这比旧的 fallback（清空勋章映射、并因 `await` 永不成交而卡住 `RequestMedalInfo`）
正确，但**在 16212 接线前，奖牌不会因真实成绩前进**。该接线是下一步独立工作。

**这条接线的真正入口不是 16212，而是 23657 推送**（调研结论，免得后人重复查）：
`16212 TryOverrideLevelRecord` 的请求体只有 `xif{gG_@1 levelId}`，**不带分数**；
客户端所有发送类（`hrf/orf/xif/kif/knC/Fif/NnC/Utp`）也都不带分数。分数只有一条来源：
`23657 → client Uif`（`emf@10 最高分`、`gG_@11 关卡`、`F12 SMs`、`trf@6` 等），
`WheelTowerData.OnAddNewRecord` 用 `r.SMs=e.emf; r.zdf<e.emf && (r.zdf=e.emf)` 落盘，
而 `zdf` 正是 26935 奖牌 Progress 读的值。服务端**已有完整契约**
`Act23657Notify{F2 erf, F3 Zdf, F4 tmf, F5 imf, F6 trf[], F9 KnC[], F10 emf, F11 gG_, F12 SMs, F13 Yma}`
（aki 字段号与客户端 `Uif` 逐一对应），且 `NewTowerLevel.InstId`（107700001/107700002）
在服务端**零引用**——即没有轮塔副本结算。所以下一步是实现轮塔结算并 push 23657，
届时 `newTowerSetScore` 写 `grp_nt_score`，26935 自动出分。

另一处刻意的保守选择：若某奖牌的 `(SeasonId, CycleId)` 在 `NewTowerParam` 里找不到对应
`ActivityId`，该组 Progress **直接给 0，不回退到「任一 `NewTowerClimbing` 活动」**——否则会用
别的活动的进度键读出串数据。表缺行本身就是配置缺口，给 0 是诚实的。

顺带查出的 proto 映射缺陷（与本次两条无关，另行登记）：
`aki_generated.zig` 把 `Act16212Response` 的 `msg_id` 写成 **15315**（客户端 15315 是 `Dif`），
并把真正的 25854（客户端 `Bif`：`ErrorCode@11` + 关卡记录 `@15`）挂在 `Act19524Response` 名下。
`Act16212Response` 的 pb 体只有 `ErrorCode@3`，与客户端 `Bif` 结构不符。

**「已声明」的正确判据 = ctor 初始化 ∪ decode ∪ encode，三者任一即算声明。**
我第一版把 decode body 当唯一来源，`Jg1` 这类「服务端从不发送所以 decode 从不赋值、
但 ctor 硬编码 `[]`」的字段就成了假「未声明」，直接导致 16151 误判为真害。
按正确判据重跑（`declared_fields_full.py`）：**全表 0 条未声明属性。**
`error_field` 是否恰好等于该字段号无所谓——声明的标量默认值就是 0。

**维护须知（`lookup` 是二分查找）**：`activity_fallback.entries` **必须保持 `req` 严格升序**，
否则 `lookup` 会静默查不到那条。当前 **334 条**已实测严格升序、零乱序。
`error_field == 0` 是**哨兵值**（不是合法字段号 ⇒ 回真空 body），**新增行一律不许再写 0**：
空 body 在客户端解码成 ctor 默认值，凡回调会读错误码的都要一个真 tag。

**2026-12-22 第二轮：`failure` 维度（334 条 = 205 旧 + 17 安全成功 + 112 显式失败）**

`64`→`362` 记那条教训的反面同样成立：给「成功分支会干活」的请求回 `ErrorCode=0`，
比不回包更糟——它会写本地模型、弹奖励界面、推进剧情流、或让 `await` 拿到伪造数据。
所以 `Entry` 新增 `failure: bool`（默认 `false`）：

| `failure` | 写出的 payload | 客户端行为 |
|---|---|---|
| `false` | `<error_field><<3\|0, 0`（`KRs`） | 走成功分支；**只准给已验证无副作用的 id** |
| `true` | `<error_field><<3\|0, 3`（`UnKnownError`） | 走错误分支（提示 + 不发奖励），不推进任何流程 |

**这 17 条安全成功**（成功分支只比较错误码或忽略回包，六批独立核验）：17532、18165、18878、20035、20901、22339、24437、24473、24725、24963、25094、25491、25936、26102、27648、27870、29745。

**这 112 条显式失败**（成功分支被读源码证实会改状态/发奖励/推流程）：
15075、15137、15153、15228、15919、16004、16084、16354、16464、16704、16785、16826、17106、17171、17207、17260、
17342、17346、17381、17484、17548、17570、17782、17883、18032、18045、18057、18528、19323、19523、19759、19883、
19973、20021、20091、20242、20363、20628、20726、21015、21214、21336、21375、21491、21590、21703、21848、21849、
21940、22052、22106、22401、22469、22709、22870、22887、22894、22989、23316、23395、23511、23634、23765、23884、
23886、23899、23965、24085、24316、24371、24513、24800、24889、25127、25131、25144、25405、25409、25581、25690、
26186、26265、26293、26427、26576、26615、26801、26852、27109、27218、27225、27262、27298、27581、27693、27855、
28074、28130、28324、28370、28705、29084、29110、29130、29178、29239、29328、29578、29582、29714、29727、29956；
其中 17883/24513/29956 属平台分支（PC 下惰性，仍按失败处理）。
完整、逐条带 tag 的机器可读清单是 `tests/regression.zig` 里
`test "requests whose success branch acts get an explicit failure"`（112 条 pin，**由
`_logforensics/gen_regress_block.py` 从核验数据生成，不要手改**）。

**为什么这批之前「没有 handler 也没 fallback」**：它们的**响应类服务端压根没声明**。
客户端 `NetDefine.messageDefine` 有 **3945** 个消息 id，服务端 `aki_generated.zig` 只声明
**2410** 个（缺 1544）。`respondRaw` 只拼裸字节、不查表，所以发得出去；但这也意味着
**新的回包类型要能进 `pb_desc` 才有编解码与断言能力**。本轮已按客户端 `Protocol.js` 的
decode 语法机械生成并拼进 `proto/src/pb.zig` / `proto/src/aki_generated.zig`
（标记块 `// --- generated: missing protocol messages ...`，由 `_logforensics/gen_proto.py`
+ `splice_proto.py` 生成，**重跑前先 `ast-check` 两个文件**）。生成的 128 个响应类正好覆盖
本轮 112 条失败行 + 17 条成功行所需的全部 wire 类（含传递引用的子消息）。

**分流判据（复用前必读）**：不要用「正则看回调里出现了哪些字段」自动判安全。
205 条旧表让我用同一分类器标了「safe」，六批人工复核把其中 112/129 判成会改状态——分类器
**对深嵌套成功分支（`if/e&&(x!==KRs?(tip):ModelFn(...))`）和「返回值被上层消费」两类系统性漏判**。
判安全的唯一可接受证据是**逐条把成功分支读完**（见 `tests/regression.zig` 的两组 pin）。


三条回归锁在 **`handoff1220/tests/regression.zig`**（注意：不在 `deploy1220/tests/` 里，
那里只有 `reward_consistency.zig`）：

| 行 | 测试 | 锁住的风险 |
|---|---|---|
| L125 | `expect(Fallback.entries[i-1].req < Fallback.entries[i].req)` | 严格升序（`lookup` 二分查找的前提） |
| L146 | `expect(Fallback.lookup(id) != null)`（38 个 A 类 id） | 每条都可查 |
| L171 | `test "no fallback entry is shadowed by a real handler"` | 零死条目 |

**注意 `verify.py` 的语义**（`handoff1220/verify.py` 全文读原文确认）：

| 行 | 行为 |
|---|---|
| `:22` | `copytree(--src/<m>/src, wd/<m>/src)` —— 拷的是 **`--src` 的源码** |
| `:26` | 把 `handoff1220/tests/*.zig` 拷进**临时副本**的 `gamesv/src` |
| `:27-29` | 往**临时副本**的 `quest_runner.zig` / `fsm.zig` 尾部追加 `.inc` |
| `:35-37` | regression 分支把**临时副本**的 `const MessageId` 改成 `pub const` |
| `:41` | `--test-no-exec` 只表示 zig **不自动运行**产物，不是不生成 |
| `:50-56` | 给 exe 打 PE 栈大小补丁（**正因为要执行它**才有意义） |
| `:57` | `subprocess.call([str(exe)], cwd=suite)` —— **真的执行了测试** |

所以：传 `--src D:\mingchao\deploy-tools\deploy1220` 时，**被校验的源码就是 deploy1220 的**，
只有测试文件来自 handoff1220，且所有改写都只发生在临时副本上、不碰原文件。

**测试是真的在本机执行的，不是「只编译」。** `:41` 的两个分支不同：

```
check 分支 : -target x86_64-linux -mcpu baseline -fno-emit-bin   ← 只做语义检查，不产码
测试分支   : -fno-llvm --test-no-exec -femit-bin=<exe>            ← 不指定 target = 本机 Windows
```

`--test-no-exec` 只表示 **zig 自己不调用它**（因为后面要打栈补丁），
`:50-56` 给 exe 改 PE `SizeOfStackReserve` 为 128 MB，`:57` 再
`subprocess.call([str(exe)], cwd=suite)` 真正执行 —— 栈补丁的存在本身就证明要运行。
我曾一度怀疑「测试从未执行」，读 `:41`/`:50-56`/`:57` 后确认**测的是运行期行为**。

**另外 `:35-37` 的 `MessageId` 补丁现在已是 no-op**：源码里 `MessageId` 本来就是 `pub const`
（我为 `hasHandler` 回归锁改的），所以那行 replace 匹配不到任何字节（`check_verify_patch.py` 验证）。
留着无害，但以后若把 `MessageId` 退回 `const`，这条补丁会重新生效。

同理 `9+1` 的算错与 `26399` 的误疑，都源于同一个坏习惯——
**先相信自己的解析结果，再去找源码确认**，顺序反了。
「删条目 vs 保持现状」仍是产品决策；真正的解法是给这 3 个 RPC 补真实实现。

### 5.5a5 自动扫客户端回调的方法论教训（重要）

要把全表裁决机械化，我写了**四版**扫描器，前三版**全部不可靠**：

| 版本 | 失败方式 |
|---|---|
| v1 固定 1600 字符窗口 | 把**下一个方法**里的比较算到本条 |
| v2 `enclosing_fn` 括号回溯 | 从最近的 `{` 起算，第一次回溯就命中自身 → 返回空 span，**所有 CallAsync 全部误判为"无比较"** |
| v3 多别名正则 | 贪婪回溯让 `Proto_ErrorCode.KRs` 的前半段被匹配；`?` 前缀让 Q4n 分支整体失配 |
| v4 朴素取点号链末段 | **校准 38/38 全错**，把 `ControllerHolder`/`KscLog` 当成属性名 |

**唯一有效的做法**：先用手工核对过的 38 条 A 类做**校准集**，
只有能 38/38 重现的扫描器才允许跑全表。v5（`scan_calibrated.py`）
满足这个条件：

```
窗口 = 从调用点到【下一个 Call/CallAsync、下一个 static、下一个 };】的最早者
比较形态必须显式列出：x.P!==Q4n.KRs / x.P=== / )?.Q4n=== / CheckErrorCode(两参、三参)
```

校准 `reproduced 38 / missed 0 / wrong 0`，再跑全表。

**结论：任何对这批压缩 JS 的正则判据，必须先用已知答案校准；不校准则结果不可用。**
我前三次直接采信未校准的扫描结果，代价是数小时和一批错误中间结论。

**教训（19651 的判法）**：`e&&e.Q4n!==KRs&&OpenTip(...),SetInsDifficult(...),Emit(...)`
这种逗号表达式里，**`&&` 链只管住 OpenTip，后面的语句无条件执行**。所以凡回调体里
`&&` 之后还有逗号分隔的**其他语句**，就一定是 B 类（成功与否都会产生副作用），
无论 ErrorCode 字段填得对不对都不该在这张表里。复查口径：

```
把回调体按顶层逗号切开；若 OpenErrorCodeTipView 所在的那一段之外还有语句
（Set/SetCurrent/Emit/Model.*/Net.Call/Load*），就是 B 类。
```

### 5.5b 表里**动手前就存在**的 56 个非-ErrorCode 条目（未处理，需产品决策）

`activity_fallback.entries` 有 338 条，其中 300 条早于 A 类工作。1号 全表复核发现
**16 条回调根本不比较 ErrorCode**，而是解引用业务字段：

```
16269 16804 18398 19901 19998 20090 20217 20486 22854
23667 24629 24785 25368 26292 26525 28535
```

回调原文（代表性）：

```js
// 20217 MoonChasing：空包写 undefined 进模型
Net_1.Net.CallAsync(20217,e); e&&ModelManager_1.ModelManager.MoonChasingBusinessModel.SetAllEditTeamData(e.eOs)
// 24785 CumulativeShop：先 clear 再解引用 e.Vm1.cMs（TypeError）
Net_1.Net.Call(24785,e,e=>{var t=this.GetCumulativeShopData(),o=(t.TaskDataMap.clear(),t.TaskTabMap.clear(),e.Vm1.cMs),...})
// 23667 SurvivorsRogue：r=r.ekd 后解引用 r.gG_（TypeError）
Net_1.Net.CallAsync(23667,r); return r&&(r=r.ekd)&&(e.LevelId=r.gG_,...)
// 20486 / 22854 FarmGold / Mowing：e||LeaveInstanceDungeonRequest() —— 空对象 truthy，
//                    但若返回严格 falsy 会整队退出副本
```

它们的统一问题：**空 payload 不是「读 undefined 还能跑」**，而是抛异常或写坏本地镜像。
`16269/18398/19998/20090/20486/22854/25368/16804` 这几条要么只 `!!e` / `e?.(...)`
要么完全不看返回值，空包影响小；`20217/26292/28535/24785/23667/19901` 会抛异常或写模型。

> 下面的"服务器本来就没有"这一前提，对其中 12 条**已不成立**——它们后来补上了真 handler
> （见 §5.5a3）。保留原文是为了记录当时的推理，结论以下文"更新"一段为准。

**为什么没有在本轮改**：改法不是换字段（这些回调要的是业务数据，服务器本来就没有），
而是二选一：

- **删掉条目** → 回到 `HandlerNotFound` = 无响应。客户端 `Net.qX` 对不在
  `InitCanTimerOutMessage` 白名单里的 id 只打日志不注册超时（原文
  `该协议未配置可超时`），所以无响应不会卡超时，只是该 rpc 永不 resolve。
- **保持现状** → 弹一次错误或抛异常。

两者都不是「修好」，而是选择哪种失败形态。这 16 个 id 属于
`MoonChasing / CumulativeShop / SurvivorsRogue / Giant / FarmGold / Mowing / Fishing`
等活动模块 —— 活动本体在服务器侧大多没建模（见 §5.2），所以**让它们无响应还是
假响应，是产品决策，需要用户定**。

本轮只处理了**明确有害且能证明有害**的 4 条 A 类，未动这 16 条。审计过程：
`gather_16.py` / `probe_16_unknown.py`。

**更新（§5.5a3 之后）**：这 20 个里的 12 个已随死条目清理删除——它们的真 handler
已存在，回包里带的是服务器真实数据，不存在"假成功"：
`16269 16804 18398 19998 20090 20486 21304 22854 24629 24785 26525 27736`。
剩下 **8 条仍 LIVE**，仍是产品决策：`19901 20217 23667 25368 25588 26292 28535 18463`。
其中真正会产生数据破坏或抛异常的是 `20217`（编队全标非自有）、`26292` `28535`
（空表写回），另加 `26935`（不在本节这组，见 §5.5c）。`24785` 已因真 handler
存在且回包是真实 `buildConsumptiveVm1` 数据而不再是问题。

### 5.5c 非-ErrorCode 条目的逐条裁决（源码级，2026-12-21 最终版）

> **本节是 337 条时期的口径，已被 §5.5a4 取代。** 差异摘要：
> 表中 12 条随后作为死条目删除；`26399` 经复核比较 `Q4n@3`，属 ErrorCode 组；
> `26292/28535` 改判为「无本地破坏」；`16151` 经复核为无害。
> **本节仅作推理过程留档**；当前条目数以 §5.5a4 与 `activity_fallback.zig` 为准（212 条）。

**判定的基础是客户端生成的构造函数**：每个类的 `create` 都初始化了所有已声明字段，
所以**空 payload 解出来不是「字段缺失」**：

```
标量   -> 0        repeated -> []        message -> void 0
```

这一条推翻了我先前「字段缺失即抛异常」的假设 —— `KBd.ekd` 默认 `void 0` 会让整条
`&&` 链短路（不抛），`lDd.IDd` 默认 `{}` 会让 `Object.keys({})` 得到空数组（不抛）。
1号 指出这点后我用 `verify_ctor_defaults.py` 直接读构造函数原文确认。

表里共 **21 条**非-ErrorCode 条目（不是 16：另有 18463 / 25588 / 21304 / 26399 边界情况，
26399 经复核其实**比较**了 Q4n，已剔除）。

**无害 16 条 —— 保留：**

| req | 依据 |
|---|---|
| 16269 | `e=>{o?.(!!e)}` 只取 truthiness |
| 18398 / 27736 | 空回调 |
| 16804 | `CallAsync(16804,r)` 无 `.then`，回包从不读取 |
| 19998 | `void 0!==e` 对已解码对象为 false，体不执行 |
| 20486 / 22854 | `e\|\|Leave()`，解码对象 truthy，分支不执行 |
| 20090 | `SetGotRewardIds(t.JeS)` 只存值 |
| 25368 | 回调无参数 |
| 25588 | 只做字段读取 |
| 21304 | `for(const n of e.BVN)` 遍历空数组，随后一次 UI Emit |
| 18463 | `UpdateSeasonTaskList([])` 遍历空数组 |
| 23667 | `KBd.ekd=void 0` ⇒ `r&&(r=r.ekd)&&(…)` **短路，不抛** |
| 19901 | `lDd.IDd={}` ⇒ `Object.keys({})` 为空，循环不跑 |
| 24629 / 26525 | `wky/sby.cby=void 0` ⇒ 守卫块跳过，只 `n?.(t)` |

**有害 5 条 —— 建议删除（回 `HandlerNotFound` = 真无响应）：**

| req | 类默认值 | 实际后果 | 现状 |
|---|---|---|---|
| 24785 | `RM1.Vm1=void 0` | 原判：`e.Vm1.cMs` 抛 TypeError + 先 `TaskDataMap.clear()` | **已解除**：真 handler `onAct24785Request` 回 `ErrorCode=.Success` + 真实 `buildConsumptiveVm1` 数据，条目已删（§5.5a3） |
| 20217 | `nfs.eOs=[]` | `SetAllEditTeamData` 首句 `for(…)t.IsOwn=!1` 在循环**之前**无条件执行 → 所有编队标成非自有 | **真害**，待产品决策 |
| 26935 | `vav.yav=[]` | `ParseMedalInfos` 先 `this.vuv.clear()` → 抹掉玩家本地勋章映射 | **真害**，待产品决策 |
| 26292 | `lfs.tOs=[]` | **改判：无本地破坏**。`SetAllBuildingData` 只对每个元素 `JOe.get(e.W6n)` 赋值，`[]` 零次循环；仅一次 UI Emit | 可保留 |
| 28535 | `rfs.ZGs=[]` | **已改判并已修复**：`Qke` **不是** config 预填的（`OnInit` 只填 `Xke`），空回复 ⇒ `GetDelegationData(id)` 恒 `undefined` ⇒ `BusinessMainView` 打「无效委托Id」且详情面板永不打开。见 §5.5a8 | **已换成真 handler** |

> 本节是**早期（337 条时）**的判断，已被 §5.5a4 的逐条源码签收取代。
> 差异：`24785` 因真 handler 存在而解除；`26292` 从「假成功」改判为
> 「无本地破坏」；`28535` 进一步查实为**有破坏**并已实现（§5.5a8）；
> `16151` 经复核判**无害**（ctor 硬编码 `Jg1=[]`）。
> 以 §5.5a4 为准。

**为什么没在本轮删**：删掉 → 该 rpc 永不 resolve（客户端 `Net.qX` 对不在白名单的 id
只打 `该协议未配置可超时`、不注册超时）；不删 → 上述破坏。两者都不是修好，
**是「哪种失败更好」的取舍，属产品决策**。已核实 `Connection.zig:459` 的
`HandlerNotFound` 分支对服务器无类型的 id 是 no-op（`request_response_table` 查不到 → 不回包）。

### 5.5d 跑测试时的 suite 陷阱（2026-12-21 踩到）

- `handoff1220/suite/assets/StoryPlan.json` = `C698AF4D`（**修复后**，与线上部署逐字节一致）→ 这是跑测试该用的。
- `storyplan_gen/suite_input/assets/StoryPlan.json` = `6075CD9B`（**修复前的冻结输入**，是重算的原料，
  **不是**用来跑测试的）。

用后者跑 `combat_probe` 会在 `expected 2514, found 8`（`q=168800009 n=141`）失败——
这不是代码 bug，是 suite 选错。`verify.py` 必须传 `--suite D:\mingchao\deploy-tools\handoff1220\suite`。

### 5.6 为什么 B 类没有做

351 里除 A 类外都属 B：回调成功分支会读取服务端数据或触发服务端本该完成的状态变更。
补它们需要**真正实现该功能**，不是补一个协议类型。HonamiStory / RecallQuest 连表都没加载，
更是要建活动本体——这是产品决策。

### 5.5a7 轮塔（WheelTower）结算链路：已修的与无法修的（2026-12-21）

#### 已修：`$ah.orf`（客户端 → 服务端的关卡 id 通道）

轮塔两个副本 107700001（试炼）/ 107700002（无尽）都是 `InstSubType 47`，
**全表只有这 2 行是 47**（`InstanceDungeon.json` 2065 行核对过），所以
`InstId` 无法区分关卡行——九个 cycle × 两种模式全靠 `$ah.orf` 携带的
`NewTowerLevel.Id` 区分。

客户端发送路径（`WheelTowerController.RequestChallenge`）：

```js
var n = new Protocol.hrf;
n.gG_ = e; n.c5n = o; n.$As = r; n.Jif = [...队伍...];
o = new Protocol.orf, o.K4s = n;
ModelManager.InstanceDungeonModel.InstanceEnterContentText.orf = o;
ControllerHolder.InstanceDungeonController.PrewarTeamFightRequest(r.InstId, a)
```

`PrewarTeamFightRequest` 把 `InstanceEnterContentText` 序列化成
`InstancePrewarEnterRequest.Sah`。`$ah` 是 36 成员 oneof（`orf` 在 **field 19**，
`orf{K4s@1:hrf}`，`hrf{gG_关卡id@1, c5n轮次@2, $As buff@3, Jif队伍@4}`）。

服务端原本只声明了 2/36 个成员（`iY_@9` Babel、`p8p@28` CyberPunk），
`orf` 被 `skipType` 静默丢弃。**已补**：

| 文件 | 改动 |
|---|---|
| `proto/src/pb.zig` | `Sah.orf: ?orf = null`（wire19）+ 新增 `pub const orf = struct { K4s: ?ActPb_hrf = null }` |
| `proto/src/aki_generated.zig` | `Sah.orf_field_number = 19` + `pub const orf = struct { K4s_field_number = 1 }` |
| `PlayerDungeonComponent.zig` | 新增 `wheel_level_id/wheel_round/wheel_started_sec/wheel_result_sent` + `clearWheelRun`/`beginWheelRun`（**不复用 `tower_*`，那是巴别塔**） |
| `dungeon.zig` | `onInstPrewarEnterRequest` 的 Sah 分支读 `orf.K4s` → `beginWheelRun`；`enterInstance` 里 `InstSubType != 47 → clearWheelRun()` |

验证：`verify.py check` 3 入口通过，全套 64/64、19/19、64/64、31/31、31/31 绿。

#### 无法修：分数本身（数据缺口，非代码缺口）

穷尽核对后确认 **客户端从不上报分数**：

- 轮塔模块 111 个文件，全部上行 Net id 共 **11 个**：
  `16212/16812/17540/18463/19524/23165/23587/23758/24038/26245/26935`。
  - `16212`(`xif`) 只有 `gG_` 关卡 id；`16812`(`Oif`) 是**空包**；
    `23758`(`Xfd`) 只有 `gG_`；其余是赛季任务/奖牌/回顾查询。
  - **没有任何一个带分数。**
- 分数只在 **服务端 → 客户端** 方向出现：`23657` 的 `Uif`，其中
  `emf@10` 是累计总分（`WheelTowerData.OnAddNewRecord` 写
  `r.SMs=e.emf, r.zdf<e.emf&&(r.zdf=e.emf)`，26935 读的正是 `zdf`）。
- **没有任何表定义公式**：
  - `NewTowerScoreLevel` 只有 `Id/Level(B..SSS)` + 配色，无阈值；
  - `NewTowerScoreReward` 只有 `Id/Level/Index/DropId`，是奖励档位；
  - `NewTowerLevel.ScoreLevelRule` 是 `{档位: 阈值}`，是判定标准不是计算式。
- `NewTowerWave.KillScore` 是唯一分数字段，但**只有 4 个无尽 level 非零**：
  Level 12/14/16/18 各 3 个 Wave × 1000 = **合计 3000**；
  其余 14 个 level 全 0。而奖牌最低 Target 是 **12000**（最高 58000）。
  差距 4 倍 ⇒ 分数不可能只来自击杀。
- 最近同类玩法巴别塔（`tower.zig`）**无任何 score 计算**，是楼层/编队玩法，无可复用公式。

**结论**：`26935` 的 Progress 依赖 `grp_nt_score`，而 `newTowerSetScore` 至今
无合法调用者。`wheel_tower.zig:buildMedalEntries` 在前者写入前正确报告 0——
这优于旧 fallback（不抹本地勋章、不卡 `RequestMedalInfo`），但奖牌不会前进。

**若将来要接线**，唯一有据可依的下界是
`NewTowerWave.KillScore` 按已清轮次求和（上限 3000）。那仍达不到任何奖牌档位，
所以只能作为「有数据依据但语义不完整」的过渡实现，**不可冒充原版公式**。

#### 顺带核实：16212 的响应 id 不致命

`aki_generated.zig` 把 `Act16212Response` 编成 `msg_id=15315`（客户端
15315 是 `Dif{Q4n@3}`），而 25854 是 `Bif{Q4n@11, dM_:nrf@15}`、现挂在
`Act19524Response` 名下。

**不影响 16212 本身**：客户端 `Net.JX` 按 **rpc_id** 命中 pending（服务端
`handlers.zig:255/276` 原样回传请求的 rpc_id），再用**回包自己的 messageId**
解码。`Dif.Q4n@3` 与 `Act16212Response` 的 pb 体逐字段一致，而
`TryOverrideLevelRecord` 只比 `Q4n`、不读 `dM_` ⇒ 16212 能正常解出并判成功。

真正的语义偏差是「本该回 `Bif` 带关卡记录，实际回 `Dif` 只有错误码」，
`nrf.SMs/zdf` 不会经 16212 下发。这在分数链路接好之前无实际影响。

#### 顺带核实：fallback 全表 217 条 resp id 全部有效

用校准过的提取器（6 个已知类 `Dif/Bif/Uif/nfs/vav/Mav` 逐字段重现后才跑全表）：

- **A：217 条 `resp` 全部存在于客户端 `NetDefine.messageDefine` 且属于
  `ResponseMessageIds`** → 0 违反。
  （注意：类名可含 `$`（`$Yg`/`$2u`/`$w0`/`$x1`/`$dv`），正则必须用 `[\w$]+`，
  否则会造出 5 条「id 不存在」假阳性。）
- **B：非零 `error_field` 全部确实在该响应类的 encode 体里** → 0 违反。
  `ef=0` 的 22 条是「发空包」（`handlers.zig:263` 对 0 不写字节），
  对应的响应类构造函数会把回调比较的字段初始化为 `0` ⇒ 仍走成功分支；
  20/22 已逐类核对 ctor（另 2 条 `19901/23667` 是此前已签收的无害项）。
- 遍历时用 `\d+(?:e\d+)?` 解析 id 表，否则 `27e3` 会被截成 `27`。

脚本：`verdict_fallback_table.py`。


## 6 已并入的 13 个（1号 交付，已验收）

`proto/src/aki_generated.zig` +141 行、`proto/src/pb.zig` +196 行、`handlers.zig` +1 个 import、
新增 `gamesv/src/network/handlers/bt_extra.zig`。三处都是**纯追加、零删除**（difflib 校验）。
13 个响应 id 在 deploy1220 里**零占用**，不会撞号。

实际生效的子集（1号 自己的核对，我同意）：

| 消息 | 处理 | 是否真有触发点 |
|---|---|---|
| 17328 SubmitWalkingPatternNode | 走 `quest_runner.submitNode` 真提交 | ✅ 是 |
| 19327 BehaviorTreeSetTimer | 确认（服务端用 `StoryPlan.Step.timer`） | ✅ 是 |
| 29936 SubmitFailedNode | 同 submitNode | ❌ `failed_condition` 在 3311 步里 0 次 |
| 18051 BehaviorTreeGiveUp | `ErrTreeNotFailedNode` | ❌ 同上 |
| 15909 / 27089 潜行 | `Success`（无潜行系统） | ❌ 同上 |
| 其余 7 个 | 各自的错误码 / 确认 | 无状态机支撑 |

## 6a fallback 表的「空包」与「假成功」两类真缺陷（2026-12-22）

原先给 `activity_fallback` 写的注释是「每条只在成功分支无状态变化时收录」。本轮把这条判断
重新做了一遍，**按客户端真实代码而不是别名表**，结果推翻了其中一类：

### (1) 16 条 `error_field = 0` 的条目是**每次必错**

`handlers.zig:263` 对 `error_field == 0` 不写任何字节。客户端解码出来的错误码字段因此是
`undefined`，而回调写的是 `reply.G9n !== KRs(0)` —— `undefined !== 0` 恒为真，于是**每次调用**
都弹错误码提示、跳过成功分支。必须写明该类真实持有错误码的 tag：

| req | resp | 类 | 字段 | 旧 tag | 新 tag |
|---|---|---|---|---|---|
| 16129 | 15011 | ZRv | G9n | 0 | **4** |
| 16654 | 29813 | Ibf | Cvs | 0 | **15**（后改为真实 handler，见 §6b） |
| 17323 | 24240 | Mbd | G9n | 0 | **2** |
| 17619 | 20918 | cfg | G9n | 0 | **15** |
| 17854 | 19481 | okg | Cvs | 0 | **1** |
| 19347 | 16828 | bAC | G9n | 0 | **2** |
| 19978 | 24428 | LTd | G9n | 0 | **3** |
| 20771 | 22634 | eug | G9n | 0 | **4** |
| 21389 | 25998 | Znf | G9n | 0 | **8** |
| 23709 | 21377 | RAC | G9n | 0 | **9** |
| 24192 | 17452 | ffg | G9n | 0 | **13** |
| 24520 | 18661 | h_g | G9n | 0 | **7** |
| 27245 | 26566 | jGf | Cvs | 0 | **1**（后改为真实 handler，见 §6b） |
| 27247 | 19632 | _fg | G9n | 0 | **12** |
| 27513 | 18127 | RTd | G9n | 0 | **3** |
| 28159 | 23962 | DAd | G9n | 0 | **4** |

另 4 条零 tag（18463/19901/23667/25588）的响应类**本身没有错误码字段**（Dtp/lDd/k0c/KBd），
回调也只解引用业务字段，所以保持空包正确——这一类不是缺陷。

同一次复核还把**全部 189 条非零 tag** 逐条对照解码器验了一遍：**0 条错误**（脚本见下）。

### (2) 47 条「假成功但客户端读业务字段」的判定必须排除变量遮蔽

旧扫描器把 `e?.Q4n===KRs && ((e = ModelManager…ActivityData) && (…e.X…))` 里**局部模型**的
`e.X` 当成了回包字段。RhythmShip 23553 / 24911 就是这种误报（`e.CurrentRole = t` 用的是请求
参数）。加「参数在箭头体内被重新赋值 → 只统计赋值前出现的字段」后，真业务读从 55 降到 47，
再降到 **37**（16654/27245 修成真 handler 后又少 2 条）。

结论：`fallback` 表里**已经没有「必须立刻修」的条目**；余下 37 条都是「需要一整套子系统」的
小游戏（FloroRanch 会话、PhantomArena 牌组、SurvivorsRogue、GuessJoker、Roverlike）。

脚本：

```
python -I D:\mingchao\_logforensics\fallback_error_field_names.py   # 逐条解析真实错误码字段名
python -I D:\mingchao\_logforensics\fallback_authoritative.py       # 真业务读分类（含遮蔽规则）
```

解码器有两种写法，都要认：`case N:n.f=t.int32()`（大消息）与 `i>>>3==N?n.f=t.int32()`（小消息）。
只看 `switch` 会把 189 条里的近一半误判为「无字段」。

## 6b Regress 试用角色两 RPC 改真实实现（16654 / 27245）

客户端 `ActivityRegressController` 的这两条回调都要 **角色数据本体**：

- 27245 `HGf{_pf:slot}` → `jGf{Cvs@1, Awf@2, Q6n@8, Pwf@11, l_g(J6n RoleInfo)@10}`，
  回调 `TrialRoleModel.SetCurUseTrialRole(e.Q6n, e.l_g)`；
- 16654 `Ebf{_pf:slot}` → `Ibf{Cvs@15, Q6n@12, l_g@11}`，回调
  `this.aNf(e.Q6n, e.l_g)` = `SetGroupTrialRoleId` + `SetCurUseTrialRole`。

`TrialRoleModel.SetCurUseTrialRole` 只在该 RoleInfo 实参存在时才生效，所以「只回错误码」会让
编队界面停在旧选择上。实现：

- 槽位语义：请求带的是 `RegressTrialRole.Id`（槽），不是 `TrialRoleInfo` 行。
  `RegressTrialRole{TrialRoleGroupId}` → `TrialRoleInfo` 同组 7 行（WorldLevel 1..7，
  等级 20/40/50/60/70/80/90）。
- 选行：`regressTrialRowFor` 取「WorldLevel ≤ 玩家 `origin_world_level` 的最高行」，
  否则世界等级 1 的玩家会拿到 90 级替身。
- 解锁：槽自身的 `ConditionGroup`（数据里是 `CheckOriginWorldLevel 1..5`），
  走既有 `condition_eval.evaluateGroup`。
- 16654 再往上抬一档，到顶回 `NewPlayerSupportWorldLvErr`。
- 存档复用 `simple_activity2` 既有槽位：`group_trial_active`（组→行）、
  `group_support_cur_role`（活动→槽）。`buildRegress` 原先写死 `CurUseTrialRoleId = 0` /
  `CurUseRoleInfo = null`，现改为读回存档，因此选择能跨登录保持。

两条 fallback 条目已删（207 条），并加进回归锁。测试：`verify.py regress_trial`（4 项，含
`Act16654Request.msg_id == 16654` / `Act16654Response.msg_id == 29813` 与真实资产上的世界等级
选行、存档往返）。`verify.py regression` 65/65。

## 6b2 Regress 战令买等级（25368）改真实实现（2026-12-22）

`25368 $Of{F2=级数}` → `25492 WOf{Q4n@11, jOf@13}`，回调是
`Net.Call(25368, r, () => Emit(RecallActivityInfoUpdate))`——**不读回包**，所以它一直
被当成「无害 fallback」。真正的问题是：原来的空包成功**一分钱不扣却把等级标成买了**。

客户端契约（源码逐条核对）：

| 量 | 来源 | 值 |
|---|---|---|
| 战令积分 | 背包**普通物品 20**（`GetCurLevelProgressData` → `GetCommonItemCount(20)`） | — |
| 等级 | `GetRegressBonusRewardConfigList(grade)` 按 NeedScore 升序，`GetLevelByScore` 数够得着的档 | Grade1: **34 档**、首档 100；Grade2: **36 档**、首档 50 |
| 一步价格 | `RegressDisposableReward{Id=105000001}` 的 `BuyLvConsumeItem × BuyLvConsumeNum` | 物品 **3**(cash_coin) × **100** |

实现（`activity_heavy_h2.zig`）：

- `regressBpLevel(assets, grade, score)` / `regressScoreForLevel` / `regressBpMaxLevel`：
  按**Grade 过滤**、NeedScore 升序走梯子（两套梯子首档不同，忽略 Grade 会算错）。
- `regressBuyBpLevel`：现读积分→算目标级→**先扣费后补分**；扣费走新
  `logic/helpers/wallet.zig`（`isCurrency/deduct/attrKey/pushAttr`，避开伪造
  `PlayerAttr.Value` union：必须同时写 `ValueType=.Int32` 与 `.Value=.{.Int32Value=}`）。
- 补分只**加差额**到物品 20（不覆盖），存量积分保留；保存背包并推
  `NormalItemUpdateNotify`。
- `buildRegress` 不需要新增字段：客户端从不从推送里读积分（只读背包物品 20）。

fallback 条目已删（204 条），并加入回归锁。测试：`verify.py regress_trial` 51/51
（含两套梯子 34/36、首档 100/50、价格 3×100 的钉子）。

## 7 复算命令

### 7a 分派表有两条，统计缺口必须都扫（2026-12-22 修正）

请求不只从 `network/handlers.zig` 的 `net_namespaces`（形参 `*Transaction(pb.X)`）分派；
战斗通道在 `network/handlers/combat.zig`，按 `CombatRequestData.Message` 的 payload tag 查
`combat_namespaces`（role/skill/damage/buff/time/fsm/attach/fragile/combat_stub），handler 形参是
`*dispatch.CombatRequestTxn(.X)`。

只看第一条会把 **20 个已实现的战斗 handler** 误报成缺口（15873 `UseSkillRequest`、
18654 `DamageExecuteRequest`、17489 `HitRequest`、20524 `ChangeStateRequest`、
21297 `OrderApplyBuffRequest`、20585 `CharacterDetachRequest` 等）。修正后：

| 口径 | 修正前 | 修正后 |
|---|---|---|
| 客户端 Call/CallAsync id | 1129 | 1124（去掉登录服务 id） |
| 有 proto 类型但无 handler | 181 | **169** |
| 既无类型也无 handler | 350 | 350 |

```
python -I D:\mingchao\_logforensics\typed_no_handler.py   # 已含 combat 路径
python -I D:\mingchao\_logforensics\combat_handlers.py     # combat 侧清单（20 个）
```

```
python -I D:\mingchao\_logforensics\call_direction_split.py
# 期望: ids client Calls but server has no message type: 266
```

若数字变了，先查 `deploy1220/proto/src/aki_generated.zig` 的声明数（应为 2409）是否被改过。
