# cron_gemini_cycle.sh

按预设时间点调用 Antigravity CLI（`agy`）发一次轻量请求，提前开启个人订阅的 Gemini 5 小时额度周期。

- 默认模型：`gemini-4-hydrogen-low` + `--effort low`（关闭斜杠命令/技能展开，尽量省周额度）
- 窗口激活自动跳过：触发前先查 `agy usage --json`，若 `gemini-5h` 仍有未过期窗口则直接记录 `SKIP`，不发模型请求；查询异常时记 `WARN` 并继续发请求
- 自动清理临时会话：每次 `agy -p` 返回 `conversation_id` 后（含失败情况）立刻删除，不污染 CLI 历史
- 自动日志轮转：默认写入 `~/Library/Logs/cron_gemini_cycle.log`，保留最近 30 行

## 前置要求

- macOS
- 已安装 **Antigravity App** 或 **`agy` CLI**，并已完成账号登录（复用系统钥匙串登录态，无需 API Key）
- 已安装 `jq`（macOS 15+ 自带；较老版本可执行 `brew install jq`）

## 安装与更新

1. 如需调整触发时间，编辑 `cron_gemini_cycle.sh` 顶部的 `schedules` 数组（默认 `01:20`、`06:30`、`11:31`、`16:32`、`20:19`）。
2. 在本目录执行：

```bash
bash ./cron_gemini_cycle.sh --install
```

`--install` 会自动完成：
- 将运行副本复制到 `~/.local/bin/cron_gemini_cycle.sh`（避免 `launchd` 访问受保护目录被拦截）
- 自动探测 `agy` 绝对路径（`GEMINI_AGY_BIN` → `PATH` → `/opt/homebrew/bin/agy` → `/usr/local/bin/agy` → `~/.local/bin/agy`）
- 生成并加载 `~/Library/LaunchAgents/local.cron-gemini-cycle.plist`（内置变更检测与 `plutil -lint` 校验）

以后修改脚本或时间点，重跑一次 `bash ./cron_gemini_cycle.sh --install` 即可同步；无变更时会提示 `Up to date: local.cron-gemini-cycle`。

## 查看日志

```bash
bash ./cron_gemini_cycle.sh --log
# 或直接用已安装副本：
~/.local/bin/cron_gemini_cycle.sh --log
```

可按需在 `~/.zshrc` 加一条快捷命令：

```zsh
alias t-gemini-log='~/.local/bin/cron_gemini_cycle.sh --log'
```

## 手动测试

```bash
# 按正常逻辑执行（5h 窗口激活时跳过，过期时发 ping）
~/.local/bin/cron_gemini_cycle.sh

# 强制发一次真实 ping 并验证临时会话自动清理
GEMINI_SKIP_ACTIVE_WINDOW=false ~/.local/bin/cron_gemini_cycle.sh

# 通过 launchd 立即触发一次（完全模拟定时环境）
launchctl kickstart -k "gui/$(id -u)/local.cron-gemini-cycle"
```

## 卸载

```bash
bash ./cron_gemini_cycle.sh --uninstall
```

会卸载 `LaunchAgent` 并删除 `plist` 与 `~/.local/bin/cron_gemini_cycle.sh`，不会删除当前目录的源脚本。

## 常用环境变量

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `GEMINI_MODEL` | `gemini-4-hydrogen-low` | 调用的模型 slug |
| `GEMINI_EFFORT` | `low` | 推理强度 |
| `GEMINI_PROMPT` | `ping` | 触发提示词 |
| `GEMINI_SKIP_ACTIVE_WINDOW` | `true` | `gemini-5h` 窗口已激活时是否跳过 |
| `GEMINI_AGY_BIN` | 自动探测 | 显式指定 `agy` 路径（`--install` 会固化进 `plist`） |
| `GEMINI_LOG_PATH` | `~/Library/Logs/cron_gemini_cycle.log` | 日志文件路径 |
| `GEMINI_MAX_RETRIES` | `1` | 失败最大尝试次数（正整数） |
| `GEMINI_RETRY_INTERVAL` | `5` | 重试间隔秒数 |
| `GEMINI_PRINT_TIMEOUT` | `60` | 单次调用超时秒数 |
| `GEMINI_LAUNCHD_LABEL` | `local.cron-gemini-cycle` | LaunchAgent label |

## 为什么用 `launchd` 而非 `cron`

1. `agy` 复用 Antigravity App 写入 macOS 登录钥匙串的登录态，`/usr/sbin/cron` 运行在无界面后台会话，无权读取钥匙串。
2. `launchd` 的 `Aqua` 会话可免密读取登录态，不用明文保存密码或 API Key，且支持 Mac 休眠唤醒后补跑、避免每分钟空转。
3. 运行副本部署在 `~/.local/bin/`，避免源脚本放在 iCloud Drive / 桌面 / 文稿等受保护目录时被系统权限拦截。
