# auto-proxy

终端代理自动配置工具。检测本地代理（mihomo / Clash 等）是否可用，自动设置终端环境变量。

支持 **macOS（zsh）** 与 **Windows（PowerShell）**。

## 一键安装

### macOS / zsh

```bash
curl -fsSL https://raw.githubusercontent.com/HangLark/auto-proxy/main/install.sh | bash
```

首次交互安装会显示 `Local mixed proxy port [7890]:`。输入代理客户端的 HTTP/SOCKS5 混合端口，或按回车使用 `7890`。无交互终端时自动使用默认值。也可以直接在安装命令中指定端口。

```bash
curl -fsSL https://raw.githubusercontent.com/HangLark/auto-proxy/main/install.sh | bash -s -- --port 10808
```

从本仓库执行 `bash install.sh --port 10808` 会安装同目录的 `proxy.zsh`。安装后打开新终端，或在当前终端重新加载配置即可生效。

```bash
source ~/.zshrc
```

重新运行一键安装命令即可从 `main` 更新。升级优先使用本次指定的 `--port`，其次使用已保存在 `~/.zshrc` 的 `AUTO_PROXY_PORT`。从旧版升级时，安装器会在替换脚本前迁移旧 `_PROXY_PORT` 的端口值。

### Windows / PowerShell

```powershell
irm https://raw.githubusercontent.com/HangLark/auto-proxy/main/install.ps1 | iex
```

首次在交互式 PowerShell 控制台安装时，输入代理客户端的混合端口，或按回车使用 `7890`。无交互安装默认使用 `7890`。要直接指定端口，可以在本地仓库运行 `.\install.ps1 -Port 10808`，也可以在线安装。

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/HangLark/auto-proxy/main/install.ps1))) -Port 10808
```

安装后打开新的 PowerShell 窗口，或在当前窗口重新加载配置。

```powershell
. $PROFILE.CurrentUserAllHosts
```

重新运行一键安装命令即可从 `main` 更新。安装器优先使用本次指定的 `-Port`，其次使用当前 PowerShell 配置文件中已保存的 `$AUTO_PROXY_PORT`。从旧版升级时会迁移 `~/.powershell/proxy.ps1` 里的 `$ProxyPort`。同时使用 Windows PowerShell 5.1 和 PowerShell 7 时，在各自的控制台安装后可以分别设置端口。[PowerShell 配置文件说明](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_profiles)

> 若新开终端时函数未生效（执行策略限制），运行：
> `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

## 工作原理

每次打开新终端时自动执行两步探测：

1. **端口检测**：检查 `127.0.0.1` 上配置的端口（默认 `7890`）。连接失败就清除当前终端的代理变量。
2. **连通性验证**：端口可连接时，通过 HTTP 代理请求 `https://www.google.com/generate_204`，最多等待 2 秒。返回 204 时启用代理，其余情况清除代理变量。

## 手动控制

两个平台均支持以下命令。

```text
proxy_port        # Show the saved port
proxy_port 10809  # Save the port and check the proxy in this shell
proxy_auto        # Check connectivity and apply the result
proxy_on          # Enable the proxy without a network check
proxy_off         # Disable the proxy in this shell
proxy_status      # Show the configured and active addresses
```

端口可以是 `1–65535` 的整数。合法端口在代理客户端离线时也会保存。新窗口自动使用新值，其他已加载新版脚本的窗口可运行 `proxy_auto` 同步。`proxy_status` 会同时显示已配置的地址和当前窗口使用的地址。

## 默认配置

| 参数 | 值 |
|---|---|
| 代理地址 | `127.0.0.1:7890`（混合端口） |
| 测试 URL | `https://www.google.com/generate_204` |
| 超时时间 | 2s |

`proxy_port` 在 macOS 上将端口写入 `~/.zshrc` 的 `AUTO_PROXY_PORT`，在 Windows 上写入 `$PROFILE.CurrentUserAllHosts` 的 `$AUTO_PROXY_PORT`。

## 设置的环境变量

| 变量 | 默认值 |
|---|---|
| `HTTP_PROXY` / `http_proxy` | `http://127.0.0.1:7890` |
| `HTTPS_PROXY` / `https_proxy` | `http://127.0.0.1:7890` |
| `ALL_PROXY` / `all_proxy`（macOS） | `socks5://127.0.0.1:7890` |
| `NO_PROXY` / `no_proxy` | `localhost,127.0.0.1,::1` |

> 本地回环地址（localhost / 127.0.0.1 / ::1）不走代理，避免本地开发服务误走代理。如需让所有流量（含 localhost）都走代理，把 `$NoProxy` / `_NO_PROXY` 改为空。

## 兼容性

- **macOS**：zsh（默认 shell）
- **Windows**：PowerShell 5.1+ / PowerShell 7+（Windows Terminal、Windows PowerShell 控制台均可）
