# Claude-WSL 离线重建

安装源含固定版本的 Ubuntu 24.04 WSL 种子、相对种子新增或升级的 Debian 安装包、已安装的独立程序、Linux 工作站配置和 Windows 启动器。可将整个 ZIP 拷到另一目录或机器，解压到本地 NTFS 磁盘。保留包外的同名 `.sha256` 以便核对传输。

Windows 端需要可用的 x64 WSL 2、PowerShell 7 和 Windows Python 3.10 或更高版本，命令分别为 `wsl.exe`、`pwsh.exe`、`python.exe`。正式启动器另需 Windows Node.js。图形应用需要 WSLg 或配套远程桌面。安装包和解压目录各约 3.4 GB，演练还会新建动态虚拟磁盘。

## 在本机演练

在解压目录打开 PowerShell。第一条命令按发布清单校验文件；后两条导入全新 WSL 发行版，再独立核验。可自行更改示例名称及磁盘位置，安装目录的父目录须已存在。

```powershell
python -B work/rebuild/package.py check .
$target = Join-Path $env:LOCALAPPDATA 'Claude-Rebuild-Demo'
python -B work/rebuild/rebuild.py build --name Claude-Rebuild-Demo --directory $target --fresh-dev-data
python -B work/rebuild/rebuild.py verify --name Claude-Rebuild-Demo --fresh-dev-data
wsl --terminate Claude-Rebuild-Demo
```

演练名称须以 `Claude-Rebuild-` 开头。安装器拒绝已注册的名称和已存在的目标目录。中断的目标保留供排查，重做演练可换一个新名称和目录。软件安装与测试在仅有回环接口的 Linux 网络命名空间执行，WSL 通过标准输入接收介质。演练禁用 Windows 盘自动挂载、互通和正式网络守护启动项。GUI、远程访问、账号登录和正式出口需在目标机单独验收。

`--fresh-dev-data` 用于创建空的开发数据库及新的本地凭据。需要迁移原有数据时，请省略此选项并恢复自己的数据备份。重新核验本身不会初始化数据库。

## 在新的 Windows 主机恢复工作站

1. 准备上面的主机依赖。将 `windows/workspace` 复制到新主机上的长期目录，按 `windows/README.md` 部署 Windows 启动器、固定出口所需的私有参数及所需桌面组件。保留一份干净的发布包。
2. 在当前用户下确认 `wsl --list --quiet` 中没有 `Claude-WSL`。通过个人备份提供仅一行公网 IPv4 的站点文件。可选的 `--site-dir` 读取获准使用的 SSH 客户端公钥及 Android 分享配置，具体文件名见 `work/rebuild/guest/README.md`。
3. 在发布包目录下执行下面示例。设置文件路径为自己的私有文件位置。首次运行前恢复 Windows 侧配套输入，再用原有启动入口检查服务状态和出口。SSH 与 RDP 会生成新的主机身份，重新核对客户端信任的指纹。

```powershell
$target = Join-Path $env:LOCALAPPDATA 'Claude-WSL-Distro'
$pin = Read-Host '请输入预期出口 IPv4 文件的完整路径'
python -B work/rebuild/rebuild.py build --production --name Claude-WSL --directory $target --expected-ip-file $pin
python -B work/rebuild/rebuild.py verify --production --name Claude-WSL
```

项目文件、历史会话、账号登录、数据库内容、个人软件扩展、浏览器资料和设备私钥由个人备份恢复。固定出口的站点配置通过私有通道提供。旧实例的 `ext4.vhdx` 不属于此安装源。

## 维护安装源

作者工作区中的 Linux 受管内容位于 `work/linux`，安装路径、权限和 SHA-256 位于 `work/rebuild/guest/files.json`。运行 `python -B work/rebuild/guest/Verify-Live.py --distro Claude-WSL` 可只读核对当前实例受管文件。基础软件锁位于 `work/rebuild/base/base-lock.json`，含种子哈希、包版本、架构、独立介质哈希和独立程序的关键文件哈希。Windows 源文件清单和可移植模板位于作者工作区的 `work/rebuild/host`。

在作者工作区或干净的解压目录执行 `python -B work/rebuild/package.py pack <新文件.zip>` 可发布新包。打包器只选取清单中的文件，完成后逐项回读归档并生成外部 SHA-256。可用 `python -B work/rebuild/package.py check <文件.zip>` 检查已有归档。
