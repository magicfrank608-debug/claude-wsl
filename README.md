# Claude-WSL

在 Windows 上管理 WSL 2 工作站的一组启动器、维护脚本和 Linux 配置。项目面向需要在 WSL 中运行 Claude Desktop、Claude Code，以及相关桌面工具的个人用户。

## 内容

- 根目录 `.cmd` 文件提供常用 Claude/WSL 入口，负责调用 `outputs/` 中的 PowerShell 脚本
- `outputs/` 包含 Claude、Cursor、Codex、文件导入和桌面维护脚本
- `work/linux/` 包含 WSL 内的安装、桌面集成、网络和验证脚本
- `work/rebuild/` 包含离线重建和发布检查工具
- `runtime/prepare-proxy.cjs` 提供代理准备逻辑的可复用模板

本仓库只发布脚本和文档。运行日志、网络审计结果、会话记录、代理配置、虚拟磁盘、安装缓存和本机备份不会纳入版本控制。

## 使用

1. 在 Windows PowerShell 中克隆仓库。
2. 根据本机 WSL 发行版和网络环境检查脚本中的路径与参数。
3. 运行根目录的 `Start-Claude-WSL.cmd`，或使用 `outputs/Start-WSL-Maintenance.ps1 -Mode Check` 做只读检查。
4. 修改启动器后运行 `powershell.exe -NoProfile -File .\work\tests\Test-ProxyRestart.ps1`。

首次使用前请阅读 `outputs/使用说明.md` 与 `work/rebuild/README.md`。脚本可能需要管理员权限、WSL 2、Windows Terminal、Node.js 或已安装的桌面应用。

## 安全与合规

请只填入你自己管理的代理、账号和网络配置，并将私密配置放在本机的 `runtime/proxy/` 中。不要把访问令牌、SSH 私钥、订阅链接或真实网络审计结果提交到仓库。Claude、Anthropic、Cursor、OpenAI 等名称和商标归其各自所有者，本项目与这些公司没有隶属关系。

## 许可证

本项目采用 MIT 许可证，详见 [LICENSE](LICENSE)。


