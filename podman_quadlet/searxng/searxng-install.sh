
#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

ROOT="$HOME/podman-quadlets"
BASE="$ROOT/searxng"
CFG="$BASE/searxng/config"
DATA="$BASE/searxng/data"
QUAD="$HOME/.config/containers/systemd"
SETTINGS="$CFG/settings.yml"
NETWORK="gateway-backend"
URL="http://127.0.0.1:8080"

info() { printf '[INFO] %s\n' "$*"; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

[[ $EUID -ne 0 ]] || die "请使用普通用户运行。"

for cmd in podman systemctl loginctl openssl awk install mkdir chmod mktemp rm sleep curl id
do
    command -v "$cmd" >/dev/null 2>&1 || die "缺少依赖：$cmd"
done

podman info >/dev/null 2>&1 || die "Rootless Podman 不可用。"
systemctl --user show-environment >/dev/null 2>&1 || die "用户 systemd 不可用。"

loginctl enable-linger "$(id -un)"
mkdir -p "$CFG" "$DATA" "$QUAD"

podman network exists "$NETWORK" || podman network create "$NETWORK" >/dev/null

printf '\nSearXNG Deployment\n'
printf '  1) SearXNG\n'
printf '  2) SearXNG + Valkey\n\n'

read -rp "Select mode [1]: " MODE
MODE="${MODE:-1}"
[[ "$MODE" =~ ^[1-2]$ ]] || die "无效部署模式。"

ENABLE_VALKEY=false
[[ "$MODE" == 2 ]] && ENABLE_VALKEY=true

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

update_settings() {
    local src="$WORK/settings.source"
    local tmp="$WORK/settings.yml"
    local secret=""

    if [[ -f "$SETTINGS" ]]; then
        podman unshare cp "$SETTINGS" "$src" || die "无法读取 settings.yml"

        awk '
            /^# BEGIN SEARXNG MANAGED$/ { begin++; if (inside) bad=1; inside=1; next }
            /^# END SEARXNG MANAGED$/ { end++; if (!inside) bad=1; inside=0; next }
            !inside && /^(use_default_settings|server|valkey):[[:space:]]*$/ { bad=1 }
            END { if (begin != 1 || end != 1 || inside || bad) exit 1 }
        ' "$src" || die "settings.yml 管理区块异常。"

        secret="$(awk '
            /^# BEGIN SEARXNG MANAGED$/ { inside=1; next }
            /^# END SEARXNG MANAGED$/ { inside=0; next }
            inside && /^[[:space:]]*secret_key:[[:space:]]*"/ {
                sub(/^[^"]*"/, "")
                sub(/".*$/, "")
                print
                exit
            }
        ' "$src")"
    fi

    secret="${secret:-$(openssl rand -hex 32)}"

    if [[ -f "$src" ]]; then
        awk -v secret="$secret" -v mode="$MODE" '
            /^# BEGIN SEARXNG MANAGED$/ {
                print "# BEGIN SEARXNG MANAGED"
                print "use_default_settings:\n  engines:\n    keep_only:\n      - bing\n      - brave\n      - duckduckgo\n"
                print "server:\n  secret_key: \"" secret "\""
                print "  limiter: " (mode == 1 ? "false" : "true")
                print "  image_proxy: false\n"
                if (mode == 2) print "valkey:\n  url: valkey://valkey:6379/0\n"
                skip=1
                next
            }
            /^# END SEARXNG MANAGED$/ { skip=0; print; next }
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
            [[ "$ENABLE_VALKEY" == false ]] ||
                printf 'valkey:\n  url: valkey://valkey:6379/0\n\n'
            echo "# END SEARXNG MANAGED"
        } > "$tmp"
    fi

    chmod 600 "$tmp"
    podman unshare install -m 0600 "$tmp" "$SETTINGS" ||
        die "settings.yml 写入失败。"

    info "配置已更新。"
}

generate_quadlets() {
    cat > "$WORK/searxng.container" <<EOF
[Unit]
Description=SearXNG Search Engine
Wants=network-online.target
After=network-online.target
$(if [[ "$ENABLE_VALKEY" == true ]]; then
    printf 'Wants=searxng-valkey.service\nAfter=searxng-valkey.service\n'
fi)

[Container]
ContainerName=searxng
Image=docker.io/searxng/searxng:latest
Network=$NETWORK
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

    chmod 644 "$WORK/searxng.container"
    mv -f "$WORK/searxng.container" "$QUAD/searxng.container"

    if [[ "$ENABLE_VALKEY" == true ]]; then
        cat > "$QUAD/searxng-valkey.container" <<'EOF'
[Unit]
Description=Valkey for SearXNG

[Container]
ContainerName=searxng-valkey
Image=docker.io/valkey/valkey:9-alpine
Network=gateway-backend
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

    info "Quadlet 已生成。"
}

wait_valkey() {
    local i reply

    info "等待 Valkey 就绪..."

    for ((i=0; i<30; i++)); do
        reply="$(podman exec searxng-valkey valkey-cli ping 2>/dev/null || true)"
        [[ "$reply" == "PONG" ]] && {
            info "Valkey 已就绪。"
            return 0
        }
        sleep 2
    done

    podman logs searxng-valkey --tail 30 || true
    return 1
}

wait_http() {
    local i code=000

    info "等待 SearXNG HTTP 服务..."

    for ((i=0; i<30; i++)); do
        code="$(curl -sS -o /dev/null -w '%{http_code}' \
            --connect-timeout 3 --max-time 5 "$URL/" 2>/dev/null)" || code=000

        [[ "$code" =~ ^(200|204|301|302|307|308|429)$ ]] && {
            info "HTTP 检查通过。"
            return 0
        }
        sleep 2
    done

    systemctl --user status searxng.service --no-pager || true
    return 1
}

systemctl --user stop searxng.service >/dev/null 2>&1 || true
systemctl --user stop searxng-valkey.service >/dev/null 2>&1 || true

update_settings
generate_quadlets

systemctl --user daemon-reload

if [[ "$ENABLE_VALKEY" == true ]]; then
    info "启动 Valkey..."
    systemctl --user start searxng-valkey.service ||
        die "Valkey 启动失败。"

    wait_valkey || die "Valkey 健康检查失败，取消 SearXNG 启动。"
fi

info "启动 SearXNG..."
systemctl --user start searxng.service ||
    die "SearXNG 启动失败。"

wait_http || die "SearXNG HTTP 检查失败。"

printf '\nSearXNG deployment completed\n'
printf 'Mode: %s\nURL: %s\nValkey: %s\n' "$MODE" "$URL" "$ENABLE_VALKEY"
printf 'Config: %s\nData: %s\nQuadlets: %s\n' "$CFG" "$DATA" "$QUAD"

printf '\nActive services:\n'
for s in searxng-valkey searxng; do
    systemctl --user is-active --quiet "$s.service" && printf '  %s\n' "$s"
done

printf '\nPodman containers:\n'
podman ps
