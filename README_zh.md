<div align="center">

# amphetamine-guard

**在整个 Amphetamine 会话期间让合盖的 Mac 保持唤醒，即使远程控制软件把睡眠又打开了。**

Amphetamine 5.x 的 Power Protect 的非官方附加组件。

[![适用于 Amphetamine 5.x](https://img.shields.io/badge/for-Amphetamine%205.x-ff9a3c)](#前提条件)
[![macOS · Apple 芯片](https://img.shields.io/badge/macOS-Apple%20silicon-1f2328?logo=apple&logoColor=white)](#前提条件)
[![Swift 5](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)](src/main.swift)
[![许可证：MIT](https://img.shields.io/badge/license-MIT-2da44e)](LICENSE)

[English](README.md) · **简体中文**

[问题](#问题) · [工作原理](#工作原理) · [安装](#安装) · [已知限制](#已知限制) · [Amphetamine 6](#amphetamine-6-与-macos-27)

</div>

> [!NOTE]
> 本项目与 Amphetamine 及其开发者无关，也未获其认可。Amphetamine™ 和 PowerProtect 是 William Gustafson 的商标。本仓库不包含 Amphetamine App 的任何部分。

## 问题

[Amphetamine](https://apps.apple.com/app/id937984704) 可以让 MacBook 合上屏幕后保持唤醒（合盖模式）。它的可选组件 [Power Protect](https://github.com/x74353/Amphetamine-Power-Protect) 的做法是：会话开始时执行 `pmset -a disablesleep 1`，结束时执行 `disablesleep 0`。

`SleepDisabled` 是整台 Mac 共用的一个设置。UU 远程等远程控制软件会定期把它改回 `0`，于是会话进行到一半，合着盖的 Mac 就睡着了，远程连接也随之断开。

amphetamine-guard 在会话期间盯着这个设置，被改掉就改回来。

| | 只用 Power Protect | 加上 amphetamine-guard |
| :-- | :-- | :-- |
| 其他程序把 `SleepDisabled` 改成 `0` | 合盖的 Mac 会睡着 | 恢复为 `1`；测试中约 80 毫秒 |
| 某个程序反复争抢这个设置 | 无 | 10 秒内恢复超过 5 次、或 60 秒内超过 10 次时放弃，并恢复正常睡眠 |
| 合着盖结束会话 | 测试中约 10 分钟后才睡眠 | 向 macOS 请求一次睡眠 |
| 后台开销 | 无 | 没有会话时不运行任何进程；会话中，90 秒采样约占单核 0.0004%，无磁盘写入 |

## 工作原理

```mermaid
flowchart LR
    A["Amphetamine 会话<br/>开始"] -->|enable| P["powerProtect.scpt<br/>（已修改）"]
    P -->|start| G["守护程序<br/>（LaunchAgent）"]
    G -->|"SleepDisabled = 1"| S(("macOS<br/>电源设置"))
    U["远程控制软件"] -.->|"改成 0"| S
    S -.->|"变化通知"| G
    E["会话结束"] -->|disable| P
    P -->|stop| G
    G -->|"恢复 0；若仍合盖，<br/>请求一次睡眠"| S
```

- **按需运行：** 修改后的 Power Protect 脚本在 Amphetamine 启用 Power Protect 时调用 `amphetamine-guard start`，停用时调用 `stop`。LaunchAgent 的 `RunAtLoad=false`，只在会话记录文件存在时运行守护程序，会话之间没有任何进程。
- **识别会话：** 启动时核对 Amphetamine 进程、进程启动时间和实际的睡眠断言，并用断言的 `GlobalUniqueID` 区分不同会话。
- **监听：** 会话期间监听电源偏好通知、IOKit 事件和电源配置文件的变化，另有每 10 秒一次的只读检查作为后备。状态稳定时不执行 shell 命令，也不写任何文件。
- **恢复：** 只有确实发现 `SleepDisabled=0` 时，才通过 Power Protect 已有的 sudo 规则执行一次 `pmset -a disablesleep 1`，不增加任何权限。
- **上限：** 间隔分散的恢复不限次数。10 秒内超过 5 次或 60 秒内超过 10 次，说明有程序在持续争抢：守护程序会恢复正常睡眠、退出，并尝试显示通知。开始新会话会重置上限，同一会话内不会。
- **结束：** 会话结束时恢复 `SleepDisabled=0`。如果仍然合着盖，且没有 Amphetamine 断言或更新的会话，就调用一次 [`IOPMSleepSystem`](https://developer.apple.com/documentation/iokit/1557121-iopmsleepsystem)。开盖、状态不明或出错时不请求睡眠。
- **安全退出：** Amphetamine 退出、断言消失、温度达到严重级别或电量降到 10% 时，也会结束保护。

完整的设计说明见 [docs/DESIGN_zh.md](docs/DESIGN_zh.md)，对 Power Protect 脚本的改动见 [patches/powerProtect.diff](patches/powerProtect.diff)。

## 前提条件

- 搭载 Apple 芯片的 MacBook，安装了 Mac App Store 版 **Amphetamine 5.x**。
- 已安装 Amphetamine 的 **Power Protect**，即存在 `~/Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt` 和 sudo 规则 `/etc/sudoers.d/amphetamine_PowerProtect`。
- 命令行工具（`xcode-select --install`）和系统自带的 `python3`。

## 安装

先结束 Amphetamine 会话。会话进行中时，所有脚本都会拒绝运行。

```sh
git clone https://github.com/jerrymaxxx8/amphetamine-guard.git
cd amphetamine-guard

# 1. 编译守护程序并运行自检
mkdir -p build
xcrun swiftc -O -swift-version 5 -import-objc-header src/Native.h \
  -module-cache-path /private/tmp/amphetamine-guard-swift-cache \
  src/Policy.swift src/main.swift -o build/amphetamine-guard
./build/amphetamine-guard self-test

# 2. 为当前账户生成修改后的 Power Protect 脚本和 LaunchAgent
python3 prepare.py

# 3. 安装
python3 install.py
```

只有当 Power Protect 的脚本与 `backups/powerProtect.original.scpt`（Amphetamine 5.x 版 Power Protect 的原始脚本）逐字节一致时，`install.py` 才会安装。它会保留一份原始脚本；任何一步失败，都会删除自己刚创建的文件。它不会改动 sudo 规则。

| 内容 | 位置 |
| :-- | :-- |
| 守护程序及事件日志 | `~/Library/Application Support/AmphetamineGuard/` |
| LaunchAgent | `~/Library/LaunchAgents/local.amphetamine.session-guard.plist` |
| 修改后的脚本 | `~/Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt` |
| 原始脚本 | 守护程序目录下的 `original/powerProtect.scpt`，以及本仓库的 `backups/` |

### 查看、更新、卸载

```sh
# 只读查看状态
"$HOME/Library/Application Support/AmphetamineGuard/amphetamine-guard" status

# 重新编译（第 1 步）后，更新已安装的守护程序
python3 update.py

# 恢复原始 Power Protect 脚本并移除守护程序
python3 rollback.py
```

`update.py` 只替换守护程序本身，并且要求已安装的脚本与 `build/powerProtect.scpt` 逐字节一致。在不同 macOS 版本上编译出的脚本字节会不同，所以重新 clone 后 `update.py` 会拒绝运行，此时请先执行 `rollback.py`，再执行 `install.py`。

`rollback.py` 不会直接删除，而是把移除的守护程序和日志移到 `backups/removed-guard-<时间>/`。如果 `status` 显示 `recoveryPending=true`，说明之前有一次恢复失败：结束会话后执行守护程序的 `stop` 即可重试。

## 已知限制

- **快速重开：** 会话结束后极短时间内又开新会话，或用脚本直接替换正在进行的会话时，Amphetamine 虽然建立了新断言，却可能不调用 Power Protect 的 `enable`，这次会话的守护程序就不会启动。原因在 Amphetamine 内部，目前没有绕过。
- **共用开关：** `SleepDisabled` 无法记录是哪个程序设置的。与原版 Power Protect 一样，会话结束时守护程序会把它设为 `0`。
- **时序竞争：** 请求睡眠前会再次检查状态，但其他程序和开合盖事件不受守护程序的锁控制，仍可能有极小的时序竞争。
- **不在范围内：** 网络或远程服务本身的故障不归守护程序处理。

## 测试

`./build/amphetamine-guard self-test` 检查恢复上限、重启后计数保留、1000 次间隔重连，以及会话结束时是否请求睡眠的各种判断。

`tests/` 中的脚本在真机上测试了已安装的守护程序，结果保存在 `build/*.json`：

- 从 Amphetamine 真实启用和停止、会话到期，以及不同会话的断言区分；
- 用一次真实的 `pmset` 写入模拟远程控制软件：写入后 61 毫秒恢复；
- 只强制结束守护程序，确认 launchd 会重启它，且上限计数保留；
- 恢复上限、拒绝重复启用、新会话中正常恢复；
- 稳态 CPU 占用、内核磁盘写入计数，以及日志和状态文件保持不变；
- 开盖结束、重复停止、新会话、定时到期时的结束睡眠逻辑。

2026 年 9 月 22 日一次 30 分钟的真实合盖测试中，8 次远程连接全部成功，UU 远程 3 次定期覆盖全部被恢复。到期自动入睡的完整合盖流程，以及系统重启后的使用，仍需人工验证。

## Amphetamine 6 与 macOS 27

开发者已为 macOS 27 重写了 **Amphetamine 6**（截至 2026 年 12 月仍是 TestFlight 测试版），并配套推出新的 [PowerProtect 3](https://github.com/x74353/Amphetamine#powerprotect-for-amphetamine-6-)。PowerProtect 3 是一个以管理员身份运行的后台服务：大约每秒检查一次 Amphetamine 是否持有 PowerProtect 断言，并据此设置 `disablesleep`。

- PowerProtect 3 不再使用 `powerProtect.scpt`，所以 **amphetamine-guard 对 Amphetamine 6 不起作用**。
- 由于它每秒都会重新检查，PowerProtect 3 本身可能已经能应对改回设置的软件。这一点本项目未测试。

如果要换到 Amphetamine 6，请先结束会话并执行 `python3 rollback.py`。

## 目录结构

```
src/            守护程序（Swift）：main.swift、Policy.swift（恢复上限与结束规则）
prepare.py      在 build/ 中生成修改后的脚本和 LaunchAgent
install.py      首次安装                 update.py   替换已安装的守护程序
rollback.py     恢复原状
patches/        对 Power Protect 脚本的改动（diff）
backups/        原始 Power Protect 脚本（源码和编译版）及其许可证
tests/          测量与集成测试脚本
build/          测试结果（*.json）和生成的脚本；编译产物不提交
docs/           完整设计说明
```

## 许可证与致谢

amphetamine-guard 采用 [MIT 许可证](LICENSE)。

`backups/` 中的原始 Power Protect 脚本，以及 `build/powerProtect.applescript` 中沿用自它的部分，版权归 William Gustafson 所有（2023），采用 MIT 许可证（[backups/LICENSE-PowerProtect](backups/LICENSE-PowerProtect)）。
