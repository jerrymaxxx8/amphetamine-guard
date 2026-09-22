# Amphetamine 按会话合盖守护

此程序接入已安装的 Amphetamine Power Protect，处理 UU 等程序将 `SleepDisabled` 改回 `0` 的情况。日常仍然用 Amphetamine 开始和结束合盖防休眠会话。

## 运行方式与资源约束

- 没有合盖防休眠会话时，没有守护进程。LaunchAgent 的 `RunAtLoad=false`，由 Power Protect 的启用入口产生启动条件。
- 开始时同时核对 Amphetamine 进程、进程启动时间和实际系统睡眠断言；用 `GlobalUniqueID` 区分不同会话。
- 运行期间监听电源偏好通知、IOKit 事件和电源配置文件变化；另有约 10 秒、允许 2 秒调度容差的只读检查。
- 电源偏好通知后最多进行几次短间隔复查，以覆盖 powerd 异步应用设置的时间差。没有通知时这个快速检查计时器不运行。
- 正常稳定时不运行 shell、不重写设置、不写心跳日志；仅开始、结束、实际恢复和故障时写少量记录。
- 事件日志在约 64 KiB 轮转，保留当前和上一份。
- 只在确实发现保护被改为 `0` 时，使用已有的受限 sudo 规则执行一次 `pmset -a disablesleep 1`。

## 冲突与退出

正常、间隔发生的恢复没有整场累计次数上限。为阻止持续密集争抢，最多允许滚动 10 秒内恢复 5 次、60 秒内恢复 10 次；超过任一上限会恢复正常睡眠并停止守护，尝试显示本地通知。

失败标记不属于 launchd 启动条件，不会为它保留后台进程。同一 Amphetamine 会话的自动再次启用不能清掉限制；用户结束后开始新会话，新的断言标识会使保护恢复。计数在异常重启后保留，守护本身同一会话反复崩溃也会停止重启。

会话结束时先恢复 `SleepDisabled=0` 并清理会话记录，再在控制锁内复查本次启动标识、当前 Amphetamine 断言、盖子状态和睡眠开关：

- 仍然合盖、没有活动 Amphetamine 断言或新会话记录时，调用一次系统睡眠接口。
- 开盖时不主动睡眠，恢复系统原有的闲置熄屏和睡眠策略。
- 状态未知、仍有活动断言、已有新会话记录、正在替换旧会话或启动失败时，不主动请求睡眠。
- 结束检查没有常驻计时器，不重试睡眠请求，仅新增一条结束结果日志。日志中的 `requested result=0` 表示系统接受请求，实际完成睡眠仍需以 powerd 日志为准。

睡眠使用 Apple 的 [IOPMSleepSystem](https://developer.apple.com/documentation/iokit/1557121-iopmsleepsystem)，可由当前控制台用户调用，不增加 sudo 权限。请求前再次读取状态，但外部应用和盖子事件不受本程序的锁控制，不能承诺消除所有微小时序竞争。

Amphetamine 进程退出、原断言消失、严重温度状态或电池低至 10% 也会结束保护；Amphetamine 原有的更早低电量结束设置仍由 Amphetamine 自己执行。主动睡眠限定在确认会话结束的路径，冲突上限和其他故障退出仍以释放睡眠开关为主。

`SleepDisabled` 是全机共享开关，无法标识属于哪个应用。本实现遵循原 Power Protect 的结束恢复 `0` 规则，适用于当前由 Amphetamine 管理合盖会话的用法。

## 已做验证

- 真实启用/停止入口、会话到期退出、不同会话的断言标识。
- 用一次真实 `pmset` 覆盖模拟 UU 的同类修改，并测量恢复时间。
- 仅强制终止本程序，验证 launchd 重启及预算保留。
- 注入测试会话的此前冲突历史，再进行一次真实覆盖，验证上限、重复启用拒绝、拒绝时不重复写日志、新会话正常恢复。
- 预算单元检查：滚动窗口、重启保留、1000 次间隔重连不受整场次数限制。
- 稳态 CPU、内核进程写盘计数，以及日志和状态文件内容不变。
- 结束策略检查：合盖仅一次请求、开盖不请求、未知状态不请求、最后复查发现新会话/开盖时取消、请求失败不重试；未知身份的活动断言不当作会话结束。

原有实机结果保存在 `build/integration-results.json` 和 `build/timer-energy-results.json`。此次结束逻辑的开盖手动结束、重复停止、独立新会话、定时到期及资源采样，由 `tests/end_sleep.py` 执行，结果保存在 `build/end-sleep-results.json`。资源数字是短时进程测量，不代表整机耗电瓦数。

2026-09-22 16:31–17:01 的旧版真实合盖测试中，8 次远程连接成功，3 次 UU 定期覆盖均被恢复；会话结束恢复 `0` 后却延迟约 10 分钟才睡眠，因此增加上述一次性睡眠请求。修复版本的真实合盖到期入睡、系统重启后的使用仍需人工联动验证；网络或 UU 服务端故障不属于这个守护处理的范围。

本轮另发现 Amphetamine 启动回调的限制：极短间隔结束后重开、以及直接用脚本替换活动会话时，App 虽建立了新睡眠断言，却可能不调用 Power Protect 的 `enable` 入口，新守护因此未启动。17:43:28 的替换测试中，新断言正确阻止了旧会话发出主动睡眠请求，但不能据此宣称连续会话已完整受保护。日志只能确认遗漏发生在 App 调用入口之前，内部原因尚未确定；没有通过新增无会话常驻监控来掩盖这一限制。

## 安装位置和状态查询

- 程序及事件日志：`~/Library/Application Support/AmphetamineGuard/`
- 按需启动项：`~/Library/LaunchAgents/local.amphetamine.session-guard.plist`
- 已接入的脚本：`~/Library/Application Scripts/com.if.Amphetamine/powerProtect.scpt`
- 原脚本备份：本项目 `backups/powerProtect.original.scpt`，以及安装目录 `original/powerProtect.scpt`。
- 现有 `/etc/sudoers.d/amphetamine_PowerProtect` 未作修改。

只读查看：

```sh
"$HOME/Library/Application Support/AmphetamineGuard/amphetamine-guard" status
```

若出现 `recoveryPending=true`，表示曾恢复失败而保留了记录；结束 Amphetamine 会话后，手动执行本程序 `stop` 会再次尝试恢复。程序不会为这类失败无休止执行命令。

## 回滚和重新构建

回滚前结束 Amphetamine 会话，然后在本项目目录执行：

```sh
python3 rollback.py
```

回滚恢复原 Power Protect 脚本、卸载启动项，并将守护文件和日志移到本项目备份目录保留。

重新编译：

```sh
xcrun swiftc -O -swift-version 5 -import-objc-header src/Native.h \
  -module-cache-path /private/tmp/amphetamine-guard-swift-cache \
  src/Policy.swift src/main.swift -o build/amphetamine-guard
./build/amphetamine-guard self-test
```

`update.py` 仅更新已安装且当前无会话的守护，更新前验证原脚本备份、接入脚本未被另行修改及二进制签名。App 或 Power Protect 将来升级可能覆盖接入脚本，届时需重新核对。

电源偏好事件名来自 [Apple IOKitUser](https://github.com/apple-oss-distributions/IOKitUser/blob/main/pwr_mgt.subproj/IOPMEnergyPrefs.c) 的实现。它是实现约定，可能随 macOS 变化，因此保留文件和低频检查作为后备。
