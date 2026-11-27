#!/usr/bin/env bash
# Keep both "bash install.sh" and "curl ... | bash" as installation entry points.
exec zsh -f -s -- "${BASH_SOURCE[0]:-}" "$@" <<'ZSH'
set -e
export LC_ALL=C
installer=$1
shift
port=""
if (( $# )); then
    if [[ $# == 1 && $1 == --help ]]; then
        print -- "Usage: bash install.sh [--port PORT]"
        exit 0
    fi
    if [[ $# != 2 || $1 != --port ]]; then
        print -u2 -- "Usage: bash install.sh [--port PORT]"
        exit 2
    fi
    if [[ $2 != <1-65535> ]]; then
        print -u2 -r -- "Invalid port '$2'. Enter a whole number from 1 to 65535."
        exit 2
    fi
    port=$2
fi

runtime="$HOME/.zsh/proxy.zsh"
zshrc="$HOME/.zshrc"
if [[ ( -e $runtime || -L $runtime ) && ! -f $runtime ]]; then
    print -u2 -r -- "Cannot replace $runtime. Expected a regular file."
    exit 1
fi
command mkdir -p -- "${runtime:h}"
runtime=${runtime:A}
stage=$(command mktemp -d "${runtime:h}/.auto-proxy-install.XXXXXXXX")
rollback_target=""
cleanup() {
    if [[ -n $rollback_target ]]; then
        if [[ -f "$stage/previous-zshrc" ]]; then
            if ! command mv -f -- "$stage/previous-zshrc" "$rollback_target"; then
                print -u2 -r -- "Could not restore $rollback_target. Backup: $stage/previous-zshrc"
                return 1
            fi
        else
            command rm -f -- "$rollback_target" || return 1
        fi
        print -u2 -- "Installation interrupted. Reverted the partial update."
    fi
    command rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if [[ -n $installer && -f "${installer:A:h}/proxy.zsh" ]]; then
    print -- "Installing auto-proxy from the local checkout..."
    command cp -- "${installer:A:h}/proxy.zsh" "$stage/proxy.zsh"
else
    print -- "Downloading auto-proxy..."
    if ! command curl -fsSL https://raw.githubusercontent.com/HangLark/auto-proxy/main/proxy.zsh \
        -o "$stage/proxy.zsh"; then
        print -u2 -- "Could not download the proxy script."
        exit 1
    fi
fi
if [[ ! -s "$stage/proxy.zsh" ]] || ! command zsh -fn "$stage/proxy.zsh"; then
    print -u2 -- "The proxy script is empty or failed its syntax check."
    exit 1
fi
_auto_proxy_installing=1
source "$stage/proxy.zsh"
if (( ! $+functions[proxy_port] )); then
    print -u2 -- "The proxy script does not support port configuration."
    exit 1
fi

# The installer itself may arrive on stdin. Read answers from the controlling terminal.
if [[ -z $port && ! -f $runtime && -t 1 ]] && { : </dev/tty; } 2>/dev/null; then
    saved=$(_auto_proxy_zshrc "$zshrc")
    if [[ -z $saved ]]; then
        while true; do
            print -n -- "Local mixed proxy port [7890]: "
            if ! IFS= read -r answer </dev/tty; then
                print -u2 -- "Installation cancelled."
                exit 1
            fi
            if [[ -z $answer ]] || port=$(_auto_proxy_port_number "$answer"); then
                break
            fi
        done
    fi
fi

_auto_proxy_lock || exit 1
if [[ -z $port ]]; then
    saved=$(_auto_proxy_zshrc "$zshrc")
    if [[ -z $saved && -f $runtime ]]; then
        # Read the old literal assignment without executing the user's previous script.
        saved=$(command sed -nE 's/^[[:blank:]]*_PROXY_PORT=([^[:blank:]#]+).*$/\1/p' "$runtime")
    fi
    port=${(Q)saved}
fi
if ! port=$(_auto_proxy_port_number "${port:-7890}"); then
    print -u2 -- "Run the installer with --port PORT to choose a valid port."
    exit 1
fi

if [[ -f $runtime ]]; then
    # Migrate the port first: even an interrupted upgrade can retry from the old runtime.
    if [[ -f $zshrc ]]; then
        command cp -p -- "$zshrc" "$stage/previous-zshrc"
    fi
    _auto_proxy_write_port "$port" || exit 1
    rollback_target=${zshrc:A}
    command mv -f -- "$stage/proxy.zsh" "$runtime"
else
    # A fresh shell must only see a source line after its target exists.
    command mv -f -- "$stage/proxy.zsh" "$runtime"
    rollback_target=$runtime
    _auto_proxy_write_port "$port" || exit 1
fi
rollback_target=""
print -r -- "Installed auto-proxy with mixed proxy port $port."
print -- "Open a new terminal or run: source ~/.zshrc"
ZSH
