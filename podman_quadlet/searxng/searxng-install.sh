#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

ROOT="$HOME/podman-quadlets"
BASE="$ROOT/searxng"
STAGE="$BASE/.staging"
CFG="$BASE/searxng/config"
QUAD="$HOME/.config/containers/systemd"
SETTINGS="$CFG/settings.yml"
NETWORK="app-searxng"

SERVICES=(searxng searxng-valkey)
START_ORDER=(searxng-valkey searxng)
STOP_ORDER=(searxng searxng-valkey)

MODE=1
ENABLE_VALKEY=false
BACKUP=""
COMMITTED=0

info() { printf '[INFO] %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

[[ $EUID -ne 0 ]] || die "请使用普通用户运行。"

for cmd in podman systemctl loginctl openssl awk sed grep \
           install cp mv mkdir chmod rm sleep curl mktemp id
do
    command -v "$cmd" >/dev/null || die "缺少依赖：$cmd"
done

podman info >/dev/null 2>&1 || die "Rootless Podman 不可用。"
systemctl --user show-environment >/dev/null 2>&1 ||
    die "用户 systemd 不可用。"

loginctl enable-linger "$(id -un)"

mkdir -p "$ROOT" "$STAGE" "$CFG" "$QUAD"
chmod 700 "$STAGE"

podman network exists "$NETWORK" ||
    podman network create "$NETWORK" >/dev/null

printf '\nSearXNG Deployment\n'
printf '  1) SearXNG\n'
printf '  2) SearXNG + Valkey\n\n'

read -rp "Select mode [1]: " MODE
MODE="${MODE:-1}"
[[ "$MODE" =~ ^[1-2]$ ]] || die "无效部署模式。"

[[ "$MODE" == 2 ]] && ENABLE_VALKEY=true
URL="http://127.0.0.1:8080"

# --------------------------------------------------
# Backup and rollback
# --------------------------------------------------

BACKUP="$(mktemp -d "$BASE/.backup.XXXXXX")"

backup() {
    local src="$1" name="$2" ns="${3:-false}"

    [[ -f "$src" ]] || return 0
    mkdir -p "$BACKUP/$(dirname "$name")"

    if [[ "$ns" == true ]]; then
        podman unshare cp -a "$src" "$BACKUP/$name"
    else
        cp -a "$src" "$BACKUP/$name"
    fi

    : > "$BACKUP/$name.exists"
}

restore() {
    local dst="$1" name="$2" ns="${3:-false}"

    if [[ -f "$BACKUP/$name.exists" ]]; then
        if [[ "$ns" == true ]]; then
            podman unshare mkdir -p "$(dirname "$dst")"
            podman unshare cp -a "$BACKUP/$name" "$dst"
        else
            mkdir -p "$(dirname "$dst")"
            cp -a "$BACKUP/$name" "$dst"
        fi
    elif [[ "$ns" == true ]]; then
        podman unshare rm -f "$dst" || true
    else
        rm -f "$dst"
    fi
}

backup_state() {
    local s

    backup "$SETTINGS" settings.yml true
    for s in "${SERVICES[@]}"; do
        backup "$QUAD/$s.container" "quadlets/$s.container"
        systemctl --user is-active --quiet "$s.service" &&
            : > "$BACKUP/active.$s" || true
    done
}

rollback() {
    local status=$? s
    trap - EXIT ERR INT TERM
    (( COMMITTED )) && return 0

    warn "部署失败，正在回滚..."

    for s in "${STOP_ORDER[@]}"; do
        systemctl --user stop "$s.service" >/dev/null 2>&1 || true
    done

    restore "$SETTINGS" settings.yml true

    for s in "${SERVICES[@]}"; do
        restore "$QUAD/$s.container" "quadlets/$s.container"
    done

    systemctl --user daemon-reload || true

    for s in "${START_ORDER[@]}"; do
        if [[ -f "$BACKUP/active.$s" ]]; then
            systemctl --user start "$s.service" >/dev/null 2>&1 || true
        fi
    done

    rm -rf "$BACKUP"
    warn "已尝试恢复原部署状态。"
    exit "$status"
}

backup_state
trap rollback EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# --------------------------------------------------
# Generate settings.yml
# --------------------------------------------------

update_settings() {
    local src="$STAGE/.settings.source"
    local tmp secret="" begin end

    if [[ -f "$SETTINGS" ]]; then
        podman unshare cp "$SETTINGS" "$src" ||
            die "无法读取 settings.yml"

        begin="$(grep -c '^# BEGIN SEARXNG MANAGED$' "$src" || true)"
        end="$(grep -c '^# END SEARXNG MANAGED$' "$src" || true)"
        (( begin == 1 && end == 1 )) ||
            die "settings.yml 管理区块缺失或重复。"

        awk '
            /^# BEGIN SEARXNG MANAGED$/ { inside=1; next }
            /^# END SEARXNG MANAGED$/ { inside=0; next }
            !inside && /^(use_default_settings|server|valkey):[[:space:]]*$/ {
                exit 1
            }
        ' "$src" || die "管理区块外存在重复配置。"

        secret="$(
            sed -n 's/^[[:space:]]*secret_key:[[:space:]]*"\([^"]*\)"[[:space:]]*$/\1/p' \
                "$src" | head -n 1
        )"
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
                print "  limiter: " (mode == 1 ? "false" : "true")
                print "  image_proxy: false\n"
                if (mode == 2)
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
  limiter: $([[ "$MODE" == 1 ]] && echo false || echo true)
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
    rm -f "$src"

    # Only update the active configuration during deployment.
    podman unshare install -m 0600 "$STAGE/settings.yml" "$SETTINGS"

    info "settings.yml 已更新。"
}

# --------------------------------------------------
# Generate Quadlets
# --------------------------------------------------

generate_quadlets() {
    local tmp

    tmp="$(mktemp "$QUAD/.searxng.XXXXXX")"

    {
        cat <<'EOF'
[Unit]
Description=SearXNG Search Engine
Wants=network-online.target
After=network-online.target
EOF

        if [[ "$ENABLE_VALKEY" == true ]]; then
            printf 'Wants=searxng-valkey.service\nAfter=searxng-valkey.service\n'
        fi

        cat <<'EOF'

[Container]
ContainerName=searxng
Image=docker.io/searxng/searxng:latest
Network=app-searxng
NetworkAlias=searxng

DNS=1.1.1.1
DNS=1.0.0.1

PublishPort=127.0.0.1:8080:8080

Volume=%h/podman-quadlets/searxng/searxng/config:/etc/searxng:Z
Volume=%h/podman-quadlets/searxng/searxng/data:/var/cache/searxng:Z

Environment=FORCE_OWNERSHIP=true
AutoUpdate=registry

[Service]
ExecStartPre=/usr/bin/podman unshare /usr/bin/mkdir -p %h/podman-quadlets/searxng/searxng/config
ExecStartPre=/usr/bin/podman unshare /usr/bin/mkdir -p %h/podman-quadlets/searxng/searxng/data

Restart=on-failure
RestartSec=5
TimeoutStartSec=600
TimeoutStopSec=70
MemoryMax=1G
CPUQuota=150%

[Install]
WantedBy=default.target
EOF
    } > "$tmp"

    chmod 644 "$tmp"
    mv -f "$tmp" "$QUAD/searxng.container"

    if [[ "$ENABLE_VALKEY" == true ]]; then
        cat > "$QUAD/searxng-valkey.container" <<'EOF'
[Unit]
Description=Valkey for SearXNG

[Container]
ContainerName=searxng-valkey
Image=docker.io/valkey/valkey:9-alpine
Network=app-searxng
NetworkAlias=valkey

Exec=valkey-server --maxmemory 320mb --maxmemory-policy allkeys-lru --appendonly no --save ""

HealthCmd=valkey-cli ping
HealthInterval=30s
HealthTimeout=5s
HealthRetries=3
HealthStartPeriod=10s

[Service]
Restart=on-failure
RestartSec=5
TimeoutStartSec=120
TimeoutStopSec=30
MemoryMax=400M
CPUQuota=50%

[Install]
WantedBy=default.target
EOF
        chmod 644 "$QUAD/searxng-valkey.container"
    else
        rm -f "$QUAD/searxng-valkey.container"
    fi
}

# --------------------------------------------------
# Start and verify
# --------------------------------------------------

wait_service() {
    local s="$1" i

    for ((i=0; i<30; i++)); do
        systemctl --user is-active --quiet "$s.service" && return 0
        sleep 2
    done

    systemctl --user status "$s.service" --no-pager || true
    return 1
}

wait_http() {
    local code=000 i

    for ((i=0; i<30; i++)); do
        code="$(curl -sS -o /dev/null -w '%{http_code}' \
            --connect-timeout 3 --max-time 5 "$URL/" 2>/dev/null)" || code=000

        [[ "$code" =~ ^(200|204|301|302|307|308)$ ]] && return 0
        sleep 2
    done

    warn "HTTP 检查失败，状态码：$code"
    return 1
}

# --------------------------------------------------
# Deployment
# --------------------------------------------------

for s in "${STOP_ORDER[@]}"; do
    systemctl --user stop "$s.service" >/dev/null 2>&1 || true
done

update_settings
generate_quadlets

systemctl --user daemon-reload

for s in "${START_ORDER[@]}"; do
    [[ "$s" != searxng-valkey || "$ENABLE_VALKEY" == true ]] || continue

    systemctl --user start "$s.service"
    wait_service "$s" || die "$s 启动失败。"
done

wait_http || die "SearXNG HTTP 检查失败。"

COMMITTED=1
trap - EXIT ERR INT TERM
rm -rf "$BACKUP"

printf '\nSearXNG deployment completed\n'
printf 'Mode: %s\nURL: %s\nValkey: %s\n' \
    "$MODE" "$URL" "$ENABLE_VALKEY"
printf 'Config: %s\nData: %s\nStaging: %s\nQuadlets: %s\n' \
    "$CFG" "$BASE/searxng/data" "$STAGE" "$QUAD"

printf '\nActive services:\n'
for s in "${START_ORDER[@]}"; do
    systemctl --user is-active --quiet "$s.service" &&
        printf '  %s\n' "$s"
done

printf '\nPodman containers:\n'
podman ps
