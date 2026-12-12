# SearXNG Rootless Podman Quadlet

基于 Rootless Podman、systemd Quadlet 部署 SearXNG，支持 Valkey 缓存、Caddy Basic Auth 反向代理及 Cloudflare Tunnel。

## 1. 功能特性

- Rootless Podman，无需以 root 身份运行容器。
- systemd Quadlet 管理容器生命周期。
- 支持四种部署模式。
- Valkey 提供搜索缓存。
- Caddy 提供反向代理和 Basic Auth。
- Caddy 自动生成 16 位随机密码。
- Cloudflare Tunnel 提供外部访问。
- SearXNG 配置自动生成和更新。
- 配置文件备份及失败回滚。
- SELinux Volume 标签支持。
- 使用 `podman unshare` 处理 Rootless UID 映射。
- 支持容器自动更新。

## 2. 部署架构

```text
                   Internet
                      |
               Cloudflare Tunnel
                      |
                 Cloudflared
                      |
                    Caddy
                 Basic Auth
                      |
                   SearXNG
                      |
                    Valkey
```

所有容器共享 `searxng` 网络。

宿主机端口：

| 服务 | 监听地址 | 端口 |
|---|---|---|
| SearXNG | `127.0.0.1` | `8080` |
| Caddy | `127.0.0.1` | `8081` |
| Valkey | 容器内部 | `6379` |
| Cloudflared | 主动连接 Cloudflare | 无需开放入站端口 |

## 3. 部署模式

安装脚本提供四种模式：

| 模式 | 服务 | 本地访问地址 |
|---|---|---|
| 0 | SearXNG | `http://127.0.0.1:8080` |
| 1 | SearXNG + Valkey | `http://127.0.0.1:8080` |
| 2 | SearXNG + Valkey + Caddy | `http://127.0.0.1:8081` |
| 3 | SearXNG + Valkey + Caddy + Cloudflared | 通过 Cloudflare 域名访问 |

- 模式 0 不启用 Valkey。
- 模式 1 启用 Valkey。
- 模式 2 增加 Caddy。
- 模式 3 增加 Cloudflare Tunnel。

## 4. 环境要求

建议使用支持 Rootless Podman 和 Quadlet 的 Linux 系统。

需要安装：

- Podman
- systemd
- systemd-container / Quadlet 支持
- OpenSSL
- curl
- Bash
- util-linux（`loginctl`）
- 常用 GNU 工具

检查 Podman：

```bash
podman info
```

检查用户 systemd：

```bash
systemctl --user show-environment
```

确认当前使用普通用户运行，不要使用 root 执行安装脚本。

## 5. 文件结构

部署完成后，目录结构如下：

```text
~/podman-quadlets/
├── searxng/
│   ├── config/
│   │   └── settings.yml
│   └── data/
│
├── searxng-caddy/
│   ├── config/
│   │   ├── Caddyfile
│   │   └── password
│   └── data/
│
├── searxng-cloudflared/
│   └── config/
│       └── token
│
└── .staging/
    ├── settings.yml
    ├── Caddyfile
    ├── password
    └── token
```

Quadlet 文件：

```text
~/.config/containers/systemd/
├── searxng.container
├── searxng-valkey.container
├── searxng-caddy.container
└── searxng-cloudflared.container
```

## 6. 安装部署

将以下文件放在同一目录：

```text
install-searxng.sh
searxng.container
searxng-valkey.container
searxng-caddy.container
searxng-cloudflared.container
```

检查脚本语法：

```bash
bash -n install-searxng.sh
```

赋予执行权限：

```bash
chmod +x install-searxng.sh
```

运行：

```bash
./install-searxng.sh
```

根据提示选择部署模式。

模式 3 需要提供 Cloudflare Tunnel Token，也支持通过环境变量传入：

```bash
CLOUDFLARE_TUNNEL_TOKEN='你的TunnelToken' ./install-searxng.sh
```

注意：Token 属于敏感凭据，不要提交到 Git 仓库或公开分享。

## 7. 配置说明

### SearXNG

配置文件：

```text
~/podman-quadlets/searxng/config/settings.yml
```

安装脚本自动管理以下配置：

- 搜索引擎白名单：Bing、Brave、DuckDuckGo。
- 自动生成 `secret_key`。
- 根据部署模式设置 `limiter`。
- 根据部署模式启用 Valkey。

DNS：

```ini
DNS=1.1.1.1
DNS=1.0.0.1
```

### Valkey

主要配置：

```text
maxmemory 320mb
maxmemory-policy allkeys-lru
appendonly no
save ""
```

内存限制：

```ini
MemoryMax=400M
CPUQuota=50%
```

Valkey 仅作为缓存使用，不配置持久化存储。

### Caddy

配置文件：

```text
~/podman-quadlets/searxng-caddy/config/Caddyfile
```

认证用户名：

```text
searx
```

密码由安装脚本自动生成，为 16 位随机十六进制字符串。

查看密码：

```bash
cat ~/podman-quadlets/searxng-caddy/config/password
```

请妥善保管，不要公开分享。

Caddy 数据目录：

```text
~/podman-quadlets/searxng-caddy/data
```

### Cloudflare Tunnel

Token 文件：

```text
~/podman-quadlets/searxng-cloudflared/config/token
```

采用只读挂载：

```ini
Volume=.../token:/etc/cloudflared/token:ro,Z
```

通过 Token 文件启动：

```bash
tunnel --no-autoupdate run --token-file /etc/cloudflared/token
```

无需开放宿主机公网入站端口。

## 8. 服务管理

查看所有容器：

```bash
podman ps
```

查看所有服务：

```bash
systemctl --user list-units --type=service
```

启动：

```bash
systemctl --user start searxng.service
systemctl --user start searxng-valkey.service
systemctl --user start searxng-caddy.service
systemctl --user start searxng-cloudflared.service
```

停止：

```bash
systemctl --user stop searxng-cloudflared.service
systemctl --user stop searxng-caddy.service
systemctl --user stop searxng.service
systemctl --user stop searxng-valkey.service
```

重启：

```bash
systemctl --user restart searxng.service
systemctl --user restart searxng-valkey.service
systemctl --user restart searxng-caddy.service
systemctl --user restart searxng-cloudflared.service
```

查看日志：

```bash
journalctl --user -u searxng.service -f
journalctl --user -u searxng-valkey.service -f
journalctl --user -u searxng-caddy.service -f
journalctl --user -u searxng-cloudflared.service -f
```

修改 Quadlet 文件后执行：

```bash
systemctl --user daemon-reload
```

## 9. 健康检查

### SearXNG

```bash
curl -I http://127.0.0.1:8080/
```

### Valkey

```bash
podman exec searxng-valkey valkey-cli ping
```

预期返回：

```text
PONG
```

### Caddy

验证配置：

```bash
podman exec searxng-caddy \
    caddy validate --config /etc/caddy/Caddyfile
```

检查认证：

```bash
curl -I http://127.0.0.1:8081/
```

未认证时返回：

```text
401 Unauthorized
```

这是正常行为。

带认证测试：

```bash
curl -I -u 'searx:你的密码' \
    http://127.0.0.1:8081/
```

### Cloudflared

```bash
systemctl --user status searxng-cloudflared.service
```

查看 Tunnel 日志：

```bash
journalctl --user -u searxng-cloudflared.service -n 100 --no-pager
```

## 10. 权限问题排查

Rootless Podman 使用用户命名空间，容器内部 UID/GID 与宿主机显示的 UID/GID 可能不同。

查看映射：

```bash
podman unshare cat /proc/self/uid_map
podman unshare cat /proc/self/gid_map
```

查看配置文件权限：

```bash
podman unshare stat \
    ~/podman-quadlets/searxng/config/settings.yml
```

查看 Caddy 配置权限：

```bash
podman unshare stat \
    ~/podman-quadlets/searxng-caddy/config/Caddyfile
```

查看 Token 权限：

```bash
podman unshare stat \
    ~/podman-quadlets/searxng-cloudflared/config/token
```

不要直接使用 `chmod 777` 或随意修改 UID/GID。

## 11. 自动更新

Quadlet 中使用：

```ini
AutoUpdate=registry
```

检查自动更新：

```bash
podman auto-update
```

建议在更新前确认配置和数据已经备份。

## 12. 备份与恢复

建议备份以下目录：

```text
~/podman-quadlets/searxng/config/
~/podman-quadlets/searxng/data/
~/podman-quadlets/searxng-caddy/
~/podman-quadlets/searxng-cloudflared/
```

同时备份：

```text
~/.config/containers/systemd/
```

其中包含敏感信息的密码和 Token 应使用安全方式保存。

恢复后检查文件所有权、权限及 SELinux 标签。

## 13. 注意事项

- 安装脚本必须使用普通用户执行。
- 不要手动修改安装脚本管理的 `settings.yml` 区块。
- 不要删除 `.staging` 目录及其中的配置文件。
- 不要将密码、Token 或 `settings.yml` 中的密钥提交到 Git。
- 修改 Quadlet 后需要执行 `systemctl --user daemon-reload`。
- Caddy 未认证时返回 HTTP 401 属于正常现象。
- Cloudflared 使用主动出站连接，不需要开放公网入站端口。
- 容器数据目录不要随意执行递归 `chown`。
- 安装脚本的回滚机制用于恢复配置和服务状态，不等同于完整的数据备份。

## 14. 许可证

请根据项目实际使用的许可证补充。
