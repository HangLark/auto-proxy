# Local mixed HTTP/SOCKS5 proxy for zsh.
_PROXY_HOST="127.0.0.1"
_PROXY_TEST_URL="https://www.google.com/generate_204"
_PROXY_TIMEOUT=2
_NO_PROXY="localhost,127.0.0.1,::1"

_auto_proxy_port_number() {
    if [[ $1 != <1-65535> ]]; then
        print -u2 -r -- "Invalid port '$1'. Enter a whole number from 1 to 65535."
        return 1
    fi
    print -r -- "$(( 10#$1 ))"
}

# With a port, render the updated file. Without one, read the saved port.
# Only the installer's block and standalone copies of its source line are managed.
_auto_proxy_zshrc() {
    local file=$1 port=${2-}
    if [[ ! -f $file ]]; then
        if [[ -e $file || -L $file ]]; then
            print -u2 -r -- "Cannot read $file. Expected a regular file."
            return 1
        fi
        file=/dev/null
    fi
    LC_ALL=C command awk -v port="$port" '
        function write_block(source_line) {
            print "# auto-proxy"
            print "AUTO_PROXY_PORT=" port
            print source_line
        }
        { line[NR] = $0 }
        END {
            for (i = 1; i <= NR; i++) {
                j = i
                if (line[j] ~ /^[[:blank:]]*# auto-proxy[[:blank:]]*$/) j++
                has_port = line[j] ~ /^[[:blank:]]*AUTO_PROXY_PORT=/
                if (has_port) j++
                if (line[j] ~ /^[[:blank:]]*(source|\.)[[:blank:]]+~\/\.zsh\/proxy\.zsh([[:blank:]]+#.*)?[[:blank:]]*$/) {
                    if (port == "" && has_port) {
                        value = line[j - 1]
                        sub(/^[[:blank:]]*AUTO_PROXY_PORT=/, "", value)
                        sub(/[[:blank:]]+.*$/, "", value)
                        print value
                        exit
                    }
                    if (port != "" && !found) write_block(line[j])
                    found = 1
                    i = j
                } else if (port != "") {
                    print line[i]
                }
            }
            if (port != "" && !found) {
                if (NR && line[NR] != "") print ""
                write_block("source ~/.zsh/proxy.zsh")
            }
        }
    ' "$file"
}

# Writers hold this advisory lock in a short-lived shell. The OS releases it on exit.
_auto_proxy_lock() {
    local lock="$HOME/.zsh/.auto-proxy.lock"
    : >> "$lock" || return 1
    zmodload zsh/system && zsystem flock -t 5 "$lock" && return 0
    print -u2 -- "Could not lock the proxy configuration. Please try again."
    return 1
}

_auto_proxy_write_port() (
    emulate -L zsh
    export LC_ALL=C
    local file="$HOME/.zshrc" temp
    if [[ ( -e $file || -L $file ) && ( ! -f $file || ! -r $file || ! -w $file ) ]]; then
        print -u2 -r -- "Cannot update $file. Check the file and its permissions."
        return 1
    fi
    file=${file:A}
    temp=$(command mktemp "${file:h}/.auto-proxy-zshrc.XXXXXXXX") || return 1
    trap 'command rm -f -- "$temp"' EXIT
    if [[ -f $file ]]; then
        command cp -p -- "$file" "$temp" || return 1
    fi
    _auto_proxy_zshrc "$file" "$1" >| "$temp" || return 1
    if [[ -f $file ]] && command cmp -s "$file" "$temp"; then
        return 0
    fi
    command mv -f -- "$temp" "$file"
)

_auto_proxy_refresh_port() {
    local saved port
    saved=$(_auto_proxy_zshrc "$HOME/.zshrc") || return 1
    saved=${(Q)saved}
    port=$(_auto_proxy_port_number "${saved:-${AUTO_PROXY_PORT:-7890}}") || return 1
    typeset -g AUTO_PROXY_PORT=$port
}

_auto_proxy_activate() {
    local address="${_PROXY_HOST}:${AUTO_PROXY_PORT}"
    export http_proxy="http://$address"        HTTP_PROXY="http://$address"
    export https_proxy="http://$address"       HTTPS_PROXY="http://$address"
    export all_proxy="socks5://$address"       ALL_PROXY="socks5://$address"
    export no_proxy="$_NO_PROXY"               NO_PROXY="$_NO_PROXY"
    print -r -- "Proxy active ($address)."
}

proxy_on() {
    emulate -L zsh
    _auto_proxy_refresh_port && _auto_proxy_activate
}

proxy_off() {
    emulate -L zsh
    unset http_proxy HTTP_PROXY https_proxy HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY
    print -r -- "Proxy inactive.${1:+ $1}"
}

proxy_status() {
    emulate -L zsh
    _auto_proxy_refresh_port || return 1
    print -r -- "Configured proxy: http://${_PROXY_HOST}:${AUTO_PROXY_PORT}"
    print -r -- "Current shell: ${http_proxy:-inactive}"
}

proxy_auto() {
    emulate -L zsh
    _auto_proxy_refresh_port || return 1
    local address="${_PROXY_HOST}:${AUTO_PROXY_PORT}" code
    if ! command nc -z "$_PROXY_HOST" "$AUTO_PROXY_PORT" 2>/dev/null; then
        proxy_off "Cannot connect to $address. Run proxy_auto after starting your proxy client."
        return
    fi

    if code=$(command curl -q --proxy "http://$address" --noproxy '' \
        --max-time "$_PROXY_TIMEOUT" --silent --output /dev/null \
        --write-out '%{http_code}' "$_PROXY_TEST_URL" 2>/dev/null); then
        if [[ $code == 204 ]]; then
            _auto_proxy_activate
        else
            proxy_off "The connectivity check through $address returned HTTP $code (expected 204)."
        fi
    elif (( $? == 28 )); then
        proxy_off "The connectivity check through $address timed out after ${_PROXY_TIMEOUT}s."
    else
        proxy_off "The connectivity check through $address failed."
    fi
}

proxy_port() {
    emulate -L zsh
    if (( $# == 0 )); then
        _auto_proxy_refresh_port && print -r -- "$AUTO_PROXY_PORT"
        return
    fi
    if (( $# != 1 )); then
        print -u2 -- "Usage: proxy_port [PORT]"
        return 1
    fi
    local port
    port=$(_auto_proxy_port_number "$1") || return 1
    if [[ ! -f "$HOME/.zsh/proxy.zsh" ]]; then
        print -u2 -- "Install auto-proxy before saving a port."
        return 1
    fi
    if ! ( _auto_proxy_lock && _auto_proxy_write_port "$port" ); then
        print -u2 -r -- "Could not save proxy port $port in $HOME/.zshrc."
        return 1
    fi
    print -r -- "Saved proxy port $port."
    proxy_auto
}

if [[ -z ${_auto_proxy_installing-} ]]; then
    proxy_auto
fi
