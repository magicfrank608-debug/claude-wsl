# Downloads of setup through a proxy, with a poor line, and without a proxy. Needs Node.js, no WSL.
# Windows PowerShell 5.1, or PowerShell 7 on Linux with the stand-ins below.
param([string]$Mihomo,             # Also test the short-lived download proxy
    [switch]$ChangeSystemProxy)    # On a DISPOSABLE Windows: check the real proxy setting
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('claude-download-test-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path (Join-Path $scratch 'outputs'), (Join-Path $scratch 'runtime/proxy')
foreach ($name in 'Download.ps1', 'Download-Proxy.cjs') { Copy-Item (Join-Path $project "outputs/$name") (Join-Path $scratch 'outputs') }
foreach ($name in 'prepare-proxy.cjs', 'clash-groups.cjs', 'subscription.cjs', 'vendor') { Copy-Item (Join-Path $project "runtime/$name") (Join-Path $scratch 'runtime') -Recurse }
foreach ($name in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'all_proxy', 'no_proxy') { [Environment]::SetEnvironmentVariable($name, $null) }
if ($env:OS -ne 'Windows_NT') {
    $bin = Join-Path $scratch 'System32'
    $null = New-Item -ItemType Directory -Path $bin
    $null = New-Item -ItemType SymbolicLink -Path (Join-Path $bin 'curl.exe') -Target (Get-Command curl).Source
    $null = New-Item -ItemType SymbolicLink -Path (Join-Path $bin 'node.exe') -Target (Get-Command node).Source
    $env:SystemRoot = $scratch
    $env:PATH += ":$bin"
    # PowerShell on Linux expands the * of --noproxy to file names. Windows does not.
    Set-Location (New-Item -ItemType Directory -Path (Join-Path $scratch 'empty'))
    function Get-NetTCPConnection { }
    function Start-Process { param($FilePath, $ArgumentList, [switch]$PassThru, $WindowStyle, $RedirectStandardOutput, $RedirectStandardError)
        $null = $PSBoundParameters.Remove('WindowStyle')
        Microsoft.PowerShell.Management\Start-Process @PSBoundParameters }
}
. (Join-Path $scratch 'outputs/Download.ps1')
function Confirm-That($Condition, $Text) {
    if (!$Condition) { throw "FAIL $Text`n$(Get-Content -LiteralPath $log -Raw)" }
    Write-Host "ok   $Text"
}
function Read-Log { $text = Get-Content -LiteralPath $log -Raw; Clear-Content -LiteralPath $log; $text }

$source = Join-Path $scratch 'source.bin'
$log = Join-Path $scratch 'requests.log'
$target = Join-Path $scratch 'target.bin'
$bytes = New-Object byte[] 2000000
(New-Object Random 1).NextBytes($bytes)
[IO.File]::WriteAllBytes($source, $bytes)
$sha256 = (Get-FileHash -LiteralPath $source).Hash.ToLowerInvariant()
$server = [Diagnostics.Process]::Start((New-Object Diagnostics.ProcessStartInfo -Property @{FileName='node'; UseShellExecute=$false
    Arguments=('"{0}" "{1}" "{2}"' -f (Join-Path $PSScriptRoot 'download-server.cjs'), $source, $log)}))
$settings = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
try {
    for ($i = 0; $i -lt 50 -and !(Test-Path -LiteralPath "$log.ports"); $i++) { Start-Sleep -Milliseconds 200 }
    Start-Sleep -Milliseconds 200
    $sitePort, $proxyPort = (Get-Content -LiteralPath "$log.ports" -Raw).Trim() -split ' '
    $null = New-Item -ItemType File -Force -Path $log
    $direct = "http://127.0.0.1:$sitePort"

    if ($ChangeSystemProxy) {
        $powershell = (Get-Process -Id $PID).Path
        $ask = ". '$(Join-Path $scratch 'outputs/Download.ps1')'; Get-SystemProxy 'https://releases.ubuntu.com/'"
        Confirm-That (!(& $powershell -NoProfile -ExecutionPolicy Bypass -Command $ask)) 'Windows without a proxy'
        Set-ItemProperty -Path $settings -Name ProxyServer -Value "127.0.0.1:$proxyPort"
        Set-ItemProperty -Path $settings -Name ProxyEnable -Value 1
        Confirm-That ((& $powershell -NoProfile -ExecutionPolicy Bypass -Command $ask) -eq "http://127.0.0.1:$proxyPort") 'the proxy in the Windows settings is found'
        Set-ItemProperty -Path $settings -Name ProxyEnable -Value 0
    }

    $systemProxy = ''
    function Get-SystemProxy { $systemProxy }
    Save-Download "$direct/file" $target $sha256
    Confirm-That ((Get-FileHash -LiteralPath $target).Hash -eq $sha256 -and (Read-Log) -notmatch 'proxy') 'without a proxy the download is direct'

    $systemProxy = "http://127.0.0.1:$proxyPort"
    Confirm-That ((Get-WebText 'http://files.test/text') -eq ('text ' + [char]0x4E2D + [char]0x6587)) 'a text comes through the system proxy'
    Remove-Item -LiteralPath $target
    Save-Download 'http://files.test/file' $target $sha256
    Confirm-That ((Get-FileHash -LiteralPath $target).Hash -eq $sha256 -and (Read-Log) -match 'proxy http://files.test/file') 'a file comes through the system proxy'

    Save-Download 'http://files.test/cut' $target $sha256
    $starts = @([regex]::Matches((Read-Log), 'site GET /cut (\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
    Confirm-That ($starts.Count -eq 3 -and $starts[1] -gt 0 -and $starts[2] -gt $starts[1]) "a broken download continues: $($starts -join ', ')"

    # Stopped between the last byte and the check.
    [IO.File]::WriteAllBytes("$target.part", $bytes)
    Save-Download "$direct/file" $target $sha256
    Confirm-That (!(Test-Path -LiteralPath "$target.part")) 'a complete leftover does not block the download'
    [IO.File]::WriteAllBytes("$target.part", (New-Object byte[] 5000))
    Remove-Item -LiteralPath $target
    Save-Download "$direct/file" $target $sha256
    Confirm-That ((Get-FileHash -LiteralPath $target).Hash -eq $sha256) 'a damaged leftover is replaced'

    Remove-Item -LiteralPath $target
    $message = try { Save-Download "$direct/file" $target ('0' * 64); '' } catch { $_.Exception.Message }
    Confirm-That ($message -and !(Test-Path -LiteralPath $target) -and !(Test-Path -LiteralPath "$target.part")) 'a file with another checksum is refused'
    $message = try { Save-Download "$direct/missing" $target $sha256; '' } catch { $_.Exception.Message }
    Confirm-That ($message -match 'curl') 'a missing file is an error'

    $systemProxy = 'http://127.0.0.1:9'
    $null = Read-Log
    Save-Download "$direct/file" $target $sha256
    Confirm-That ((Get-WebText "$direct/text") -match '^text') 'a dead system proxy does not stop the installation'

    if ($Mihomo) {
        Copy-Item -LiteralPath $Mihomo -Destination (Join-Path $scratch 'runtime/proxy/mihomo.exe')
        $systemProxy = ''
        Start-DownloadProxy -Test 'http://files.test/text'
        Confirm-That (!$downloadProxy) 'no download proxy without a proxy to use'
        $systemProxy = "http://127.0.0.1:$proxyPort"
        Start-DownloadProxy -Test 'http://files.test/text'
        Confirm-That $downloadProxy "the download proxy runs at $downloadProxy"
        $null = Read-Log
        $process = $downloadProcess
        $systemProxy = ''
        Save-Download 'http://files.test/file' $target $sha256
        Confirm-That ((Read-Log) -match 'proxy CONNECT files.test:80') 'it carries downloads through the system proxy'
        Stop-DownloadProxy
        Confirm-That ($process.HasExited -and !$downloadProxy -and !(Test-Path (Join-Path $scratch 'runtime/proxy/download.yaml'))) 'it leaves nothing behind'
        $systemProxy = 'http://127.0.0.1:9'
        Start-DownloadProxy -Test 'http://files.test/text'
        Confirm-That (!$downloadProxy) 'a dead proxy is not used'
    }
    Write-Host 'All download tests passed.'
} finally {
    if ($ChangeSystemProxy) { Set-ItemProperty -Path $settings -Name ProxyEnable -Value 0 }
    Stop-DownloadProxy
    $server.Kill()
    Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue
}
