# Check this computer, install Claude-WSL, update it, or replace it with a new installation.
# Runs in Windows PowerShell 5.1 and PowerShell 7.
param(
    [string]$Image,              # Ubuntu 24.04 .wsl image. Downloaded when omitted
    [string]$ExpectedIp,         # Public IPv4 that websites must see
    [string]$Components,         # Comma-separated, see work/rebuild/guest/components.json
    [string]$Proxy,              # HTTP proxy used only while downloading Ubuntu packages
    [string]$Mihomo,             # mihomo.exe. Downloaded when omitted
    [string]$InstallDirectory = (Join-Path $env:LOCALAPPDATA 'Claude-WSL-Distro'),
    [switch]$Reinstall,          # Back up personal files, delete the old installation, install and restore
    [switch]$Yes,                # Ask nothing
    [switch]$ProxyOnly,          # Only download mihomo
    [switch]$CheckOnly,
    [switch]$Json                # With -CheckOnly: print the result for the control panel
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
. (Join-Path $PSScriptRoot 'Native-Process.ps1')
. (Join-Path $PSScriptRoot 'Download.ps1')
$name = 'Claude-WSL'
$firewallRule = 'Claude-WSL-Proxy'
$root = Split-Path -Parent $PSScriptRoot
$customDirectory = $PSBoundParameters.ContainsKey('InstallDirectory')
$proxyDirectory = Join-Path $root 'runtime/proxy'
$proxyExe = Join-Path $proxyDirectory 'mihomo.exe'
$downloads = Join-Path ([IO.Path]::GetTempPath()) 'claude-wsl-setup'
$backups = Join-Path $env:LOCALAPPDATA 'Claude-WSL-Backup'
$pending = Join-Path $backups 'pending.json'  # A backup that still has to be restored
$record = Join-Path $root 'runtime/components.json'  # What is installed, for the panel
$personal = 'projects', '.claude', '.claude.json', '.gitconfig', '.ssh'
$stage = '/var/lib/claude-workstation-rebuild/source'
$wsl = Join-Path $env:SystemRoot 'System32/wsl.exe'

# The control panel shows these lines as steps.
function Write-Phase([string]$Text) { Write-Host "`n== $Text" }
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
    New-Check 'WSL 2' $wslVersion $(if ($wslVersion) { $wslVersion } else { '还没有安装 Windows 的 Linux 支持' })
    $config = Join-Path $env:USERPROFILE '.wslconfig'
    $mode = if (Test-Path -LiteralPath $config) {
        [regex]::Match((Get-Content -LiteralPath $config -Raw), '(?im)^\s*networkingMode\s*=\s*"?(\w+)').Groups[1].Value
    }
    New-Check 'WSL 网络模式' (!$mode -or $mode -eq 'nat') $(if ($mode) { "当前为 $mode，需要 NAT" } else { 'NAT' })
    $node = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $nodeVersion = if ($node) { (& $node.Source --version) -replace '^v', '' }
    New-Check 'Node.js' ($nodeVersion -and [version]$nodeVersion -ge [version]'18.16') $(if ($nodeVersion) { "$nodeVersion（需要 18.16 以上）" } else { '安装 Node.js 18.16 以上版本并加入 PATH' })
    New-Check 'mihomo' (Test-Path -LiteralPath $proxyExe) 'runtime/proxy/mihomo.exe' -Later
    New-Check '防火墙规则' (Test-FirewallRule) '允许 WSL 访问专用代理' -Later
    New-Check '发行版' ((Get-Distributions) -contains $name) $name -Later
    New-Check '代理配置' (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) '用 .\Claude-WSL panel 填写' -Later
}
function Write-Checks($Checks) {
    foreach ($check in $Checks) {
        $state = if ($check.Ok) { '[正常]' } elseif ($check.Later) { '[待办]' } else { '[缺少]' }
        $color = if ($check.Ok) { 'Green' } elseif ($check.Later) { 'Yellow' } else { 'Red' }
        Write-Host "$state $($check.Name)：$($check.Detail)" -ForegroundColor $color
    }
}
function Get-UbuntuImage {
    Write-Phase '下载 Ubuntu'
    Start-DownloadProxy
    try { Save-UbuntuImage } finally { Stop-DownloadProxy }
}
function Save-UbuntuImage {
    $base = 'https://releases.ubuntu.com/noble/'
    $entry = [regex]::Matches((Get-WebText ($base + 'SHA256SUMS')), '(?m)^([0-9a-f]{64})\s+\*?(ubuntu-24\.04[0-9.]*-wsl-amd64\.wsl)\s*$') | Select-Object -Last 1
    if (!$entry) { throw "没有在 $base 找到 WSL 镜像。可以手动下载后用 -Image 指定。" }
    $target = Join-Path $downloads $entry.Groups[2].Value
    if (!(Test-Path -LiteralPath $target) -or (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $entry.Groups[1].Value) {
        Save-Download ($base + $entry.Groups[2].Value) $target $entry.Groups[1].Value
    }
    $target
}
function Get-Mihomo {
    Write-Phase '下载 mihomo'
    $release = Get-WebText 'https://api.github.com/repos/MetaCubeX/mihomo/releases/latest' | ConvertFrom-Json
    $asset = $release.assets | Where-Object name -match '^mihomo-windows-amd64-compatible-v[0-9.]+\.zip$' | Select-Object -First 1
    if (!$asset -or $asset.digest -notmatch '^sha256:([0-9a-f]{64})$') { throw '没有找到可校验的 mihomo 发布文件。可以手动下载后用 -Mihomo 指定。' }
    $sha256 = $Matches[1]
    $archive = Join-Path $downloads $asset.name
    Save-Download $asset.browser_download_url $archive $sha256
    $folder = Join-Path $downloads 'mihomo'
    if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
    Expand-Archive -LiteralPath $archive -DestinationPath $folder
    (Get-ChildItem -LiteralPath $folder -Filter '*.exe' | Select-Object -First 1).FullName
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
    if (!$Mihomo) { $script:Mihomo = Get-Mihomo }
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
    Write-Phase '添加防火墙规则'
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
# False for an installation that stopped half-way: deploy.py writes wsl.conf last.
function Test-Installed {
    $probe = 'if test -x /usr/local/sbin/claude-egress-guard && grep -q claude-egress-guard /etc/wsl.conf; then echo complete; else echo unfinished; fi'
    $state = "$(& $wsl -d $name -u root --exec /bin/bash -c $probe | Select-Object -Last 1)".Trim()
    if ($state -notin 'complete', 'unfinished') { throw "WSL 无法启动 $name，所以没有改动它。请重启电脑再试。如果仍然这样，而且确定里面没有需要的文件，请运行 wsl --unregister $name，再重新安装。" }
    $state -eq 'complete'
}
# Only for an unfinished installation, and only when Linux positively says so. The account
# and its home directory are among the last things an installation creates.
function Test-NoPersonalFiles {
    $probe = 'if test -e /home/claude; then cd /home/claude && ls -A && echo end-of-list; else echo no-home; fi'
    $names = @(& $wsl -d $name -u root --exec /bin/bash -c $probe | ForEach-Object { $_.Trim() })
    if (!$names.Count) { return $false }
    $names[-1] -eq 'no-home' -or ($names[-1] -eq 'end-of-list' -and !($names | Where-Object { $_ -in $personal }))
}
# Personal files of the old installation. The archive holds the Claude sign-in, so it stays
# in the user's own profile.
function Backup-Personal {
    Write-Phase '备份个人文件'
    $null = New-Item -ItemType Directory -Force -Path $backups
    $archive = Join-Path $backups ('personal-' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '.tar.gz')
    & $wsl --terminate $name | Out-Null
    $list = 'cd /home/claude && exec tar -czf - $(ls -d ' + ($personal -join ' ') + ' 2>/dev/null)'
    $process = Start-NativeProcess $wsl @('-d', $name, '-u', 'claude', '--exec', '/bin/bash', '-c', $list)
    $errors = $process.StandardError.ReadToEndAsync()
    $file = [IO.File]::Create($archive)
    try { $process.StandardOutput.BaseStream.CopyTo($file) } finally { $file.Dispose() }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw "备份失败，旧版没有改动：$($errors.Result)" }
    # Read it back completely before anything is deleted.
    $file = [IO.File]::OpenRead($archive)
    try {
        $gzip = New-Object IO.Compression.GZipStream($file, [IO.Compression.CompressionMode]::Decompress)
        $buffer = New-Object byte[] 1048576
        $size = 0
        while (($count = $gzip.Read($buffer, 0, $buffer.Length)) -gt 0) { $size += $count }
    } finally { $file.Dispose() }
    if ($size -lt 1024) { throw '备份是空的，旧版没有改动。' }
    Write-Host ('已备份项目、Claude 登录状态和 Git 设置（{0:N1} MB）：{1}' -f ($size / 1MB), $archive)
    $archive
}
function Restore-Personal([string]$Archive) {
    Write-Phase '恢复个人文件'
    $process = Start-NativeProcess $wsl -RedirectInput @('-d', $name, '-u', 'claude', '--exec', '/usr/bin/tar', '-xzf', '-', '-C', '/home/claude')
    $errors = $process.StandardError.ReadToEndAsync()
    $file = [IO.File]::OpenRead($Archive)
    try { $file.CopyTo($process.StandardInput.BaseStream) }
    finally { $process.StandardInput.BaseStream.Dispose(); $file.Dispose() }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw "恢复失败，备份仍在 ${Archive}：$($errors.Result)" }
    Write-Host '已恢复项目、Claude 登录状态和 Git 设置。'
}
# A backup that a stopped reinstallation still has to restore.
function Get-PendingBackup {
    if (!(Test-Path -LiteralPath $pending)) { return }
    $saved = try { Get-Content -LiteralPath $pending -Raw | ConvertFrom-Json } catch { $null }
    if ($saved.archive -and (Test-Path -LiteralPath $saved.archive)) { return $saved }
    Write-Host "上次重新安装留下的备份找不到了，这次不恢复。其他备份在 $backups。" -ForegroundColor Yellow
    Move-Item -LiteralPath $pending -Destination "$pending.old" -Force
}
function Read-ExpectedIp {
    if (!$ExpectedIp -and $Yes) { throw '缺少固定 IP（网站看到的地址）。请填写后再试。' }
    if (!$ExpectedIp) { $script:ExpectedIp = (Read-Host '网站应看到的公网出口 IPv4（由代理供应商提供）').Trim() }
    if (!(Test-ExitAddress $ExpectedIp)) { throw '公网出口 IP 须为 IPv4 地址。' }
}
# Everything that can fail or needs an answer happens before the old distribution is deleted.
function Remove-Distribution([bool]$Complete, $Resume) {
    if (!$ExpectedIp) {
        # Keep the configured address. The first releases stored it inside the guard.
        $find = 'cat /etc/claude-workspace/expected-egress-ip 2>/dev/null || grep -m1 ^EXPECTED /usr/local/sbin/claude-egress-guard | tr -dc 0-9.'
        $address = "$(& $wsl -d $name -u root --exec /bin/bash -c $find | Select-Object -Last 1)".Trim()
        if (Test-ExitAddress $address) { $script:ExpectedIp = $address; Write-Host "沿用原来的出口 IP：$address" }
    }
    Read-ExpectedIp
    if (!$Image) { $script:Image = Get-UbuntuImage }
    Install-Proxy
    $archive = if (!$Complete -and (Test-NoPersonalFiles)) { Write-Host '上次安装没有完成，里面还没有个人文件，不需要备份。' } else { Backup-Personal }
    Write-Host "`n接下来会永久删除旧的 $name，其中没有备份的文件（例如下载目录和数据库）会丢失。" -ForegroundColor Yellow
    Write-Host '还会运行 wsl --shutdown，关闭包括 Docker Desktop 在内的所有 WSL 环境。请先保存工作。' -ForegroundColor Yellow
    if (!$Yes -and (Read-Host '输入 DELETE 确认') -cne 'DELETE') { throw '已取消，旧版没有删除。' }
    Write-Phase '删除旧版'
    & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Stop
    # An earlier backup that was never restored holds the real files, so it stays the pending one.
    $new = $archive -and !$Resume
    if ($new) { @{archive=$archive; ip=$ExpectedIp} | ConvertTo-Json | Set-Content -LiteralPath $pending -Encoding UTF8 }
    & $wsl --unregister $name
    if ($LASTEXITCODE -ne 0) { if ($new) { Remove-Item -LiteralPath $pending }; throw '无法删除旧版。' }
    # Older versions leave their firewall rules in the shared WSL network.
    & $wsl --shutdown
}
function Test-GateOpen {
    $status = & $wsl -d $name -u root --exec /usr/local/sbin/claude-egress-guard status
    [bool]($LASTEXITCODE -eq 0 -and ($status | ConvertFrom-Json).open)
}
# Returns once the exit is verified. The user fills in the panel when no working proxy is saved.
function Connect-Workspace {
    if (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) {
        Write-Phase '核验固定 IP'
        & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Init | Out-Null
        if ($LASTEXITCODE -eq 0) { return $true }
    }
    if ($Yes) { return $false }
    Write-Host "`n已打开控制面板。请填写代理，点“保存并应用”。核验通过后，这里会自动继续。" -ForegroundColor Cyan
    Start-Process -FilePath node.exe -ArgumentList ('"' + (Join-Path $root 'panel/server.cjs') + '"')
    while (!(Test-GateOpen)) { Start-Sleep -Seconds 3 }
    $true
}
# 127.0.0.1 in WSL is not the one in Windows, so apt reaches the proxy at the WSL gateway, where the
# firewall rule of the dedicated proxy applies. Only during a first installation, before the workspace can run.
function Start-PackageProxy {
    if (!(Get-SystemProxy 'http://archive.ubuntu.com/') -and !(Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json'))) { return }
    Install-FirewallRule
    $routes = @((& $wsl -d $name -u root --exec ip -j route | ConvertFrom-Json) | ForEach-Object { $_ })
    $default = $routes | Where-Object dst -eq 'default' | Select-Object -First 1
    $connected = $routes | Where-Object { $_.prefsrc -and $_.dev -eq $default.dev } | Select-Object -First 1
    if ($default.gateway -and $connected.prefsrc) {
        Start-DownloadProxy $default.gateway 17897 $connected.prefsrc @($wsl, '-d', $name, '-u', 'root', '--exec', '/usr/bin/curl')
    }
}
function Install-Distribution {
    Read-ExpectedIp
    [IO.File]::WriteAllText($record, (@{unfinished=@($Components -split ',')} | ConvertTo-Json -Compress))
    Install-Proxy  # First, because it also carries the other downloads.
    if (!((Get-Distributions) -contains $name)) {
        if (!$Image) { $script:Image = Get-UbuntuImage }
        # Removing a distribution can leave its empty directory behind, and an interrupted import its disk.
        if (Get-ChildItem -LiteralPath $InstallDirectory -Force -ErrorAction SilentlyContinue | Select-Object -First 1) {
            if ($customDirectory) { throw "安装目录不是空的：$InstallDirectory" }
            Write-Host "$InstallDirectory 里有以前留下的文件，没有改动它们。这次装到旁边的新目录。" -ForegroundColor Yellow
            $script:InstallDirectory += '-' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss')
        }
        & $wsl --import $name $InstallDirectory $Image --version 2
        if ($LASTEXITCODE -ne 0) { throw '导入 Ubuntu 失败。' }
    } else {
        Write-Host '上次安装没有完成，现在接着装。'
        # Ends a package manager that still runs, and lets WSL write its DNS settings again.
        & $wsl --terminate $name | Out-Null
    }
    try {
        if (!$Proxy) { Start-PackageProxy }
        Write-Phase '安装 Linux 环境'
        Copy-GuestSources
        $options = @('--ip', $ExpectedIp, '--with', $Components)
        # A proxy that the user named is the only way. One that setup found may be left out.
        if ($Proxy) { $options += @('--proxy', $Proxy) } elseif ($downloadProxy) { $options += @('--try-proxy', $downloadProxy) }
        Invoke-Guest (@('/bin/bash', "$stage/work/linux/bootstrap.sh") + $options) '安装未完成。如果提示网络不可达，先运行 wsl --shutdown（会关闭所有 WSL 发行版）。然后重新运行 setup 即可继续。'
    } finally { Stop-DownloadProxy }
}
function Update-Distribution {
    Write-Host '更新会重启 Claude-WSL，其中正在运行的程序会被结束。主目录里你改过的配置会保留，被替换的文件会先备份。'
    if (!$Yes -and (Read-Host '继续？输入 y 确认') -ne 'y') { throw '已取消。' }
    Write-Phase '更新 Linux 环境'
    Copy-GuestSources
    $add = if ($Components) { @('--with', $Components) } else { @() }
    if ($Components) {
        # The installed distribution reaches the package mirror only through its verified exit.
        # A first installation can have stopped before these two.
        Install-Proxy
        Install-FirewallRule
        & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Init
        if ($LASTEXITCODE -ne 0) { throw '固定出口不可用，无法下载新组件。请先在面板中修好代理。' }
        $route = (& $wsl -d $name -u root --exec ip -j route | ConvertFrom-Json) | Where-Object dst -eq 'default' | Select-Object -First 1
        Invoke-Guest (@('/usr/local/sbin/claude-workspace', 'admin', $route.gateway, '/bin/bash', "$stage/work/linux/bootstrap.sh", '--packages-only') + $add) '下载新组件失败。'
    }
    Invoke-Guest (@('/usr/bin/python3', "$stage/work/rebuild/guest/deploy.py", 'install', '--adopt') + $add) '更新失败。旧文件的备份在 /var/backups/claude-wsl。'
}

try {
    if ($ProxyOnly) { $null = New-Item -ItemType Directory -Force -Path $downloads; Install-Proxy; exit 0 }
    $checks = @(Get-Checks)
    if ($Json) { ConvertTo-Json -InputObject $checks -Compress; exit 0 }
    Write-Checks $checks
    if ($CheckOnly) { exit [int](@($checks | Where-Object { !$_.Ok -and !$_.Later }).Count -gt 0) }
    if ($checks | Where-Object { !$_.Ok -and !$_.Later }) { throw '请先解决标为“缺少”的项目。' }

    $null = New-Item -ItemType Directory -Force -Path $downloads
    $exists = (Get-Distributions) -contains $name
    # An interrupted reinstallation continues here instead of backing up an empty system.
    $resume = Get-PendingBackup
    if ($resume -and !$ExpectedIp) { $ExpectedIp = $resume.ip }
    $complete = $exists -and (Test-Installed)
    $remove = $Reinstall -and $exists -and !($resume -and $complete)
    $installed = $complete -and !$remove
    if (!$PSBoundParameters.ContainsKey('Components') -and !$Yes) {
        $list = Get-Content -LiteralPath (Join-Path $root 'work/rebuild/guest/components.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        Write-Host "`n可选组件："
        foreach ($item in $list.PSObject.Properties) { Write-Host ('  {0,-8} {1}' -f $item.Name, $item.Value.about) }
        $prompt = if ($installed) { '要新增的组件，逗号分隔，直接回车只更新' } else { '要安装的组件，逗号分隔，直接回车安装 gui' }
        $Components = (Read-Host $prompt).Replace('，', ',').Replace(' ', '')
    }
    if (!$Components -and !$installed) { $Components = 'gui' }
    if ($remove) { Remove-Distribution $complete $resume }
    if ($installed) { Update-Distribution } else { Install-Distribution }
    # The panel shows the installed components without starting the distribution.
    $selected = & $wsl -d $name -u root --exec /bin/cat /var/lib/claude-workstation-rebuild/components.json
    if ($LASTEXITCODE -eq 0) { [IO.File]::WriteAllText($record, ($selected -join '')) }
    if ($installed) { & $wsl -d $name -u root --exec /usr/local/sbin/claude-egress-guard remove }
    & $wsl --terminate $name | Out-Null
    if (Test-Path -LiteralPath $pending) {
        Restore-Personal (Get-Content -LiteralPath $pending -Raw | ConvertFrom-Json).archive
        Remove-Item -LiteralPath $pending
    }
    Install-Proxy
    Install-FirewallRule
    if (!(Connect-Workspace)) {
        Write-Host "`n已安装，但还没有可用的代理。运行 .\Claude-WSL panel 填写代理，再运行 .\Claude-WSL install-apps。" -ForegroundColor Yellow
        exit 0
    }
    Write-Phase '安装应用'
    & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode InstallApps
    if ($LASTEXITCODE -ne 0) { throw '应用没有装完。稍后运行 .\Claude-WSL install-apps 继续。' }
    Write-Host "`n全部完成。运行 .\Claude-WSL code 启动 Claude Code。" -ForegroundColor Green
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}
