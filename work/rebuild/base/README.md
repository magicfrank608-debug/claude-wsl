# 离线软件基线

从工作区的 Ubuntu 24.04 WSL 种子开始恢复。此版锁定 900 个已安装 Debian 包的名称、架构、版本、自动安装标记及 hold 状态。种子与目标的差量为 473 个安装包。恢复所需的第三方桌面软件也已放进介质。

| 安装材料 | 用途 |
| --- | --- |
| work/ubuntu-24.04.wsl | 原始 Ubuntu 种子，SHA256 记录在 base-lock.json 中 |
| media/debs | 文件名为 SHA256 的发行商安装包，合计约 1.54 GB |
| media/tools.tar.gz | 已安装的 Node、Firefox、Claude CLI、Codex CLI、Pi、Agy、Devin 和辅助工具，约 1.38 GB |
| base-lock.json | 受信任 APT 缓存提供的软件包 SHA256、官方来源、版本锁、程序内容摘要及种子状态 |

日常重建请使用上一级总入口。分层调试可在已导入的全新验收发行版上运行以下命令。

~~~powershell
.\work\rebuild\base\Install-Base.ps1 -Distro Claude-Rebuild-Review-20261119
.\work\rebuild\base\Install-Base.ps1 -Distro Claude-Rebuild-Review-20261119 -VerifyOnly
~~~

Windows 侧需要 Python 3.10 或更高版本。安装脚本通过 WSL 标准输入传送锁定文件，在仅有回环接口的临时网络命名空间中校验所有制品。APT 仅使用本地文件，并在安装期间阻止服务启动。验收检查 dpkg 完整性、软件包精确版本和选择状态、14 个程序摘要，再用普通用户和临时 HOME 执行 4 个版本命令。程序可以依赖本机 CPU 和 WSLg；这里的 CLI 验收不覆盖实际 GUI 登录。

Prepare-Base.py 可以按版本锁补回丢失的 deb。Windows 使用 HTTPS 读取 Ubuntu 和厂商公共仓库。常规 Ubuntu 镜像淘汰旧版本时使用锁中日期对应的 Ubuntu 官方快照，两条来源都校验同一 SHA256。离线保管整套材料可避免第三方仓库撤回历史包导致恢复中断。程序压缩包应随材料保存，此文件来自 pack-tools.py 列出的程序白名单。

在独立的新发布目录中执行 Prepare-Base.py --capture 可以重新采集运行版。程序白名单中含随版本变化的路径，新版本采集前应核对。此操作以受信任的原机安装作为非 deb 二进制来源；记录摘要用于检验它们与该版本的一致性。浏览器资料、SSH 身份、AI 登录、数据服务库和用户项目需按用户自己的备份单独恢复。
