param([switch]$AutoProxySkipProbe)

$ProxyHost = '127.0.0.1'
$ProxyTestUrl = 'https://www.google.com/generate_204'
$ProxyTimeout = 2
$NoProxy = 'localhost,127.0.0.1,::1'

function ConvertTo-AutoProxyPort ([string]$Value) {
    $number = 0
    if ($Value -notmatch '^[0-9]+\z' -or -not [int]::TryParse($Value, [ref]$number) -or
        $number -lt 1 -or $number -gt 65535) {
        throw "Invalid port '$Value'. Enter a whole number from 1 to 65535."
    }
    return $number
}

function Get-AutoProxyProfile ([string]$Path = $PROFILE.CurrentUserAllHosts) {
    $sourceLine = '. (Join-Path $HOME ''.powershell/proxy.ps1'')'
    $legacyLine = '. "{0}"' -f (Join-Path (Join-Path $HOME '.powershell') 'proxy.ps1')
    $encoding = [Text.UTF8Encoding]::new($true)
    $text = ''
    if ([IO.File]::Exists($Path)) {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.LinkType -eq 'SymbolicLink') {
            $target = @($item.Target)[0]
            if (-not [IO.Path]::IsPathRooted($target)) { $target = Join-Path $item.DirectoryName $target }
            $Path = [IO.Path]::GetFullPath($target)
        }
        # Honor BOMs, including UTF-16. Try strict UTF-8 before the legacy ANSI code page.
        $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
        $stream = [IO.File]::Open($Path, 'Open', 'Read', $share)
        $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false, $true), $true)
        try {
            $text = $reader.ReadToEnd()
            $encoding = $reader.CurrentEncoding
        } catch [Text.DecoderFallbackException] {
            $codePage = [Text.Encoding]::Default.CodePage
            if ($codePage -eq 65001) { $codePage = [cultureinfo]::CurrentCulture.TextInfo.ANSICodePage }
            $encoding = [Text.Encoding]::GetEncoding($codePage,
                [Text.EncoderFallback]::ExceptionFallback, [Text.DecoderFallback]::ExceptionFallback)
            $text = [IO.File]::ReadAllText($Path, $encoding)
        } finally {
            $reader.Dispose()
        }
    } elseif (Test-Path -LiteralPath $Path) {
        throw "Cannot read $Path. Expected a regular profile file."
    }

    $newline = [regex]::Match($text, '\r?\n').Value
    if (-not $newline) { $newline = [Environment]::NewLine }
    $pattern = '(?im)^(?:[ \t]*# auto-proxy[ \t]*\r?\n)?' +
        '(?:[ \t]*\$AUTO_PROXY_PORT[ \t]*=[ \t]*(?<port>[^\r\n#]*?)[ \t]*(?:#[^\r\n]*)?\r?\n)?' +
        '[ \t]*(?<source>' + [regex]::Escape($sourceLine) + '|' + [regex]::Escape($legacyLine) +
        ')(?=[ \t]*(?:#[^\r\n]*)?\r?$)'

    # A source line quoted in a here-string, comment or function is not a startup hook.
    $tokens = $parseErrors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$parseErrors)
    $starts = [Collections.Generic.HashSet[int]]::new()
    if ($ast.EndBlock) {
        foreach ($statement in $ast.EndBlock.Statements) { [void]$starts.Add($statement.Extent.StartOffset) }
    }
    $blocks = @(foreach ($match in [regex]::Matches($text, $pattern)) {
        if ($starts.Contains($match.Groups['source'].Index)) { $match }
    })
    $saved = $null
    foreach ($block in $blocks) {
        if ($block.Groups['port'].Success) {
            $saved = $block.Groups['port'].Value.Trim().Trim('"', "'")
            break
        }
    }
    [pscustomobject]@{
        Path = $Path; Text = $text; Encoding = $encoding; Newline = $newline
        Source = $sourceLine; Blocks = $blocks; Port = $saved
    }
}

function Get-AutoProxyOtherEditionPort {
    # 5.1 and 7 share the runtime. An old hook may outlive the other edition's upgrade.
    $directory = [IO.DirectoryInfo]::new([IO.Path]::GetDirectoryName($PROFILE.CurrentUserAllHosts))
    $other = switch ($directory.Name) {
        'WindowsPowerShell' { 'PowerShell' }
        'PowerShell' { 'WindowsPowerShell' }
        default { return }
    }
    $sibling = Join-Path (Join-Path $directory.Parent.FullName $other) ([IO.Path]::GetFileName($PROFILE.CurrentUserAllHosts))
    if ([IO.File]::Exists($sibling)) { (Get-AutoProxyProfile $sibling).Port }
}

function Get-AutoProxyPort {
    $saved = (Get-AutoProxyProfile).Port
    if ($null -eq $saved) { $saved = Get-AutoProxyOtherEditionPort }
    if ($null -eq $saved) { $saved = 7890 }
    ConvertTo-AutoProxyPort $saved
}

function Enter-AutoProxyLock {
    $lockPath = Join-Path (Join-Path $HOME '.powershell') '.auto-proxy.lock'
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            return [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
        } catch [IO.IOException] {
            if ($timer.Elapsed.TotalSeconds -ge 5) {
                throw 'Could not lock the proxy configuration. Please try again.'
            }
            Start-Sleep -Milliseconds 100
        }
    }
}

function Set-AutoProxyProfilePort ($Config, [int]$Port, $Backup = [NullString]::Value) {
    $newBlock = '# auto-proxy', ('$AUTO_PROXY_PORT = ' + $Port), $Config.Source -join $Config.Newline
    $text = $Config.Text
    if ($Config.Blocks.Count) {
        for ($i = $Config.Blocks.Count - 1; $i -ge 0; $i--) {
            $block = $Config.Blocks[$i]
            $text = $text.Remove($block.Index, $block.Length)
            if ($i -eq 0) { $text = $text.Insert($block.Index, $newBlock) }
        }
    } else {
        if ($text -and -not $text.EndsWith("`n")) { $text += $Config.Newline }
        $text += $newBlock + $Config.Newline
    }
    if ($text -ceq $Config.Text) { return $false }
    if ([IO.File]::Exists($Config.Path) -and
        ([IO.File]::GetAttributes($Config.Path) -band [IO.FileAttributes]::ReadOnly)) {
        throw "The PowerShell profile is read-only: $($Config.Path)"
    }

    $directory = [IO.Path]::GetDirectoryName($Config.Path)
    [void][IO.Directory]::CreateDirectory($directory)
    $temp = Join-Path $directory ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllText($temp, $text, $Config.Encoding)
        if ([IO.File]::Exists($Config.Path)) {
            [IO.File]::Replace($temp, $Config.Path, $Backup)
        } else {
            [IO.File]::Move($temp, $Config.Path)
        }
    } finally {
        [IO.File]::Delete($temp)
    }
    return $true
}

function Enable-AutoProxyEnvironment ([int]$Port) {
    $address = "http://${ProxyHost}:$Port"
    $env:http_proxy = $env:HTTP_PROXY = $address
    $env:https_proxy = $env:HTTPS_PROXY = $address
    $env:no_proxy = $env:NO_PROXY = $NoProxy
    Write-Host "[+] Proxy active (${ProxyHost}:$Port)."
}

function proxy_on {
    Enable-AutoProxyEnvironment (Get-AutoProxyPort)
}

function proxy_off ([string]$Reason) {
    foreach ($name in 'HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'NO_PROXY', 'no_proxy') {
        Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue
    }
    Write-Host ("[-] Proxy inactive. " + $Reason).TrimEnd()
}

function proxy_status {
    $port = Get-AutoProxyPort
    Write-Host "Configured proxy: http://${ProxyHost}:$port"
    $active = if ($env:HTTP_PROXY) { $env:HTTP_PROXY } else { 'inactive' }
    Write-Host "Current shell: $active"
}

function Test-AutoProxyListener ([int]$Port) {
    $client = [Net.Sockets.TcpClient]::new()
    try {
        return $client.ConnectAsync($ProxyHost, $Port).Wait($ProxyTimeout * 1000)
    } catch {
        return $false
    } finally {
        $client.Close()
    }
}

function proxy_auto {
    $port = Get-AutoProxyPort
    $address = "${ProxyHost}:$port"
    if (-not (Test-AutoProxyListener $port)) {
        proxy_off "Cannot connect to $address. Run proxy_auto after starting your proxy client."
        return
    }
    try {
        # A comma-only noproxy list has no hosts and survives 5.1 native argument passing.
        $PSNativeCommandUseErrorActionPreference = $false
        $code = curl.exe -q --proxy "http://$address" --noproxy ',' --max-time $ProxyTimeout `
            --silent --output NUL --write-out '%{http_code}' $ProxyTestUrl 2>$null
        $result = $LASTEXITCODE
    } catch {
        proxy_off "Could not run curl.exe to check connectivity through $address."
        return
    }
    if ($result -eq 0 -and $code -eq '204') {
        Enable-AutoProxyEnvironment $port
    } elseif ($result -eq 28) {
        proxy_off "The connectivity check through $address timed out after ${ProxyTimeout}s."
    } elseif ($result -ne 0) {
        proxy_off "The connectivity check through $address failed."
    } else {
        proxy_off "The connectivity check through $address returned HTTP $code (expected 204)."
    }
}

function proxy_port {
    [CmdletBinding()]
    param([Parameter(Position = 0)][string]$Port)
    if (-not $PSBoundParameters.ContainsKey('Port')) { return Get-AutoProxyPort }
    $number = ConvertTo-AutoProxyPort $Port
    if (-not [IO.File]::Exists((Join-Path $HOME '.powershell/proxy.ps1'))) {
        throw 'Install auto-proxy before saving a port.'
    }
    $lock = Enter-AutoProxyLock
    try {
        $config = Get-AutoProxyProfile
        [void](Set-AutoProxyProfilePort $config $number)
    } catch {
        throw "Could not save proxy port $number in $($PROFILE.CurrentUserAllHosts). $($_.Exception.Message)"
    } finally {
        $lock.Dispose()
    }
    $global:AUTO_PROXY_PORT = $number
    Write-Host "Saved proxy port $number."
    proxy_auto
}

if (-not $AutoProxySkipProbe) { proxy_auto }
