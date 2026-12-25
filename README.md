# Claude-WSL

在 Windows 上管理 WSL 2 工作站的一组启动器、维护脚本和 Linux 配置。项目面向需要在 WSL 中运行 Claude Desktop、Claude Code，以及相关桌面工具的个人用户。

## 内容

- 根目录仅保留 `Claude-WSL.cmd`，通过子命令调用 `outputs/` 中的 PowerShell 脚本
- `outputs/` 包含 Claude、Cursor、Codex、文件导入和桌面维护脚本
- `panel/` 包含本机控制面板，用于配置代理、固定出口 IP 和断网开关
- `work/linux/` 包含 WSL 内的安装、桌面集成、网络和验证脚本
- `work/rebuild/` 包含离线重建和发布检查工具
- `runtime/prepare-proxy.cjs` 提供代理准备逻辑的可复用模板

本仓库只发布脚本和文档。运行日志、网络审计结果、会话记录、代理配置、虚拟磁盘、安装缓存和本机备份不会纳入版本控制。

## 使用

1. 在 Windows PowerShell 中克隆仓库。
2. 根据本机 WSL 发行版和网络环境检查脚本中的路径与参数。
3. 运行 `Claude-WSL.cmd shell`，或使用 `outputs/Start-WSL-Maintenance.ps1 -Mode Check` 做只读检查。
4. 修改启动器后运行 `powershell.exe -NoProfile -File .\work\tests\Test-ProxyRestart.ps1`。

首次使用前请阅读 `outputs/使用说明.md` 与 `work/rebuild/README.md`。脚本可能需要管理员权限、WSL 2、Windows Terminal、Node.js 或已安装的桌面应用。

## 控制面板

运行 `Claude-WSL.cmd panel`，浏览器会打开仅本机可访问的面板。需要 Node.js 18.16 或更高版本、`runtime/proxy/mihomo.exe` 和已部署的 `Claude-WSL` 发行版。

- **上游代理**：第一跳，可填多个，按顺序故障切换。
- **固定 IP 出口**：第二跳 SOCKS5 代理，以及预期的公网出口 IP。
- **保存并应用**：先断网，再写入配置、锁定出口 IP、重启专用代理，两个检测点都返回预期 IP 后才放行。任何一步失败都保持断网。
- **立即断网 / 恢复网络**：手动控制出口守卫。手动断网后守卫不会自动恢复；点“恢复网络”或运行其他启动命令会重新核验并放行。

凭据保存在本机 `runtime/proxy/`，不会回传给浏览器。修改后可运行 `node --test work/tests/test-panel.cjs`。离线发布包目前不含面板。

## 安全与合规

请只填入你自己管理的代理、账号和网络配置，并将私密配置放在本机的 `runtime/proxy/` 中。不要把访问令牌、SSH 私钥、订阅链接或真实网络审计结果提交到仓库。Claude、Anthropic、Cursor、OpenAI 等名称和商标归其各自所有者，本项目与这些公司没有隶属关系。

## 许可证

本项目采用 MIT 许可证，详见 [LICENSE](LICENSE)。



