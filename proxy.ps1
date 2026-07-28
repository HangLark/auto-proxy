# 终端代理自动配置 - PowerShell (Windows)
# mihomo 混合端口（HTTP + SOCKS5 共用 7890）
# 函数：proxy_on / proxy_off / proxy_auto / proxy_status
#
# 注1：状态输出使用 ASCII 标记（[+]/[-]）而非 emoji。
# Windows PowerShell 5.1 默认控制台代码页常为 GBK(936)，emoji 会乱码。
#
# 注2：探测 URL 用 HTTP（而非 HTTPS）。经代理建立 TLS 隧道（CONNECT）较慢，
# 用 HTTP generate_204 可在 <1s 内完成探测，启动更快更稳。
#
# 注3：超时设为 5s（macOS 版为 2s）。Windows 下 curl.exe 经代理偶发较慢，
# 2s 会误判失败；5s 兼顾速度与可靠性。

$ProxyHost = "127.0.0.1"
$ProxyPort = "7890"
$ProxyHttp = "http://${ProxyHost}:${ProxyPort}"
$ProxySocks = "socks5://${ProxyHost}:${ProxyPort}"
$ProxyTestUrl = "http://www.gstatic.com/generate_204"
$ProxyTimeout = 5
# 本地回环不走代理（与 macOS 版保持一致）
$NoProxy = "localhost,127.0.0.1,::1"

function proxy_on {
    $env:HTTP_PROXY = $ProxyHttp
    $env:HTTPS_PROXY = $ProxyHttp
    $env:http_proxy = $ProxyHttp
    $env:https_proxy = $ProxyHttp
    $env:NO_PROXY = $NoProxy
    $env:no_proxy = $NoProxy
    Write-Host "[+] Proxy active (${ProxyHost}:${ProxyPort})"
}

function proxy_off {
    Remove-Item Env:HTTP_PROXY -ErrorAction SilentlyContinue
    Remove-Item Env:HTTPS_PROXY -ErrorAction SilentlyContinue
    Remove-Item Env:http_proxy -ErrorAction SilentlyContinue
    Remove-Item Env:https_proxy -ErrorAction SilentlyContinue
    Remove-Item Env:NO_PROXY -ErrorAction SilentlyContinue
    Remove-Item Env:no_proxy -ErrorAction SilentlyContinue
    Write-Host "[-] Proxy inactive"
}

function proxy_status {
    if ($env:HTTP_PROXY) {
        Write-Host "[+] Proxy active -> $env:HTTP_PROXY"
    } else {
        Write-Host "[-] Proxy inactive"
    }
}

function proxy_auto {
    # 第一步：端口探测（本地操作，瞬间）
    $portOpen = $false
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $iar = $tcp.BeginConnect($ProxyHost, $ProxyPort, $null, $null)
        if ($iar.AsyncWaitHandle.WaitOne($ProxyTimeout * 1000, $false) -and $tcp.Connected) {
            $portOpen = $true
        }
        $tcp.Close()
    } catch {
        $portOpen = $false
    }

    if (-not $portOpen) {
        proxy_off
        return
    }

    # 第二步：连通性验证（最多等 $ProxyTimeout 秒）
    $code = curl.exe `
        --proxy $ProxyHttp `
        --max-time $ProxyTimeout `
        --silent `
        --output NUL `
        --write-out "%{http_code}" `
        $ProxyTestUrl 2>$null

    if ($code -eq "204") {
        proxy_on
    } else {
        proxy_off
    }
}

# shell 启动时自动探测一次
proxy_auto
