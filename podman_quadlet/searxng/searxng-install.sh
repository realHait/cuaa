#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

# ==========================================
# SearXNG Rootless Podman Quadlet
# ==========================================

SRC="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE="$HOME/podman-quadlets/searxng"
CFG="$BASE/config"
DATA="$BASE/data"
QUAD="$HOME/.config/containers/systemd"

SETTINGS="$CFG/settings.yml"
CADDY="$CFG/caddy"
CF="$CFG/cloudflared"

SERVICES=(searxng searxng-valkey searxng-caddy searxng-cloudflared)
START_ORDER=(searxng-valkey searxng searxng-caddy searxng-cloudflared)

BACKUP=""
COMMITTED=0
MODE=0
URL=""
PASSWORD=""
HASH=""
TOKEN=""

info() { printf '[INFO] %s\n' "$*"; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

# ==========================================
# 1. Environment
# ==========================================

[[ $EUID -ne 0 ]] || die "请使用普通用户运行。"

for cmd in podman systemctl loginctl openssl awk sed grep head curl install; do
    command -v "$cmd" >/dev/null || die "缺少依赖：$cmd"
done

podman info >/dev/null 2>&1 || die "Rootless Podman 不可用。"
systemctl --user show-environment >/dev/null 2>&1 ||
    die "用户 systemd 不可用。"

for service in "${SERVICES[@]}"; do
    [[ -f "$SRC/$service.container" ]] || die "缺少 $service.container"
done

# ==========================================
# 2. Directories and network
# ==========================================

mkdir -p "$CFG" "$DATA/valkey" "$DATA/caddy" "$CADDY" "$CF" "$QUAD"
chmod 700 "$CFG" "$CADDY" "$CF"

loginctl enable-linger "$(id -un)"

podman network exists searxng ||
    podman network create searxng >/dev/null

# ==========================================
# 3. Select deployment mode
# ==========================================

echo
echo "SearXNG Deployment"
echo "  0) SearXNG"
echo "  1) SearXNG + Valkey"
echo "  2) Caddy + SearXNG + Valkey"
echo "  3) Cloudflare Tunnel + Caddy + SearXNG + Valkey"
echo

read -rp "Select mode [0]: " MODE
MODE="${MODE:-0}"

[[ "$MODE" =~ ^[0-3]$ ]] || die "无效部署模式。"

URL="http://127.0.0.1:$(( MODE >= 2 ? 8081 : 8080 ))"

# ==========================================
# 4. Backup and rollback
# ==========================================

BACKUP="$(mktemp -d "$BASE/.backup.XXXXXX")"

backup_file() {
    local file="$1" name="$2"

    [[ -f "$file" ]] || return 0

    mkdir -p "$BACKUP/$(dirname "$name")"
    cp -a "$file" "$BACKUP/$name"
    touch "$BACKUP/$name.exists"
}

restore_file() {
    local file="$1" name="$2"

    if [[ -f "$BACKUP/$name.exists" ]]; then
        mkdir -p "$(dirname "$file")"
        cp -a "$BACKUP/$name" "$file"
    else
        rm -f "$file"
    fi
}

backup_state() {
    local service

    backup_file "$SETTINGS" settings.yml
    backup_file "$CADDY/Caddyfile" caddy/Caddyfile
    backup_file "$CADDY/password" caddy/password
    backup_file "$CF/token" cloudflared/token

    for service in "${SERVICES[@]}"; do
        backup_file "$QUAD/$service.container" "quadlets/$service.container"

        systemctl --user is-active --quiet "$service.service" &&
            touch "$BACKUP/active.$service" || true
    done
}

restore_state() {
    local service

    for file in \
        "$SETTINGS:settings.yml" \
        "$CADDY/Caddyfile:caddy/Caddyfile" \
        "$CADDY/password:caddy/password" \
        "$CF/token:cloudflared/token"; do

        restore_file "${file%%:*}" "${file#*:}"
    done

    for service in "${SERVICES[@]}"; do
        restore_file "$QUAD/$service.container" "quadlets/$service.container"
    done
}

rollback() {
    local status=$?
    local service

    trap - EXIT ERR INT TERM
    (( COMMITTED )) && return 0

    echo
    info "部署失败，正在回滚..."

    for ((i=${#START_ORDER[@]}-1; i>=0; i--)); do
        systemctl --user stop "${START_ORDER[i]}.service" \
            >/dev/null 2>&1 || true
    done

    restore_state
    systemctl --user daemon-reload || true

    for service in "${START_ORDER[@]}"; do
        if [[ -f "$BACKUP/active.$service" ]]; then
            systemctl --user start "$service.service" \
                >/dev/null 2>&1 || true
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

# ==========================================
# 5. SearXNG settings
# ==========================================

update_settings() {
    local secret="" tmp begin end

    if [[ -f "$SETTINGS" ]]; then
        begin="$(grep -c '^# BEGIN SEARXNG MANAGED$' "$SETTINGS" || true)"
        end="$(grep -c '^# END SEARXNG MANAGED$' "$SETTINGS" || true)"

        (( begin == 1 && end == 1 )) ||
            die "settings.yml 管理区块缺失或重复。"

        secret="$(
            sed -n 's/^[[:space:]]*secret_key:[[:space:]]*"\([^"]*\)"[[:space:]]*$/\1/p' \
                "$SETTINGS" | head -n 1
        )"

        awk '
            /^# BEGIN SEARXNG MANAGED$/ { inside=1; next }
            /^# END SEARXNG MANAGED$/ { inside=0; next }
            !inside && /^(use_default_settings|server|valkey):[[:space:]]*$/ {
                exit 1
            }
        ' "$SETTINGS" || die "管理区块外存在重复配置。"
    fi

    secret="${secret:-$(openssl rand -hex 32)}"
    tmp="$(mktemp "$CFG/.settings.XXXXXX")"

    if [[ -f "$SETTINGS" ]]; then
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
        ' "$SETTINGS" > "$tmp"
    else
        {
            echo "# BEGIN SEARXNG MANAGED"
            cat <<EOF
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
            if (( MODE >= 1 )); then
                echo "valkey:"
                echo "  url: valkey://valkey:6379/0"
                echo
            fi
            echo "# END SEARXNG MANAGED"
        } > "$tmp"
    fi

    chmod 600 "$tmp"
    mv -f "$tmp" "$SETTINGS"
}

update_settings

# ==========================================
# 6. Caddy and Cloudflare
# ==========================================

configure_caddy() {
    [[ -s "$CADDY/password" ]] ||
        openssl rand -hex 8 > "$CADDY/password"

    chmod 600 "$CADDY/password"
    PASSWORD="$(cat "$CADDY/password")"

    HASH="$(
        podman run --rm docker.io/library/caddy:2-alpine \
            caddy hash-password --plaintext "$PASSWORD"
    )" || die "Caddy 密码生成失败。"

    [[ -n "$HASH" ]] || die "Caddy bcrypt 生成结果为空。"

    cat > "$CADDY/Caddyfile" <<EOF
:80 {
    encode zstd gzip

    basic_auth {
        searx $HASH
    }

    reverse_proxy searxng:8080
}
EOF

    chmod 600 "$CADDY/Caddyfile"
}

configure_cloudflare() {
    [[ -s "$CF/token" ]] && {
        chmod 600 "$CF/token"
        return
    }

    if [[ -n "${CLOUDFLARE_TUNNEL_TOKEN:-}" ]]; then
        TOKEN="$CLOUDFLARE_TUNNEL_TOKEN"
        unset CLOUDFLARE_TUNNEL_TOKEN
    else
        read -rsp "Cloudflare Tunnel Token: " TOKEN
        echo
    fi

    [[ -n "$TOKEN" ]] || die "Token 不能为空。"

    printf '%s' "$TOKEN" > "$CF/token"
    chmod 600 "$CF/token"
    unset TOKEN
}

(( MODE < 2 )) || configure_caddy
(( MODE != 3 )) || configure_cloudflare

# ==========================================
# 7. Install Quadlets
# ==========================================

install_quadlets() {
    local service tmp

    info "停止旧服务..."

    for ((i=${#START_ORDER[@]}-1; i>=0; i--)); do
        systemctl --user stop "${START_ORDER[i]}.service" \
            >/dev/null 2>&1 || true
    done

    info "安装 Quadlet 文件..."

    for service in "${SERVICES[@]}"; do
        rm -f "$QUAD/$service.container"
    done

    for ((i=0; i<=MODE; i++)); do
        install -m 644 "$SRC/${SERVICES[i]}.container" "$QUAD/"
    done

    # Add Valkey dependency.
    if (( MODE >= 1 )); then
        tmp="$(mktemp "$QUAD/.searxng.XXXXXX")"

        awk '
            /^After=network-online.target$/ {
                print
                print "Wants=searxng-valkey.service"
                print "After=searxng-valkey.service"
                next
            }
            { print }
        ' "$QUAD/searxng.container" > "$tmp"

        chmod 644 "$tmp"
        mv -f "$tmp" "$QUAD/searxng.container"
    fi

    systemctl --user daemon-reload
}

# ==========================================
# 8. Service management
# ==========================================

wait_service() {
    local service="$1"

    for ((i=0; i<30; i++)); do
        systemctl --user is-active --quiet "$service.service" &&
            return 0
        sleep 2
    done

    systemctl --user status "$service.service" --no-pager || true
    return 1
}

start_service() {
    local service="$1"

    info "启动 $service"
    systemctl --user start "$service.service"

    wait_service "$service" || die "$service 启动失败。"
}

start_services() {
    local service

    for service in "${START_ORDER[@]}"; do
        case "$service" in
            searxng-valkey) (( MODE >= 1 )) || continue ;;
            searxng)        ;;
            searxng-caddy)  (( MODE >= 2 )) || continue ;;
            searxng-cloudflared) (( MODE == 3 )) || continue ;;
        esac

        start_service "$service"
    done
}

# ==========================================
# 9. HTTP health check
# ==========================================

health_check() {
    local -a auth=()

    (( MODE < 2 )) || auth=(-u "searx:$PASSWORD")

    info "检查 HTTP 服务..."

    for ((i=0; i<30; i++)); do
        if curl -fsS --max-time 5 "${auth[@]}" "$URL" >/dev/null; then
            info "HTTP 健康检查通过。"
            return 0
        fi
        sleep 2
    done

    return 1
}

# ==========================================
# 10. Deploy
# ==========================================

install_quadlets
start_services

health_check || die "HTTP 健康检查失败。"

# ==========================================
# 11. Commit
# ==========================================

COMMITTED=1
trap - EXIT ERR INT TERM

rm -rf "$BACKUP"

echo
echo "================================"
echo " SearXNG Deployment Completed"
echo "================================"
echo
echo "Mode: $MODE"
echo "URL:  $URL"

if (( MODE >= 2 )); then
    echo "Username: searx"
    echo "Password: $PASSWORD"
fi

echo
echo "Config:   $CFG"
echo "Data:     $DATA"
echo "Quadlets: $QUAD"

echo
echo "Active services:"

for service in "${START_ORDER[@]}"; do
    systemctl --user is-active "$service.service" 2>/dev/null ||
        continue
    echo "  $service"
done

echo
echo "Podman containers:"
podman ps

echo
echo "Management commands:"
echo "  systemctl --user daemon-reload"
echo "  systemctl --user start searxng.service"
echo "  systemctl --user stop searxng.service"
echo "  systemctl --user restart searxng.service"
echo "  systemctl --user status searxng.service"
echo "  journalctl --user -u searxng.service -f"
echo
