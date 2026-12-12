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
BACKUP=""
COMMITTED=0
MODE=0
URL=""
PASSWORD=""

info() { echo "[INFO] $*"; }
die()  { echo "[ERROR] $*" >&2; exit 1; }

# ==========================================
# 1. Environment
# ==========================================

[[ $EUID -ne 0 ]] || die "请使用普通用户运行。"

for cmd in podman systemctl loginctl openssl awk sed grep curl install; do
    command -v "$cmd" >/dev/null || die "缺少依赖：$cmd"
done

podman info >/dev/null 2>&1 || die "Rootless Podman 不可用。"
systemctl --user show-environment >/dev/null 2>&1 ||
    die "用户 systemd 不可用。"

for service in "${SERVICES[@]}"; do
    [[ -f "$SRC/$service.container" ]] ||
        die "缺少 $service.container"
done

# ==========================================
# 2. Directories and network
# ==========================================

mkdir -p "$CFG" "$DATA/valkey" "$DATA/caddy" \
    "$CADDY" "$CF" "$QUAD"

chmod 700 "$CFG" "$CADDY" "$CF"

loginctl enable-linger "$(id -un)"
podman network exists searxng ||
    podman network create searxng >/dev/null

# ==========================================
# 3. Select mode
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

    if [[ -f "$file" ]]; then
        mkdir -p "$BACKUP/$(dirname "$name")"
        cp -a "$file" "$BACKUP/$name"
        touch "$BACKUP/$name.exists"
    fi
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

# Save configuration and original service state.
backup_file "$SETTINGS" settings.yml
backup_file "$CADDY/Caddyfile" caddy/Caddyfile

for service in "${SERVICES[@]}"; do
    backup_file "$QUAD/$service.container" "quadlets/$service.container"

    systemctl --user is-active --quiet "$service.service" &&
        touch "$BACKUP/active.$service" || true

    systemctl --user is-enabled --quiet "$service.service" &&
        touch "$BACKUP/enabled.$service" || true
done

rollback() {
    local status=$?

    trap - EXIT ERR INT TERM
    (( COMMITTED )) && return

    echo
    echo "[ERROR] 部署失败，正在回滚..."

    # Stop in reverse dependency order.
    for ((i=3; i>=0; i--)); do
        systemctl --user stop "${SERVICES[i]}.service" \
            >/dev/null 2>&1 || true
    done

    restore_file "$SETTINGS" settings.yml
    restore_file "$CADDY/Caddyfile" caddy/Caddyfile

    for service in "${SERVICES[@]}"; do
        restore_file "$QUAD/$service.container" "quadlets/$service.container"
    done

    systemctl --user daemon-reload || true

    # Restore enablement.
    for service in "${SERVICES[@]}"; do
        if [[ -f "$BACKUP/enabled.$service" ]]; then
            systemctl --user enable "$service.service" >/dev/null 2>&1 || true
        else
            systemctl --user disable "$service.service" >/dev/null 2>&1 || true
        fi
    done

    # Restore active services in dependency order.
    for service in "${SERVICES[@]}"; do
        [[ ! -f "$BACKUP/active.$service" ]] ||
            systemctl --user start "$service.service" >/dev/null 2>&1 || true
    done

    rm -rf "$BACKUP"
    echo "[ERROR] 已尝试恢复原部署状态。"
    exit "$status"
}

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
            sed -n \
                's/^[[:space:]]*secret_key:[[:space:]]*"\([^"]*\)"[[:space:]]*$/\1/p' \
                "$SETTINGS" | head -n 1
        )"

        # Prevent duplicate managed top-level configuration.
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
                print "      - duckduckgo"
                print ""
                print "server:"
                print "  secret_key: \"" secret "\""
                print "  limiter: " (mode == 0 ? "false" : "true")
                print "  image_proxy: false"
                print ""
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

if (( MODE >= 2 )); then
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
fi

if (( MODE == 3 )) && [[ ! -s "$CF/token" ]]; then
    if [[ -n "${CLOUDFLARE_TUNNEL_TOKEN:-}" ]]; then
        printf '%s' "$CLOUDFLARE_TUNNEL_TOKEN" > "$CF/token"
        unset CLOUDFLARE_TUNNEL_TOKEN
    else
        read -rsp "Cloudflare Tunnel Token: " TOKEN
        echo
        [[ -n "$TOKEN" ]] || die "Token 不能为空。"
        printf '%s' "$TOKEN" > "$CF/token"
        unset TOKEN
    fi
fi

[[ ! -f "$CF/token" ]] || chmod 600 "$CF/token"

# ==========================================
# 7. Install Quadlets
# ==========================================

# Stop old services in reverse order.
for ((i=3; i>=0; i--)); do
    systemctl --user stop "${SERVICES[i]}.service" \
        >/dev/null 2>&1 || true
done

# Remove only managed Quadlets.
for service in "${SERVICES[@]}"; do
    rm -f "$QUAD/$service.container"
done

# Install selected files.
for ((i=0; i<=MODE; i++)); do
    install -m 644 "$SRC/${SERVICES[i]}.container" "$QUAD/"
done

# Dynamic Valkey dependency.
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

# ==========================================
# 8. Start and health check
# ==========================================

systemctl --user daemon-reload

wait_service() {
    local service="$1"

    for ((i=0; i<30; i++)); do
        systemctl --user is-active --quiet "$service.service" && return 0
        sleep 2
    done

    systemctl --user status "$service.service" --no-pager || true
    return 1
}

start_service() {
    info "启动 $1"
    systemctl --user enable --now "$1.service"
    wait_service "$1" || die "$1 启动失败。"
}

# Dependency order.
for ((i=1; i<=MODE; i++)); do
    start_service "${SERVICES[i]}"
done
start_service searxng

health_check() {
    for ((i=0; i<30; i++)); do
        if (( MODE >= 2 )); then
            curl -fsS --max-time 5 \
                -u "searx:$PASSWORD" "$URL" >/dev/null && return 0
        else
            curl -fsS --max-time 5 "$URL" >/dev/null && return 0
        fi
        sleep 2
    done
    return 1
}

info "检查 HTTP 服务..."
health_check || die "HTTP 健康检查失败。"

# ==========================================
# 9. Disable unused services
# ==========================================

for ((i=3; i>MODE; i--)); do
    systemctl --user disable "${SERVICES[i]}.service" \
        >/dev/null 2>&1 || true
done

# ==========================================
# 10. Commit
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
echo "URL: $URL"

if (( MODE >= 2 )); then
    echo "Username: searx"
    echo "Password: $PASSWORD"
fi

echo
echo "Config: $CFG"
echo "Data:   $DATA"
echo

podman ps
