# SearXNG — Rootless Podman Quadlet

基于 Rootless Podman 和 systemd Quadlet 部署 SearXNG，支持独立运行或搭配 Valkey 缓存。

## 1. 部署模式

| 模式 | 服务 | 访问地址 |
|---|---|---|
| S1 | SearXNG | http://127.0.0.1:8080 |
| S2 | SearXNG + Valkey | http://127.0.0.1:8080 |

## 2. 目录结构

```text
~/podman-quadlets/searxng/
├── .staging/
│   └── settings.yml
├── searxng/
│   ├── config/
│   │   └── settings.yml
│   └── data/
└── valkey/
```

Quadlet 文件：

```text
~/.config/containers/systemd/
├── searxng.container
└── searxng-valkey.container
```

Podman 网络：`app-searxng`

## 3. 环境要求

- Linux
- Rootless Podman
- systemd 用户服务
- `podman unshare`
- `loginctl`
- `openssl`
- `curl`
- Bash

## 4. 安装

```bash
chmod 700 install-searxng.sh
./install-searxng.sh
```

根据提示选择：

1. 仅部署 SearXNG。
2. 部署 SearXNG + Valkey。

安装脚本自动完成目录、网络、配置文件和 Quadlet 创建，并启动服务。

## 5. 配置管理

配置文件：

```text
~/podman-quadlets/searxng/searxng/config/settings.yml
```

安装脚本自动管理以下配置：

- Secret Key：首次生成，后续保留。
- 搜索引擎：Bing、Brave、DuckDuckGo。
- Limiter：S1 关闭，S2 开启。
- Image Proxy：关闭。
- Valkey：仅 S2 启用。

管理区块之外的自定义配置会保留。

手动修改配置：

```bash
nano ~/podman-quadlets/searxng/searxng/config/settings.yml
systemctl --user restart searxng
```

重启服务不会重新覆盖配置。

## 6. Gateway 接入

SearXNG 通过 `app-searxng` 网络向 Gateway 提供服务。

Caddy 需要加入该网络：

```ini
Network=app-searxng
```

Caddyfile：

```caddyfile
search.example.com {
    reverse_proxy searxng:8080
}
```

启用 Authelia 时，可在 Caddy 站点配置中增加 Forward Auth。

Gateway 独立管理，不由本安装脚本创建或修改。

## 7. 服务管理

查看状态：

```bash
systemctl --user status searxng
systemctl --user status searxng-valkey
```

查看日志：

```bash
journalctl --user -u searxng -f
journalctl --user -u searxng-valkey -f
```

重启：

```bash
systemctl --user restart searxng
```

停止：

```bash
systemctl --user stop searxng
systemctl --user stop searxng-valkey
```

## 8. 检查

查看容器：

```bash
podman ps
```

查看网络：

```bash
podman network inspect app-searxng
```

HTTP 检查：

```bash
curl -I http://127.0.0.1:8080/
```

## 9. 更新

```bash
podman auto-update
```

当前使用 `latest` 镜像标签，更新前建议备份配置。

## 10. 备份

建议备份：

```text
~/podman-quadlets/searxng/
~/.config/containers/systemd/searxng.container
~/.config/containers/systemd/searxng-valkey.container
```

恢复后执行：

```bash
systemctl --user daemon-reload
systemctl --user restart searxng
```

## 11. 注意事项

- 全程使用普通用户运行，不使用 `sudo`。
- SearXNG 只监听宿主机回环地址 `127.0.0.1:8080`。
- Valkey 不发布宿主机端口，仅在 Podman 网络内部通信。
- Valkey 使用非持久化缓存策略。
- 安装脚本不管理 Gateway，也不影响其他应用。
- 部署失败时会尝试恢复原配置、Quadlet 和服务状态。
- 回滚不包含业务数据目录。