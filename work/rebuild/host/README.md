# Windows 工作站恢复

下列命令在解压后的 windows 目录、以注册 Claude-WSL 的同一 Windows 用户运行。先按发布包根目录 README 校验文件。WSL 演练只需要根目录的重建入口。下面的步骤用于新主机上的正式实例。

## 启动器与固定出口

主机需要 x64 Windows、WSL 2、Windows PowerShell 5.1、PowerShell 7 和可从 PATH 调用的 Windows Node.js。运行发行版重建工具还需要 Windows Python 3.10 以上。WSLg 用于本地 Linux 图形窗口。发布包包含受管启动器、专用 mihomo.exe 和离线 Linux 软件。WSL、Windows 工具和驱动由主机提供。

把 workspace 复制到当前用户的长期目录。保留目录层级；后续移动会影响已绑定路径的计划任务与快捷方式。

~~~powershell
$workspace = Join-Path $env:LOCALAPPDATA 'Claude-WSL-Workspace'
if (Test-Path -LiteralPath $workspace) { throw '请选择新的工作区目录' }
Copy-Item -LiteralPath .\workspace -Destination $workspace -Recurse
Get-Command wsl.exe,pwsh.exe,node.exe,python.exe
$private = Read-Host '输入已恢复的私有代理参数目录'
.\Initialize-ProxyInputs.ps1 -Workspace $workspace -PrivateInputDirectory $private
~~~

在受保护的独立目录里放入三个文件。请勿复制整个运行目录，也不要把私有文件放入发布包。

- 当前多节点配置使用 `upstreams.json`，旧版单节点配置使用 `node.json`。只放其中一个。
- `exit.json` 来自个人私有备份。
- `approved-exit.pin` 单独存一行经确认的代理服务器 IPv4。Linux 生产安装另需经确认的公网出口 IPv4，用于根目录文档中的 `--expected-ip-file`。

初始化器在复制前后离线校验输入并限制新机目录权限。实际出口复核需要供应商及检测站点可达。

Linux 生产恢复完成后用新工作区的 Claude-WSL.cmd shell 进入终端。启动器工作区与发行版的虚拟磁盘分别使用独立目录。应用、导入及本地桌面的入口均在工作区根目录。需要 Windows Cursor 时，将 Cursor.exe 加入 PATH 或将其完整路径设为环境变量 CLAUDE_WSL_CURSOR_PATH。

## 本机 Cursor SSH

1. 安装 Windows OpenSSH Client。使用自己保管的客户端私钥，或用 ssh-keygen 生成新的 Ed25519 密钥对，文件名为 ~/.ssh/id_ed25519_claude_wsl_cursor。如果该位置已有密钥，保留原文件。只将 .pub 公钥提供给 Linux 生产安装的 site-dir，文件名为 cursor-authorized-keys。
2. 将 profile/ssh_config_claude_wsl 复制到自己的 ~/.ssh/ssh_config_claude_wsl，在 ~/.ssh/config 的第一个 Host 段之前加入一行 **Include ~/.ssh/ssh_config_claude_wsl**。如有同名别名，合并已有配置。模板中的 ProxyCommand 指向系统 wsl.exe。如果系统目录不同于 C:\Windows，请修改该路径。
3. 新实例会生成新的 SSH 主机密钥。通过本机 WSL 取得可信公钥，在用户专用的 known_hosts 文件中固定该身份。下面的命令保护已有文件。

~~~powershell
$env:WSL_UTF8='1'
$pub = & wsl.exe -d Claude-WSL -u root --exec cat /home/claude/.local/share/cursor-ssh/host_ed25519.pub
if ($LASTEXITCODE -ne 0 -or $pub -notmatch '^ssh-ed25519\s+([A-Za-z0-9+/]+=*)(?:\s|$)') { throw '无法读取新实例公钥' }
$known = Join-Path $env:USERPROFILE '.ssh\known_hosts_claude_wsl_cursor'
if (Test-Path -LiteralPath $known) { throw '请核对已有主机记录并手动合并新公钥' }
"claude-wsl-isolated ssh-ed25519 $($Matches[1])" | Set-Content -LiteralPath $known -Encoding ascii
~~~

## 可选远程桌面

需要从获准的 Tailscale 设备用 RDP 接入时，先安装并登录 Windows Tailscale。在同一 WSL 所有者的管理员 PowerShell 窗口，用前面工作区的绝对路径运行以下命令。

~~~powershell
.\Install-DesktopTasks.ps1 -Workspace $workspace
~~~

安装器复制四个管理脚本到 %ProgramData%\ClaudeWslDesktop，绑定工作区，注册 Prepare 与 Network 两个登录任务。初始状态为禁用。使用 ProgramData 中的桌面管理脚本启用、检查或停用。

复制 templates/WSL-Desktop.rdp.in，扩展名改为 .rdp。将 __TAILSCALE_IPV4__ 替换成 Windows 主机的 Tailscale IPv4，将 __RDP_USER__ 替换成该实例的 RDP 用户。保留端口 3390 和重定向设置，在客户端用 Windows 远程桌面连接并核对新证书。密码在首次启动远程桌面时随机生成，用 `Manage-Desktop.ps1 -Action Credential` 查看。DPAPI 数据和登录凭据由目标机重新生成或输入。

## 可选远程 SSH

这个组件用于另一台已登记设备通过 Tailscale 接入 WSL。需要宿主用户的管理员权限、OpenSSH 和 Tailscale。安装 Windows OpenSSH Server 可能需要 Windows 更新或预装离线功能介质。也可向安装器提供本机的官方签名 Tailscale MSI。安装会配置专用 Windows sshd、登录任务和防火墙，并将接电时睡眠设置为永不。已有其他用途的 sshd 时，安装器会拒绝替换其配置。

~~~powershell
.\programdata\ClaudeWslRemote\Install-Host.ps1 -Workspace $workspace
~~~

在同一 WSL 所有者的管理员 PowerShell 窗口执行；需要安装 Tailscale 时追加 -TailscaleMsi 和 MSI 的绝对路径。该入口将脚本复制到 %ProgramData%\ClaudeWslRemote 并生成新的主机身份。使用该目录中的 Manage-Remote.ps1 执行 Status 和 ConfigureNetwork。远端客户端通过 Setup-Client.ps1 -Action GenerateKeys 生成设备密钥。宿主用 AddClient 登记设备公钥及 Tailscale 地址，用 ExportClient 生成客户资料。远端再从导出目录执行 Setup-Client.ps1 -Action InstallConfig 并核对指纹。

profile/.wslconfig.example 与 profile/.wslgconfig.example 是可选的用户全局配置示例。按目标机资源和显示设备合并所需项目，保留其他发行版使用的设置。



