# The diagnostic report: planted secrets must never appear, and a broken machine must still give a report.
#   pwsh -NoProfile -File work/tests/Test-Diagnose.ps1
# On Windows the last part collects from the real machine. Elsewhere stand-ins answer for Windows and WSL.
# -SingleFile PATH.cmd only writes the version for people with an older copy: one file to double-click.
param([string]$SingleFile)
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$script = Join-Path $project 'outputs/Diagnose.ps1'
$onWindows = $env:OS -eq 'Windows_NT'
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('claude-wsl-diagnose-' + [Guid]::NewGuid().ToString('N'))
$utf8 = New-Object Text.UTF8Encoding($false)
$failed = 0
function Confirm-That($Condition, $Text) { if ($Condition) { Write-Output "ok   $Text" } else { Write-Output "FAIL $Text"; $script:failed++ } }
function Save($Path, [string]$Text) {
    $file = Join-Path $scratch $Path
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file, $Text.Replace("`r", ''), $utf8)
}

function Write-SingleFile([string]$Path) {
    $header = @'
@echo off
rem Claude-WSL: collect errors and states in one text file, without passwords. Double-click to run.
setlocal DisableDelayedExpansion
chcp 65001 >nul
set "CLAUDE_WSL_SELF=%~f0"
set "CLAUDE_WSL_NEAR=%~dp0."
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -Command "$t = [IO.File]::ReadAllText($env:CLAUDE_WSL_SELF, [Text.Encoding]::UTF8); & ([ScriptBlock]::Create($t.Substring($t.IndexOf('#PS' + '1#')))) -Near $env:CLAUDE_WSL_NEAR"
echo.
pause
exit /b
#PS1#

'@
    # cmd.exe needs CRLF and stumbles over a byte order mark.
    [IO.File]::WriteAllText($Path, (($header + [IO.File]::ReadAllText($script)) -replace '\r?\n', "`r`n"), $utf8)
}
if ($SingleFile) { Write-SingleFile $SingleFile; exit 0 }

# Every value below is invented. None of them may be in a report.
$secrets = @('Exit-Pa55', 'word"', 'env-proxy-pw', 'exit-user-77', 'node-secret-91', 'obfs-secret-3', 'b7e1c1de-1111-4222-8333-0123456789ab', 'tok_9f8e7d6c5b4a39281706', 'sub.airport.example',
    'hk01.airport.example', 'us02.airport.example', '香港专线 01', 'My Node X', '81.2.69.160', '81.2.69.144', '89.160.20.112', '2a02:db8:1:2:3:4:5:6', 'ZhangSan', '张三的电脑', 'DESKTOP-ZS77',
    'HomeWifi_5G', '咖啡馆 Wi-Fi', 'zhang.san@example.org', '00-15-5D-01-02-03', 'S-1-5-21-111-222-333', 'private.browsing.example', 'Secret Client Project', 'MyWorkDistro', 'panel-token-1234567890abcdef', '公司内网VPN')
$inside = 'Users/ZhangSan/Secret Client Project/claude-wsl'
$proxy = "$inside/runtime/proxy"

try {
    # 1. Redaction of single lines
    if (!$env:SystemRoot) { $env:SystemRoot = $scratch }
    . $script -DefineOnly
    $root = Join-Path $scratch $inside   # After the script, which has a parameter of this name
    $redactor = New-Redactor
    foreach ($pair in @('密码', 'Exit-Pa55 "word'), @('用户', 'ZhangSan'), @('电脑名', 'DESKTOP-ZS77'), @('节点', '香港专线 01'), @('服务器', 'hk01.airport.example'), @('网络名称', 'HomeWifi_5G'), @('密码', 'claude'), @('服务器', 'www.microsoft.com')) { Add-Known $redactor $pair[0] $pair[1] }
    $cases = @(
        @('dial tcp 81.2.69.160:1080: i/o timeout', 'dial tcp <公网IP-1>:<端口>: i/o timeout'),
        @('seen 81.2.69.160, expected 89.160.20.112', 'seen <公网IP-1>, expected <公网IP-2>'),
        @('172.20.0.1:17897 192.168.1.5 127.0.0.1:7890 198.18.0.3', '172.20.0.1:17897 192.168.1.5 127.0.0.1:7890 198.18.0.3'),
        @('exit=Exit-Pa55 "word.', 'exit=<密码>.'),
        @('exit=Exit-Pa55%20%22word&', 'exit=<密码>&'),
        @('"Exit-Pa55 \"word"', '"<密码>"'),
        @('http://ZhangSan:pw1@81.2.69.160:3128 https://api.ipify.org：正常', 'http://<网址> https://api.ipify.org：正常'),
        @('https://sub.other.example/link/AbCd?token=1 end', 'https://<网址> end'),
        @('Failed http://archive.ubuntu.com/ubuntu/pool/a.deb?x=1', 'Failed http://archive.ubuntu.com/ubuntu/pool/a.deb'),
        @('http://127.0.0.1:17890/#panel-token-1234567890abcdef', 'http://127.0.0.1:17890'),
        @('http://user:pw@github.com/x/y', 'http://github.com'),
        @('trojan://pw@hk.example.net:443#name', 'trojan://<网址>'),
        @('C:\Users\ZhangSan\AppData C:\Users\ZHANGS~1\Temp', 'C:\Users\<用户>\AppData C:\Users\<用户>\Temp'),
        @('api.ipify.org:443 hk01.airport.example:443 other.example.net:8443', 'api.ipify.org:443 <服务器-1>:443 <域名-1>:<端口>'),
        @('Setup.ps1 config.yaml mihomo.exe bootstrap.sh System.Net.WebException', 'Setup.ps1 config.yaml mihomo.exe bootstrap.sh System.Net.WebException'),
        @('evil.host.sh a.host.zip', '<域名-2> <域名-3>'),
        @('"password": "abc def", username=joe; token: xyz', '"password": <已隐藏>, username=<已隐藏>; token: <已隐藏>'),
        @('Authorization: Bearer abcdefgh123', 'Authorization: <已隐藏>'),
        @('fe80::1ff:fe23:4567:890a ::1 12:30:45', '<IPv6-1> ::1 12:30:45'),
        @('00-15-5D-01-02-03 2026-12-25', '<网卡地址> 2026-12-25'),
        @('key AbCdEf0123456789XyZ', 'key <长字符串>'),
        @('Wsl/Service/CreateInstance/CreateVm/HCS/0x80370102', 'Wsl/Service/CreateInstance/CreateVm/HCS/0x80370102'),
        @('Claude-WSL claude www.microsoft.com', 'Claude-WSL claude www.microsoft.com'),
        @('[香港专线 01] homewifi_5g desktop-zs77 a@b.example.com', '[<节点-1>] <网络名称> <电脑名> <邮箱>')
    )
    foreach ($case in $cases) {
        $actual = Protect-Text $redactor $case[0]
        Confirm-That ($actual -ceq $case[1]) "$($case[1])$(if ($actual -cne $case[1]) { "   got: $actual" })"
    }

    # 2. A project folder with private files and a log that repeats them
    foreach ($file in 'Claude-WSL.cmd', 'outputs/Setup.ps1') { Save "$inside/$file" ([IO.File]::ReadAllText((Join-Path $project $file))) }
    Save "$proxy/exit.json" (@{type='socks5'; server='81.2.69.144'; port=1080; username='exit-user-77'; password='Exit-Pa55 "word'} | ConvertTo-Json)
    Save "$proxy/subscription.json" '{"url":"https://sub.airport.example/api/v1/client/subscribe?token=tok_9f8e7d6c5b4a39281706","file":"subscription-0123456789abcdef.yaml","node":"香港专线 01","updatedAt":1766600000000}'
    Save "$proxy/subscription-0123456789abcdef.yaml" "proxies:`n  - {name: '香港专线 01', type: hysteria2, server: hk01.airport.example, port: 443, password: node-secret-91, obfs-password: obfs-secret-3}`n  - name: My Node X`n    type: vless`n    server: us02.airport.example`n    uuid: b7e1c1de-1111-4222-8333-0123456789ab`n"
    Save "$proxy/config.yaml" '{}'
    Save "$proxy/stdout.log" ("x" * 70000 + "node-secret-91`n" + @'
time="2026-12-25T10:00:00Z" level=warning msg="[TCP] dial Pinned exit (match Match/) 172.20.1.2:40000 --> private.browsing.example:443 error: hk01.airport.example:443 connect error: dial tcp 89.160.20.112:443: i/o timeout"
time="2026-12-25T10:00:05Z" level=warning msg="[Provider] My Node X failed, 香港专线 01 password node-secret-91 obfs-secret-3 uuid b7e1c1de-1111-4222-8333-0123456789ab"
time="2026-12-25T10:00:06Z" level=error msg="socks5 81.2.69.144:1080 rejected exit-user-77/Exit-Pa55 \"word\", local 2a02:db8:1:2:3:4:5:6 on 公司内网VPN"
time="2026-12-25T10:00:07Z" level=error msg="get https://sub.airport.example/api/v1/client/subscribe?token=tok_9f8e7d6c5b4a39281706"
'@)
    Save "$inside/runtime/panel-jobs.json" ('[{"at":"2026-12-25 22:00:00","title":"安装","ok":false,"steps":[{"name":"保存代理设置","state":"done","detail":""},{"name":"安装 Linux 环境","state":"failed","detail":"E: Unable to fetch some archives\n安装未完成。"}],"log":["== 安装 Linux 环境","Err:1 http://archive.ubuntu.com/ubuntu noble InRelease","C:\\Users\\ZhangSan\\x http://127.0.0.1:17890/#panel-token-1234567890abcdef zhang.san@example.org"]}]')

    if ($onWindows) {
        # 3. The real machine, in the engine that users have
        $env:USERNAME = 'ZhangSan'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Root $root -OutputDirectory $scratch -NoStart -NoOpen
        Confirm-That ($LASTEXITCODE -eq 0) 'Windows PowerShell 5.1 writes a report'
        $file = @(Get-ChildItem -LiteralPath $scratch -Filter '*.txt')
        Confirm-That ($file.Count -eq 1) 'one file'
        $report = [IO.File]::ReadAllText($file[0].FullName)
        $report -split "`r`n" | Where-Object { $_ -match '读取失败|没有响应' } | ForEach-Object { Write-Output "     $_" }
        Confirm-That ($report.Contains('安装 Linux 环境：失败') -and $report.Contains('内部版本')) 'the last error and the Windows version are in it'
        Write-Output $report
        # This machine has no adapter of that name, so nothing says that it is private.
        $secrets = $secrets | Where-Object { $_ -ne '公司内网VPN' }

        Write-Output "`nthe single file, started like a double-click from a folder with spaces"
        $downloads = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
        $single = Join-Path $root 'Claude-WSL-诊断.cmd'
        Write-SingleFile $single
        cmd.exe /d /c "`"$single`" <nul"
        $file = @(Get-ChildItem -LiteralPath $downloads -Filter 'Claude-WSL-诊断-*.txt')
        Confirm-That ($file.Count -eq 1) 'one report in the downloads folder'
        if ($file) {
            $second = [IO.File]::ReadAllText($file[0].FullName)
            Confirm-That $second.Contains('安装 Linux 环境：失败') 'it found the project folder by itself'
            $report += $second
            Remove-Item -LiteralPath $file[0].FullName
        }
    } else {
        # 3. Stand-ins for Windows. They print private values wherever Windows would.
        $probePrelude += @'

function Get-ItemProperty($Path, $LiteralPath) {
    switch -Wildcard ("$Path$LiteralPath") {
        '*NetworkList*' { return [pscustomobject]@{ProfileName='咖啡馆 Wi-Fi 2'} }
        '*Lxss\ours' { return [pscustomobject]@{DistributionName='Claude-WSL'; State=1; Version=2; BasePath='\\?\C:\Users\ZhangSan\x'} }
        '*Lxss\other' { return [pscustomobject]@{DistributionName='MyWorkDistro'; State=1; Version=2} }
        '*Windows NT\CurrentVersion' { return [pscustomobject]@{ProductName='Windows 10 Pro'; DisplayVersion='24H2'; EditionID='Professional'; CurrentBuild='26100'; UBR=1} }
        '*Internet Settings' { return [pscustomobject]@{ProxyEnable=1; ProxyServer='127.0.0.1:9'; AutoConfigURL='http://x.example.net/p.pac'} }
    }
}
function Get-ChildItem($Path, $LiteralPath, $Filter, [switch]$Force, [switch]$File, [switch]$Directory, $ErrorAction) {
    switch -Wildcard ("$Path$LiteralPath") {
        '*NetworkList*' { return [pscustomobject]@{PSPath='NetworkList\1'} }
        '*Lxss' { return @([pscustomobject]@{PSPath='Lxss\ours'}, [pscustomobject]@{PSPath='Lxss\other'}) }
        default { $null = $PSBoundParameters.Remove('ErrorAction'); Microsoft.PowerShell.Management\Get-ChildItem @PSBoundParameters -ErrorAction SilentlyContinue }
    }
}
function Get-NetConnectionProfile { [pscustomobject]@{Name='HomeWifi_5G'} }
function Get-NetAdapter([switch]$Physical, [bool]$IncludeHidden) {
    [pscustomobject]@{Name='WLAN'; Status='Up'; InterfaceDescription='Intel(R) Wi-Fi 6'}
    if (!$Physical) { [pscustomobject]@{Name='公司内网VPN'; Status='Up'; InterfaceDescription='WireGuard Tunnel'}; [pscustomobject]@{Name='Meta'; Status='Up'; InterfaceDescription='Meta Tunnel'} }
}
function Get-NetRoute { [pscustomobject]@{InterfaceAlias='WLAN'; NextHop='192.168.1.1'; RouteMetric=0; InterfaceIndex=5}; [pscustomobject]@{InterfaceAlias='公司内网VPN'; NextHop='81.2.69.144'; RouteMetric=0; InterfaceIndex=6} }
function Get-NetIPInterface { [pscustomobject]@{InterfaceMetric=25} }
function Get-NetIPAddress { [pscustomobject]@{InterfaceAlias='vEthernet (WSL (Hyper-V firewall))'; IPAddress='172.20.0.1'; PrefixLength=20} }
function Get-NetTCPConnection($State, $LocalPort) { if ($LocalPort -eq 17897) { [pscustomobject]@{OwningProcess=$PID; LocalAddress='172.20.0.1'} } }
function Get-NetFirewallProfile { [pscustomobject]@{Name='Public'; Enabled='True'; DefaultInboundAction='Block'} }
function Get-NetFirewallRule { }
function Get-NetFirewallApplicationFilter { }
function Get-Service { Start-Sleep -Seconds 60 }
function Get-CimInstance($ClassName, $Namespace, $Filter) {
    switch ($ClassName) {
        'Win32_ComputerSystem' { [pscustomobject]@{HypervisorPresent=$true; TotalPhysicalMemory=16GB} }
        'Win32_UserAccount' { [pscustomobject]@{FullName='张三的电脑'} }
        'AntiVirusProduct' { [pscustomobject]@{displayName='Windows Defender'} }
        'Win32_OptionalFeature' { [pscustomobject]@{InstallState=2} }
        default { throw 'not available for ZhangSan at C:\Users\ZhangSan' }
    }
}
'@
        Save 'System32/wsl.exe' @'
#!/bin/bash
here=$(dirname "$0")
echo "$*" >>"$here/calls"
utf16() { iconv -f UTF-8 -t UTF-16LE; }
case "$*" in
    --version) printf 'WSL 版本： 2.6.1.0\r\n内核版本： 6.6.87.2-1\r\nWSLg 版本： 1.0.66\r\n' | utf16 ;;
    --status) printf '默认分发: MyWorkDistro\r\n默认版本: 2\r\n' | utf16 ;;
    '--list --running --quiet') [[ ! -e "$here/running" ]] || printf 'Claude-WSL\r\n' | utf16 ;;
    *'/bin/true') [[ ! -e "$here/broken" ]] || { printf 'Catastrophic failure for ZhangSan\r\nError code: Wsl/Service/0x8000ffff\r\n' | utf16; exit 255; }; touch "$here/running" ;;
    *'/bin/bash -s') cat >"$here/guest-script"; [[ ! -e "$here/hang" ]] || { head -n 12 "$here/guest"; exec sleep 100; }; cat "$here/guest" ;;
    --terminate*) rm -f "$here/running" ;;
esac
'@
        Save 'System32/guest' (@"
@@fields
epoch=$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 500)
os=Ubuntu 24.04.5 LTS
kernel=6.6.87.2-microsoft-standard-WSL2
stage=yes
uid1000=claude
guard=yes
manager=yes
pin=81.2.69.160
installed_list=yes
claude_code=no
gateway=172.20.0.1
dpkg_problems=0
nft_table=yes
"@ + @'

@@guard
{"open": false, "gateway": "172.20.0.1", "expected_ip": "81.2.69.160", "probes": [{"endpoint": "https://api.ipify.org", "ip": "89.160.20.112", "ok": false, "error": "unexpected_response"}, {"endpoint": "https://ipv4.icanhazip.com", "ip": null, "ok": false, "error": "TimeoutError"}], "reason": "egress_check_failed", "checked_at": 1, "monitor_alive": true, "kernel_lease": "set application_lease { }"}
@@counts
rounds=9
single=7
recovered=2
error=https://ipv4.icanhazip.com TimeoutError 9
@@apt
E: Failed to fetch http://archive.ubuntu.com/ubuntu/pool/main/x.deb Temporary failure
@@log monitor
{"event": "egress_check_failed", "probes": [{"endpoint": "https://api.ipify.org", "ip": "89.160.20.112"}]}
@@log host-relay
2026/12/25 socat E connect(5, AF=2 172.20.0.1:17897, 16): Connection timed out
@@log local-proxy
@@log dns
[NOTICE] private.browsing.example 81.2.69.144
@@end
'@)
        Save 'System32/curl.exe' @'
#!/bin/bash
url=${@: -1}
case "$url" in *api.github*) printf '403 0.1' ;; *//github*) echo 'curl: (28) Connection timed out for ZhangSan' >&2; printf '000 8.0'; exit 28 ;; *) printf '200 0.2' ;; esac
'@
        Save 'System32/slow' "#!/bin/bash`
echo first`
exec sleep 100`
".Replace('`\', '')
        Save "$proxy/mihomo.exe" "#!/bin/bash`necho 'Mihomo Meta v1.19.10 windows amd64'`n"
        & chmod +x (Join-Path $root 'runtime/proxy/mihomo.exe') (Join-Path $scratch 'System32/wsl.exe') (Join-Path $scratch 'System32/curl.exe') (Join-Path $scratch 'System32/slow')
        $answer = Invoke-Native (Join-Path $scratch 'System32/slow') @() 1
        Confirm-That ($answer.TimedOut -and $answer.Out -eq 'first') 'a hanging program is stopped and what it said is kept'
        $answer = Invoke-Native (Join-Path $scratch 'System32/absent') @() 1
        Confirm-That ($null -eq $answer.Code -and $answer.Err) 'a missing program is reported'
        # The last run below asks the real sites.
        $readNames = { foreach ($site in $Values.Sites) { "解析 ${site}：正常" } }
        $readWebWithProxy = { @{WebWithProxy=3} }
        $env:SystemRoot = $scratch
        $env:USERNAME = 'ZhangSan'; $env:COMPUTERNAME = 'DESKTOP-ZS77'; $env:USERPROFILE = Join-Path $scratch 'Users/ZhangSan'; $env:LOCALAPPDATA = Join-Path $scratch 'local'
        $env:HTTPS_PROXY = 'http://exit-user-77:env-proxy-pw@81.2.69.144:3128'
        $system32 = Join-Path $scratch 'System32'
        $calls = Join-Path $system32 'calls'
        $runningFlag = Join-Path $system32 'running'
        function Test-Run([string]$Label, [string[]]$Expected, [switch]$Agree) {
            $facts.Clear()
            $Root = $script:root; $Start = $Agree; $NoStart = !$Agree
            [IO.File]::WriteAllText($calls, '')
            $report = (Invoke-Diagnosis) -replace '\r', ''
            [IO.File]::WriteAllText((Join-Path $scratch "report-$Label.txt"), $report)
            foreach ($secret in $secrets) { if ($report.IndexOf($secret, [StringComparison]::OrdinalIgnoreCase) -ge 0) { Confirm-That $false "${Label}: '$secret' is in the report" } }
            foreach ($text in $Expected) { Confirm-That $report.Contains($text) "${Label}: $text" }
            $script:lastReport = $report
        }
        Write-Output "`nstopped, and not started"
        Test-Run 'stopped' @('Windows 功能“虚拟机平台”没有打开', '没有启动它，所以缺少', '安装 Linux 环境：失败', 'WSL 2.6.1.0，内核 6.6.87.2-1', '超过 10 秒没有响应，已跳过', '安全软件：Windows Defender', '6 个下载站点只通 5 个', 'GitHub 拒绝了版本查询（HTTP 403）', '用户名已填：是', '系统代理是打开的，但对应端口没有程序在用', '<自定义网卡名，7 个字符>', '专用代理端口 17897')
        Confirm-That (([IO.File]::ReadAllText($calls)) -notmatch '-d Claude-WSL|terminate') 'a stopped distribution is left alone'

        Write-Output "`nstopped, started with the user's agreement"
        $probePrelude = $probePrelude.Replace('Start-Sleep -Seconds 60', '')
        Test-Run 'started' @('固定出口：socks5，服务器 <公网IP-1>', '预期出口 IP：<公网IP-2>', '看到 <公网IP-3>', 'mihomo：v1.19.10 正常', '其中只有一个站点没响应：7 轮', 'WSL 的时间和 Windows 差得太多', '检测站点看到的 IP 和预期不同', '缺少防火墙规则') -Agree
        $sequence = ([IO.File]::ReadAllText($calls)).Trim() -split "`n" | Select-Object -Last 4
        Confirm-That ("$sequence" -match '/bin/true.*/bin/bash -s.*claude-egress-guard remove.*--terminate Claude-WSL$') 'it is stopped again after its firewall rules are gone'
        Confirm-That (([IO.File]::ReadAllBytes((Join-Path $system32 'guest-script'))) -notcontains 13) 'the Linux script has Unix line endings'
        & bash -n (Join-Path $system32 'guest-script')
        Confirm-That ($LASTEXITCODE -eq 0) 'the Linux script parses'

        Write-Output "`nalready running"
        Save 'System32/running' ''
        Test-Run 'running' @('收集前正在运行：是', '出口：断开，原因 核验没有通过（egress_check_failed）')
        Confirm-That (([IO.File]::ReadAllText($calls)) -notmatch 'terminate|remove|/bin/true') 'a running distribution keeps running'
        Remove-Item -LiteralPath $runningFlag

        Write-Output "`ndoes not start"
        Save 'System32/broken' ''
        Test-Run 'broken' @('发行版启动失败', 'Wsl/Service/0x8000ffff', 'Catastrophic failure for <用户>') -Agree
        Remove-Item -LiteralPath (Join-Path $system32 'broken')

        Write-Output "`nprivate files cannot be read"
        $keep = $readSecrets
        $readSecrets = { throw 'locked' }
        Test-Run 'locked' @('没有写入：无法读出需要隐藏的内容')
        Confirm-That (!$lastReport.Contains('dial tcp') -and !$lastReport.Contains('InRelease"')) 'then no log is copied'
        $readSecrets = $keep

        Write-Output "`nnothing there: the whole script, without any stand-in for Windows"
        $empty = Join-Path $scratch 'empty'
        $null = [IO.Directory]::CreateDirectory($empty)
        $env:SystemRoot = $empty
        Push-Location $empty
        # Started like the single-file version: without a script folder, only told where it lies.
        $env:DIAGNOSE_TEST = "$script|$empty"
        & (Get-Process -Id $PID).Path -NoProfile -Command '$file, $folder = $env:DIAGNOSE_TEST -split ''\|''; & ([ScriptBlock]::Create([IO.File]::ReadAllText($file))) -Near "$folder/." -OutputDirectory $folder -NoOpen'
        $code = $LASTEXITCODE
        Pop-Location
        $file = @([IO.Directory]::GetFiles($empty, '*.txt'))
        Confirm-That ($code -eq 0 -and $file.Count -eq 1) 'a report is written even then'
        $bytes = [IO.File]::ReadAllBytes($file[0])
        Confirm-That ($bytes[0] -eq 0xEF -and [IO.File]::ReadAllText($file[0]) -match "没有安装 WSL。\r\n") 'readable in Notepad'
        $report = ''
    }
    foreach ($secret in $secrets) { if ($report -and $report.IndexOf($secret, [StringComparison]::OrdinalIgnoreCase) -ge 0) { Confirm-That $false "'$secret' is in the report" } }
} finally {
    if ($env:KEEP_DIAGNOSE_TEST) { Write-Output $scratch } else { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($failed) { Write-Output "$failed failed"; exit 1 }
Write-Output 'All diagnostic tests passed.'
exit 0
