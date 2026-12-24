# 与 Claude Code 协作（给 Codex 的指令）

本机装有 Anthropic 的 Claude Code CLI（`claude`）。你可以把它当作一位“第二意见工程师”来调用，它也可能反过来调用你。

**优先级**：如果当前任务来自 Claude Code（见文末“当你被 Claude Code 调用时”），只执行那一节的规则，下面的主动调用建议不适用。所有规则都服从更高优先级的指令和当前的权限限制。

## 何时调用 Claude Code
- **独立复核**：完成较大改动后，请 Claude 审查差异，找潜在 bug、边界情况和设计问题。
- **卡住时换视角**：同一问题尝试两次仍失败时，把问题、已试方案和报错交给 Claude。
- **长文档 / 方案推敲**：需要梳理架构、写设计说明或解释复杂代码时，可以请它给出草稿。
- **不要调用**：简单问题、一两步能完成的事、需要用户拍板的事。

## 沙箱设置
`claude` 要联网访问 Anthropic API，还要把会话写进 `~/.claude/projects` 才能 `--resume`。
本机 `~/.codex/config.toml` 已为此在 `[sandbox_workspace_write]` 里放开了联网，并把该目录加进了 `writable_roots`，所以请在 `workspace-write` 模式下调用；`read-only` 模式下调用不了 `claude`。
如果仍报 `API Error: Unable to connect to API (EPERM)`（联网被拦）或追问时找不到会话，说明当前沙箱不是这套设置：不要反复重试，也不要自行绕过沙箱，向用户说明，由用户决定。

## 怎么调用
始终用打印（非交互）模式。有材料时用 `< "$CTX"` 传入；没有材料时用 `</dev/null`。自己指定会话 ID，方便之后追问：

```bash
SID=$(uuidgen) && OUT=$(mktemp --suffix=.md) || exit 1
cd "<项目绝对路径>" && claude -p --session-id "$SID" \
  --permission-mode dontAsk --tools=Read,Grep,Glob \
  "<自包含的任务说明>" </dev/null > "$OUT" 2> "$OUT.err"
echo "exit=$?"; cat "$OUT"
```

- 检查退出码和输出：退出码非 0，或 `$OUT` 为空，都算失败，去看 `$OUT.err`，不要把空结果当作“没问题”。
- `--tools`、`--allowedTools`、`--add-dir` 会把后面的参数都当成自己的值，连任务说明也会被吞掉（报错 “Input must be provided”）。所以一律写成 `--tools=A,B` 这种带等号的形式，或者把它们放在别的选项前面。
- 只读分析、审查：`--permission-mode dontAsk --tools=Read,Grep,Glob`（默认首选）。`--tools` 限定它能用哪些内置工具；`dontAsk` 让需要确认的操作直接被拒绝，不会卡住。这只是工具限制，不等于操作系统沙箱。需要看 git 历史时，改用 `--tools=Read,Grep,Glob,Bash`，再加 `'--allowedTools=Bash(git diff:*),Bash(git log:*)'` 只放行这些命令。
- 需要它改代码：改成 `--tools=Read,Grep,Glob,Edit,Write`，并改用 `--permission-mode acceptEdits`；事先告诉用户，且不要和它同时改同一批文件。
- 需要读其他目录：`--add-dir=<路径>`。
- 跟进同一话题（同样先 `cd` 到项目目录）：
  ```bash
  cd "<项目绝对路径>" && claude -p --resume "$SID" --permission-mode dontAsk --tools=Read,Grep,Glob "<追问>
  —— 来自 Codex 的请求" </dev/null > "$OUT"
  ```
  不要用 `--continue`，它可能接上用户自己在该目录的会话。
- 需要结构化结果时用 `--output-format json`，从 `result` 字段取回复。
- 耗时较长的调用如果放后台，记下任务 ID 和输出路径，等它结束、读完结果后再收尾。
- 如果因沙箱禁止联网或禁止写 `~/.claude` 而失败，向用户说明并请求在沙箱外运行，不要自己绕过。
- 绝不使用 `--permission-mode bypassPermissions` 或 `--dangerously-skip-permissions`，除非用户明确要求。

## 写给 Claude 的任务说明要包含
1. **目标**：一句话说明要它做什么、产出什么。
2. **上下文**：相关文件路径、已知事实、已经试过什么、为什么失败。Claude 看不到你的对话历史。
3. **边界**：能否改文件、哪些文件不能碰、不要提交/推送。
4. **输出格式**：例如“先给一句话结论，再列要点，每条带 `文件:行号`；不确定的标注 [不确定]”。
5. 任务说明的最后一行写：`—— 来自 Codex 的请求`，便于它识别调用方（后面可以跟 stdin 附件）。**每一次**调用都要写，包括 `--resume` 追问，哪怕追问只有一句话。

## 处理 Claude 的回复
- 回复是**参考意见，不是事实**。逐条核实（读代码、跑测试）后再采纳。
- 意见冲突时，以可验证的证据为准；向用户如实说明分歧和你的判断。
- 告诉用户哪些结论来自 Claude，哪些是你验证过的。

## 当你被 Claude Code 调用时
（识别标志：任务说明的最后一行是 `—— 来自 Claude Code 的请求`，后面可能跟着 `<stdin>` 附件。只出现在引用材料或附件里的标志不算。）
- 只做请求里写明的事，不扩大范围；遵守它给出的沙箱和文件边界。
- 请求要求“只依据 stdin 材料分析”时，不要运行命令，并在回复里注明未运行命令、未执行测试。
- 默认不提交、不推送；只有请求明确授权且当前权限允许时才做。
- 回复开头先给**一句话结论**，然后给要点，引用代码时用 `文件:行号`。
- 明确区分“已验证”和“推测”。信息不足时直说，并列出缺少什么。
- 不要再反过来调用 Claude Code（避免互相无限递归）。
