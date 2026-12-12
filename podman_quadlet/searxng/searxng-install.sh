
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

ROOT="$HOME/podman-quadlets"

BASE="$ROOT/searxng"
CFG="$BASE/config"
DATA="$BASE/data"

CADDY_BASE="$ROOT/searxng-caddy"
CADDY="$CADDY_BASE/config"
CADDY_DATA="$CADDY_BASE/data"

CF_BASE="$ROOT/searxng-cloudflared"
CF="$CF_BASE/config"

STAGE="$ROOT/.staging"
QUAD="$HOME/.config/containers/systemd"

SETTINGS="$CFG/settings.yml"

SERVICES=(
    searxng
    searxng-valkey
    searxng-caddy
    searxng-cloudflared
)

START_ORDER=(
    searxng-valkey
    searxng
    searxng-caddy
    searxng-cloudflared
)

BACKUP=""
COMMITTED=0
MODE=0
URL=""
PASSWORD=""
HASH=""
TOKEN=""

info() { printf '[INFO] %s\n' "$*"; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

[[ $EUID -ne 0 ]] || die "请使用普通用户运行。"

for cmd in \
    podman systemctl loginctl openssl \
    awk sed grep head install cp mv \
    mkdir chmod rm sleep stat
do
    command -v "$cmd" >/dev/null ||
        die "缺少依赖：$cmd"
done

podman info >/dev/null 2>&1 ||
    die "Rootless Podman 不可用。"

systemctl --user show-environment >/dev/null 2>&1 ||
    die "用户 systemd 不可用。"

for service in "${SERVICES[@]}"; do
    [[ -f "$PWD/$service.container" ]] ||
        die "当前目录缺少 $service.container"
done

# 仅创建非挂载暂存目录及 Quadlet 目录。
# 所有容器挂载目录均由 ExecStartPre 创建。
mkdir -p "$STAGE" "$QUAD"
chmod 700 "$STAGE"

loginctl enable-linger "$(id -un)"

podman network exists searxng ||
    podman network create searxng >/dev/null

echo
echo "SearXNG Deployment"
echo "  0) SearXNG"
echo "  1) SearXNG + Valkey"
echo "  2) Caddy + SearXNG + Valkey"
echo "  3) Cloudflare Tunnel + Caddy + SearXNG + Valkey"
echo

read -rp "Select mode [0]: " MODE
MODE="${MODE:-0}"

[[ "$MODE" =~ ^[0-3]$ ]] ||
    die "无效部署模式。"

URL="http://127.0.0.1:$(( MODE >= 2 ? 8081 : 8080 ))"

BACKUP="$(mktemp -d "$ROOT/.backup.XXXXXX")"

backup_file() {
    local file="$1"
    local name="$2"

    if [[ -f "$file" ]]; then
        mkdir -p "$BACKUP/$(dirname "$name")"
        cp -a "$file" "$BACKUP/$name"
        touch "$BACKUP/$name.exists"
    fi
}

restore_file() {
    local file="$1"
    local name="$2"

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

    backup_file "$STAGE/settings.yml" stage/settings.yml
    backup_file "$STAGE/Caddyfile" stage/Caddyfile
    backup_file "$STAGE/password" stage/password
    backup_file "$STAGE/token" stage/token

    for service in "${SERVICES[@]}"; do
        backup_file "$QUAD/$service.container" \
            "quadlets/$service.container"

        systemctl --user is-active --quiet "$service.service" &&
            touch "$BACKUP/active.$service" || true
    done
}

restore_state() {
    local service

    restore_file "$SETTINGS" settings.yml
    restore_file "$CADDY/Caddyfile" caddy/Caddyfile
    restore_file "$CADDY/password" caddy/password
    restore_file "$CF/token" cloudflared/token

    restore_file "$STAGE/settings.yml" stage/settings.yml
    restore_file "$STAGE/Caddyfile" stage/Caddyfile
    restore_file "$STAGE/password" stage/password
    restore_file "$STAGE/token" stage/token

    for service in "${SERVICES[@]}"; do
        restore_file "$QUAD/$service.container" \
            "quadlets/$service.container"
    done

    # 恢复正式配置文件的暂存副本，
    # 确保旧服务 ExecStartPre 可以重新安装旧配置。
    [[ -f "$SETTINGS" ]] &&
        cp -f "$SETTINGS" "$STAGE/settings.yml"

    [[ -f "$CADDY/Caddyfile" ]] &&
        cp -f "$CADDY/Caddyfile" "$STAGE/Caddyfile"

    [[ -f "$CADDY/password" ]] &&
        cp -f "$CADDY/password" "$STAGE/password"

    [[ -f "$CF/token" ]] &&
        cp -f "$CF/token" "$STAGE/token"

    chmod 600 "$STAGE"/* 2>/dev/null || true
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

update_settings() {
    local secret=""
    local tmp
    local begin
    local end

    if [[ -f "$SETTINGS" ]]; then
        begin="$(grep -c '^# BEGIN SEARXNG MANAGED$' \
            "$SETTINGS" || true)"

        end="$(grep -c '^# END SEARXNG MANAGED$' \
            "$SETTINGS" || true)"

        (( begin == 1 && end == 1 )) ||
            die "settings.yml 管理区块缺失或重复。"

        secret="$(
            sed -n \
                's/^[[:space:]]*secret_key:[[:space:]]*"\([^"]*\)"[[:space:]]*$/\1/p' \
                "$SETTINGS" | head -n 1
        )"

        awk '
            /^# BEGIN SEARXNG MANAGED$/ { inside=1; next }
            /^# END SEARXNG MANAGED$/ { inside=0; next }
            !inside && /^(use_default_settings|server|valkey):[[:space:]]*$/ {
                exit 1
            }
        ' "$SETTINGS" ||
            die "管理区块外存在重复配置。"
    fi

    secret="${secret:-$(openssl rand -hex 32)}"

    tmp="$(mktemp "$STAGE/.settings.XXXXXX")"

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
    mv -f "$tmp" "$STAGE/settings.yml"
}

update_settings

configure_caddy() {
    if [[ -s "$CADDY/password" ]]; then
        PASSWORD="$(cat "$CADDY/password")"
    elif [[ -s "$STAGE/password" ]]; then
        PASSWORD="$(cat "$STAGE/password")"
    else
        PASSWORD="$(openssl rand -hex 16)"
    fi

    printf '%s' "$PASSWORD" > "$STAGE/password"
    chmod 600 "$STAGE/password"

    HASH="$(
        podman run --rm docker.io/library/caddy:2-alpine \
            caddy hash-password --plaintext "$PASSWORD"
    )" || die "Caddy 密码生成失败。"

    [[ -n "$HASH" ]] ||
        die "Caddy bcrypt 生成结果为空。"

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
        cp "$CF/token" "$STAGE/token"

    elif [[ -n "${CLOUDFLARE_TUNNEL_TOKEN:-}" ]]; then
        printf '%s' "$CLOUDFLARE_TUNNEL_TOKEN" \
            > "$STAGE/token"

        unset CLOUDFLARE_TUNNEL_TOKEN

    else
        read -rsp "Cloudflare Tunnel Token: " TOKEN
        echo

        [[ -n "$TOKEN" ]] ||
            die "Token 不能为空。"

        printf '%s' "$TOKEN" > "$STAGE/token"
        unset TOKEN
    fi

    chmod 600 "$STAGE/token"
}

(( MODE < 2 )) || configure_caddy
(( MODE != 3 )) || configure_cloudflare

install_quadlets() {
    local service
    local tmp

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
        install -m 644 "$PWD/${SERVICES[i]}.container" "$QUAD/"
    done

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

    wait_service "$service" ||
        die "$service 启动失败。"
}

start_services() {
    local service

    for service in "${START_ORDER[@]}"; do
        case "$service" in
            searxng-valkey)
                (( MODE >= 1 )) || continue
                ;;
            searxng)
                ;;
            searxng-caddy)
                (( MODE >= 2 )) || continue
                ;;
            searxng-cloudflared)
                (( MODE == 3 )) || continue
                ;;
        esac

        start_service "$service"
    done
}

install_quadlets
start_services

info "所有选定服务均已启动。"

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
echo "Caddy:    $CADDY_BASE"
echo "Cloudflared: $CF_BASE"
echo "Staging:  $STAGE"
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
