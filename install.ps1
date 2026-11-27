# Install from a checkout with .\install.ps1 [-Port PORT], or run the online installer.
[CmdletBinding()]
param([Alias('Port')][string]$AutoProxyInstallPort)

# Keep installer variables, functions and preferences out of the caller's iex session.
& {
    param($InstallRoot, $RequestedPort, $HasPort)
    $ErrorActionPreference = 'Stop'
    $directory = Join-Path $HOME '.powershell'
    $runtime = Join-Path $directory 'proxy.ps1'
    [void][IO.Directory]::CreateDirectory($directory)
    $stage = Join-Path $directory ('.auto-proxy-' + [guid]::NewGuid() + '.ps1')
    $backup = $null
    $keepBackup = $false
    $lock = $null
    try {
        if ($InstallRoot -and [IO.File]::Exists((Join-Path $InstallRoot 'proxy.ps1'))) {
            Write-Host 'Installing auto-proxy from the local checkout...'
            [IO.File]::Copy((Join-Path $InstallRoot 'proxy.ps1'), $stage)
        } else {
            Write-Host 'Downloading auto-proxy...'
            $uri = 'https://raw.githubusercontent.com/HangLark/auto-proxy/main/proxy.ps1'
            Invoke-WebRequest -UseBasicParsing -Uri $uri -OutFile $stage
        }
        $tokens = $parseErrors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($stage, [ref]$tokens, [ref]$parseErrors)
        $portCommand = $ast.Find({
            param($node)
            $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'proxy_port'
        }, $false)
        if ($parseErrors.Count -or -not $portCommand) {
            throw 'The proxy script is incomplete or failed its syntax check.'
        }
        . $stage -AutoProxySkipProbe

        if ($HasPort) {
            $RequestedPort = ConvertTo-AutoProxyPort $RequestedPort
        } elseif (-not [IO.File]::Exists($runtime) -and $Host.Name -eq 'ConsoleHost' -and
            [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and
            -not [Console]::IsOutputRedirected -and -not ([Environment]::GetCommandLineArgs() -match '^-noni')) {
            $config = Get-AutoProxyProfile
            if ($null -eq $config.Port) {
                while ($true) {
                    Write-Host -NoNewline 'Local mixed proxy port [7890]: '
                    $answer = [Console]::ReadLine()
                    if ($null -eq $answer) { throw 'Installation cancelled.' }
                    if ($answer.Length -eq 0) { break }
                    try {
                        $RequestedPort = ConvertTo-AutoProxyPort $answer
                        $HasPort = $true
                        break
                    } catch {
                        Write-Host $_.Exception.Message
                    }
                }
            }
        }

        $lock = Enter-AutoProxyLock
        $config = Get-AutoProxyProfile
        $upgrading = [IO.File]::Exists($runtime)
        if (-not $HasPort) {
            $RequestedPort = $config.Port
            if ($null -eq $RequestedPort -and $upgrading) {
                # Read the old literal assignment without running the user's old script.
                $legacy = [regex]::Match([IO.File]::ReadAllText($runtime),
                    '(?im)^[ \t]*\$ProxyPort[ \t]*=[ \t]*(?<value>[^ \t#\r\n]+)[ \t]*(?:#[^\r\n]*)?\r?$')
                if ($legacy.Success) { $RequestedPort = $legacy.Groups['value'].Value.Trim('"', "'") }
            }
            if ($null -eq $RequestedPort) { $RequestedPort = Get-AutoProxyOtherEditionPort }
            if ($null -eq $RequestedPort) { $RequestedPort = 7890 }
            $RequestedPort = ConvertTo-AutoProxyPort $RequestedPort
        }

        if ($upgrading) {
            # Persist the old port before replacing the only copy that contains it.
            $backup = Join-Path ([IO.Path]::GetDirectoryName($config.Path)) ([IO.Path]::GetRandomFileName())
            $changed = Set-AutoProxyProfilePort $config $RequestedPort $backup
            try {
                [IO.File]::Replace($stage, $runtime, [NullString]::Value)
            } catch {
                if ($changed) {
                    if ([IO.File]::Exists($backup)) {
                        $keepBackup = $true
                        try { [IO.File]::Replace($backup, $config.Path, [NullString]::Value) }
                        catch { throw "Could not restore the PowerShell profile. Backup: $backup" }
                        $keepBackup = $false
                    } else {
                        [IO.File]::Delete($config.Path)
                    }
                }
                throw
            }
        } else {
            [IO.File]::Move($stage, $runtime)
            try { [void](Set-AutoProxyProfilePort $config $RequestedPort) }
            catch {
                [IO.File]::Delete($runtime)
                throw
            }
        }
        Write-Host "Installed auto-proxy with mixed proxy port $RequestedPort."
        Write-Host 'Open a new PowerShell window or run: . $PROFILE.CurrentUserAllHosts'
    } finally {
        if ($lock) { $lock.Dispose() }
        if ($backup -and -not $keepBackup -and [IO.File]::Exists($backup)) { [IO.File]::Delete($backup) }
        [IO.File]::Delete($stage)
    }
} $PSScriptRoot $AutoProxyInstallPort ($PSBoundParameters.ContainsKey('AutoProxyInstallPort'))
