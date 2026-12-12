#!/bin/bash
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive

# 安装 Podman
apt-get update
apt-get install -y --no-install-recommends podman uidmap fuse-overlayfs passt aardvark-dns

# 配置镜像仓库
mkdir -p /etc/containers
cat > /etc/containers/registries.conf <<'EOF'
unqualified-search-registries = ["docker.io"]

[[registry]]
location = "docker.io"

[[registry]]
location = "ghcr.io"
EOF

# 配置普通用户 Rootless 环境
while IFS=: read -r user _ uid gid _ home shell; do
    [[ "$uid" -ge 1000 && "$uid" -lt 65534 ]] || continue
    [[ "$shell" != */nologin && "$shell" != */false ]] || continue

    grep -q "^${user}:" /etc/subuid ||
        usermod --add-subuids 100000-165535 "$user"

    grep -q "^${user}:" /etc/subgid ||
        usermod --add-subgids 100000-165535 "$user"

    install -d -o "$user" -g "$gid" \
        "$home/.config/containers/systemd"

    loginctl enable-linger "$user"

    echo "[OK] Rootless: $user"
done < /etc/passwd

# 启用 Rootful Socket
systemctl enable --now podman.socket

# 验证
podman --version
echo "Debian 13 Podman Rootless 安装完成！"
