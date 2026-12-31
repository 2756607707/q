# zizzy
Server Emulator for Wuthering Waves, 4.0 branch

> **This repository is a fork / derivative work of the open-source project
> [zizzy](https://git.xeondev.com/WavyRooms/zizzy) by WavyRooms / xeondev.**
> See [NOTICE](NOTICE) for full attribution. No upstream license text exists,
> so no license is attached here; upstream terms take precedence.
>
> 本仓库仅为学习与研究目的而发布，请阅读 [DISCLAIMER.md](DISCLAIMER.md)
>（仅限学习研究、禁止商用或非法用途、24 小时内删除、支持正版）。

# 修复进度 / Progress

数字为当前源码实测统计（`main` 分支）：

| 项目 | 数量 |
|---|---:|
| Zig 源文件 | 1,365 |
| 源码总行数 | 199,581 |
| 网络 handler 模块 | 114 |
| 数据表模块（`gamesv/src/data/tables`） | 925 |
| 协议消息结构（`proto/src/aki_generated.zig`） | 3,984 |
| 客户端补丁脚本 | 22 |

已完成并接通的系统：

- 账号与登录（`loginsv` / `auth`），4.0 进本服链路
- 角色、武器、声骸、皮肤、唤取、编队、装备、背包
- 世界、场景、战斗、Buff、载具/摩托车、探索、区域
- 任务运行时（`quest_runner`，含主线/支线/委托）、状态机、剧情流与黑幕
- 活动系统：成就、签到、商店、战令、天气、区域活动、Babel 塔、赛博朋克、领主试炼、轮塔流程、登记委托等
- 玩法与副本（`level_play`）、塔（`tower`）、教程、附件、活跃度、图鉴

尚未完成的部分集中在两类，证据与结论见仓库内的分析文档：

- 依赖官方服务端私有映射表的数据（如 `DropGroup.UnitId` 与物品 ID 的对应），源码中没有真实数据源，只能做保守降级
- 部分玩法奖励实体在官方数据中处于休眠状态，需要服务端主动唤醒

主要分析文档：`FINAL-REPORT.md`、`PROTOCOL-GAP.md`、`run_reward_suite.py`。

# Getting Started
## Requirements
- Zig 0.16.0 [Linux](https://ziglang.org/download/0.16.0/zig-x86_64-linux-0.16.0.tar.xz)/[Windows](https://ziglang.org/download/0.16.0/zig-x86_64-windows-0.16.0.zip)

## Setup
### BinData Setup
1. Go to [BinData repository's releases](https://git.xeondev.com/WavyRooms/bindata/releases) and grab the latest release corresponding to the server's/client's version.
2. Go to `assets` in this repo and delete the old BinData folder if there is one.
3. Put the zip in `assets` and unzip it, it should create a BinData folder.
4. Delete the zip.

It should be `assets/BinData` if done correctly. BinData is **not** included in
this repository.

### Building from source
Make sure Git is installed before running the commands below.

#### Linux
```sh
git clone https://github.com/2756607707/q
cd q
. ./envrc # In case you don't have zig installed, `envrc` can do this for you.
zig build serve-all
```
#### Windows
```sh
git clone https://github.com/2756607707/q
cd q
zig build serve-all -Doptimize=ReleaseSmall
```

### Logging in
Depending on the version the private server currently targets, you may need to get the client from a third-party (if it's a BETA) OR get the client from Kuro's official launcher (or steam) (if it's LIVE).

Next, you have to apply the necessary [client patch](https://git.xeondev.com/WavyRooms/helios). Follow the instructions from the patch's README.

本站提供的一切软件、教程和内容信息仅限用于学习和研究目的。
2 不得私自将上述内容用于商业或者非法用途，否则，一切后果请用户自负。
3 本站资源来自网络收集整理，版权争议与本站无关。您必须在下载后的24个小时之内，从您的设备中彻底删除上述内容。
4 如果您喜欢该程序和内容，请支持正版，购买注册，得到更好的正版服务。
5 我们非常重视版权问题，如有侵权请邮件与我们联系处理删除。敬请谅解！
