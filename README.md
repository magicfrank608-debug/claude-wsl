# Claude-WSL

在 Windows 上搭一个网络隔离的 Claude 工作环境。Claude Code、Claude Desktop 和浏览器运行在独立的 WSL 发行版里，所有流量只能从你指定的固定 IP 出去。出口 IP 不对时，网络会自动断开。

```text
Claude Code / 浏览器 → 只有回环的网络空间 → 出口守卫 → mihomo → 上游代理（可选）→ 固定 IP 出口 → 网站
```

- **隔离**：程序所在的网络空间没有外网网卡，绕不过代理，也看不到 Windows 磁盘。
- **守卫**：每 5 秒从两个站点核对出口 IP。地址不符立即断网，连续两次无响应也断网。守卫本身停止后，内核会在 12 秒内自动断网。
- **控制面板**：配置代理和固定 IP、查看状态、一键断网。

## 安装

需要 x64 Windows、WSL 2（NAT 网络模式）、Node.js 18.16 以上，以及一个固定 IP 的 SOCKS5 或 HTTP 代理。

1. 准备两个文件：Ubuntu 24.04 的 WSL 镜像（[releases.ubuntu.com/noble](https://releases.ubuntu.com/noble/)，`.wsl` 文件）和 Windows x64 版 [mihomo](https://github.com/MetaCubeX/mihomo/releases)。
2. 克隆本仓库，运行 `Claude-WSL.cmd check`。它只检查，不改动任何东西。
3. 运行 `Claude-WSL.cmd setup`，按提示选择组件和文件。
4. 运行 `Claude-WSL.cmd panel`，填写代理，点“保存并应用”。
5. 运行 `Claude-WSL.cmd install-apps`，经固定出口下载所选组件的应用。
6. 运行 `Claude-WSL.cmd code`。

`setup` 会请求一次管理员权限，用来添加防火墙规则，让 WSL 能访问专用代理。安装 Ubuntu 软件包时还没有固定出口，这一步使用 Windows 的普通网络。

## 从旧版升级

1. 保存 WSL 里的工作，备份整个发行版：`wsl --export Claude-WSL claude-wsl-backup.tar`。
2. 在原来的仓库目录更新代码。`runtime/proxy/` 里的代理配置和 mihomo 会保留。
3. 运行 `Claude-WSL.cmd setup`。询问组件时直接回车，只更新已有的部分。
4. 运行 `Claude-WSL.cmd panel`，点“恢复网络”，确认显示“出口已锁定”。

项目文件、登录状态和主目录里改过的配置都会保留。被替换的系统文件会先存到发行版内的 `/var/backups/claude-wsl`。

## 删除旧版重新安装

`wsl --unregister` 会永久删除发行版里的全部文件，包括项目和登录状态。先备份项目：

```bat
cmd /c "wsl -d Claude-WSL -u claude --exec tar -czf - -C /home/claude projects > claude-projects.tar.gz"
```

确认文件大小正常后，在项目目录运行：

```bat
Claude-WSL.cmd stop
wsl --unregister Claude-WSL
wsl --shutdown
```

`wsl --shutdown` 会关闭所有 WSL 发行版，包括 Docker Desktop，请先保存其中的工作。这一步用来清除残留的断网规则，否则新装的环境无法联网。

更新代码后按“安装”一节重新运行 `Claude-WSL.cmd setup`。`runtime/proxy/` 不受影响，留在原目录就不用重填代理。换新目录时，把整个 `runtime/proxy/` 复制过去。

恢复项目：用 `Claude-WSL.cmd import-files` 导入备份，然后在 `Claude-WSL.cmd shell` 里运行：

```sh
tar -xzf ~/Downloads/Imports/*/claude-projects.tar.gz -C ~
```

## 组件

`setup` 默认安装 `gui`。以后重新运行 `setup` 可以更新或添加组件，你在主目录里改过的配置会保留。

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

运行 `Claude-WSL.cmd help` 查看全部命令。常用的有：

| 命令 | 作用 |
| --- | --- |
| `shell`、`code`、`desktop`、`browser` | 打开终端、Claude Code、Claude Desktop、浏览器 |
| `import-files`、`import-folder` | 把 Windows 文件复制进去 |
| `panel` | 打开控制面板 |
| `maintenance` | 打开经过固定出口的 root 终端 |
| `stop` | 停止发行版和专用代理 |

手动断网后，守卫不会自行恢复。点面板的“恢复网络”，或运行任一启动命令，会重新核验并放行。

## 限制

- 所有 WSL 2 发行版共用一个网络。Claude-WSL 运行时，其他发行版（包括 Docker Desktop 的）也不能直接联网。用 `Claude-WSL.cmd stop` 停止后恢复；如果是被 `wsl --terminate` 等其他方式结束的，运行 `wsl --shutdown` 恢复。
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
