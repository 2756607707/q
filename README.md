# zizzy
Server Emulator for Wuthering Waves, 4.0 branch

> **This repository is a fork / derivative work of the open-source project
> [zizzy](https://git.xeondev.com/WavyRooms/zizzy) by WavyRooms / xeondev.**
> See [NOTICE](NOTICE) for full attribution. The upstream AGPL-3.0 license
> text is kept in [LICENSE](LICENSE).

# 修复进度 / Progress

数字为当前源码实测统计（`main` 分支，2027-01-02）：

| 项目 | 数量 |
|---|---:|
| Zig 源文件 | 1,069 |
| 源码总行数 | 242,051 |
| 网络 handler 模块 | 97 |
| 数据表模块（`gamesv/src/data/tables`） | 638 |
| 协议消息结构（`proto/src/aki_generated.zig`） | 6,297 |
| 客户端补丁脚本 | 21 |

本轮（2027-01-02）修复的条目：

- 团子乱斗（DangoBrawl）数据面接入：新增 10 张表（物品/合成/等级/模板/对手/分组/回合/商店事件/商店刷新），落实货架权重、时段与结束判定
- 深渊（Abyss）补齐 5 张表并接线
- 钓鱼：接入 `FishingReputation`，重写 `handlers/fishing.zig`
- 弹球（Pinball）：接入 `PinballRoleConfig`
- 扭蛋（Doll）handler 重写、邮件（mail）handler 更新
- 活动批次：H1/H2/H3、M1/M3/M4、L3/L4 与 `simple_activity2` 条件求值同步更新
- 协议层重生成（`aki_generated.zig` / `pb.zig`）
- 角色/武器/声骸/皮肤/地图/任务/成就/活跃度等 handler 与数据表字段同步更新

上一轮（2026-12-31）修复的条目：

- 月圆追逐「投资」无一次性门（`onInvestRequest` 可无限 +EV）——已加 `delegation_done` 门与 `group_trackmoon_invested` 一次性位，并入单笔 `item_txn`
- 月圆追逐「派遣」可重复领赏（`onAcceptEntrustRequest` 不读台账）——已加已派校验
- 角色训练 Lv10 门差一（`cur_level + 1 < len` 导致 14 个角色上限锁在 9）——已修
- 大富翁任务领取无完成度校验——已按条件组 fail-closed
- 深渊 SelfPass 无通关证明——已要求实例/通关计数

已完成并接通的系统：

- 账号与登录（`loginsv` / `auth`），4.0 进本服链路
- 角色、武器、声骸、皮肤、唤取、编队、装备、背包
- 世界、场景、战斗、Buff、载具/摩托车、探索、区域、天气
- 任务运行时（`quest_runner`）、剧情流与黑幕、条件求值（`condition_eval` / `quest_conditions`）
- 活动系统：成就、签到、商店、战令、区域活动、Babel 塔、赛博朋克、领主试炼、轮塔
- 月圆追逐（`moon_chasing` / `moon_business` / `track_moon`）：委托、投资、训练、建筑、乐评
- 钓鱼、节奏游戏、陷阱防守、掷骰大富翁、深渊、飞镖、机甲
- 玩法与副本（`level_play`）、塔（`tower`）、教程、附件、活跃度、图鉴

尚未完成的部分：

- 依赖官方服务端私有映射表的数据（如部分 `DropGroup.UnitId` 与物品 ID 的对应），源码中没有真实数据源，只能做保守降级
- 部分玩法奖励实体在官方数据中处于休眠状态，需要服务端主动唤醒

# Getting Started
## Requirements
- Zig 0.16.0 [Linux](https://ziglang.org/download/0.16.0/zig-x86_64-linux-0.16.0.tar.xz)/[Windows](https://ziglang.org/download/0.16.0/zig-x86_64-windows-0.16.0.zip)

## Setup
### BinData Setup
BinData is **not** included in this repository. Put your own BinData at
`assets/BinData` (the server reads `assets/BinData/CommonParam.json` and the
per-table JSON files from the current working directory).

### Building from source
#### Linux
```sh
git clone https://github.com/2756607707/q
cd q
zig build serve-all -Doptimize=ReleaseSmall
```
#### Windows
```sh
git clone https://github.com/2756607707/q
cd q
zig build serve-all -Doptimize=ReleaseSmall
```
或直接使用 [Releases](https://github.com/2756607707/q/releases) 里的预编译包。

### Logging in
Apply the necessary [client patch](https://git.xeondev.com/WavyRooms/helios) to the client, then point it at this server.

## 免责声明 / Disclaimer

本站提供的一切软件、教程和内容信息仅限用于学习和研究目的。
2 不得私自将上述内容用于商业或者非法用途，否则，一切后果请用户自负。
3 本站资源来自网络收集整理，版权争议与本站无关。您必须在下载后的24个小时之内，从您的设备中彻底删除上述内容。
4 如果您喜欢该程序和内容，请支持正版，购买注册，得到更好的正版服务。
5 我们非常重视版权问题，如有侵权请邮件与我们联系处理删除。敬请谅解！
