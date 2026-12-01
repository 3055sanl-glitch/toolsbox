# 本地执行助手：从 codex / opencode 1:1 借鉴了什么

> 核对时间：**2026-11-30**。所有源码路径与片段均通过 GitHub Contents API 实取，
> 仓库与分支：`openai/codex@main`、`anomalyco/opencode@dev`（原 `sst/opencode`，已改名）。
> 本文只记录**真的落到代码里**的借鉴，以及明确不抄的部分与理由。

## 一句话结论

我们抄的是两个项目里**最不容易做错的三件事**：补丁协议、权限判定、上下文压缩；
不抄的是它们的**运行时架构**（插件内核、Rust 事件总线、Effect 框架、TUI）。
这个 App 需要的是「一个能改代码的助手」，不是「一个 Agent 平台」。

## 一、借了什么（逐条对照）

| 能力 | 来源（文件） | 我们怎么落地 | 差异与理由 |
|---|---|---|---|
| 补丁语法 | codex `patch-grammar.txt` / `apply-patch` | `Agent/PatchParser.swift`：`*** Begin Patch` / `Add File` / `Update File` / `Delete File` / `Move to` / `@@` 段 | 语法完全一致，模型不用重新学；省略了 `*** End of File` 的严格处理，遇到就当结束 |
| 补丁安全判定 | codex `codex-rs/core/src/safety.rs` 的 `SafetyCheck{AutoApprove, AskUser, Reject}` | `Agent/AgentPolicy.swift` 的 `AgentVerdict{auto, ask, reject}` | 三态一致；**没有** Seatbelt 沙箱，改用「路径解析后必须在项目根内，否则直接 reject」 |
| 权限规则模型 | opencode `packages/core/src/permission/policy.ts`：`Rule{action, resource, effect}` + 通配符 + 后匹配优先 + 默认 ask | `Agent/AgentPolicy.swift` 的 `AgentRule` / `AgentWildcard` | 保留「后匹配覆盖先匹配」和「默认 ask」；去掉了 override/fallback 双层策略与落盘 saved rules（我们只记内存，重启失效） |
| 命令只读判定 | codex 的 safe-command 白名单思路 | `CommandRisk.readOnlyHeads` + `isReadOnly()` | 自己写的启发式：`git status` 只读、`git push` 不是；有重定向/命令替换一律不算只读 |
| 压缩阈值 | opencode `session/compaction.ts`：预留 15%（至少 16k），阶梯收缩 `[0.85,0.7,0.5,0.35]` | `Agent/AgentLoop.swift`：预算 80% 触发，压缩成一条摘要替换历史 | 只用一级阈值；token 估算用「CJK 一字≈1 token，其余 4 字符≈1 token」，不引 BPE 表 |
| 压缩产物形态 | codex `compact.rs` + `SUMMARY_PREFIX`：摘要替换历史而非追加 | `context/compacted` 事件 → `deriveAgentHistory()` 把此前消息整体替换为摘要 | 摘要要求固定五项：目标/改动文件/已验证结论/未完成/风险 |
| 事件流驱动 UI | codex `EventMsg` 单向流 | `AgentEvent` 枚举 + `Hooks`，循环不认识 UI 和日志 | 循环是纯生产者；日志与界面都是订阅方 |
| 会话即日志 | codex rollout JSONL | 已有 `AISessionLog`（v0.6.15 建），本次加 `tool/call`、`tool/result`、`plan/updated`、`approval/*`、`context/compacted` | 复用上版本的 append-only 事实源，恢复靠重放而不是内存快照 |
| 子 Agent | opencode `tool/task`：派生子会话、独立上下文 | `AgentLoop.spawnSubagent`：depth+1、maxSteps 16、不暴露 `task` 工具 | 只允许一层嵌套；子 Agent 的工具事件不进主时间线，只回一段结论 |
| 计划清单 | opencode `/todowrite` 工具 | `todo_write` 工具 + `plan/updated` 事件 + 计划卡片 | 状态收敛为 pending/active/done/blocked 四态 |

## 二、明确不抄的

| 没抄的东西 | 出处 | 为什么 |
|---|---|---|
| 插件内核 / 四层 patch / fork / PTC | dsh 类 harness | 对单人桌面 App 是纯负债：多一层抽象，换来的是没人写的插件 |
| Seatbelt（sandbox-exec）真沙箱 | codex `codex-sandboxing` | 需要签名与 entitlement，且 `sandbox-exec` 已被 Apple 标记弃用；当前用路径闸门 + 命令启发式，**这是已知弱点**，见下 |
| Rust 事件总线 / JSON-RPC | codex `protocol/` | Swift 单进程，`@MainActor` + 闭包回调足够 |
| Effect-TS 的分层依赖注入 | opencode `Layer` / `Context.Service` | 我们只有一条链路，引入后调试成本远大于收益 |
| TUI / 终端渲染 | 两者 | 本产品是 macOS 原生窗口 |
| 自动 compaction 的后台预计算 | opencode `compaction-background` | 单机单会话，同步压缩几百毫秒可接受，不做双缓冲 |

## 三、已知弱点（写在这里，避免被当成「已解决」）

1. **bash 不做真沙箱。** `CommandRisk.touchesOutside` 只是扫描命令字符串里的绝对路径，
   `python3 -c "open('/etc/x','w')"` 这类写法绕得过去。真正的隔离要上 `sandbox-exec`
   或 App Sandbox，代价是需要重新签名与权限声明，本次没做。
2. **"本会话总是允许"只记内存。** 重启后重新问一遍。这是刻意的：不希望几个月后
   忘了自己放行过什么。破坏性命令即使放行过同类，也永远重新问（有自测守着）。
3. **token 估算是近似值。** 中文按一字一 token、英文按 4 字符一 token。对阈值判断够用，
   但如果某模型 tokenizer 偏差大，压缩会偏早或偏晚。
4. **子 Agent 只支持一层。** 再深容易失控，且主时间线会变得难以阅读。
5. **补丁定位要求上下文逐字匹配**（忽略行尾空白）。大范围重构时模型可能需要多试几次；
   报错会带行号，让它自己重读。

## 四、验证方式

`--agent-selftest` 在进程内跑 21 项断言（不联网，用假 Provider 脚本化模型行为），覆盖：

- 路径闸门（`..` 逃逸、绝对路径越界、正常相对路径）
- 补丁应用与**错误上下文必须报错**（不能静默改错位置）
- 命令执行、破坏性命令分级
- 完整循环：todo → glob → read → patch → bash → 越界读 → 破坏性命令被拒 → 子 Agent → 收尾
- 规则学习生效、且不能成为绕过破坏性拦截的后门
- 超预算触发压缩
- 日志 → LLMMessage 往返（会话恢复）

跑法：

```bash
cd src-swift && swift build -c release --disable-sandbox
./.build/release/WorkbenchApp --agent-selftest
```
