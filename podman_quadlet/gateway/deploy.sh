#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

[[ $EUID -ne 0 ]] || {
    echo "ERROR: Do not run as root."
    exit 1
}

for cmd in podman systemctl loginctl openssl; do
    command -v "$cmd" >/dev/null || {
        echo "Missing dependency: $cmd"
        exit 1
    }
done

systemctl --user is-system-running >/dev/null 2>&1 || {
    echo "User systemd is unavailable."
    exit 1
}

QUADLET_DIR="$HOME/.config/containers/systemd"
GATEWAY_DIR="$HOME/podman-quadlets/gateway"
CADDY_DIR="$GATEWAY_DIR/caddy"
AUTHELIA_DIR="$GATEWAY_DIR/authelia"
CLOUDFLARED_DIR="$GATEWAY_DIR/cloudflared"

mkdir -p "$QUADLET_DIR" "$CADDY_DIR/data" "$CADDY_DIR/config"

echo
echo "========== Gateway Deployment =========="
echo "1) Local HTTP"
echo "2) Authelia + Cloudflare Tunnel"
echo

read -rp "Select mode [1/2]: " MODE
[[ "$MODE" == "1" || "$MODE" == "2" ]] || exit 1

if [[ "$MODE" == "2" ]]; then

    read -rp "Main domain: " DOMAIN
    DOMAIN="${DOMAIN,,}"

    [[ "$DOMAIN" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || {
        echo "Invalid domain."
        exit 1
    }

    read -rp "Authelia prefix [authx]: " AUTH_PREFIX
    AUTH_PREFIX="${AUTH_PREFIX:-authx}"

    read -rp "SearXNG prefix [searchx]: " SEARCH_PREFIX
    SEARCH_PREFIX="${SEARCH_PREFIX:-searchx}"

    for prefix in "$AUTH_PREFIX" "$SEARCH_PREFIX"; do
        [[ "$prefix" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || {
            echo "Invalid prefix."
            exit 1
        }
    done

    [[ "$AUTH_PREFIX" != "$SEARCH_PREFIX" ]] || {
        echo "Prefixes must be different."
        exit 1
    }

    AUTH_HOST="${AUTH_PREFIX}.${DOMAIN}"
    SEARCH_HOST="${SEARCH_PREFIX}.${DOMAIN}"

    read -rp "Authelia username [searx]: " ADMIN_USER
    ADMIN_USER="${ADMIN_USER:-searx}"

    [[ "$ADMIN_USER" =~ ^[a-zA-Z0-9._-]+$ ]] || {
        echo "Invalid username."
        exit 1
    }

    read -rp "Admin email [searx@${DOMAIN}]: " ADMIN_EMAIL
    ADMIN_EMAIL="${ADMIN_EMAIL:-searx@${DOMAIN}}"

    [[ "$ADMIN_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || {
        echo "Invalid email."
        exit 1
    }

    read -rsp "Admin password (12+ characters): " ADMIN_PASSWORD
    echo

    [[ ${#ADMIN_PASSWORD} -ge 12 ]] || {
        echo "Password must contain at least 12 characters."
        exit 1
    }

    read -rsp "Confirm password: " PASSWORD_CONFIRM
    echo

    [[ "$ADMIN_PASSWORD" == "$PASSWORD_CONFIRM" ]] || {
        echo "Passwords do not match."
        exit 1
    }

    unset PASSWORD_CONFIRM

    read -rsp "Cloudflare Tunnel Token: " TUNNEL_TOKEN
    echo

    [[ -n "$TUNNEL_TOKEN" ]] || {
        echo "Tunnel Token cannot be empty."
        exit 1
    }

    mkdir -p \
        "$AUTHELIA_DIR/config" \
        "$AUTHELIA_DIR/secrets" \
        "$CLOUDFLARED_DIR/config"

    chmod 700 \
        "$AUTHELIA_DIR" \
        "$AUTHELIA_DIR/config" \
        "$AUTHELIA_DIR/secrets" \
        "$CLOUDFLARED_DIR" \
        "$CLOUDFLARED_DIR/config"

fi

for service in gateway-cloudflared gateway-caddy gateway-authelia; do
    systemctl --user stop "${service}.service" 2>/dev/null || true
done

rm -f \
    "$QUADLET_DIR/gateway-caddy.container" \
    "$QUADLET_DIR/gateway-authelia.container" \
    "$QUADLET_DIR/gateway-cloudflared.container"

systemctl --user daemon-reload

for net in gateway-edge gateway-backend; do
    podman network exists "$net" || podman network create "$net"
done

if [[ "$MODE" == "1" ]]; then

    rm -rf "$AUTHELIA_DIR" "$CLOUDFLARED_DIR"

    cat > "$CADDY_DIR/Caddyfile" <<'EOF'
{
    admin off
}
:80 {
    reverse_proxy searxng:8080
}
EOF

    cat > "$QUADLET_DIR/gateway-caddy.container" <<EOF
[Unit]
Description=Gateway Caddy

[Container]
Image=docker.io/library/caddy:2
ContainerName=gateway-caddy
Network=gateway-edge
Network=gateway-backend
PublishPort=127.0.0.1:8081:80
Volume=$CADDY_DIR/Caddyfile:/etc/caddy/Caddyfile:ro,Z
Volume=$CADDY_DIR/data:/data:Z
Volume=$CADDY_DIR/config:/config:Z

[Service]
MemoryMax=128M
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF

else

    podman pull docker.io/authelia/authelia:latest
    podman pull docker.io/library/caddy:2
    podman pull docker.io/cloudflare/cloudflared:latest

    for secret in session storage jwt; do
        FILE="$AUTHELIA_DIR/secrets/$secret"

        if [[ ! -s "$FILE" ]]; then
            openssl rand -hex 32 > "$FILE"
            chmod 600 "$FILE"
        fi
    done

    SESSION_SECRET=$(cat "$AUTHELIA_DIR/secrets/session")
    STORAGE_KEY=$(cat "$AUTHELIA_DIR/secrets/storage")
    JWT_SECRET=$(cat "$AUTHELIA_DIR/secrets/jwt")

    HASH_OUTPUT=$(
        podman run --rm docker.io/authelia/authelia:latest \
            authelia crypto hash generate argon2 \
            --password "$ADMIN_PASSWORD" --no-confirm
    )

    PASSWORD_HASH=$(
        printf '%s\n' "$HASH_OUTPUT" |
        sed -n 's/^Digest: //p'
    )

    unset ADMIN_PASSWORD HASH_OUTPUT

    [[ "$PASSWORD_HASH" == '$argon2id$'* ]] || {
        echo "Password hash generation failed."
        exit 1
    }

    cat > "$AUTHELIA_DIR/config/users_database.yml" <<EOF
users:
  ${ADMIN_USER}:
    displayname: "${ADMIN_USER}"
    password: '${PASSWORD_HASH}'
    email: "${ADMIN_EMAIL}"
    groups:
      - admins
EOF

    chmod 600 "$AUTHELIA_DIR/config/users_database.yml"

    cat > "$AUTHELIA_DIR/config/configuration.yml" <<EOF
server:
  address: 'tcp://0.0.0.0:9091'
  endpoints:
    authz:
      forward-auth:
        implementation: 'ForwardAuth'

log:
  level: info

identity_validation:
  reset_password:
    jwt_secret: '${JWT_SECRET}'

authentication_backend:
  file:
    path: /config/users_database.yml

access_control:
  default_policy: deny
  rules:
    - domain: '${SEARCH_HOST}'
      policy: two_factor

session:
  secret: '${SESSION_SECRET}'
  cookies:
    - domain: '${DOMAIN}'
      authelia_url: 'https://${AUTH_HOST}'
      default_redirection_url: 'https://${SEARCH_HOST}'
      same_site: lax

regulation:
  max_retries: 5
  find_time: 2m
  ban_time: 5m

storage:
  encryption_key: '${STORAGE_KEY}'
  local:
    path: /config/db.sqlite3

notifier:
  filesystem:
    filename: /config/notification.txt
EOF

    chmod 600 "$AUTHELIA_DIR/config/configuration.yml"

    TOKEN_FILE="$CLOUDFLARED_DIR/config/tunnel-token"
    printf '%s' "$TUNNEL_TOKEN" > "$TOKEN_FILE"
    chmod 600 "$TOKEN_FILE"
    unset TUNNEL_TOKEN

    cat > "$CADDY_DIR/Caddyfile" <<EOF
{
    admin off
    auto_https off
}

http://${AUTH_HOST} {
    reverse_proxy gateway-authelia:9091 {
        header_up X-Forwarded-Proto https
    }
}

http://${SEARCH_HOST} {
    forward_auth gateway-authelia:9091 {
        uri /api/authz/forward-auth
        header_up X-Forwarded-Proto https
        copy_headers Remote-User Remote-Groups Remote-Email Remote-Name
    }

    reverse_proxy searxng:8080
}
EOF

    cat > "$QUADLET_DIR/gateway-authelia.container" <<EOF
[Unit]
Description=Gateway Authelia

[Container]
Image=docker.io/authelia/authelia:latest
ContainerName=gateway-authelia
Network=gateway-edge
Volume=$AUTHELIA_DIR/config:/config:Z

[Service]
MemoryMax=256M
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF

    cat > "$QUADLET_DIR/gateway-caddy.container" <<EOF
[Unit]
Description=Gateway Caddy
Requires=gateway-authelia.service
After=gateway-authelia.service

[Container]
Image=docker.io/library/caddy:2
ContainerName=gateway-caddy
Network=gateway-edge
Network=gateway-backend
Volume=$CADDY_DIR/Caddyfile:/etc/caddy/Caddyfile:ro,Z
Volume=$CADDY_DIR/data:/data:Z
Volume=$CADDY_DIR/config:/config:Z

[Service]
MemoryMax=128M
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF

    cat > "$QUADLET_DIR/gateway-cloudflared.container" <<EOF
[Unit]
Description=Gateway Cloudflared
Requires=gateway-caddy.service
After=gateway-caddy.service

[Container]
Image=docker.io/cloudflare/cloudflared:latest
ContainerName=gateway-cloudflared
Network=gateway-edge
User=0:0
Volume=$TOKEN_FILE:/run/secrets/tunnel-token:ro,Z
Exec=tunnel --no-autoupdate run --token-file /run/secrets/tunnel-token

[Service]
ExecStartPre=/usr/bin/podman unshare /usr/bin/mkdir -p "$CLOUDFLARED_DIR/config"
ExecStartPre=/usr/bin/podman unshare /usr/bin/touch "$TOKEN_FILE"
ExecStartPre=/usr/bin/podman unshare /usr/bin/chown 0:0 "$TOKEN_FILE"
ExecStartPre=/usr/bin/podman unshare /usr/bin/chmod 600 "$TOKEN_FILE"

MemoryMax=128M
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF

fi

systemctl --user daemon-reload

loginctl enable-linger "$USER" 2>/dev/null || \
    echo "WARNING: Enable lingering manually if required."

if [[ "$MODE" == "1" ]]; then
    systemctl --user start gateway-caddy.service
else
    systemctl --user start gateway-authelia.service
    systemctl --user start gateway-caddy.service
    systemctl --user start gateway-cloudflared.service
fi

echo
echo "======================================"
echo "Gateway deployment completed."
echo "======================================"

if [[ "$MODE" == "1" ]]; then
    echo "Mode: Local HTTP"
    echo "URL: http://127.0.0.1:8081"
else
    echo "Mode: Authelia + Cloudflare Tunnel"
    echo "Login: $ADMIN_USER"
    echo "Email: $ADMIN_EMAIL"
    echo "Authelia: https://${AUTH_HOST}"
    echo "SearXNG:  https://${SEARCH_HOST}"
    echo
    echo "Cloudflare Tunnel routes:"
    echo "${AUTH_HOST}  -> http://gateway-caddy:80"
    echo "${SEARCH_HOST} -> http://gateway-caddy:80"
fi

echo
echo "Caddy directory: $CADDY_DIR"
echo "Rootless Podman deployment completed."
echo "======================================"
