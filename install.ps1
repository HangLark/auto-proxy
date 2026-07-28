# auto-proxy installer (Windows / PowerShell)
# Usage: irm https://raw.githubusercontent.com/HangLark/auto-proxy/main/install.ps1 | iex
#
# 注：输出使用 ASCII 标记。Windows PowerShell 5.1 在 GBK(936) 控制台下 emoji 会乱码。

$ErrorActionPreference = "Stop"

$Repo = "HangLark/auto-proxy"
$Branch = "main"
$RawBase = "https://raw.githubusercontent.com/$Repo/$Branch"

$ProxyDir = Join-Path $HOME ".powershell"
$ProxyFile = Join-Path $ProxyDir "proxy.ps1"
$ProfilePath = $PROFILE.CurrentUserAllHosts
$SourceMark = "# auto-proxy"
$SourceLine = ". `"$ProxyFile`""

Write-Host "> Installing auto-proxy..."

# 创建目录
New-Item -ItemType Directory -Force -Path $ProxyDir | Out-Null

# 下载 proxy.ps1
Write-Host "> Downloading proxy.ps1..."
Invoke-WebRequest -Uri "$RawBase/proxy.ps1" -OutFile $ProxyFile -UseBasicParsing
Write-Host "  Saved to $ProxyFile"

# 写入 PowerShell profile（幂等：已有则跳过）
$profileDir = Split-Path $ProfilePath -Parent
if (-not (Test-Path $profileDir)) {
    New-Item -ItemType Directory -Force -Path $profileDir | Out-Null
}

if (Test-Path $ProfilePath) {
    $content = Get-Content $ProfilePath -Raw -ErrorAction SilentlyContinue
    if ($content -and ($content -match [regex]::Escape($SourceLine))) {
        Write-Host "> Profile already configured, skipping"
    } else {
        Add-Content -Path $ProfilePath -Value "`n$SourceMark`n$SourceLine`n"
        Write-Host "> Added source line to $ProfilePath"
    }
} else {
    New-Item -ItemType File -Force -Path $ProfilePath | Out-Null
    Set-Content -Path $ProfilePath -Value "$SourceMark`n$SourceLine`n"
    Write-Host "> Created and configured $ProfilePath"
}

Write-Host ""
Write-Host "[+] Done! To activate now, run:"
Write-Host "    . `$PROFILE.CurrentUserAllHosts"
