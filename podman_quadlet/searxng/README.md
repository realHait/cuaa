# SearXNG Rootless Podman 部署脚本

`searxng-install.sh` 使用 Rootless Podman、用户级 systemd 和 Podman Quadlet 部署 SearXNG。脚本支持以下两种交互式部署模式：

| 模式 | 含义 | Limiter |
|---|---|---|
| `1`（默认） | 仅部署 SearXNG | 关闭 |
| `2` | 部署 SearXNG 和 Valkey | 开启 |

部署成功后，SearXNG 可通过 `http://127.0.0.1:8080` 访问；容器仅绑定宿主机回环地址。

## 功能

- 检查普通用户、依赖命令、Rootless Podman 和用户 systemd 环境。
- 启用当前用户的 systemd linger。
- 创建或复用名为 `gateway-backend` 的 Podman 网络。
- 首次安装时生成随机 `secret_key`，后续更新会保留已有密钥。
- 生成并启动 SearXNG Quadlet。
- 模式 2 同时生成、启动并连接 Valkey。
- 启动后进行 systemd 状态和 HTTP 可用性检查。
- 部署失败时尝试停止新服务并恢复配置、Quadlet 和原服务状态。

## 环境要求

- Linux
- 使用普通用户运行，不使用 `sudo` 或 root 用户。
- 已启用 Rootless Podman。
- 已启用用户级 systemd：例如 `systemctl --user` 可正常执行。
- 可使用 `loginctl enable-linger`。
- 必需命令：`podman`、`systemctl`、`loginctl`、`openssl`、`awk`、`sed`、`grep`、`install`、`cp`、`mv`、`mkdir`、`chmod`、`rm`、`sleep`、`curl`、`mktemp`、`id`。

## 安装

在仓库目录中执行：

```bash
chmod 700 podman_quadlet/searxng/searxng-install.sh
./podman_quadlet/searxng/searxng-install.sh
```

脚本会提示选择部署模式：

```text
Select mode [1]: 1
```

直接回车使用模式 1；输入 `2` 部署 SearXNG 和 Valkey。

脚本完成后会输出访问地址、配置和数据目录、Quadlet 目录，以及当前容器状态。

## 创建的文件和目录

```text
~/podman-quadlets/
├── searxng/
│   ├── .staging/
│   └── searxng/
│       ├── config/
│       │   └── settings.yml
│       └── data/
└── .backup.XXXXXX/              # 部署期间的临时备份

~/.config/containers/systemd/
├── searxng.container
└── searxng-valkey.container     # 仅模式 2
```

Quadlet 启动前会通过 `podman unshare` 创建配置和数据目录，并将配置目录和数据目录挂载到容器。

## Podman 网络

脚本使用 Podman 网络：

```text
gateway-backend
```

网络不存在时会自动创建；网络已存在时不会修改它。

SearXNG 和 Valkey（模式 2）都加入该网络。Valkey 的网络别名为 `valkey`，SearXNG 配置使用 `valkey://valkey:6379/0`。

## 配置管理

配置文件：

```text
~/podman-quadlets/searxng/searxng/config/settings.yml
```

脚本会在该文件中维护以下标记区块：

```text
# BEGIN SEARXNG MANAGED
...
# END SEARXNG MANAGED
```

管理区块内的配置包括：

- 随机生成并保留的 `secret_key`
- 仅保留 Bing、Brave、DuckDuckGo 搜索引擎
- `limiter`：模式 1 为 `false`，模式 2 为 `true`
- `image_proxy: false`
- 模式 2 的 Valkey 地址

标记区块之外的自定义配置会保留，但脚本要求标记区块在原文件中恰好存在一次，并禁止在标记区块之外重复配置以下顶层键：

- `use_default_settings`
- `server`
- `valkey`

修改自定义配置后重启：

```bash
systemctl --user restart searxng
```

切换到模式 1 时，脚本会移除 `searxng-valkey.container` 并停止它已有的服务；切换到模式 2 时会重新生成 Valkey 服务。

## 服务管理

查看状态：

```bash
systemctl --user status searxng.service
systemctl --user status searxng-valkey.service
```

查看日志：

```bash
journalctl --user -u searxng.service -f
journalctl --user -u searxng-valkey.service -f
```

重启、停止和启动：

```bash
systemctl --user restart searxng.service
systemctl --user stop searxng.service
systemctl --user start searxng.service
```

Valkey 仅在模式 2 部署：

```bash
systemctl --user restart searxng-valkey.service
```

## 镜像和资源限制

SearXNG 使用：

```text
docker.io/searxng/searxng:latest
```

Valkey 使用：

```text
docker.io/valkey/valkey:9-alpine
```

Quadlet 配置了容器自动更新：

```ini
AutoUpdate=registry
```

可执行以下命令检查并应用更新：

```bash
podman auto-update
systemctl --user daemon-reload
systemctl --user restart searxng.service
```

资源限制：

| 容器 | 内存上限 | CPU 配额 |
|---|---:|---:|
| SearXNG | 1 GB | 150% |
| Valkey | 400 MB | 50% |

Valkey 配置为最多使用 320 MB 内存，采用 `allkeys-lru` 淘汰策略，不启用持久化文件（`appendonly no`、`save ""`）。

## 检查与诊断

查看容器：

```bash
podman ps
```

检查网络：

```bash
podman network exists gateway-backend
podman network inspect gateway-backend
```

检查 HTTP：

```bash
curl -I http://127.0.0.1:8080/
```

检查 Quadlet 用户单元：

```bash
systemctl --user daemon-reload
systemctl --user status searxng.service
journalctl --user -u searxng.service --no-pager
```

脚本启动后最多等待 60 秒（30 次、每次间隔 2 秒）等待 systemd 激活，最多等待 60 秒等待 HTTP 端点返回允许的状态码：`200`、`204`、`301`、`302`、`307`、`308`。

## 备份与回滚

脚本会在部署前临时备份：

- `settings.yml`
- 已存在的 `searxng.container`
- 已存在的 `searxng-valkey.container`
- 每个服务部署前的激活状态

部署成功后会删除临时备份。部署失败时脚本尝试恢复上述配置和 Quadlet，并仅重新启动原先处于激活状态的服务。

注意：脚本的自动回滚不备份或恢复 `searxng/data` 数据目录。长期存储和备份应额外管理：

```text
~/podman-quadlets/searxng/searxng/config/
~/podman-quadlets/searxng/searxng/data/
~/.config/containers/systemd/searxng.container
~/.config/containers/systemd/searxng-valkey.container
```

## 卸载

脚本本身不提供卸载参数。手动卸载时：

```bash
systemctl --user stop searxng.service searxng-valkey.service
rm -f ~/.config/containers/systemd/searxng.container
rm -f ~/.config/containers/systemd/searxng-valkey.container
systemctl --user daemon-reload
```

如需同时删除数据、配置和网络，确认无其他容器使用后执行：

```bash
rm -rf ~/podman-quadlets/searxng
podman network rm gateway-backend
```