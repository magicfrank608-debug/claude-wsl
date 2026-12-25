# Downloads for setup. Every address is tried through the proxies this computer already has, then directly.
# curl.exe, unlike the .NET classes, ignores the proxy in the Windows settings, so it has to be told.
# Dot-source. Runs in Windows PowerShell 5.1 and PowerShell 7.
$runtime = Join-Path (Split-Path -Parent $PSScriptRoot) 'runtime'
$downloadProxy = ''  # Set while Start-DownloadProxy has a mihomo running

# The proxy that Windows would use for this address, PAC scripts included. Empty when there is none.
function Get-SystemProxy([string]$Url) {
    try { $proxy = [Net.WebRequest]::GetSystemWebProxy().GetProxy([Uri]$Url) } catch { return '' }
    # Without a proxy the answer is the address itself. A login never goes on a command line.
    if (!$proxy -or $proxy -eq [Uri]$Url -or $proxy.Scheme -ne 'http' -or $proxy.UserInfo) { return '' }
    'http://{0}:{1}' -f $proxy.Host, $proxy.Port
}
function Get-DownloadRoutes([string]$Url) {
    $routes = @($script:downloadProxy)
    if ($env:HTTPS_PROXY -or $env:ALL_PROXY) { $routes += 'environment' }
    $routes += Get-SystemProxy $Url
    @($routes | Where-Object { $_ }) + 'direct'
}
function New-DownloadError([string]$Url, [string]$Reason) {
    '下载失败：{0}（{1}）。如果这台电脑有代理软件，请先打开它的“系统代理”，再试一次。' -f $Url, $Reason
}
function Get-WebText([string]$Url) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    foreach ($route in Get-DownloadRoutes $Url) {
        if ($route -eq 'environment') { continue }  # Only curl reads these variables.
        $client = New-Object Net.WebClient
        try {
            $client.Headers.Add('User-Agent', 'claude-wsl-setup')
            $client.Proxy = if ($route -eq 'direct') { $null } else { New-Object Net.WebProxy $route }
            return [Text.Encoding]::UTF8.GetString($client.DownloadData($Url))
        } catch { $reason = $_.Exception.GetBaseException().Message } finally { $client.Dispose() }
    }
    throw (New-DownloadError $Url $reason)
}
# An interrupted download continues where it stopped, also after setup is started again.
function Save-Download([string]$Url, [string]$Target, [string]$Sha256) {
    Write-Host "正在下载 $Url"
    $part = "$Target.part"
    $length = { if (Test-Path -LiteralPath $part) { (Get-Item -LiteralPath $part).Length } else { 0 } }
    foreach ($route in Get-DownloadRoutes $Url) {
        $via = @(switch ($route) { 'environment' { } 'direct' { '--noproxy', '*' } default { '--proxy', $route } })
        Write-Host $(switch ($route) { 'environment' { '使用环境变量里的代理' } 'direct' { '直接连接' } default { "使用代理 $route" } })
        # Give up on a route after three attempts in a row without progress.
        for ($failures = 0; $failures -lt 3; Start-Sleep -Seconds 1) {
            $before = & $length
            $status = & (Join-Path $env:SystemRoot 'System32/curl.exe') --fail --location --connect-timeout 20 --speed-limit 1000 --speed-time 60 `
                --progress-bar --continue-at - --write-out '%{http_code}' --output $part @via $Url
            $code = $LASTEXITCODE
            if ($code -eq 0) {
                if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -eq $Sha256) { Move-Item -LiteralPath $part -Destination $Target -Force; return }
                Remove-Item -LiteralPath $part
                $reason = '文件校验不一致'
                break
            }
            $reason = "curl 错误 $code"
            # The server cannot continue this file, so start again.
            if ($before -and ($code -eq 33 -or $status -eq '416')) { Remove-Item -LiteralPath $part }
            if ((& $length) -gt $before) { $failures = 0 } else { $failures++ }
        }
    }
    throw (New-DownloadError $Url $reason)
}

# A short-lived mihomo that carries downloads through the system proxy or the node entered in the
# panel. Sets $downloadProxy only after a test request got through it. $Curl is the curl that has to
# reach it, as a program and its first arguments.
function Start-DownloadProxy([string]$Address = '127.0.0.1', [int]$Port = 17898, [string]$Source = '127.0.0.1',
    [string[]]$Curl = (Join-Path $env:SystemRoot 'System32/curl.exe'), [string]$Test = 'http://archive.ubuntu.com/ubuntu/dists/noble/InRelease') {
    $program = [IO.Path]::GetFullPath((Join-Path $runtime 'proxy/mihomo.exe'))
    if (!(Test-Path -LiteralPath $program)) { return }
    # Setup may have been closed while its proxy was running.
    foreach ($id in @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue).OwningProcess | Sort-Object -Unique) {
        $owner = Get-Process -Id $id -ErrorAction SilentlyContinue
        if ($owner.Path -ne $program) { return }
        Stop-Process -InputObject $owner
        $null = $owner.WaitForExit(5000)
    }
    $summary = & node.exe (Join-Path $PSScriptRoot 'Download-Proxy.cjs') $Address $Port $Source $Test (Get-SystemProxy $Test)
    if ($LASTEXITCODE -ne 0) { return }
    Write-Host "正在连接下载用的代理：$summary"
    $log = Join-Path ([IO.Path]::GetTempPath()) 'claude-wsl-download'
    $script:downloadProcess = Start-Process -FilePath $program -PassThru -WindowStyle Hidden -RedirectStandardOutput "$log.out" -RedirectStandardError "$log.err" `
        -ArgumentList @('-d', ('"' + (Join-Path $runtime 'proxy') + '"'), '-f', ('"' + (Join-Path $runtime 'proxy/download.yaml') + '"'))
    $url = "http://${Address}:$Port"
    $command, $first = $Curl
    $first = @($first | Where-Object { $_ })
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($wait.Elapsed.TotalSeconds -lt 20 -and !$script:downloadProcess.HasExited) {
        $null = & $command @first --silent --fail --head --max-time 8 --proxy $url $Test
        if ($LASTEXITCODE -eq 0) { $script:downloadProxy = $url; return }
        Start-Sleep -Milliseconds 500
    }
    Write-Host '这个代理没有响应，改用其他方式下载。' -ForegroundColor Yellow
    Stop-DownloadProxy
}
function Stop-DownloadProxy {
    $script:downloadProxy = ''
    if ($script:downloadProcess) {
        if (!$script:downloadProcess.HasExited) { Stop-Process -InputObject $script:downloadProcess; $null = $script:downloadProcess.WaitForExit(5000) }
        $script:downloadProcess = $null
    }
    Remove-Item -LiteralPath (Join-Path $runtime 'proxy/download.yaml') -Force -ErrorAction SilentlyContinue
}
