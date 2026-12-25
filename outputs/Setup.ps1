# Check this computer, install Claude-WSL, or update an existing installation.
# Runs in Windows PowerShell 5.1 and PowerShell 7.
param(
    [string]$Image,              # Ubuntu 24.04 .wsl image or root file system archive
    [string]$ExpectedIp,         # Public IPv4 that websites must see
    [string]$Components,         # Comma-separated, see work/rebuild/guest/components.json
    [string]$Proxy,              # HTTP proxy used only while downloading Ubuntu packages
    [string]$Mihomo,             # mihomo.exe to copy into runtime/proxy
    [string]$InstallDirectory = (Join-Path $env:LOCALAPPDATA 'Claude-WSL-Distro'),
    [switch]$Yes,                # Update without asking
    [switch]$CheckOnly
)
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
. (Join-Path $PSScriptRoot 'Native-Process.ps1')
$name = 'Claude-WSL'
$firewallRule = 'Claude-WSL-Proxy'
$root = Split-Path -Parent $PSScriptRoot
$proxyDirectory = Join-Path $root 'runtime/proxy'
$proxyExe = Join-Path $proxyDirectory 'mihomo.exe'
$stage = '/var/lib/claude-workstation-rebuild/source'
$wsl = Join-Path $env:SystemRoot 'System32/wsl.exe'

function Get-Distributions {
    # Windows PowerShell turns redirected stderr into errors when the preference is Stop.
    $ErrorActionPreference = 'Continue'
    if (!(Test-Path -LiteralPath $wsl)) { return @() }
    @(& $wsl --list --quiet 2>$null | ForEach-Object { $_.Replace([string][char]0, '').Trim() } | Where-Object { $_ })
}
function Invoke-Guest([string[]]$Arguments, [string]$Failure) {
    & $wsl -d $name -u root --exec @Arguments
    if ($LASTEXITCODE -ne 0) { throw $Failure }
}
# Read-only: starts no distribution, proxy or service.
function Get-Checks {
    $ErrorActionPreference = 'Continue'
    function New-Check($Name, $Ok, $Detail, [switch]$Later) {
        [pscustomobject]@{Name=$Name; Ok=[bool]$Ok; Detail=$Detail; Later=[bool]$Later}
    }
    New-Check '处理器' ($env:PROCESSOR_ARCHITECTURE -eq 'AMD64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'AMD64') '需要 x64 Windows'
    $wslVersion = if (Test-Path -LiteralPath $wsl) { (& $wsl --version 2>$null | Select-Object -First 1) -replace '[^0-9.]', '' }
    New-Check 'WSL 2' $wslVersion $(if ($wslVersion) { $wslVersion } else { '运行 wsl --install --no-distribution，再运行 wsl --update' })
    $config = Join-Path $env:USERPROFILE '.wslconfig'
    $mode = if (Test-Path -LiteralPath $config) {
        [regex]::Match((Get-Content -LiteralPath $config -Raw), '(?im)^\s*networkingMode\s*=\s*"?(\w+)').Groups[1].Value
    }
    New-Check 'WSL 网络模式' (!$mode -or $mode -eq 'nat') $(if ($mode) { "当前为 $mode，需要 NAT（在 .wslconfig 中删除 networkingMode）" } else { 'NAT' })
    $node = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $nodeVersion = if ($node) { (& $node.Source --version) -replace '^v', '' }
    New-Check 'Node.js' ($nodeVersion -and [version]$nodeVersion -ge [version]'18.16') $(if ($nodeVersion) { "$nodeVersion（需要 18.16 以上）" } else { '安装 Node.js 18.16 以上版本并加入 PATH' })
    New-Check 'mihomo' (Test-Path -LiteralPath $proxyExe) 'runtime/proxy/mihomo.exe' -Later
    New-Check '防火墙规则' (Test-FirewallRule) '允许 WSL 访问专用代理' -Later
    New-Check '发行版' ((Get-Distributions) -contains $name) $name -Later
    New-Check '代理配置' (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) '用 Claude-WSL.cmd panel 填写' -Later
}
function Write-Checks($Checks) {
    foreach ($check in $Checks) {
        $state = if ($check.Ok) { '[正常]' } elseif ($check.Later) { '[待办]' } else { '[缺少]' }
        $color = if ($check.Ok) { 'Green' } elseif ($check.Later) { 'Yellow' } else { 'Red' }
        Write-Host "$state $($check.Name)：$($check.Detail)" -ForegroundColor $color
    }
}
function Select-File([string]$Title, [string]$Filter) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = New-Object Windows.Forms.OpenFileDialog
    try {
        $dialog.Title = $Title
        $dialog.Filter = $Filter
        if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { throw '已取消。' }
        $dialog.FileName
    } finally { $dialog.Dispose() }
}
function Test-ExitAddress([string]$Value) {
    $address = $null
    [Net.IPAddress]::TryParse($Value, [ref]$address) -and $address.AddressFamily -eq 'InterNetwork' -and $address.ToString() -eq $Value
}
# The installed distribution mounts no Windows drive, so sources always travel through stdin.
function Copy-GuestSources {
    Invoke-Guest @('/bin/rm', '-rf', '--', $stage) '无法清理旧的安装文件。'
    Invoke-Guest @('/usr/bin/install', '-d', '-m', '0700', $stage) '无法创建安装目录。'
    $receiver = Start-NativeProcess $wsl -RedirectInput @('-d', $name, '-u', 'root', '--exec', '/usr/bin/tar', '--no-same-owner', '-xf', '-', '-C', $stage)
    $receiverError = $receiver.StandardError.ReadToEndAsync()
    $sender = Start-NativeProcess (Join-Path $env:SystemRoot 'System32/tar.exe') -WorkingDirectory $root @('-cf', '-', 'work/linux', 'work/rebuild/guest')
    # tar.exe cannot open a path outside the system code page, but it can start inside one.
    $senderError = $sender.StandardError.ReadToEndAsync()
    try { $sender.StandardOutput.BaseStream.CopyTo($receiver.StandardInput.BaseStream) }
    finally { $receiver.StandardInput.BaseStream.Dispose() }
    $sender.WaitForExit()
    $receiver.WaitForExit()
    if ($sender.ExitCode -ne 0) { throw "读取安装文件失败：$($senderError.Result)" }
    if ($receiver.ExitCode -ne 0) { throw "复制安装文件失败：$($receiverError.Result)" }
}
function Install-Proxy {
    if (Test-Path -LiteralPath $proxyExe) { return }
    if (!$Mihomo) {
        Write-Host "`n请选择 Windows x64 版 mihomo.exe（从 github.com/MetaCubeX/mihomo/releases 下载并解压）。"
        $script:Mihomo = Select-File '选择 mihomo.exe' 'mihomo (*.exe)|*.exe'
    }
    # Read everything: stopping the pipeline early would end the program with a random exit code.
    $version = @(& $Mihomo -v)[0]
    if ($LASTEXITCODE -ne 0 -or $version -notmatch 'Mihomo') { throw '选择的文件不是 mihomo。' }
    $null = New-Item -ItemType Directory -Force -Path $proxyDirectory
    Copy-Item -LiteralPath $Mihomo -Destination $proxyExe
    Write-Host "已安装 $version"
}
# The rule names the program, so it must be replaced when the project moves.
function Test-FirewallRule {
    $rule = Get-NetFirewallRule -Name $firewallRule -ErrorAction SilentlyContinue
    [bool]($rule -and ($rule | Get-NetFirewallApplicationFilter).Program -eq [IO.Path]::GetFullPath($proxyExe))
}
# WSL reaches the proxy through Windows Firewall. mihomo listens only on the WSL gateway address.
function Install-FirewallRule {
    if (Test-FirewallRule) { return }
    $program = (Get-Item -LiteralPath $proxyExe).FullName.Replace("'", "''")
    # Dismissing the Windows prompt leaves a block rule, which wins over an allow rule.
    $command = @"
`$ErrorActionPreference = 'Stop'
Get-NetFirewallApplicationFilter -Program '$program' -ErrorAction SilentlyContinue | Get-NetFirewallRule |
    Where-Object { `$_.Action -eq 'Block' -and `$_.Direction -eq 'Inbound' } | Remove-NetFirewallRule
Remove-NetFirewallRule -Name '$firewallRule' -ErrorAction SilentlyContinue
`$null = New-NetFirewallRule -Name '$firewallRule' -DisplayName 'Claude-WSL proxy (WSL only)' -Direction Inbound -Action Allow ``
    -Program '$program' -Protocol TCP -LocalPort 17897 -RemoteAddress LocalSubnet -Profile Any
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    Write-Host '正在添加防火墙规则，请在弹出的窗口中允许管理员权限。'
    $arguments = @{FilePath=(Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'); Wait=$true; PassThru=$true; WindowStyle='Hidden'
        ArgumentList=@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)}
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (!$admin) { $arguments.Verb = 'RunAs' }
    try { $result = Start-Process @arguments } catch { $result = $null }
    if (!$result -or $result.ExitCode -ne 0) { Write-Host '没有添加防火墙规则。如果出口检测无响应，请重新运行 setup。' -ForegroundColor Yellow }
}
function Install-Distribution {
    if (!$ExpectedIp) { $script:ExpectedIp = (Read-Host '网站应看到的公网出口 IPv4（由代理供应商提供）').Trim() }
    if (!(Test-ExitAddress $ExpectedIp)) { throw '公网出口 IP 须为 IPv4 地址。' }
    if (!((Get-Distributions) -contains $name)) {
        if (!$Image) {
            Write-Host '请选择 Ubuntu 24.04 的 WSL 镜像（从 releases.ubuntu.com/noble 下载 .wsl 文件）。'
            $script:Image = Select-File '选择 Ubuntu 24.04 WSL 镜像' 'WSL 镜像 (*.wsl;*.tar.gz;*.tar.xz)|*.wsl;*.gz;*.xz'
        }
        # Removing a distribution can leave its empty directory behind.
        if (Get-ChildItem -LiteralPath $InstallDirectory -Force -ErrorAction SilentlyContinue | Select-Object -First 1) { throw "安装目录不是空的：$InstallDirectory" }
        & $wsl --import $name $InstallDirectory $Image --version 2
        if ($LASTEXITCODE -ne 0) { throw '导入 Ubuntu 失败。' }
    }
    Copy-GuestSources
    $options = @('--ip', $ExpectedIp, '--with', $Components)
    if ($Proxy) { $options += @('--proxy', $Proxy) }
    Invoke-Guest (@('/bin/bash', "$stage/work/linux/bootstrap.sh") + $options) '安装未完成。如果提示网络不可达，先运行 wsl --shutdown（会关闭所有 WSL 发行版）。然后重新运行 setup 即可继续。'
}
function Update-Distribution {
    Write-Host '更新会重启 Claude-WSL，其中正在运行的程序会被结束。主目录里你改过的配置会保留，被替换的文件会先备份。'
    if (!$Yes -and (Read-Host '继续？输入 y 确认') -ne 'y') { throw '已取消。' }
    Copy-GuestSources
    $add = if ($Components) { @('--with', $Components) } else { @() }
    if ($Components) {
        # The installed distribution reaches the package mirror only through its verified exit.
        & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Init
        if ($LASTEXITCODE -ne 0) { throw '固定出口不可用，无法下载新组件。请先在面板中修好代理。' }
        $route = (& $wsl -d $name -u root --exec ip -j route | ConvertFrom-Json) | Where-Object dst -eq 'default' | Select-Object -First 1
        Invoke-Guest (@('/usr/local/sbin/claude-workspace', 'admin', $route.gateway, '/bin/bash', "$stage/work/linux/bootstrap.sh", '--packages-only') + $add) '下载新组件失败。'
    }
    Invoke-Guest (@('/usr/bin/python3', "$stage/work/rebuild/guest/deploy.py", 'install', '--adopt') + $add) '更新失败。旧文件的备份在 /var/backups/claude-wsl。'
}

try {
    $checks = @(Get-Checks)
    Write-Checks $checks
    if ($CheckOnly) { exit [int](@($checks | Where-Object { !$_.Ok -and !$_.Later }).Count -gt 0) }
    if ($checks | Where-Object { !$_.Ok -and !$_.Later }) { throw '请先解决标为“缺少”的项目。' }

    $installed = $false
    if ((Get-Distributions) -contains $name) {
        & $wsl -d $name -u root --exec /usr/bin/test -x /usr/local/sbin/claude-egress-guard
        $installed = $LASTEXITCODE -eq 0
    }
    if (!$PSBoundParameters.ContainsKey('Components') -and !$Yes) {
        $list = Get-Content -LiteralPath (Join-Path $root 'work/rebuild/guest/components.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        Write-Host "`n可选组件："
        foreach ($item in $list.PSObject.Properties) { Write-Host ('  {0,-8} {1}' -f $item.Name, $item.Value.about) }
        $prompt = if ($installed) { '要新增的组件，逗号分隔，直接回车只更新' } else { '要安装的组件，逗号分隔，直接回车安装 gui' }
        $Components = (Read-Host $prompt).Replace('，', ',').Replace(' ', '')
    }
    if (!$Components -and !$installed) { $Components = 'gui' }
    if ($installed) { Update-Distribution } else { Install-Distribution }
    if ($installed) { & $wsl -d $name -u root --exec /usr/local/sbin/claude-egress-guard remove }
    & $wsl --terminate $name
    Install-Proxy
    Install-FirewallRule
    Write-Host "`n完成。接下来："
    Write-Host '  1. Claude-WSL.cmd panel        填写代理并核验出口'
    Write-Host '  2. Claude-WSL.cmd install-apps 安装 Node、Firefox、Claude Code 和 Claude Desktop'
    Write-Host '  3. Claude-WSL.cmd code         启动 Claude Code'
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
