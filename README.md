# Claude-WSL

在 Windows 上搭一个网络隔离的 Claude 工作环境。Claude Code、Claude Desktop 和浏览器运行在独立的 WSL 发行版里，所有流量只能从你指定的固定 IP 出去。出口 IP 不对时，网络会自动断开。

```text
Claude Code / 浏览器 → 只有回环的网络空间 → 出口守卫 → mihomo → 上游代理（可选）→ 固定 IP 出口 → 网站
```

- **隔离**：程序所在的网络空间没有外网网卡，绕不过代理，也看不到 Windows 磁盘。
- **守卫**：每 5 秒从两个站点核对出口 IP。地址不符立即断网，连续两次无响应也断网。守卫本身停止后，内核会在 12 秒内自动断网。
- **控制面板**：配置代理和固定 IP、查看状态、一键断网。

## 安装

需要 x64 Windows、[WSL 2](https://learn.microsoft.com/windows/wsl/install)（NAT 网络模式）、[Node.js](https://nodejs.org) 18.16 以上、Git，以及一个固定 IP 的 SOCKS5 或 HTTP 代理。在 PowerShell 里运行：

```powershell
git clone https://github.com/magicfrank608-debug/claude-wsl; cd claude-wsl; .\Claude-WSL setup
```

它会下载 Ubuntu 和 mihomo 并核对校验值，安装完成后打开控制面板。填好代理、核验通过后，会自动装好 Claude Code 和所选组件的应用。之后用 `.\Claude-WSL code` 启动。

过程中会请求一次管理员权限，用来添加防火墙规则，让 WSL 能访问专用代理。固定出口可用之前的下载使用 Windows 的普通网络。`.\Claude-WSL check` 只检查环境，不改动任何东西。

## 更新

在原来的项目目录里选一条运行。代理配置都会保留。

**升级**，保留现有环境：

```powershell
git pull --rebase https://github.com/magicfrank608-debug/claude-wsl main; .\Claude-WSL setup
```

**重装**，删除旧版后全新安装：

```powershell
git pull --rebase https://github.com/magicfrank608-debug/claude-wsl main; .\Claude-WSL reinstall
```

重装会先备份项目、Claude 登录状态、Git 和 SSH 设置，检查备份完好后才请你确认删除，装好后自动恢复。其他文件不会保留。它会关闭所有 WSL 环境，包括 Docker Desktop。备份留在 `%LOCALAPPDATA%\Claude-WSL-Backup`，里面有登录信息，确认没问题后请自行删除。中途失败时，重新运行同一条命令会继续。

## 组件

`setup` 默认安装 `gui`。重新运行 `setup` 可以更新或添加组件，你在主目录里改过的配置会保留。

| 组件 | 内容 |
| --- | --- |
| `core` | 隔离网络、出口守卫、终端和 Claude Code。始终安装 |
| `gui` | Claude Desktop、Firefox、文件管理器、中文输入法 |
| `desktop` | 独立的 Xfce 桌面，可经 RDP 在本机或 Tailscale 远程使用 |
| `ssh` | 隔离环境内的 SSH 服务，供 Windows 上的 Cursor 或 T3 Code 接入 |
| `apps` | Cursor、Codex、ChatGPT、Devin、Chrome 的软件源和隔离启动器 |
| `android` | 把安卓模拟器或设备接入同一出口 |
| `devdata` | MySQL、Redis、MinIO 的启动脚本。程序文件只在离线发布包中 |

## 命令

运行 `.\Claude-WSL help` 查看全部命令。常用的有：

| 命令 | 作用 |
| --- | --- |
| `shell`、`code`、`desktop`、`browser` | 打开终端、Claude Code、Claude Desktop、浏览器 |
| `import-files`、`import-folder` | 把 Windows 文件复制进去 |
| `panel` | 打开控制面板 |
| `maintenance` | 打开经过固定出口的 root 终端 |
| `stop` | 停止发行版和专用代理 |

手动断网后，守卫不会自行恢复。点面板的“恢复网络”，或运行任一启动命令，会重新核验并放行。

## 限制

- 所有 WSL 2 发行版共用一个网络。Claude-WSL 运行时，其他发行版（包括 Docker Desktop 的）也不能直接联网。用 `.\Claude-WSL stop` 停止后恢复；如果是被 `wsl --terminate` 等其他方式结束的，运行 `wsl --shutdown` 恢复。
- 发行版名 `Claude-WSL`、Linux 账户 `claude`（UID 1000）和端口 17897 是固定的。
- 代理服务器须填 IPv4 地址，不支持域名。
- 不支持 ARM 和 WSL 镜像网络模式。
- 固定出口不能代替服务商的使用条款和地区限制。

## 目录

| 目录 | 内容 |
| --- | --- |
| `outputs/` | Windows 端脚本 |
| `panel/` | 控制面板 |
| `runtime/` | 代理配置生成器。`runtime/proxy/` 存放本机凭据，不进入 Git |
| `work/linux/` | Linux 端文件 |
| `work/rebuild/guest/` | 组件清单和部署工具，见[说明](work/rebuild/guest/README.md) |
| `work/rebuild/` | 离线发布包，见[说明](work/rebuild/README.md)。远程桌面和远程 SSH 见[主机说明](work/rebuild/host/README.md) |
| `work/tests/` | 测试 |

## 测试

```sh
node --test work/tests/test-panel.cjs
docker run --rm --privileged -v "$PWD:/src:ro" ubuntu:24.04 bash /src/work/tests/guest-e2e.sh
```

在 Windows 上另外运行 `powershell.exe -NoProfile -File .\work\tests\Test-ProxyRestart.ps1`。GitHub Actions 还会在真实的 Windows 和 WSL 2 上运行 `Test-Windows.ps1`，覆盖安装、面板、隔离、导入、应用安装和更新。它会改动系统，只适合一次性机器。

## 安全

不要提交访问令牌、SSH 私钥、订阅链接或真实出口地址。Claude、Anthropic、Cursor、OpenAI 等名称和商标归各自所有者，本项目与这些公司没有隶属关系。

本项目采用 [MIT 许可证](LICENSE)。
