# Gateway Deployment

基于 **Rootless Podman + Quadlet** 的网关自动部署脚本，为 SearXNG 提供统一入口，支持本地 HTTP 访问和通过 Cloudflare Tunnel 实现 HTTPS 远程访问，并可集成 Authelia 双因素身份认证。

## 1. 功能特性

- **Rootless Podman**：以普通用户身份运行容器，无需 Root 权限。
- **Quadlet 管理**：通过 systemd User Service 管理容器生命周期。
- **Caddy 反向代理**：统一处理访问请求并转发至 SearXNG。
- **Authelia 认证**：支持双因素身份认证（2FA）。
- **Cloudflare Tunnel**：无需开放公网入站端口，实现 HTTPS 远程访问。
- **自动配置**：自动生成配置文件、认证密码哈希及随机密钥。
- **安全控制**：限制敏感配置文件权限，使用独立容器网络。

## 2. 部署模式

脚本提供两种部署模式：

| 模式 | 组件 | 访问方式 |
|---|---|---|
| 1. Local HTTP | Caddy | 本机 HTTP |
| 2. Authelia + Cloudflare Tunnel | Caddy + Authelia + Cloudflared | HTTPS 远程访问 |

### 模式一：Local HTTP

部署 Caddy 作为反向代理，将本地请求转发至 SearXNG。

访问地址：

```text
http://127.0.0.1:8081
```

适用于本地访问和基础环境测试。

### 模式二：Authelia + Cloudflare Tunnel

部署三个服务：

- **Caddy**：反向代理及请求转发。
- **Authelia**：身份认证及双因素认证。
- **Cloudflared**：连接 Cloudflare Tunnel，实现远程访问。

默认子域名：

| 服务 | 默认前缀 | 访问地址 |
|---|---|---|
| Authelia | `authx` | `https://authx.example.com` |
| SearXNG | `searchx` | `https://searchx.example.com` |

实际域名及前缀可在部署过程中自定义。

访问 SearXNG 时，需要先通过 Authelia 身份认证。

## 3. 环境要求

运行环境需要满足：

- Linux 系统。
- 普通用户账户，禁止以 Root 身份运行脚本。
- Podman。
- systemd User Service。
- `loginctl`。
- OpenSSL。
- 已部署并能够通过容器网络访问的 SearXNG 服务。

模式二还需要：

- Cloudflare 域名及 DNS 管理权限。
- 已创建的 Cloudflare Tunnel。
- Cloudflare Tunnel Token。
- 将两个子域名配置为指向同一个 Tunnel，目标服务均为 `http://gateway-caddy:80`。

## 4. 部署步骤

### 4.1 准备脚本

将部署脚本保存为：

```text
deploy-gateway.sh
```

赋予执行权限：

```bash
chmod +x deploy-gateway.sh
```

### 4.2 执行部署

使用普通用户运行：

```bash
./deploy-gateway.sh
```

根据提示选择部署模式。

#### 模式一

```text
1) Local HTTP
```

直接完成本地网关部署。

#### 模式二

```text
2) Authelia + Cloudflare Tunnel
```

按照提示输入：

1. 主域名。
2. Authelia 子域名前缀。
3. SearXNG 子域名前缀。
4. 管理员用户名。
5. 管理员邮箱。
6. 管理员密码（至少 12 位）。
7. Cloudflare Tunnel Token。

脚本自动完成配置生成、密钥创建、密码哈希计算及容器启动。

## 5. 目录结构

部署完成后的主要目录：

```text
~/
├── .config/
│   └── containers/
│       └── systemd/
│           ├── gateway-caddy.container
│           ├── gateway-authelia.container
│           └── gateway-cloudflared.container
│
└── podman-quadlets/
    └── gateway/
        ├── caddy/
        │   ├── Caddyfile
        │   ├── data/
        │   └── config/
        │
        ├── authelia/
        │   ├── config/
        │   │   ├── configuration.yml
        │   │   ├── users_database.yml
        │   │   └── db.sqlite3
        │   └── secrets/
        │       ├── session
        │       ├── storage
        │       └── jwt
        │
        └── cloudflared/
            └── config/
                └── tunnel-token
```

> 注：模式一不会创建 Authelia 和 Cloudflared 目录。

## 6. 服务管理

所有服务均由 systemd User Service 管理。

查看服务状态：

```bash
systemctl --user status gateway-caddy
systemctl --user status gateway-authelia
systemctl --user status gateway-cloudflared
```

查看运行日志：

```bash
journalctl --user -u gateway-caddy -f
journalctl --user -u gateway-authelia -f
journalctl --user -u gateway-cloudflared -f
```

重启服务：

```bash
systemctl --user restart gateway-caddy
```

停止服务：

```bash
systemctl --user stop gateway-caddy
```

## 7. 网络架构

脚本自动创建两个 Podman 网络：

- `gateway-edge`：网关组件之间的通信网络。
- `gateway-backend`：网关与后端服务之间的通信网络。

服务关系：

```text
                 Internet
                    |
                Cloudflare
                    |
             Cloudflare Tunnel
                    |
               Cloudflared
                    |
                  Caddy
                 /     \
                /       \
           Authelia    SearXNG
             :9091      :8080
```

本地 HTTP 模式不启用 Authelia 和 Cloudflared，Caddy 通过 `127.0.0.1:8081` 提供本地访问入口。

## 8. 安全说明

- 禁止以 Root 身份运行部署脚本。
- 管理员密码以 Argon2id 哈希形式保存，不保存明文密码。
- 自动生成 Session、Storage 和 JWT 随机密钥。
- 敏感文件设置严格访问权限。
- Cloudflare Tunnel Token 以文件形式挂载到容器。
- Authelia 默认采用双因素认证策略。
- 使用 Rootless Podman 隔离容器运行权限。

> 请妥善保管 Authelia 密钥及 Cloudflare Tunnel Token。不要公开分享 `secrets/` 和 `tunnel-token` 中的内容。

## 9. 注意事项

1. SearXNG 必须已经部署，并且在 `gateway-backend` 网络中能够通过 `searxng:8080` 访问。
2. Cloudflare Tunnel 必须提前创建，并正确配置两个子域名的路由。
3. 脚本会停止并重新创建网关相关服务配置，请勿在已有重要配置未备份时直接重复执行。
4. 两种模式切换时，原有 Authelia 和 Cloudflared 配置可能被删除。
5. `loginctl enable-linger` 用于支持用户退出登录后继续运行 User Service。
6. 容器镜像使用 `latest` 标签，生产环境建议根据实际需求固定镜像版本。

---

**Deployment Stack:** Podman · Quadlet · systemd · Caddy · Authelia · Cloudflare Tunnel  
**Deployment Type:** Rootless Container Deployment