# SearXNG Rootless Podman Quadlets

基于 Rootless Podman、Quadlet 和 systemd 部署 SearXNG，使用纯 Bash 实现自动化安装和管理。

支持四种可交互选择的部署架构：

- SearXNG
- SearXNG + Valkey
- Caddy + SearXNG + Valkey
- Cloudflare Tunnel + Caddy + SearXNG + Valkey

## 1. 功能特性

- Rootless Podman，无需 root 权限运行容器。
- 使用 systemd Quadlet 管理容器服务。
- 支持四种交互式部署模式。
- 纯 Bash 安装脚本。
- 自动检查 Podman、systemd 和相关依赖。
- 自动启用 systemd linger。
- 自动创建 Podman 网络。
- 自动生成并持久化 SearXNG Secret Key。
- 搜索引擎限制为 Bing、Brave、DuckDuckGo。
- 支持 Valkey 9，最大内存限制 320MB。
- 根据部署模式自动启用 Limiter。
- 集成 Caddy 反向代理和 Basic Authentication。
- 自动生成随机密码并使用 bcrypt 加密。
- 自动保存 Cloudflare Tunnel Token。
- 支持环境变量传入 Cloudflare Token。
- 自动管理 Quadlet 文件和服务启动顺序。
- 配置文件修改前自动备份。
- 部署失败时尝试恢复原配置和服务状态。
- HTTP 健康检查。
- 模式切换时停止不需要的服务。
- 保留配置、密码、Token 和容器数据。

## 2. 部署架构

| 模式 | 架构                                           | 访问方式    |
|----|----------------------------------------------|---------|
| 0  | SearXNG                                      | 本机 8080 |
| 1  | SearXNG + Valkey                             | 本机 8080 |
| 2  | Caddy + SearXNG + Valkey                     | 本机 8081 |
| 3  | Cloudflare Tunnel + Caddy + SearXNG + Valkey | 公网域名    |

### 模式 0：仅 SearXNG

```text
Client
  |
  v
SearXNG :8080
```

特点：

- 不使用 Valkey。
- Limiter 关闭。
- 直接访问 SearXNG。
- 适合个人本机使用。

访问地址：

```text
http://127.0.0.1:8080
```

### 模式 1：SearXNG + Valkey

```text
Client
  |
  v
SearXNG :8080
  |
  v
Valkey :6379
```

特点：

- 启用 Valkey。
- 启用 Limiter。
- Valkey 最大内存 320MB。
- 使用 `allkeys-lru` 淘汰策略。
- 关闭 AOF 和 RDB。

访问地址：

```text
http://127.0.0.1:8080
```

### 模式 2：Caddy + SearXNG + Valkey

```text
Client
  |
  v
Caddy :8081
  |
  | Basic Authentication
  v
SearXNG :8080
  |
  v
Valkey :6379
```

特点：

- Caddy 提供反向代理。
- 启用 Basic Authentication。
- 默认用户名：`searx`。
- 自动生成随机密码。
- 使用 bcrypt 保存密码哈希。
- SearXNG 保留本机 8080 直连入口。

访问地址：

```text
http://127.0.0.1:8081
```

### 模式 3：Cloudflare Tunnel + Caddy + SearXNG + Valkey

```text
Internet
   |
   v
Cloudflare Edge
   |
   v
Cloudflare Tunnel
   |
   v
Caddy
   |
   | Basic Authentication
   v
SearXNG
   |
   v
Valkey
```

特点：

- 使用 Cloudflare Tunnel 提供公网访问。
- 无需开放公网入站端口。
- Caddy 提供 Basic Authentication。
- 支持绑定自己的域名。
- 建议额外启用 Cloudflare Access。

公网访问地址由 Cloudflare Public Hostname 决定。

## 3. 环境要求

建议使用支持 Quadlet 的较新版本 Podman。

### 依赖

- Linux
- Podman
- systemd
- OpenSSL
- `loginctl`
- curl
- awk
- sed
- grep
- install
- crun 或其他兼容 OCI runtime

### 棥查环境

```bash
podman --version
systemctl --version
openssl version
loginctl --version
curl --version
```

确认 Rootless Podman 正常：

```bash
podman info
```

确认用户 systemd 正常：

```bash
systemctl --user show-environment
```

> 安装脚本要求使用普通用户执行，不要使用 `sudo` 或 root 运行。

## 4. 项目结构

### 项目目录

```text
searxng-podman/
├── install.sh
├── searxng.container
├── searxng-valkey.container
├── searxng-caddy.container
└── searxng-cloudflared.container
```

### 安装后的目录

```text
~/podman-quadlets/searxng/
├── config/
│   ├── settings.yml
│   ├── caddy/
│   │   ├── Caddyfile
│   │   └── password
│   └── cloudflared/
│       └── token
├── data/
│   ├── valkey/
│   └── caddy/
└── .backup.XXXXXX/
```

备份目录只在部署过程中临时存在，成功提交后自动删除。

### Quadlet 安装目录

```text
~/.config/containers/systemd/
├── searxng.container
├── searxng-valkey.container
├── searxng-caddy.container
└── searxng-cloudflared.container
```

只有当前部署模式需要的 Quadlet 文件会被安装。

## 5. 安装

### 5.1 下载项目

```bash
git clone <YOUR_REPOSITORY_URL>
cd searxng-podman
```

### 5.2 设置执行权限

```bash
chmod 700 install.sh
```

### 5.3 执行安装

```bash
./install.sh
```

交互界面：

```text
SearXNG Deployment
  0) SearXNG
  1) SearXNG + Valkey
  2) Caddy + SearXNG + Valkey
  3) Cloudflare Tunnel + Caddy + SearXNG + Valkey

Select mode [0]:
```

选择模式后直接开始部署，不需要再次确认。

直接回车默认选择模式 0。

### 5.4 部署完成

模式 0、1：

```text
Mode: 0
URL: http://127.0.0.1:8080
```

模式 2：

```text
Mode: 2
URL: http://127.0.0.1:8081
Username: searx
Password: RANDOM_PASSWORD
```

模式 3：

```text
Mode: 3
URL: http://127.0.0.1:8081
Username: searx
Password: RANDOM_PASSWORD
```

公网域名通过 Cloudflare Dashboard 配置。

## 6. SearXNG 配置

配置文件：

```text
~/podman-quadlets/searxng/config/settings.yml
```

安装脚本自动维护以下配置：

```yaml
# BEGIN SEARXNG MANAGED

use_default_settings:
  engines:
    keep_only:
      - bing
      - brave
      - duckduckgo

server:
  secret_key: "GENERATED_SECRET_KEY"
  limiter: true
  image_proxy: false

valkey:
  url: valkey://valkey:6379/0

# END SEARXNG MANAGED
```

以上为启用 Valkey 时的示例。

模式 0 不启用 Valkey，并关闭 Limiter。

### 6.1 搜索引擎限制

仅保留：

- Bing
- Brave
- DuckDuckGo

通过 SearXNG 的 `use_default_settings.engines.keep_only` 管理。

### 6.2 Secret Key

首次部署自动生成：

```bash
openssl rand -hex 32
```

保存于：

```text
config/settings.yml
```

重复执行安装脚本不会主动重新生成已有 Secret Key。

### 6.3 Valkey 配置

模式 1、2、3 自动添加：

```yaml
valkey:
  url: valkey://valkey:6379/0
```

模式 0 不启用 Valkey。

### 6.4 配置管理说明

脚本使用纯 Bash、awk、sed 维护 `settings.yml` 中的管理区块。

管理区块：

```text
# BEGIN SEARXNG MANAGED
...
# END SEARXNG MANAGED
```

注意：

- 管理区块必须唯一且完整。
- 不应在管理区块外重复定义脚本管理的顶层配置。
- 自定义配置应放在管理区块之外。
- 管理区块由安装脚本维护，不建议手动修改。
- 当前实现不是通用 YAML 解析器，不支持任意复杂 YAML 结构的安全合并。

## 7. Valkey 配置

镜像：

```text
docker.io/valkey/valkey:9-alpine
```

配置：

```bash
valkey-server \
  --maxmemory 320mb \
  --maxmemory-policy allkeys-lru \
  --appendonly no \
  --save ""
```

| 参数                | 配置             |
|-------------------|----------------|
| 容器名               | searxng-valkey |
| 网络别名              | valkey         |
| 最大内存              | 320MB          |
| 淘汰策略              | allkeys-lru    |
| AOF               | 关闭             |
| RDB               | 关闭             |
| systemd MemoryMax | 400M           |
| CPUQuota          | 50%            |

> `maxmemory` 是 Valkey 自身的数据内存限制，`MemoryMax` 是 systemd 服务级内存限制，两者不是同一个概念。

关闭 AOF 和 RDB 意味着 Valkey 缓存数据不保证持久化。

## 8. Caddy 认证

模式 2、3 启用 Caddy。

默认用户名：

```text
searx
```

密码文件：

```text
~/podman-quadlets/searxng/config/caddy/password
```

查看密码：

```bash
cat ~/podman-quadlets/searxng/config/caddy/password
```

权限：

```bash
chmod 600 \
  ~/podman-quadlets/searxng/config/caddy/password
```

### 8.1 密码生成

安装脚本使用：

```bash
openssl rand -hex 8
```

生成随机密码。

密码通过 Caddy 的 `hash-password` 命令生成 bcrypt 哈希。

Caddyfile：

```caddyfile
:80 {
    encode zstd gzip

    basic_auth {
        searx YOUR_BCRYPT_HASH
    }

    reverse_proxy searxng:8080
}
```

密码以明文保存在权限为 600 的 `password` 文件中，以便用户查询；Caddyfile 中保存的是 bcrypt 哈希。

重复运行安装脚本不会主动重新生成已有密码。

## 9. Cloudflare Tunnel 配置

仅模式 3 需要配置。

### 9.1 创建 Tunnel

登录 Cloudflare Dashboard：

<https://one.dash.cloudflare.com/>

进入：

```text
Networks
  └── Connectors
      └── Cloudflare Tunnels
```

创建 Tunnel，选择 Cloudflared，获取 Tunnel Token。

### 9.2 部署 Tunnel

运行：

```bash
./install.sh
```

选择模式 3。

首次部署时输入：

```text
Cloudflare Tunnel Token:
```

Token 自动保存至：

```text
~/podman-quadlets/searxng/config/cloudflared/token
```

后续部署不需要重复输入。

### 9.3 环境变量方式

也可以通过环境变量提供 Token：

```bash
CLOUDFLARE_TUNNEL_TOKEN='YOUR_TUNNEL_TOKEN' ./install.sh
```

> Token 属于敏感凭据，不要提交到 Git 仓库，也不要将其写入公开脚本或日志。

### 9.4 配置 Public Hostname

在 Cloudflare Tunnel 中添加 Public Hostname：

| 配置项       | 内容                        |
|-----------|---------------------------|
| Subdomain | search                    |
| Domain    | example.com               |
| Type      | HTTP                      |
| Service   | `http://searxng-caddy:80` |

最终访问地址：

```text
https://search.example.com
```

公网请求链路：

```text
Cloudflare HTTPS
       |
       v
Cloudflare Tunnel
       |
       v
Caddy Basic Auth
       |
       v
SearXNG
```

建议额外启用 Cloudflare Access，提供第二层身份认证。

## 10. 服务管理

### 10.1 查看服务状态

```bash
systemctl --user status searxng
systemctl --user status searxng-valkey
systemctl --user status searxng-caddy
systemctl --user status searxng-cloudflared
```

未部署的服务可能不存在，这是正常现象。

### 10.2 查看日志

```bash
journalctl --user -u searxng -f
journalctl --user -u searxng-valkey -f
journalctl --user -u searxng-caddy -f
journalctl --user -u searxng-cloudflared -f
```

### 10.3 重启服务

```bash
systemctl --user restart searxng
systemctl --user restart searxng-valkey
systemctl --user restart searxng-caddy
systemctl --user restart searxng-cloudflared
```

### 10.4 查看容器

```bash
podman ps -a
```

### 10.5 查看资源占用

```bash
podman stats
```

### 10.6 查看网络

```bash
podman network inspect searxng
```

### 10.7 查看失败服务

```bash
systemctl --user --failed
```

## 11. 配置更新

修改 Quadlet 文件后：

```bash
systemctl --user daemon-reload
```

重新启动对应服务：

```bash
systemctl --user restart searxng
```

修改 Caddyfile 后：

```bash
systemctl --user restart searxng-caddy
```

修改 Cloudflare Token 后：

```bash
systemctl --user restart searxng-cloudflared
```

修改 `settings.yml` 后：

```bash
systemctl --user restart searxng
```

## 12. 模式切换

直接重新运行：

```bash
./install.sh
```

选择新的部署模式即可。

脚本会：

1. 备份当前配置文件。
2. 记录现有服务启用和运行状态。
3. 按反向依赖顺序停止旧服务。
4. 移除自己管理的 Quadlet 文件。
5. 安装新模式需要的 Quadlet 文件。
6. 更新 SearXNG 配置。
7. 根据模式生成 Caddy 和 Cloudflare 配置。
8. 重新加载 systemd。
9. 按依赖顺序启动服务。
10. 执行 HTTP 健康检查。
11. 禁用不再需要的服务。
12. 删除临时备份并完成部署。

### 模式切换示例

模式 0 → 模式 1：

```text
启用 Valkey 和 Limiter。
```

模式 1 → 模式 2：

```text
增加 Caddy 和 Basic Authentication。
```

模式 2 → 模式 3：

```text
增加 Cloudflare Tunnel。
```

模式 3 → 模式 0：

```text
停止并禁用不再需要的服务，恢复 SearXNG 本机直连模式。
```

> 模式切换不会主动删除密码、Token、配置文件和数据目录。

## 13. 失败回滚

安装脚本使用临时备份目录保存：

- 原始 `settings.yml`
- 原始 Caddyfile
- 原始 Quadlet 文件
- 原服务启用状态
- 原服务运行状态

如果部署过程中发生错误，会尝试：

- 停止当前管理的服务。
- 恢复原始配置文件。
- 恢复原始 Quadlet 文件。
- 重新加载 systemd。
- 恢复服务启用状态。
- 恢复原服务运行状态。
- 清理临时备份。

### 回滚限制

回滚属于尽力恢复机制，并非完整的原子事务。

以下操作不会自动撤销：

- 已拉取的容器镜像。
- 已创建的 Podman 网络。
- 容器运行期间产生的数据变化。
- 已经完成的外部 Cloudflare 配置变更。
- 安装脚本之外的系统状态变化。

因此，重要环境仍建议提前备份配置和数据。

## 14. 安全注意事项

- Rootless Podman 不代表容器服务自动具备公网安全防护。
- SearXNG 默认绑定宿主机 `127.0.0.1:8080`。
- Caddy 默认绑定宿主机 `127.0.0.1:8081`。
- Cloudflare Tunnel 不需要开放公网入站端口。
- Cloudflare Token 属于敏感凭据。
- Caddy 密码以明文保存在本机文件中，必须限制文件权限。
- 建议使用 Cloudflare Access 保护公网入口。
- Valkey 关闭 AOF 和 RDB，不保证缓存数据持久化。
- `MemoryMax` 与 Valkey `maxmemory` 不同。
- 建议生产环境固定镜像版本，不要长期使用 latest。
- 定期检查镜像更新和容器日志。
- 不要将密码、Token、Secret Key 提交到 Git 仓库。
- 不建议在公网直接暴露 SearXNG 的 8080 端口。

## 15. 数据与配置持久化

以下路径在模式切换时不会主动删除：

| 路径                         | 用途               |
|----------------------------|------------------|
| `config/settings.yml`      | SearXNG 配置       |
| `config/caddy/password`    | Caddy 密码         |
| `config/caddy/Caddyfile`   | Caddy 配置         |
| `config/cloudflared/token` | Cloudflare Token |
| `data/valkey`              | Valkey 数据目录      |
| `data/caddy`               | Caddy 数据目录       |

模式切换主要管理 Quadlet 文件和服务，不主动清理上述数据。

## 16. 部署验收

### 16.1 棥查 Bash 语法

```bash
bash -n install.sh
```

### 16.2 棥查 Quadlet 文件

```bash
for f in *.container; do
    echo "Checking $f"
    grep -E '^\[Unit\]|^Description=|^Requires=|^Wants=|^After=|^Image=|^Network=' "$f"
done
```

### 16.3 棥查服务

```bash
systemctl --user --failed
systemctl --user status searxng
```

### 16.4 棥查容器

```bash
podman ps -a
```

### 16.5 棥查网络

```bash
podman network inspect searxng
```

### 16.6 棥查搜索引擎

```bash
grep -A5 'keep_only:' \
  ~/podman-quadlets/searxng/config/settings.yml
```

预期结果：

```yaml
keep_only:
  - bing
  - brave
  - duckduckgo
```

### 16.7 棥查敏感文件权限

```bash
stat -c '%a %n' \
  ~/podman-quadlets/searxng/config/settings.yml \
  ~/podman-quadlets/searxng/config/caddy/password \
  ~/podman-quadlets/searxng/config/cloudflared/token
```

敏感文件应为：

```text
600
```

## 17. 生产环境建议

### 镜像版本固定

当前 Quadlet 示例使用：

```ini
Image=docker.io/searxng/searxng:latest
```

生产环境建议使用经过测试的固定版本或镜像 digest。

Valkey、Caddy、Cloudflared 同样建议固定版本。

### 自动更新

SearXNG 配置启用了：

```ini
AutoUpdate=registry
```

生产环境建议配合更新前备份、更新后健康检查和回滚机制使用。

不要仅依赖自动拉取镜像保证服务稳定。

### 备份

建议定期备份：

```text
~/podman-quadlets/searxng/config/
~/podman-quadlets/searxng/data/
~/.config/containers/systemd/
```

特别注意保护 Secret Key、密码和 Cloudflare Token。

## License

本项目部署脚本及配置可按个人使用需求修改。

SearXNG、Valkey、Caddy、Podman 和 Cloudflare 均遵循各自项目的许可协议。