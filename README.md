# auto-proxy

终端代理自动配置工具。检测本地代理（mihomo / Clash 等）是否可用，自动设置终端环境变量。

支持 **macOS（zsh）** 与 **Windows（PowerShell）**。

## 一键安装

### macOS / zsh

```bash
curl -fsSL https://raw.githubusercontent.com/HangLark/auto-proxy/main/install.sh | bash
```

安装完成后执行：

```bash
source ~/.zshrc
```

### Windows / PowerShell

```powershell
irm https://raw.githubusercontent.com/HangLark/auto-proxy/main/install.ps1 | iex
```

安装完成后执行：

```powershell
. $PROFILE.CurrentUserAllHosts
```

> 若新开终端时函数未生效（执行策略限制），运行：
> `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

## 工作原理

每次打开新终端时自动执行两步探测：

1. **端口检测**：检查 `127.0.0.1:7890` 是否在监听（瞬间完成）
2. **连通性验证**：通过代理请求 `google.com/generate_204`，返回 204 则确认可用

代理不可用时立即返回，不阻塞终端启动。

## 手动控制

两个平台命令一致：

```bash
proxy_auto    # 重新探测，自动决定开关
proxy_on      # 强制开启代理
proxy_off     # 强制关闭代理
proxy_status  # 查看当前状态（不发网络请求）
```

## 默认配置

| 参数 | macOS | Windows |
|---|---|---|
| 代理地址 | `127.0.0.1:7890` | `127.0.0.1:7890` |
| 测试 URL | `https://www.google.com/generate_204` | `http://www.gstatic.com/generate_204` |
| 超时时间 | 2s | 5s |

> Windows 默认用 HTTP 探测 URL 与更长超时：经代理建立 TLS 隧道较慢，
> 改用 HTTP `generate_204` 可在 <1s 内完成探测，5s 超时兼顾偶发慢请求。

如需修改：
- macOS：编辑 `~/.zsh/proxy.zsh` 顶部的变量
- Windows：编辑 `~/.powershell/proxy.ps1` 顶部的变量

## 设置的环境变量

| 变量 | 值 |
|---|---|
| `HTTP_PROXY` / `http_proxy` | `http://127.0.0.1:7890` |
| `HTTPS_PROXY` / `https_proxy` | `http://127.0.0.1:7890` |
| `NO_PROXY` / `no_proxy` | `localhost,127.0.0.1,::1` |

> 本地回环地址（localhost / 127.0.0.1 / ::1）不走代理，避免本地开发服务误走代理。如需让所有流量（含 localhost）都走代理，把 `$NoProxy` / `_NO_PROXY` 改为空。

## 兼容性

- **macOS**：zsh（默认 shell）
- **Windows**：PowerShell 5.1+ / PowerShell 7+（Windows Terminal、Windows PowerShell 控制台均可）
