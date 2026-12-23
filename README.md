# sing-run - sing-box 代理管理工具

基于 sing-box 的区域化代理管理工具，支持多区域并发、多源切换、TUN 透明代理、自定义域名规则。

## 核心概念

- **每个实例 = (区域, 源, 节点索引)**
- **一个区域只能运行一个实例**
- **所有操作都基于区域**

## 特性

- 🌍 **多区域管理** - 支持 16 个国家/地区，独立端口和 TUN 接口
- 🔄 **多源支持** - 每个区域可使用不同的订阅源，自由切换
- 🚀 **并发实例** - 同时运行多个区域的代理，互不干扰
- 🌐 **TUN 透明代理** - 一键启用全局代理，切换节点/源时自动保持
- 📋 **域名规则** - 自定义代理/直连域名，内置广告拦截和中国域名直连
- ⚡ **完全独立** - 不依赖其他外部工具

## 安装

### 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/VinVC/sing-run/main/install.sh | bash
```

或手动克隆：

```bash
git clone https://github.com/VinVC/sing-run.git
cd sing-run
./install.sh
```

安装脚本会自动：
- 检查依赖（sing-box, yq, jq, curl, python3）并提示缺失项
- 配置 `~/.zshrc` 自动加载
- 创建 `sources.sh` 配置文件模板

### 更新 / 卸载

```bash
./install.sh update      # 更新到最新版本
./install.sh uninstall   # 卸载
```

### 前置条件

```bash
# macOS (Homebrew)
brew install sing-box yq jq
```

### Docker 安装

不需要 zsh 环境，只需 Docker。支持两种运行模式：本地代理和海外网关（Reverse 模式）。

> Docker 模式仅支持 SOCKS/HTTP 端口代理，不支持 TUN 透明代理。

#### 快速开始

```bash
git clone https://github.com/VinVC/sing-run.git
cd sing-run

# 1. 创建源配置
cp sources.sh.example sources.sh
vim sources.sh     # 添加你的订阅 URL

# 2. 构建镜像
docker compose build

# 3. 更新节点
docker compose run --rm sing-run update-nodes

# 4. 启动（默认日本区域，见 docker-compose.yml）
docker compose up -d
```

**自定义 sing-box 版本：**

```bash
docker compose build --build-arg SING_BOX_VERSION=1.12.0
```

#### 运行模式

| 模式 | 场景 | 端口 | 路由逻辑 |
|------|------|------|---------|
| 默认模式 | 本地/国内使用，出国代理 | 区域端口（7810/7811 等） | 中国直连，非中国走代理 |
| Reverse 模式 | 海外服务器网关，回国代理 | 固定 7890/7891 | 中国走代理，非中国直连 |

默认模式下，每个区域使用各自的端口（见 [可用区域](#可用区域)）。Reverse 模式使用固定端口，不随区域变化。

#### Reverse 模式（海外网关）

适用场景：海外服务器需要访问中国大陆 API（AKShare、CLS 等），其他流量直连。

使用方式一：修改 `docker-compose.yml`（推荐，见注释中的 `sing-run-gateway` 服务），然后：

```bash
docker compose up -d sing-run-gateway
```

使用方式二：直接 `docker run`：

```bash
docker run -d --name sing-run-gateway \
  -v ./sources.sh:/app/sources.sh:ro \
  -v sing-run-data:/data \
  -p 7890:7890 -p 7891:7891 \
  -e SING_RUN_REGION=tw \
  sing-run --reverse
```

验证代理是否工作：

```bash
# 测试中国大陆域名（应通过代理节点回国）
curl -x http://127.0.0.1:7891 https://push2.eastmoney.com/api/qt/ulist.np/get

# 测试海外域名（应直连）
curl -x http://127.0.0.1:7891 https://api.github.com
```

路由逻辑（与默认模式相反）：
- 中国域名/IP → 通过代理节点回国
- Google 等外国域名/IP → 直连
- 默认出口 → 直连

DNS 设计：中国域名通过代理节点出口解析（223.5.5.5），确保 CDN 返回最优 IP。

固定端口设计：Reverse 模式下，SOCKS 始终 `7890`、HTTP 始终 `7891`，无论选择哪个区域。这样作为网关时，其他容器的 `HTTP_PROXY=http://sing-run:7891` 永远不变。

#### 环境变量

Docker 模式支持通过环境变量控制区域、节点和源，优先级高于 command 参数：

| 变量 | 作用 | 默认 | 示例 |
|------|------|------|------|
| `SING_RUN_REGION` | 区域 | 无（使用 command 参数） | `tw`, `hk`, `jp`, `sg` |
| `SING_RUN_NODE` | 节点 | 上次使用的节点 | `0`, `3`, `next`, `prev` |
| `SING_RUN_SOURCE` | 订阅源 | 上次使用的源 | `mp`, `an` |
| `SING_RUN_REVERSE` | Reverse 模式 | 无（由 `--reverse` 设置） | `true` |

节点状态持久化在 Docker volume 中，`next`/`prev` 基于上次位置递增。

#### 切换区域 / 节点 / 源

只需修改环境变量并重启 sing-run 容器，其他容器无感：

```bash
# 切区域
SING_RUN_REGION=hk docker compose up -d sing-run

# 同区域换节点（换 IP）
SING_RUN_NODE=next docker compose up -d sing-run

# 切源（换机场）
SING_RUN_SOURCE=mp docker compose up -d sing-run

# 组合使用
SING_RUN_REGION=jp SING_RUN_NODE=0 docker compose up -d sing-run
```

也可以写在 `.env` 文件中，修改后 `docker compose up -d sing-run` 即可。

#### 作为 Docker Compose 网关

在海外 VPS 上，sing-run 可以作为其他容器的透明代理网关。应用容器通过 `HTTP_PROXY` 环境变量自动将流量发送到 sing-run，由 sing-box 规则自动分流。完整示例见 [场景五：海外服务器网关](#场景五海外服务器网关docker)。

关键要点：

- sing-run 使用 `--reverse` + `expose` 暴露固定端口 7891（不用 `ports`，仅限容器间通信）
- 应用容器设置 `HTTP_PROXY=http://sing-run:7891`、`HTTPS_PROXY=http://sing-run:7891`
- `NO_PROXY` 排除所有容器间服务名，避免内部请求绕行代理
- Python `requests`、`httpx`、`aiohttp` 均自动读取 `HTTP_PROXY`，应用代码无需修改
- 切换区域/节点/源只需 `docker compose up -d sing-run`，其他容器不受影响

#### 管理命令

```bash
docker compose run --rm sing-run sources        # 查看可用源
docker compose run --rm sing-run regions        # 查看可用区域
docker compose run --rm sing-run update-nodes   # 更新所有节点
docker compose run --rm sing-run ruleset update # 更新路由规则集
```

查看当前区域的节点列表：

```bash
docker compose exec sing-run zsh -c 'source /app/sing-run.sh && sing-run tw --nodes'
```

#### 直接使用 `docker run`

```bash
# 更新节点
docker run --rm -v ./sources.sh:/app/sources.sh:ro -v sing-run-data:/data sing-run update-nodes

# 默认模式：启动日本代理
docker run -d --name sing-run-jp \
  -v ./sources.sh:/app/sources.sh:ro \
  -v sing-run-data:/data \
  -p 7810:7810 -p 7811:7811 \
  sing-run jp

# 指定源和节点
docker run -d --name sing-run-jp \
  -v ./sources.sh:/app/sources.sh:ro \
  -v sing-run-data:/data \
  -p 7810:7810 -p 7811:7811 \
  -e SING_RUN_SOURCE=mp -e SING_RUN_NODE=2 \
  sing-run jp

# Reverse 模式
docker run -d --name sing-run-gateway \
  -v ./sources.sh:/app/sources.sh:ro \
  -v sing-run-data:/data \
  -p 7890:7890 -p 7891:7891 \
  -e SING_RUN_REGION=tw \
  sing-run --reverse
```

### 源配置

首次使用前，编辑源配置文件（安装脚本已自动创建）：

```bash
vim /path/to/sing-run/sources.sh
```

编辑 `sources.sh`，配置代理源：

```zsh
# 格式: 显示名 | 短名 | 订阅URL
SING_RUN_SOURCE_DEFS=(
  "MyProvider | mp | https://example.com/subscribe?token=YOUR_TOKEN"
  "Another    | an | https://example.net/api/subscribe"
)

# 节点名称过滤 (过滤非节点行)
SING_RUN_NODE_FILTER_PATTERN="剩余流量|下次重置|套餐到期|用户群|使用说明"
```

- **显示名**: `sing-run status` 中展示的名称
- **短名**: 命令中使用的标识符，也用于文件命名 (`proxies-<短名>.yaml`)
- **订阅URL**: 用于 `sing-run update-nodes`（可省略，省略时自动查找 `data/<短名>` 本地文件）
- 颜色自动分配，无需配置

详细说明见 `sources.sh.example`。

## 快速开始

```bash
# 1. 更新节点列表
sing-run update-nodes

# 2. 交互式选择区域启动
sing-run

# 3. 或直接启动指定区域
sing-run jp
```

## 命令参考

### 启动实例

```bash
sing-run                              # 交互式选择区域
sing-run jp                           # 启动日本（使用保存的源和节点）
sing-run jp --source mp               # 指定源启动
sing-run jp --node 2                  # 指定节点启动
sing-run jp --source mp --node 2      # 同时指定源和节点
sing-run jp --tun                     # 启用 TUN 透明代理
```

### 停止 / 重启

```bash
sing-run stop jp                      # 停止日本实例
sing-run stop                         # 停止所有实例
sing-run -x                           # 停止所有实例（兼容 sing-tun）
sing-run restart jp                   # 重启日本（保持 TUN/代理模式）
sing-run restart                      # 重启所有运行中的实例
sing-run untun                        # 关闭 TUN 透明代理（自动重启为普通模式）
```

### 恢复上次运行

```bash
sing-run restore                      # 恢复上次一起运行的区域、源、节点和 TUN
```

实例启动成功后，区域、源、节点名和是否启用 TUN 会写入 `~/.sing-run/state/last-session.json`。节点名是匹配依据，索引只在名字找不到时作后备。

- 单独 `sing-run stop <区域>` 会把该区域从记录里去掉
- `sing-run stop` 停止全部时保留停止前的整组记录
- 已经在运行的区域会跳过；源不可用或节点已不在列表中的区域会跳过并继续其余区域
- 普通代理先启动，带 TUN 的区域最后启动

`sing-run status` 在没有区域实例运行、但记录还在时，会显示这段「上次运行」。

### 节点操作

```bash
sing-run jp --nodes                   # 列出日本的所有节点（所有源）
sing-run jp --check-nodes             # 真实代理检测所有源的日本节点
sing-run jp --check-nodes --source mp  # 检测指定源
sing-run jp --node next               # 切换下一个节点
sing-run jp --node prev               # 切换上一个节点
sing-run jp --node 5                  # 切换到指定节点
```

`--check-nodes` 会为每个节点临时启动独立的 SOCKS 代理并访问测试 URL（默认 `https://www.google.com/generate_204`，同时自动识别 Google 出口地区与 `[CN 送中]` 状态；也可用 `--url` 指定其他测试地址），按订阅源分块展示可用状态（`✓` 与毫秒延迟 / `✗`）。默认检测所有源、并发数为 4，并发批次中失败的节点会自动做一次静默单路确认以减少误判；也可用 `--source` 限定单个源。
检测结果会缓存到本机 `~/.sing-run/node-checks/`，供 `sing-run <区域> --nodes` 和 `sing-run sources` 显示上次状态及送中标记；缓存不保存节点服务器、端口、UUID、密码或订阅 URL。

> 切换节点/源时会自动保持 TUN 模式，无需重新指定 `--tun`。

### 源操作

```bash
sing-run sources                      # 查看所有源及节点列表
sing-run jp --source mp               # 为日本切换源
sing-run update-nodes                 # 更新所有源的节点列表
sing-run update-nodes mp              # 更新指定源
sing-run update-nodes mp --url <URL>  # 从指定 URL 更新
sing-run update-nodes mp --file <文件> # 从本地文件更新
sing-run update-nodes mp --string <BASE64> # 从 Base64 订阅内容更新
sing-run update-date mp YYYY-MM-DD   # 手动记录指定源的到期日期
```

配置了订阅下载插件时，使用 `sing-run update-nodes <源>` 调用插件。插件需要登录时，
按终端提示输入凭据。也可显式指定 `--url`、`--file` 或 `--string` 手动导入。
批量更新会尝试每个源，任一源失败时返回非零退出状态。

到期日期需由用户输入，保存后通过 `sing-run sources` 查看。剩余天数按北京时间的自然日计算，
到期当天显示 `0 天`，次日起隐藏。日期保存在本机的 `~/.sing-run/subscription-expiry/`。

支持的输入格式：
- **Clash YAML** - 包含 `proxies:` 的 YAML 配置（vmess / ss / vless / trojan）
- **vmess:// / vless:// / trojan:// 订阅** - base64 编码的链接列表（含 Reality / Vision / Trojan TLS）

### 域名规则

```bash
sing-run --rules                      # 显示所有自定义规则
sing-run --add-proxy example.com      # 添加到代理列表
sing-run --add-direct corp.com        # 添加到直连列表（本地 DNS + 直连）
sing-run --del-rule example.com       # 删除规则
sing-run ruleset update               # 更新内置路由规则集
sing-run ruleset status               # 查看本地库、最近更新和定时状态
```

> 修改规则后会提示是否重启运行中的实例以生效。

### 插件

```bash
sing-run plugin                       # 查看已加载的插件
```

### 查看信息

```bash
sing-run status                       # 查看所有运行的实例
sing-run restore                      # 恢复上次运行的区域和节点
sing-run regions                      # 列出所有可用区域
sing-run sources                      # 列出所有可用源及节点
sing-run --help                       # 完整帮助信息
```

### 单独启动 ChatGPT / Codex / T3 Code / Antigravity

```bash
sing-run chatgpt                      # 用日本实例的 HTTP 代理启动 ChatGPT
sing-run chatgpt jp                   # 指定区域；已挂同代理时直接唤出窗口
sing-run t3 jp                        # 用日本实例的 HTTP 代理启动 T3 Code
sing-run antigravity                  # 用日本实例的 HTTP 代理启动 Antigravity
sing-run antigravity usa --restart    # 自动退出正在运行的实例并切换为美国代理重启
sing-run codex                        # 用台湾实例的 HTTP 代理启动 Codex
sing-run codex usa                    # 用指定区域的 HTTP 代理启动
```

为应用进程设置 `HTTP_PROXY` / `HTTPS_PROXY`（同时设置小写变量），并传入 Electron 的 `--proxy-server`，让原生客户端和界面层的 HTTPS / WebSocket 请求使用同一个本地 HTTP 代理。目标区域必须已经在运行。代理设置仅作用于新启动的应用进程。

`sing-run chatgpt` / `t3` / `antigravity` 在应用已使用**相同代理**后台驻留时，会直接唤出应用窗口；若应用未挂代理或挂的是其他区域代理，会提示先退出或传入 `-r` / `--restart` 自动退出并重新启动。`sing-run codex` 保留原有的默认自动退出并重新启动行为。

`sing-run t3` 同样默认使用 `jp`，支持安装在 `/Applications` 的 T3 Code Beta 和 T3 Code。请先退出 T3 Code，再执行命令。代理环境会随 T3 进程传给它启动的 Codex 客户端，用于模型请求及远程压缩等任务。若 T3 作为后台服务独立运行，需要在该服务的启动环境中设置代理并重启服务。

## 代理使用方式

### 方式一：TUN 透明代理

启动后系统流量自动通过代理，**无需额外配置**。

```bash
sing-run jp --tun
```

- 需要 root 权限（会提示输入密码）
- 同时只能有一个实例启用 TUN（自动互斥）
- 切换节点/源会自动保持 TUN 模式
- 自动接管活跃网卡 DNS 防止同网段网关/IPv6 DNS 绕过 TUN，同时保留 DHCP 内网 DNS（`.lan`/`.local`/`.internal`/`.corp`、无点主机名及 `--add-direct` 域名仍走内网解析），停止或关闭 TUN 时自动恢复原 DNS
- 中国大陆 IP 会在系统路由层绕过 TUN，走真实网卡直连
- `sing-run status` 中 🌐 标记表示 TUN 已启用

**适用场景**：单实例全局代理、主实例作为默认出口

### 方式二：手动配置代理端口（默认）

启动后通过 SOCKS/HTTP 端口使用代理：

```bash
sing-run jp

# 测试代理
curl -x socks5h://127.0.0.1:7810 https://www.google.com
curl -x http://127.0.0.1:7811 https://www.google.com
```

**浏览器扩展推荐**：
- Chrome/Edge: [SwitchyOmega](https://chrome.google.com/webstore/detail/padekgcemlokbadohgkifijomclgjgif)
- Firefox: [FoxyProxy](https://addons.mozilla.org/zh-CN/firefox/addon/foxyproxy-standard/)

**适用场景**：多实例并发、只需特定应用走代理

## 输出示例

### `sing-run status`

```
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
                      sing-run 实例状态
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

  ● 台湾 (tw)  ·  PID 37246
    SOCKS :7830 · HTTP :7831
    ProviderA (pa) · 台湾2 [1/3] · vmess · server:port

  ● 美国 (usa) 🌐  ·  PID 40130
    utun6 · 172.19.0.1/30 · SOCKS :7800 · HTTP :7801
    ProviderB (pb) · 美国01 [0/2] · ss · server:port

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  2 个实例运行中
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
```

### `sing-run sources`

```
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
                        可用代理源
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

  [pa] ProviderA · 30 个节点

    区域          数量  节点
    ────────────  ────  ─────────────────────────────────────────
    台湾   tw        3  台湾1 · 台湾2 · 台湾3
    香港   hk        5  香港1 · 香港2 · 香港3 · 香港4 · 香港5
    日本   jp        3  日本1 · 日本2 · 日本3
    美国   usa       6  美国1 · 美国2 · 美国3 · 美国4 · 美国5 (+1)
    ...

  [pb] ProviderB · 40 个节点

    区域          数量  节点
    ────────────  ────  ─────────────────────────────────────────
    台湾   tw        1  台湾01
    香港   hk        8  香港01 · 香港02 · 香港03 · 香港04 · 香港05 (+3)
    日本   jp       12  日本01 · 日本02 · 日本03 · 日本04 · 日本05 (+7)
    美国   usa       2  美国01 · 美国02
    ...

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  运行中的实例
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

  tw     台湾       ProviderA (pa) · 节点 1
  usa    美国       ProviderB (pb) · 节点 0

  切换源: sing-run <区域> --source <源名称>
  查看节点详情: sing-run <区域> --nodes
```

### `sing-run jp --nodes`

列出指定区域在**所有源**下的节点：

```
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
                    日本 (jp) 节点列表
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

  ProviderA (pa) · 3 个节点

    #     名称                                    类型      上次检测
    ──  ────────────────────────────────────────  ────    ────────
     0  日本1                                     vmess     ✓ 240ms 06-12 16:39
     1  日本2                                     vmess     -
     2  日本3                                     vmess     -

  ProviderB (pb) · 12 个节点 [当前]

    #     名称                                    类型      上次检测
    ──  ────────────────────────────────────────  ────    ────────
  →  0  日本01                                    ss       ✗ 06-12 16:39
     1  日本02                                    ss       -
     2  日本03                                    ss       -
    ...
```

- `[当前]` 标记当前使用的源
- `→` 标记当前使用的节点
- `上次检测` 来自最近一次 `--check-nodes` 缓存，`-` 表示未检测或节点已变化
- 不显示服务器域名

### `sing-run jp --check-nodes`

真实代理检测指定区域的节点，默认覆盖所有源并按源分块显示：

```
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
                      日本 (jp) 节点检测
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

  ProviderA (pa) · 2 个节点

     0  ✓  240ms    [CN 送中]  日本1
     1  ✗  -        日本2

  ProviderB (pb) · 2 个节点 [当前]

  →  0  ✓  315ms    [JP]       日本01
     1  ✓  298ms    [JP]       日本02

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  可用 3/4 · 送中 1 (pa 1/2 · pb 2/2)
  切换节点: sing-run jp --source <源> --node <编号>
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
```

常用选项：

```bash
sing-run jp --check-nodes --limit 3
sing-run jp --check-nodes --timeout 5
sing-run jp --check-nodes --concurrency 8
sing-run jp --check-nodes --url https://www.gstatic.com/generate_204
```

## 域名规则详解

### 内置规则集

sing-run 包含完整的路由规则集（首次启动时自动下载）：

- **广告拦截** - 自动拦截广告域名
- **Google / Claude / OpenAI 服务** - 相关域名走代理
- **中国域名/IP** - 国内域名和 IP 直连
- **内网域名** - `.lan`, `.local` 等内网域名直连

大陆域名分流同时匹配 SagerNet 的主规则集和 MetaCubeX 的补充规则集。两套域名库共用当前模式的 DNS 和出站规则，自定义规则仍然优先。大陆 IP 继续使用 SagerNet 的规则集。

默认代理和 TUN 模式下，命中内置大陆域名规则的公网域名使用公共 DNS `direct-dns` 并直连。TUN 内置的内网后缀和通过 `--add-direct` 指定的域名使用 `internal-dns`，由当前网络的内网 DNS 解析。

生成配置时会尝试下载缺失的补充库。下载失败且没有可用缓存时，实例继续使用主规则集。

### 管理域名库和 IP 库

```bash
sing-run ruleset                     # 离线查看 7 个库的状态和来源
sing-run ruleset update              # 一次更新全部库，逐个校验并替换
sing-run ruleset auto on             # 开启每日 10:00（本地时间）更新
sing-run ruleset auto on --at 03:30  # 改为每日 03:30
sing-run ruleset auto off            # 关闭定时更新
sing-run ruleset match example.org   # 查本地全部域名库
sing-run ruleset match 192.0.2.1     # 查 IP 库，支持 IPv4、IPv6
```

更新失败的库保留已有文件，其他库继续更新。状态页分别显示最近检查时间、内容变更时间和更新结果。域名查询不会发起 DNS 请求。查询退出码 0 表示完整查询且有命中，1 表示完整查询且全部未命中，2 表示输入错误或查询不完整。实际出站还取决于实例模式、自定义规则及路由优先级。

自动更新默认关闭。macOS 使用登录用户的 LaunchAgent，睡眠期间错过的日程在唤醒后合并触发。原生 Linux 使用 systemd 用户 timer，开启 Persistent 补跑。Docker 由宿主机调度，在 Compose 项目目录运行 `docker compose run --rm sing-run ruleset update`，与实例共用数据卷。更新命令不会重启实例。已引用的本地库由 sing-box 监视变更；此前缺失的补充库若尚未写入实例配置，需要重新生成配置后才会参与匹配。

### 自定义规则

域名规则对所有实例生效，生成时会同时使用 `domain` 和 `domain_suffix` 匹配根域名及其所有子域名。

**代理域名**：流量走代理出口，DNS 通过代理服务器解析。

```bash
sing-run --add-proxy openai.com       # openai.com 及子域名走代理
```

**直连域名**：流量直连，DNS 使用本地路由器解析。适用于公司内网域名或无需代理的域名。

```bash
sing-run --add-direct corp.com        # corp.com 及子域名直连 + 本地 DNS
```

> 当连接公司 WiFi 时，路由器可以解析内网域名。将这些域名加入直连列表，即可在透明代理开启时正常访问。

**自定义规则优先级高于内置规则集。**

## 可用区域

| 代码 | 区域 | SOCKS 端口 | HTTP 端口 | IP 地址 |
|------|------|-----------|----------|---------|
| usa | 美国 | 7800 | 7801 | 172.19.0.1/30 |
| jp | 日本 | 7810 | 7811 | 172.19.4.1/30 |
| hk | 香港 | 7820 | 7821 | 172.19.8.1/30 |
| tw | 台湾 | 7830 | 7831 | 172.19.12.1/30 |
| sg | 新加坡 | 7840 | 7841 | 172.19.16.1/30 |
| kr | 韩国 | 7850 | 7851 | 172.19.20.1/30 |
| in | 印度 | 7860 | 7861 | 172.19.24.1/30 |
| uk | 英国 | 7870 | 7871 | 172.19.28.1/30 |
| de | 德国 | 7880 | 7881 | 172.19.32.1/30 |
| ca | 加拿大 | 7890 | 7891 | 172.19.36.1/30 |
| au | 澳大利亚 | 7900 | 7901 | 172.19.40.1/30 |
| fr | 法国 | 7910 | 7911 | 172.19.44.1/30 |
| ru | 俄罗斯 | 7920 | 7921 | 172.19.48.1/30 |
| tr | 土耳其 | 7930 | 7931 | 172.19.52.1/30 |
| ar | 阿根廷 | 7940 | 7941 | 172.19.56.1/30 |
| ua | 乌克兰 | 7950 | 7951 | 172.19.60.1/30 |

- **TUN 接口**：动态分配（从 `utun6` 开始查找可用接口），保存后复用
- **IP 地址**：每个区域有独立的 `/30` 子网
- **端口规则**：每区域间隔 10，SOCKS 端口为偶数，HTTP = SOCKS + 1

## 使用场景

### 场景一：全局代理

```bash
# 启动日本透明代理，所有流量自动走代理
sing-run jp --tun

# 切换节点（TUN 自动保持）
sing-run jp --node next

# 关闭 TUN，改回手动模式
sing-run untun
```

### 场景二：TUN 主实例 + 手动辅助实例

```bash
# 主实例：日本透明代理（浏览器自动使用）
sing-run jp --tun

# 辅助实例：美国手动端口
sing-run usa

# 指定应用走美国
curl -x socks5h://127.0.0.1:7800 https://api.example.com
```

### 场景三：多区域并发

```bash
# 启动多个区域
sing-run jp
sing-run usa
sing-run tw

# 浏览器用 SwitchyOmega 按需切换：
#   日本 → 127.0.0.1:7810
#   美国 → 127.0.0.1:7800
#   台湾 → 127.0.0.1:7830

# 查看状态
sing-run status

# 只停止美国
sing-run stop usa
```

### 场景四：内网 + 代理并存

```bash
# 开启 TUN 全局代理
sing-run usa --tun

# 内网域名无法访问？添加到直连列表
sing-run --add-direct corp.internal.com

# 重启生效后，内网和外网同时可用
```

### 场景五：海外服务器网关（Docker）

海外 VPS 上的多个服务需要访问中国大陆 API，使用 sing-run 作为透明代理网关：

```yaml
# docker-compose.yml
services:
  sing-run:
    build: { context: /path/to/sing-run }
    command: ["--reverse"]
    environment:
      - SING_RUN_REGION=${SING_RUN_REGION:-tw}
    volumes:
      - ./sources.sh:/app/sources.sh:ro
      - sing-run-data:/data
    expose: ["7891"]
    restart: unless-stopped

  my-app:
    image: my-app:latest
    environment:
      - HTTP_PROXY=http://sing-run:7891
      - HTTPS_PROXY=http://sing-run:7891
      - NO_PROXY=localhost,127.0.0.1,sing-run,postgres,redis
    depends_on: [sing-run]
```

```bash
# 切区域（只重启 sing-run，my-app 无感）
SING_RUN_REGION=hk docker compose up -d sing-run

# 同区域换节点（换 IP）
SING_RUN_NODE=next docker compose up -d sing-run

# 查看 sing-run 日志
docker compose logs -f sing-run
```

## 文件结构

### 数据目录

```
~/.sing-run/
├── state/
│   └── last-session.json              # 上次一起运行的区域、源、节点和 TUN
├── instances/                         # 实例运行时数据
│   ├── jp/
│   │   ├── config/config.json         # 生成的 sing-box 配置
│   │   ├── logs/sing-box.log          # 运行日志
│   │   ├── state/
│   │   │   ├── source.txt             # 当前源
│   │   │   ├── node.txt               # 当前节点索引
│   │   │   ├── auto_route.txt         # TUN 状态 (true/false)
│   │   │   └── interface.txt          # TUN 接口名
│   │   └── cache/                     # 规则集缓存
│   ├── usa/ ...
│   └── tw/ ...
├── rules/
│   ├── proxy-domains.txt              # 自定义代理域名
│   └── direct-domains.txt             # 自定义直连域名
├── node-checks/                       # 节点检测缓存（不含节点凭证）
├── proxies-pa.yaml                    # 源节点数据（自动生成）
└── proxies-pb.yaml
```

### 项目文件

```
sing-run/
├── install.sh                         # 安装/更新/卸载脚本
├── sing-run.sh                        # 主入口、命令解析
├── sing-run-instance.sh               # 实例生命周期管理
├── sing-run-region.sh                 # 区域定义、节点检索
├── sing-run-source.sh                 # 源查询、订阅更新
├── sing-run-node-check.sh             # 节点真实代理检测、检测缓存
├── sing-run-rules.sh                  # 域名规则增删查
├── sing-run-ruleset.sh                # 域名库和 IP 库管理入口
├── sing-run-template.sh               # sing-box JSON 配置生成
├── sing-run-plugin.sh                 # 插件框架（注册、加载、钩子分发）
├── sing-run-system.sh                 # 进程管理、TUN 接口
├── sources.sh.example                 # 源配置模板
├── sources.sh                         # 用户源配置 (gitignore)
├── Dockerfile                         # Docker 镜像定义
├── docker-entrypoint.sh               # Docker 容器入口脚本
├── docker-compose.yml                 # Docker Compose 示例
├── .dockerignore                      # Docker 构建排除规则
├── data/                              # 本地源数据文件 (gitignore)
├── plugins/                           # 内置插件目录
├── custom/                            # 私有插件目录 (gitignore)
└── templates/
    ├── tun-template.json              # TUN 模式配置模板
    ├── proxy-template.json            # 普通代理模式配置模板
    └── reverse-proxy-template.json    # Reverse 模式配置模板（海外网关）
```

## 架构

### 模块职责

| 模块 | 文件 | 职责 |
|------|------|------|
| 主入口 | `sing-run.sh` | 命令解析、模块加载、帮助信息 |
| 实例管理 | `sing-run-instance.sh` | 启动/停止/重启、TUN 接口分配、进程管理 |
| 区域管理 | `sing-run-region.sh` | 区域定义、节点检索和过滤、交互式选择 |
| 源管理 | `sing-run-source.sh` | 源查询、源文件管理、实例-源绑定、订阅更新与解析 |
| 节点检测 | `sing-run-node-check.sh` | 临时代理探测节点可用性，维护本机检测缓存 |
| 规则管理 | `sing-run-rules.sh` | 自定义代理/直连域名规则，生成 DNS 和路由规则 |
| 模板引擎 | `sing-run-template.sh` | 基于模板生成 sing-box JSON 配置，注入自定义规则 |
| 插件框架 | `sing-run-plugin.sh` | 插件发现、注册 API、钩子分发 |
| 系统工具 | `sing-run-system.sh` | 进程管理、TUN 接口发现、DNS 检测 |

### 数据流

```
用户命令 → sing-run.sh 解析
    │
    ├─→ sources.sh (用户配置) → 确定可用源
    ├─→ proxies-*.yaml (节点数据) → 获取节点列表
    ├─→ state/ (实例状态) → 读取当前源/节点/TUN 状态
    ├─→ state/last-session.json → 上次一起运行的区域集合
    ├─→ rules/ (域名规则) → 生成自定义路由和 DNS 规则
    ├─→ template.json → 模板引擎 → config.json
    └─→ sing-box run -c config.json → 启动代理进程
```

### 配置生成流程

```
tun-template.json / proxy-template.json
    │
    ├─ 替换占位符: 端口、节点、接口、IP
    ├─ 注入自定义 DNS 规则 (直连域名 → 本地 DNS)
    ├─ 注入自定义路由规则 (代理/直连域名)
    ├─ 注入内置规则集 (广告、Google、Claude、OpenAI、中国域名)
    ├─ 插件 post_config 钩子 (注入额外 outbound/路由/DNS 规则)
    └─→ config.json
```

### 设计原则

1. **区域为核心** - 所有操作都明确指定区域
2. **无全局状态** - 不使用全局"当前区域"概念
3. **独立实例** - 每个区域实例完全独立（端口、接口、配置、日志）
4. **显式源绑定** - 每个实例绑定到明确的代理源
5. **状态保持** - 切换节点/源时自动保持 TUN 模式

## 插件系统

sing-run 通过注册式插件框架扩展功能，插件可以拦截命令、修改配置、注入状态显示等。

### 插件格式

支持两种格式：

- **目录插件**：`<搜索路径>/<名称>/init.zsh`（推荐，可附带 `.env`、数据文件等）
- **单文件插件**：`<搜索路径>/<名称>.zsh`

### 搜索路径

插件按以下顺序扫描加载：

```
SING_PLUGIN_PATH=(
  "$SING_RUN_SCRIPT_DIR/plugins"   # 内置插件（随项目版本管理）
  "$SING_RUN_SCRIPT_DIR/custom"    # 私有插件（gitignore，不随项目开源）
  "$SING_RUN_DIR/plugins"          # 用户级插件（~/.sing-run/plugins/）
)
```

可在 `source sing-run.sh` 前设置 `SING_PLUGIN_PATH` 自定义搜索路径。

### 编写插件

一个最小的目录插件结构：

```
my-plugin/
├── init.zsh       # 入口（必需）
├── .env           # 配置（可选，自动加载需插件自行实现）
└── README.md      # 文档（可选）
```

`init.zsh` 示例：

```zsh
#!/bin/zsh

# 1. 注册插件（名称 + 描述）
sing_plugin "my-plugin" "一句话描述"

# 2. 加载配置（SING_PLUGIN_DIR 指向插件自身目录）
if [[ -f "$SING_PLUGIN_DIR/.env" ]]; then
  source "$SING_PLUGIN_DIR/.env"
fi

# 3. 定义功能函数
_myplugin_start() { echo "hello from my-plugin"; }

# 4. 定义钩子实现
_myplugin_pre_command() {
  [[ "$1" == "my-cmd" ]] && { _myplugin_start; return 0; }
  return 1
}

_myplugin_help() {
  echo "我的插件:"
  echo "  sing-run my-cmd                   # 执行插件命令"
}

# 5. 注册钩子
sing_hook pre_command  _myplugin_pre_command
sing_hook help         _myplugin_help
```

### 订阅下载插件

插件可用 `sing_source_fetcher <源短名> <处理函数>` 为 `sources.sh` 中已配置的源注册默认下载方式。
处理函数接收一个临时文件路径，把原始订阅保存到该路径，并以退出状态报告结果。
sing-run 负责解析和保存节点。Docker 中可将本地插件挂载到 `/data/plugins/`。

### 可用钩子

| 钩子 | 签名 | 执行模式 | 说明 |
|---|---|---|---|
| `pre_command` | `func "$@"` → 返回 0 消费命令 | 竞争 | 拦截自定义命令 |
| `post_config` | `func "$config" "$template" "$auto_route"` → 输出 JSON | 管道 | 修改 sing-box 配置 |
| `status` | `func` → 输出文本 | 广播 | 在 `sing-run status` 中追加显示 |
| `status_count` | `func` → 输出数字 | 求和 | 计入运行实例总数 |
| `stop_all` | `func` | 广播 | `sing-run stop`（无参数）时执行清理 |
| `help` | `func` → 输出文本 | 广播 | 在 `sing-run --help` 中追加帮助文本 |

执行模式说明：

- **竞争**：按注册顺序调用，首个返回 0（或调用 `sing_command_result <exit_code>`）的处理器消费命令，后续不再调用；`sing_command_result` 可保留真实的失败退出码
- **管道**：上一个处理器的输出作为下一个的输入（用于配置变换链）；失败、空输出或非 JSON 对象输出会保留上一份配置并输出告警到 stderr
- **广播**：所有处理器依次调用
- **求和**：所有返回值累加

### 上下文变量

| 变量 | 可用时机 | 说明 |
|---|---|---|
| `SING_PLUGIN_DIR` | `init.zsh` 执行期间 | 插件自身目录的绝对路径 |
| `SING_RUN_SCRIPT_DIR` | 始终 | sing-run 项目根目录 |
| `SING_RUN_DIR` | 始终 | 数据目录（`~/.sing-run`） |

## 故障排查

### 首次启动后无法访问网页

首次启动需下载路由规则集（约 10-30 秒）：

```bash
tail -f ~/.sing-run/instances/jp/logs/sing-box.log
# 等待所有 "download rule-set" 完成
```

也可预先下载：`sing-run ruleset update`

### 实例无法启动

```bash
# 检查 sing-box 是否安装
which sing-box

# 检查日志
tail -20 ~/.sing-run/instances/jp/logs/sing-box.log

# 检查端口占用
lsof -i :7810

# 检查进程
ps aux | grep sing-box
```

### TUN 模式需要密码

TUN 模式需要 root 权限创建网络接口，会提示输入 sudo 密码。这是正常行为。

### 内网域名无法访问

开启 TUN 后，DNS 请求由 sing-box 处理，内网域名可能无法解析：

```bash
# 将内网域名添加到直连列表
sing-run --add-direct corp.internal.com

# 直连域名会使用本地路由器 DNS 解析，同时直连访问
```

### 节点连接失败

```bash
# 切换节点
sing-run jp --node next

# 查看所有可用节点（包括所有源）
sing-run jp --nodes

# 切换到其他源
sing-run jp --source mp
```

### Docker：容器启动后立刻退出

```bash
# 查看容器日志
docker compose logs sing-run

# 常见原因：
# 1. sources.sh 未挂载或为空 → 检查 volumes 挂载
# 2. 节点未更新 → docker compose run --rm sing-run update-nodes
# 3. 区域代码错误 → docker compose run --rm sing-run regions
```

### Docker：代理不通

```bash
# 1. 确认容器正在运行
docker compose ps sing-run

# 2. 从其他容器测试连通性
docker compose exec my-app curl -x http://sing-run:7891 https://www.baidu.com

# 3. 确认 NO_PROXY 没有包含目标域名
# 4. 查看 sing-box 日志确认路由是否命中
docker compose logs --tail 50 sing-run
```

### Docker：切区域/节点后不生效

环境变量通过 `docker compose up -d` 传入时，需要注意：
- 命令行 `SING_RUN_REGION=hk docker compose up -d sing-run` 会覆盖 `.env` 中的值
- 修改 `.env` 后需要 `docker compose up -d sing-run` 重建容器才能生效
- `docker compose restart` **不会**重新读取环境变量，必须用 `up -d`

## 许可证

MIT License
