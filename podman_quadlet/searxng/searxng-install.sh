#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

ROOT="$HOME/podman-quadlets"
BASE="$ROOT/searxng"
CFG="$BASE/config"
DATA="$BASE/data"
CADDY_BASE="$ROOT/searxng-caddy"
CADDY="$CADDY_BASE/config"
CF_BASE="$ROOT/searxng-cloudflared"
CF="$CF_BASE/config"
STAGE="$ROOT/.staging"
QUAD="$HOME/.config/containers/systemd"
SETTINGS="$CFG/settings.yml"

SERVICES=(searxng searxng-valkey searxng-caddy searxng-cloudflared)
ORDER=(searxng-valkey searxng searxng-caddy searxng-cloudflared)

MODE=0
BACKUP=""
COMMITTED=0
PASSWORD=""
HASH=""
URL=""

info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

[[ $EUID -ne 0 ]] || die "请使用普通用户运行。"

for cmd in podman systemctl loginctl openssl awk sed grep \
           head install cp mv mkdir chmod rm sleep curl \
           touch mktemp id
do
    command -v "$cmd" >/dev/null || die "缺少依赖：$cmd"
done

podman info >/dev/null 2>&1 || die "Rootless Podman 不可用。"
systemctl --user show-environment >/dev/null 2>&1 ||
    die "用户 systemd 不可用。"

for s in "${SERVICES[@]}"; do
    [[ -f "$PWD/$s.container" ]] || die "缺少 $s.container"
done

mkdir -p "$ROOT" "$STAGE" "$QUAD"
chmod 700 "$STAGE"
loginctl enable-linger "$(id -un)"
podman network exists searxng || podman network create searxng >/dev/null

printf '\nSearXNG Deployment\n'
printf '  0) SearXNG\n'
printf '  1) SearXNG + Valkey\n'
printf '  2) Caddy + SearXNG + Valkey\n'
printf '  3) Cloudflare Tunnel + Caddy + SearXNG + Valkey\n\n'

read -rp "Select mode [0]: " MODE
MODE="${MODE:-0}"
[[ "$MODE" =~ ^[0-3]$ ]] || die "无效部署模式。"

ENABLE_VALKEY=false
ENABLE_CADDY=false
ENABLE_CF=false

(( MODE >= 1 )) && ENABLE_VALKEY=true
(( MODE >= 2 )) && ENABLE_CADDY=true
(( MODE == 3 )) && ENABLE_CF=true

URL="http://127.0.0.1:$(( MODE >= 2 ? 8081 : 8080 ))"

ns_cp() { podman unshare cp "$@"; }
ns_cp_a() { podman unshare cp -a "$@"; }
ns_rm() { podman unshare rm "$@"; }

BACKUP="$(mktemp -d "$ROOT/.backup.XXXXXX")"

backup_file() {
    local src="$1" name="$2" ns="${3:-false}"
    [[ -f "$src" ]] || return 0
    mkdir -p "$BACKUP/$(dirname "$name")"

    if [[ "$ns" == true ]]; then
        ns_cp_a "$src" "$BACKUP/$name" || die "备份失败：$src"
    else
        cp -a "$src" "$BACKUP/$name" || die "备份失败：$src"
    fi

    touch "$BACKUP/$name.exists"
}

restore_file() {
    local dst="$1" name="$2" ns="${3:-false}"

    if [[ -f "$BACKUP/$name.exists" ]]; then
        if [[ "$ns" == true ]]; then
            podman unshare mkdir -p "$(dirname "$dst")"
            ns_cp_a "$BACKUP/$name" "$dst" || warn "恢复失败：$dst"
        else
            mkdir -p "$(dirname "$dst")"
            cp -a "$BACKUP/$name" "$dst" || warn "恢复失败：$dst"
        fi
    else
        if [[ "$ns" == true ]]; then
            ns_rm -f "$dst" || true
        else
            rm -f "$dst"
        fi
    fi
}

backup_state() {
    local s

    backup_file "$SETTINGS" settings.yml true
    backup_file "$CADDY/Caddyfile" caddy/Caddyfile true
    backup_file "$CADDY/password" caddy/password true
    backup_file "$CF/token" cloudflared/token true

    for f in settings.yml Caddyfile password token; do
        [[ ! -f "$STAGE/$f" ]] || backup_file "$STAGE/$f" "stage/$f"
    done

    for s in "${SERVICES[@]}"; do
        backup_file "$QUAD/$s.container" "quadlets/$s.container"
        systemctl --user is-active --quiet "$s.service" &&
            touch "$BACKUP/active.$s" || true
    done
}

restore_state() {
    local s

    restore_file "$SETTINGS" settings.yml true
    restore_file "$CADDY/Caddyfile" caddy/Caddyfile true
    restore_file "$CADDY/password" caddy/password true
    restore_file "$CF/token" cloudflared/token true

    for f in settings.yml Caddyfile password token; do
        restore_file "$STAGE/$f" "stage/$f"
    done

    for s in "${SERVICES[@]}"; do
        restore_file "$QUAD/$s.container" "quadlets/$s.container"
    done

    systemctl --user daemon-reload || true
}

rollback() {
    local status=$? i s
    trap - EXIT ERR INT TERM
    (( COMMITTED )) && return 0

    warn "部署失败，正在回滚..."

    for ((i=${#ORDER[@]}-1; i>=0; i--)); do
        systemctl --user stop "${ORDER[i]}.service" >/dev/null 2>&1 || true
    done

    restore_state

    for s in "${ORDER[@]}"; do
        if [[ -f "$BACKUP/active.$s" ]]; then
            systemctl --user start "$s.service" >/dev/null 2>&1 || true
        fi
    done

    rm -rf "$BACKUP"
    info "已尝试恢复原部署状态。"
    exit "$status"
}

backup_state
trap rollback EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

update_settings() {
    local secret="" src="$SETTINGS" tmp begin end

    if [[ -f "$SETTINGS" ]]; then
        src="$STAGE/.settings.source"
        ns_cp "$SETTINGS" "$src" || die "无法读取 settings.yml"

        begin="$(grep -c '^# BEGIN SEARXNG MANAGED$' "$src" || true)"
        end="$(grep -c '^# END SEARXNG MANAGED$' "$src" || true)"
        (( begin == 1 && end == 1 )) ||
            die "settings.yml 管理区块缺失或重复。"

        secret="$(sed -n \
            's/^[[:space:]]*secret_key:[[:space:]]*"\([^"]*\)"[[:space:]]*$/\1/p' \
            "$src" | head -n 1)"

        awk '
            /^# BEGIN SEARXNG MANAGED$/ { inside=1; next }
            /^# END SEARXNG MANAGED$/ { inside=0; next }
            !inside && /^(use_default_settings|server|valkey):[[:space:]]*$/ {
                exit 1
            }
        ' "$src" || die "管理区块外存在重复配置。"
    fi

    secret="${secret:-$(openssl rand -hex 32)}"
    tmp="$(mktemp "$STAGE/.settings.XXXXXX")"

    if [[ -f "$src" ]]; then
        awk -v secret="$secret" -v mode="$MODE" '
            /^# BEGIN SEARXNG MANAGED$/ {
                print "# BEGIN SEARXNG MANAGED"
                print "use_default_settings:"
                print "  engines:"
                print "    keep_only:"
                print "      - bing"
                print "      - brave"
                print "      - duckduckgo\n"
                print "server:"
                print "  secret_key: \"" secret "\""
                print "  limiter: " (mode == 0 ? "false" : "true")
                print "  image_proxy: false\n"
                if (mode >= 1)
                    print "valkey:\n  url: valkey://valkey:6379/0\n"
                skip=1
                next
            }
            /^# END SEARXNG MANAGED$/ {
                skip=0
                print "# END SEARXNG MANAGED"
                next
            }
            !skip { print }
        ' "$src" > "$tmp"
    else
        {
            cat <<EOF
# BEGIN SEARXNG MANAGED
use_default_settings:
  engines:
    keep_only:
      - bing
      - brave
      - duckduckgo

server:
  secret_key: "$secret"
  limiter: $([[ "$MODE" == 0 ]] && echo false || echo true)
  image_proxy: false

EOF
            if [[ "$ENABLE_VALKEY" == true ]]; then
                printf 'valkey:\n  url: valkey://valkey:6379/0\n\n'
            fi
            echo "# END SEARXNG MANAGED"
        } > "$tmp"
    fi

    chmod 600 "$tmp"
    mv -f "$tmp" "$STAGE/settings.yml"
    rm -f "$STAGE/.settings.source"
}

configure_caddy() {
    local old=""

    if [[ -s "$CADDY/password" ]]; then
        old="$(podman unshare cat "$CADDY/password")" ||
            die "无法读取 Caddy 密码。"
    elif [[ -s "$STAGE/password" ]]; then
        old="$(cat "$STAGE/password")"
    fi

    if [[ "$old" =~ ^[a-f0-9]{16}$ ]]; then
        PASSWORD="$old"
    else
        PASSWORD="$(openssl rand -hex 8)"
    fi

    printf '%s' "$PASSWORD" > "$STAGE/password"
    chmod 600 "$STAGE/password"

    HASH="$(
        podman run --rm docker.io/library/caddy:2-alpine \
            caddy hash-password --plaintext "$PASSWORD"
    )" || die "Caddy 密码生成失败。"

    [[ -n "$HASH" ]] || die "Caddy bcrypt 结果为空。"

    cat > "$STAGE/Caddyfile" <<EOF
:80 {
    encode zstd gzip

    basic_auth {
        searx $HASH
    }

    reverse_proxy searxng:8080
}
EOF
    chmod 600 "$STAGE/Caddyfile"
}

configure_cloudflare() {
    if [[ -s "$CF/token" ]]; then
        podman unshare cp "$CF/token" "$STAGE/token" ||
            die "无法读取 Cloudflare Token。"
    elif [[ -n "${CLOUDFLARE_TUNNEL_TOKEN:-}" ]]; then
        printf '%s' "$CLOUDFLARE_TUNNEL_TOKEN" > "$STAGE/token"
        unset CLOUDFLARE_TUNNEL_TOKEN
    else
        local token
        read -rsp "Cloudflare Tunnel Token: " token
        printf '\n'
        [[ -n "$token" ]] || die "Token 不能为空。"
        printf '%s' "$token" > "$STAGE/token"
        unset token
    fi

    chmod 600 "$STAGE/token"
}

add_dependency() {
    local file="$1" dep="$2" relation="$3" tmp

    grep -q "^${relation}=${dep}$" "$file" && return 0

    tmp="$(mktemp "$QUAD/.dependency.XXXXXX")"
    awk -v dep="$dep" -v rel="$relation" '
        /^\[Unit\]$/ {
            print
            print rel "=" dep
            next
        }
        { print }
    ' "$file" > "$tmp"

    chmod 644 "$tmp"
    mv -f "$tmp" "$file"
}

install_searxng_quadlet() {
    local tmp
    tmp="$(mktemp "$QUAD/.searxng.XXXXXX")"

    awk '
        /^\[Container\]$/ {
            print
            print "DNS=1.1.1.1"
            print "DNS=1.0.0.1"
            next
        }
        /^DNS=/ { next }
        /^ExecStartPre=/ &&
        /\/usr\/bin\/(mkdir|install)([[:space:]]|$)/ &&
        !/podman unshare/ {
            sub(/^ExecStartPre=/,
                "ExecStartPre=/usr/bin/podman unshare ")
        }
        { print }
    ' "$PWD/searxng.container" > "$tmp"

    chmod 644 "$tmp"
    mv -f "$tmp" "$QUAD/searxng.container"
}

install_quadlets() {
    local i s

    for ((i=${#ORDER[@]}-1; i>=0; i--)); do
        systemctl --user stop "${ORDER[i]}.service" >/dev/null 2>&1 || true
    done

    for s in "${SERVICES[@]}"; do
        rm -f "$QUAD/$s.container"
    done

    for ((i=0; i<=MODE; i++)); do
        s="${SERVICES[i]}"
        if [[ "$s" == searxng ]]; then
            install_searxng_quadlet
        else
            install -m 644 "$PWD/$s.container" "$QUAD/$s.container"
        fi
    done

    if [[ "$ENABLE_VALKEY" == true ]]; then
        add_dependency "$QUAD/searxng.container" searxng-valkey.service Wants
        add_dependency "$QUAD/searxng.container" searxng-valkey.service After
    fi

    if [[ "$ENABLE_CADDY" == true ]]; then
        add_dependency "$QUAD/searxng-caddy.container" searxng.service Requires
        add_dependency "$QUAD/searxng-caddy.container" searxng.service After
    fi

    if [[ "$ENABLE_CF" == true ]]; then
        add_dependency "$QUAD/searxng-cloudflared.container" searxng-caddy.service Requires
        add_dependency "$QUAD/searxng-cloudflared.container" searxng-caddy.service After
    fi

    systemctl --user daemon-reload
}

wait_service() {
    local s="$1"

    for ((i=0; i<30; i++)); do
        systemctl --user is-active --quiet "$s.service" && return 0
        sleep 2
    done

    systemctl --user status "$s.service" --no-pager || true
    return 1
}

wait_http() {
    local url="$1" name="$2" auth="${3:-false}" code

    for ((i=0; i<30; i++)); do
        code="$(curl -sS -o /dev/null -w '%{http_code}' \
            --connect-timeout 3 --max-time 5 "$url" 2>/dev/null)" ||
            code=000

        case "$code" in
            200|204|301|302|307|308)
                return 0
                ;;
            401|403)
                [[ "$auth" == true ]] && return 0
                ;;
        esac
        sleep 2
    done

    warn "$name HTTP 检查失败，状态码：$code"
    return 1
}

start_services() {
    local s

    for s in "${ORDER[@]}"; do
        case "$s" in
            searxng-valkey) [[ "$ENABLE_VALKEY" == true ]] || continue ;;
            searxng) ;;
            searxng-caddy) [[ "$ENABLE_CADDY" == true ]] || continue ;;
            searxng-cloudflared) [[ "$ENABLE_CF" == true ]] || continue ;;
        esac

        systemctl --user start "$s.service"
        wait_service "$s" || die "$s 启动失败。"

        case "$s" in
            searxng)
                if [[ "$ENABLE_CADDY" == false ]]; then
                    wait_http http://127.0.0.1:8080/ SearXNG ||
                        die "SearXNG HTTP 检查失败。"
                fi
                ;;
            searxng-caddy)
                wait_http "$URL/" Caddy true ||
                    die "Caddy HTTP 检查失败。"
                ;;
        esac
    done
}

update_settings
[[ "$ENABLE_CADDY" == true ]] && configure_caddy
[[ "$ENABLE_CF" == true ]] && configure_cloudflare

install_quadlets
start_services

COMMITTED=1
trap - EXIT ERR INT TERM
rm -rf "$BACKUP"

printf '\nSearXNG deployment completed\n'
printf 'Mode: %s\nURL: %s\n' "$MODE" "$URL"

if [[ "$ENABLE_CADDY" == true ]]; then
    printf 'Username: searx\nPassword: %s\n' "$PASSWORD"
fi

printf 'Config: %s\nCaddy: %s\nCloudflared: %s\nQuadlets: %s\n' \
    "$CFG" "$CADDY_BASE" "$CF_BASE" "$QUAD"

printf '\nActive services:\n'
for s in "${ORDER[@]}"; do
    if systemctl --user is-active --quiet "$s.service" 2>/dev/null; then
        printf '  %s\n' "$s"
    fi
done

printf '\nPodman containers:\n'
podman ps