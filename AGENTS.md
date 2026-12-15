# AGENTS.md — xadmin-web（nginx 静态托管与反代镜像）

> 继承工作区根 `../AGENTS.md`（环境、测试门禁、安全禁区、验证口径都在那里）；
> 本文件只写**本仓库特有的约定**。规则优先级：用户当前指令 > 本文件 > 工作区根。
>
> 本仓库产物只有一个：**web 镜像**（前端静态资源 + nginx 反代）。它是生产流量的唯一入口，
> 配置改错的代价是线上白屏 / 502 / 安全头丢失，改动必须过「语法 + 实机响应」双验证。

## 一、仓库地图

| 路径 | 内容 |
|------|------|
| `Dockerfile` | 多阶段：`FROM nineaiyu/xadmin-client:${VERSION}` 取构建产物（`/usr/share/nginx/html`）→ 落 `nginx:1.31.10-alpine` 的 `/opt/xadmin-client`；apk 装 `curl`（**healthcheck 依赖**，删了容器会 unhealthy）；`ARG ALPINE_MIRROR` 换源 |
| `default.conf` | SPA 文档层 server（内网 51980）：安全头 / **CSP 强制头** / 静态缓存策略 / `^/(api|ws|flower|media|api-docs)` 转发 / `/web/health/`（纯 nginx 端点，**是 installer 容器 healthcheck 契约**） |
| `xadmin-api-conf` | 反代片段（被 `default.conf` 的 location `include`）：`resolver 127.0.0.11 valid=10s ipv6=off` + 变量 `proxy_pass` 转发 `server:8896`；`X-Forwarded-Host` / `X-Forwarded-Proto` 用本机观测值**覆写**（不透传客户端原值） |
| `http_server.conf` | 对外 80 端口 server → 转发 `localhost:51980`。**放 `sites-enabled/` 只是暂存不生效**——http 块只 include `conf.d/`，由 `init.sh` 的 `config_http` 复制过去才加载 |
| `nginx.conf` | 主配置：`stream` 块（include `stream.d/*.conf`，**当前无消费方**——安装器 LB/HTTPS 形态实际走 installer `compose/lb.yml`，把 `config_init/nginx/lb_http_server.conf` 挂成 `https_server.conf`，走 HTTP 层 443）+ `http` 基础项 + 日志格式 |
| `init.sh` | 容器入口脚本（装到 `/docker-entrypoint.d/40-init-config.sh`）：按环境变量改写配置，共 8 个——`HTTP_PORT` `HTTPS_PORT` `USE_LB` `SERVER_NAME` `CLIENT_MAX_BODY_SIZE` `GZIP`（仅 `=off` 时改写）`SSL_CERTIFICATE` `SSL_CERTIFICATE_KEY`；HTTPS 分支由「`sites-enabled/https_server.conf` 文件存在」触发（即完全由 installer 挂载决定） |
| `README.md` | buildx 构建速查 |
| `.github/` | `build-image.yml`（tag 触发，双架构 amd64+arm64，`provenance: false`，内置「等待 client 镜像」有界轮询）+ `release-drafter.yml` + `release-config.yml`（发布说明模板） |

installer 传参契约（`web.yml` + `lb.yml`）：`HTTP_PORT` `USE_LB` `GZIP`（默认 on）`CLIENT_MAX_BODY_SIZE`
（默认 4096m，`default.conf` 内置 5000m）`HTTPS_PORT` `SERVER_NAME` `SSL_CERTIFICATE` `SSL_CERTIFICATE_KEY`；
证书挂载路径是 `${CONFIG_DIR}/nginx/cert:/etc/nginx/cert`。

## 二、改动红线

1. **CSP 三处同源**：`default.conf` 的 CSP 策略串必须与 `xadmin-server/server/settings/csp.py`
   的 `_CSP_DIRECTIVES`（`base.py` 仅再导出，别再引用 base.py 当本体）、`xadmin-client/scripts/csp-page-server.mjs`
   的 `CSP` 完全一致；
   漂移由服务端单测 `tests/unit/common/test_csp.py::TestCSPPolicySync` 拦截（需要三仓齐全才生效，
   单仓检出会自动 skip——改策略时**必须三仓一起改**）。
2. **安全头只在 server 级声明**：nginx `add_header` 的继承规则是「子级一旦声明即整体不继承」——
   新增响应头一律加在 `default.conf` 的 server 块顶部，不得散落到 location。location 级
   `add_header` 会让该 location 丢掉全部 server 级安全头（CSP、nosniff 全没）。
   现存例外只剩一类：`/static/` 的 `Cache-Control`（有注释说明，有意为之）。
   `Content-Type` 一律用 `default_type`（`/robots.txt` 的 `text/plain`、`/web/health/` 的
   `application/json` 已按此改写）：`add_header Content-Type` 既会让该 location 丢掉
   server 级安全头，又会与 nginx 自身生成的 Content-Type 并列成重复响应头。
3. **后端地址必须运行期解析**：`xadmin-api-conf` 用 `resolver 127.0.0.11 valid=10s ipv6=off` +
   变量 `proxy_pass`，**勿改回**静态 `proxy_pass http://server:8896;`——静态写法在 nginx 配置加载期解析域名，
   容器启动顺序（web 早于 server）会 `[emerg] host not found` 且 server 重建换 IP 后必须手工 restart。
4. **`/media/` 走应用鉴权**：媒体文件一律转发后端（Cookie JWT 校验后返回，或按
   `MEDIA_X_ACCEL_PREFIX` 走 `X-Accel-Redirect` 内转到 `/_protected_media/`），
   不要恢复匿名直链 `alias`。
5. **X-Forwarded-* 一律覆写、不透传**：`xadmin-api-conf` 的 `X-Forwarded-Host` /
   `X-Forwarded-Proto` 用本机观测值覆写，防伪造 Host / 伪造 is_secure（Django 侧无条件信任）；
   上层 SLB 终止 TLS 时才切 `$http_x_forwarded_proto`（配置里有注释开关）。
6. **SPA 缓存策略保持现状**：`/static/`（带内容哈希）一年 `immutable` 长缓存；
   `index.html` / `platform-config.json` 禁缓存（`expires -1`，**不要换成 add_header**——
   会让 index.html 丢掉 server 级 CSP）；新增 location 时先想清楚这两条。
7. **镜像 tag 由构建参数 `VERSION` 决定**：基础镜像 `xadmin-client:${VERSION}` 与自身 tag 必须同版本；
   不要在配置文件里写死版本号，发布说明文案只改 `.github/release-config.yml`。
   工作流里 `provenance: false` 与双架构（amd64+arm64）都不能动（见工作区根 §十）。
8. **`init.sh` 的环境变量是安装器契约**：`HTTP_PORT` / `USE_LB` / `SSL_CERTIFICATE` 等被
   `xadmin-installer` 依赖，改名 / 改语义要两侧同步（`xadmin-installer/AGENTS.md` §二）。
9. **`/web/health/` 是 healthcheck 契约**：纯 nginx 端点（`return 200 '{"status": "ok"}'`），
   installer 的 `web.yml` 用 `curl -fsL http://localhost:51980/web/health/` 判健康——
   别挪路径、别改返回体、别给它加后端依赖。
10. **LB 上游端口**：installer 把 `config_init/nginx/lb_http_server.conf` 挂成
    `https_server.conf`。该模板的上游与 `init.sh` 的改写目标都必须是 `51980`（本镜像
    `default.conf` 的监听端口）；`init.sh` 同时兼容旧版静态 upstream 的
    `server web:8080;` 写法（升级保留的旧配置），统一改写成 `localhost:51980`。
    改这段必须跑下面的 HTTPS 冒烟。
11. **证书缺失必须 fail-closed**：HTTPS 模式下 `init.sh` 要求 `SSL_CERTIFICATE` /
    `SSL_CERTIFICATE_KEY` 非空且文件存在于 `/etc/nginx/cert`，缺失即启动失败；并按 SHA256
    拒绝历史随包示例私钥（该私钥已公开，等价于无密钥）。**不要恢复静默回退模板默认证书**。

## 三、验证（改配置后必做）

```bash
# ① 镜像构建（tag 与 xadmin-client 同版本；工作流内置「等待 nineaiyu/xadmin-client:${VERSION}
#    出现」的有界轮询，因此 client 镜像未构建完时不会以 not found 失败）
VERSION=dev docker buildx build -t nineaiyu/xadmin-web:dev . --load

# ② 起容器实测（需同网络里有名为 server 的后端容器，否则 /api 转发会 502——可先只验静态面）
docker run --rm -p 8899:80 nineaiyu/xadmin-web:dev
curl -sI http://127.0.0.1:8899/ | grep -Ei "content-security-policy|x-content-type|referrer"
curl -s  http://127.0.0.1:8899/web/health/        # {"status": "ok"}

# ③ CSP 页面护栏回归（在 xadmin-client 仓跑：构建产物 + 强制头 + 真实浏览器零违规）
cd ../xadmin-client && pnpm test:e2e:csp

# ④ 入口脚本静态检查（POSIX sh：不要用 bash 专属的 == / [[ ]]）
shellcheck -s sh -S warning init.sh
```

- 改 `default.conf` / `xadmin-api-conf` 后必须复验：响应头（`curl -I`）+ 登录页可打开（`/api` 转发通）；
- **HTTPS / LB 形态单独验**：启用 `HTTPS_PORT` 后 `curl -k https://<host>:<HTTPS_PORT>/web/health/`
  应返回健康体；上游改写规则见 §二 第 10 条。未传 `SSL_CERTIFICATE` / `SSL_CERTIFICATE_KEY`
  时容器必须退出（exit 1）而不是带示例证书启动，见 §二 第 11 条。
- CSP 策略变更按「先在隔离 harness 验证（`test:e2e:csp`）→ 再切强制」口径走，
  历史执行记录见 `xadmin-server/docs/ops/release-checklist.md` §1；
- 本仓库无单元测试：**验证 = 镜像构建 + 容器实测 + 跨仓 CSP 门禁 + HTTPS 冒烟**，都跑过才算完成。
