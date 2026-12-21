# CheckinDeck · 多平台每日签到自托管面板

> 把每天重复点击的签到工作，交给跑在自己机器上的一个小容器。  
> 一个 Docker Compose 应用：Web 面板录入账号、设置定时、容器内执行签到、令牌自动轮换与回写、日志在线查看。  
> **不需要 GitHub 账号、不需要 Actions、不需要私有仓库、不需要付费服务。** 凭据只存在你自己的 Docker 数据卷里。

![Docker](https://img.shields.io/badge/Docker-Compose-2496ED) ![FastAPI](https://img.shields.io/badge/FastAPI-Backend-009485) ![Python](https://img.shields.io/badge/Python-3.11-blue) ![License](https://img.shields.io/badge/License-MIT-green)

CheckinDeck 把 [gdemoni/Daily-Auto](https://github.com/gdemoni/Daily-Auto) 原本「靠 GitHub Actions + 私有仓库 Secrets 定时跑」的方案，改造成**完全自托管**的 Docker Compose 应用，并在上游脚本之上做了若干稳定性与可用性修补（见 [对上游脚本做的改动](#a8)）。

> 想保留 GitHub Actions 云端方案的，请直接使用上游项目 [gdemoni/Daily-Auto](https://github.com/gdemoni/Daily-Auto)。本仓库是「不想依赖 GitHub / 想让凭据留在自己机器上」的另一种选择。

---

<a id="toc"></a>

## 目录

- [✨ 它能做什么](#a1)
- [支持的应用](#a2)
- [💡 与上游项目的关系](#a3)
- [🚀 快速部署](#a4)
  - [1. 准备一台机器并安装 Docker](#a4-1)
  - [2. 获取代码并启动](#a4-2)
  - [3. 获取凭据（Windows / iOS 导出脚本）](#a4-3)
    - [首次配置：拿到 `手机号:AT:RT`](#a4-3-1)
    - [后续配置：添加多个账号或更新令牌](#a4-3-2)
  - [4. 在面板录入账号](#a4-4)
  - [5. 设置定时，点一下跑起来](#a4-5)
- [📸 界面预览](#a5)
- [运行计划](#a6)
- [执行原理](#a7)
- [对上游脚本做的改动](#a8)
- [项目结构](#a9)
- [数据持久化与备份](#a10)
- [验证清单](#a11)
- [常见问题](#a12)
- [欢迎贡献](#a13)
- [致谢与 License](#a14)

---

<a id="a1"></a>

## ✨ 它能做什么

| 功能 | 说明 |
| --- | --- |
| 🌐 多平台统一管理 | 一个面板、一个容器，管理 WorkBuddy / Qoder CN / TRAE CN / 华为云码道的每日签到 |
| 👥 多账号管理 | 每个平台可独立配置任意多个已授权账号，同账号自动覆盖 |
| ⏰ 本地定时运行 | 容器内置调度器（Asia/Shanghai），每个平台可设多个时间点互为兜底 |
| 🔄 漏跑自动补跑 | 容器停机 / 重启错过定时点后，在窗口内自动补跑一次 |
| 🎁 奖励领取 | 自动完成签到积分、成长中心任务（旅行 / 盲盒 / 任务领奖等） |
| 🔑 令牌自动续期 | 运行前写状态文件 → 脚本按平台规则续期 → 运行后回写新令牌，重启不丢 |
| 📊 运行记录与日志 | 最近 200 条记录（时间 / 触发方式 / 状态 / 耗时 / 退出码），日志在线查看且令牌脱敏 |
| 🔒 凭据不出本机 | 所有账号与令牌只存在你自己的 Docker 数据卷里，不上云、不进 Git |

---

<a id="a2"></a>

## 支持的应用

| 平台 | 支持功能 | 凭据格式（面板粘贴） | 免费额度与活动福利 |
| --- | --- | --- | --- |
| WorkBuddy | 每日签到、成长中心任务（连登兑换 / 盲盒 / 旅行）、积分查询 | `手机号:AT:RT`（可多行 / JSON） | 签到与任务积分；旅行任务需账号已开通 Buddy |
| Qoder CN | 每日签到领取 Credits | `手机号:AT:RT` | 以平台最新活动为准 |
| TRAE CN | 每日签到、子任务（如抽奖） | `UID:AT:RT:DeviceID:ReqSource` 或 JSON | 以平台最新活动为准 |
| 华为云码道 | 每日签到领取积分，长期 AK/SK 鉴权 | `[{"ak":"...","sk":"..."}]` 或 `AK:SK` | 以平台最新活动为准 |

> 各平台奖励与参与资格以官方最新活动为准。本面板只负责「用你自己已授权的凭据自动执行签到」，不参与、不改变平台规则。

---

<a id="a3"></a>

## 💡 与上游项目的关系

CheckinDeck 是 [gdemoni/Daily-Auto](https://github.com/gdemoni/Daily-Auto) 的**自托管衍生版**：

| 对比项 | 上游 Daily-Auto | 本仓库 CheckinDeck |
| --- | --- | --- |
| 运行环境 | GitHub Actions 云端 | 你自己的服务器 / NAS / 家用机器（Docker） |
| 凭据存放 | 私有仓库 Secrets / 账号 JSON 文件 | 本地 Docker 数据卷 |
| 配置入口 | 编辑仓库 Secrets + 工作流 | Web 面板粘贴导入 / 手动填写 |
| 定时 | GitHub Actions cron | 容器内 APScheduler（北京时间，多时间点） |
| 状态回写 | `git commit/push` 回私有仓库 | 本地状态文件回写配置 |
| 是否需要 GitHub | 需要 | **不需要** |

核心签到脚本、平台适配思路、凭据导出脚本均源自上游；本仓库只做自托管所需的最小改动，逐条见 [对上游脚本做的改动](#a8)。

---

<a id="a4"></a>

## 🚀 快速部署

<details>
<summary><strong>📖 完整部署教程（点击展开）</strong></summary>

### <a id="a4-1"></a>1. 准备一台机器并安装 Docker

前置条件：

- 一台 Linux 服务器 / NAS / 常开的家用机器（Windows / macOS 装 Docker Desktop 亦可）
- 已安装 Docker 与 Docker Compose 插件：`docker compose version` 能输出版本号即可
- 准备一个端口（默认 `8787`）供访问

### <a id="a4-2"></a>2. 获取代码并启动

```bash
# 1) 获取代码
git clone https://github.com/bingfengxiyang/checkindeck.git
cd checkindeck

# 2) 配置环境变量（重点：改密码）
cp .env.example .env
vi .env
#   PANEL_PORT=8787                  -> 宿主机映射端口，按需改
#   PANEL_PASSWORD=change-me-please  -> 必须改成强密码
#   RUN_TIMEOUT=900                  -> 单平台一次运行最长秒数
#   CATCHUP_WINDOW_MINUTES=360       -> 漏跑补跑窗口（分钟），0 关闭
#   CATCHUP_SWEEP_SECONDS=300        -> 补跑巡检间隔（秒）

# 3) 构建并启动
docker compose up -d --build

# 4) 查看状态与日志（STATUS 应显示 healthy）
docker compose ps
docker compose logs --tail=50

# 5) 冒烟验证（7 项全部 PASS 即部署成功）
bash verify.sh http://127.0.0.1:8787 '你的面板密码'
```

浏览器打开 `http://<服务器IP>:8787`，输入 `PANEL_PASSWORD` 登录，进入控制台首页：

![登录界面](docs/screenshots/01-login.png)

> **公网服务器请勿裸奔 8787**：建议用 Nginx / Caddy 反代 + HTTPS，并叠加 IP 白名单或 Basic Auth；或只监听内网 / VPN。Nginx 片段示例：
>
> ```nginx
> location /checkindeck/ {
>     proxy_pass http://127.0.0.1:8787/;
>     proxy_set_header Host $host;
>     proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
> }
> ```

### <a id="a4-3"></a>3. 获取凭据（Windows / iOS 导出脚本）

仓库提供两个**凭据配置脚本**，按你的设备选一个：

| 设备 | 脚本 | 直接下载 |
| --- | --- | --- |
| Windows | `credentials-export.cmd` | [⬇️ 下载 Windows 脚本](https://github.com/bingfengxiyang/checkindeck/releases/download/v1.0.0/credentials-export.cmd) · [查看源码](scripts/credentials-export.cmd) |
| iPhone / iPad | `credential-export-ios.js`（Scriptable） | [⬇️ 下载 iOS 脚本](https://github.com/bingfengxiyang/checkindeck/releases/download/v1.0.0/credential-export-ios.js) · [查看源码](scripts/credential-export-ios.js) |

> ⚠️ **先说清 iOS 的限制**：Windows 版会调用本机已登录的桌面客户端，**自动解密导出** AT/RT；iOS 是沙箱系统，读不到其它 App 的数据，设备上也没有 WorkBuddy / Qoder / TRAE 桌面端登录态，因此这一步做不到自动导出。iOS 版改为**菜单式手动输入 → 自动校验 → 生成面板可识别的 Secret/JSON → 复制到剪贴板**，交互流程与 Windows 版一致。也就是说：**导出凭据这一步在电脑（Windows / Mac）上做，面板签到这一步在 iPhone 上做**。

**Windows 版运行方式**：双击 `credentials-export.cmd`（或 `cmd /k credentials-export.cmd` 保留窗口看报错），看到菜单：

```text
=============================================
 CheckinDeck - Credential Export Tool (Windows)
=============================================
 Only for your own authorized accounts. Never share real credentials.

 [1] WorkBuddy
 [2] Qoder CN
 [3] TRAE CN
 [4] Huawei CodeArts
 [0] Exit
```

> 🪟 **WorkBuddy 多账号 / 长期稳定续期专用**：如果面板与日常客户端共用同一份登录态，或在一个客户端里切换登录多个账号，旧会话会被客户端刷新 / 退出 / 切换吊销（日志报 `RT 已失效（会话被服务端吊销）`）。推荐使用 [`scripts/workbuddy-isolated/`](scripts/workbuddy-isolated/README.md) 的独立窗口工具：每个账号用全新的隔离配置目录单独登录并导出 `手机号:AT:RT`，导出后直接关闭该窗口（不要点“退出登录”），由面板独占这份会话。

各平台前置要求：

| 平台 | 前置要求 |
| --- | --- |
| WorkBuddy | 桌面客户端已登录。若客户端用自定义 `--user-data-dir` 启动，脚本会自动从运行中的 `WorkBuddy-app.exe` 命令行提取目录并定位认证文件；也可设 `WORKBUDDY_AUTH_FILE` 手动指定。运行时打印「认证文件: ...」确认路径 |
| Qoder CN | **需 PowerShell 7.4+**（`pwsh`）：安装 `winget install --id Microsoft.PowerShell --source winget -e`，装完重开终端。原因：脚本用 `AesGcm`，Windows 自带 PowerShell 5.1 没有该类 |
| TRAE CN | 需安装 Git、Node.js 22+、npm（`where git` / `where node` / `where npm` 均要能找到） |
| 华为云码道 | 客户端已登录，脚本读取本地登录态导出 AK/SK |

**iOS 版运行方式**：

1. App Store 安装 **Scriptable**（免费）；
2. 把 `credential-export-ios.js` 传到手机（AirDrop / 微信 / iCloud 云盘），在「文件」App 长按 → 共享 → 选 Scriptable → 保存脚本；
3. 打开 Scriptable，运行 `credential-export-ios`，选择平台 → 填输入框 → 结果自动复制到剪贴板；
4. 粘贴到 checkindeck 面板的账号导入框（见第 4 步）。

#### <a id="a4-3-1"></a>首次配置：拿到 `手机号:AT:RT`

以 WorkBuddy 为例：选 `[1] WorkBuddy` → 再选输出用途 `1`（首次配置）→ 脚本打印认证文件路径和完整一行 `手机号:AT:RT`：

```text
认证文件: C:\...\auth\workbuddy-desktop.info
13800138000:eyJhbGci...:eyJhbGci...
```

复制这完整一行（不要省略手机号或分隔符），到第 4 步粘贴导入。各平台格式对照见 [支持的应用](#a2)。

#### <a id="a4-3-2"></a>后续配置：添加多个账号或更新令牌

- **加账号**：再导出一个新的 `手机号:AT:RT`，粘贴导入时选择「追加 / 覆盖同账号」；
- **更新令牌**：重新导出后粘贴覆盖同账号旧令牌即可。建议每个账号用**独立配置目录**单独打开客户端登录并导出（一个账号一个隔离窗口，导出后直接关闭窗口、不要点「退出登录」）；不要同时登录多个账号后切换账号，也不要把导出的会话继续留在某个客户端里使用，否则客户端的刷新/退出/切换会把旧会话吊销；
- **令牌失效**：WorkBuddy 收到 HTTP 401 时会先用 RT 自动续期并重试一次；若续期也失败（日志显示 `RT 已失效（会话被服务端吊销）`），则按上面的独立登录方式重新登录 → 重新导出 → 覆盖导入。

> 🔑 **只导出你自己拥有、已获授权使用的账号凭据。** 不要把输出发给他人或提交到 Git 仓库。脚本本身不联网、不修改客户端登录状态。

### <a id="a4-4"></a>4. 在面板录入账号

每个平台卡片点 **「管理账号」**：

- **方式 A：粘贴导入（推荐）** —— 把第 3 步脚本输出整段粘贴 → 点「解析」→ 确认解析条数 → 选「追加 / 覆盖同账号」或「替换全部账号」→ 点「保存导入」；
- **方式 B：手动添加** —— 弹窗下方按字段填写 → 点「添加到账号」。

已保存账号以掩码显示（如 `eyJhbGci···ddyRT`），可单个删除；解析阶段会校验手机号位数、令牌字符集、DeviceID 位数、ReqSource 等，格式不对给出明确中文提示。

![管理账号与解析](docs/screenshots/03-accounts.png)

### <a id="a4-5"></a>5. 设置定时，点一下跑起来

- 每个平台卡片点 **「立即运行」**，或顶部 **「立即运行全部」**，先手动跑一次验证；
- 点顶部 **「设置」**，勾选需要定时的平台，用时间标签管理每个平台的时间点（选时间 → 「添加时间点」，点 `×` 移除）；可加任意多个时间点（如再加 `09:00`、`15:00` 兜底），自动排序去重，**保存后立即重排调度，无需重启容器**；
- 同处可填 PushPlus Token（仅 WorkBuddy 运行报告推送，留空关闭）。

![定时设置](docs/screenshots/04-settings.png)

在「运行记录」点「查看日志」确认签到结果：

![运行日志](docs/screenshots/05-log.png)

看到状态「成功」/「部分完成」、积分到账，即首次运行成功 🎉 后续按定时计划自动运行，无需保持电脑开机。

</details>

---

<a id="a5"></a>

## 📸 界面预览

| 控制台首页 | 管理账号 |
| --- | --- |
| ![控制台首页](docs/screenshots/02-dashboard.png) | ![管理账号](docs/screenshots/03-accounts.png) |

| 定时设置 | 运行日志 |
| --- | --- |
| ![定时设置](docs/screenshots/04-settings.png) | ![运行日志](docs/screenshots/05-log.png) |

> 以上截图使用**虚构演示数据**，仅展示界面，不含任何真实账号或令牌。

---

<a id="a6"></a>

## 运行计划

以下为默认建议的北京时间（`Asia/Shanghai`）运行计划，可在面板「设置」里按需增减时间点。

| 平台 | 默认时间点 |
| --- | --- |
| WorkBuddy | 07:00、12:00、18:00、23:30 |
| Qoder CN | 08:05、20:05 |
| TRAE CN | 08:10、20:10 |
| 华为云码道 | 08:15、20:15 |

> **多时间点 = 防漏兜底**：同一平台配多个点（如 09:00、15:00）互为备份；若某点因停机 / 并发跳过，窗口内（默认 360 分钟）容器恢复后会自动补跑一次，每个时段最多补一次。关闭补跑：`.env` 设 `CATCHUP_WINDOW_MINUTES=0` 并重启。

---

<a id="a7"></a>

## 执行原理

<details>
<summary>⚙️ 容器内签到流程（点击展开）</summary>

```mermaid
flowchart TD
    A[APScheduler 定时 / 手动触发] --> B[读取面板账号配置]
    B --> C[写出各平台状态文件]
    C --> D{令牌有效?}
    D -->|需续期| E[按平台规则续期并写回状态]
    D -->|有效| F[查询当天签到状态]
    E --> F
    F --> G{已签到?}
    G -->|是| I[输出结果与积分]
    G -->|否| H[请求签到并确认结果]
    H --> I
    I --> J[读回状态文件 → 回写新令牌到配置]
    J --> K[日志脱敏落盘 → 更新运行记录]
```

- **调度**：容器内 APScheduler，串行执行、带并发锁，避免同一平台任务重叠；
- **令牌**：运行前由 `runner.py` 按 `config.json` 写出状态文件，脚本在容器内续期，运行后回读并写回配置；
- **脱敏**：日志落盘前把 AT / RT / AK / SK 及 `::add-mask::` 内容统一替换为 `***`；
- **状态分级**：退出码 `0` = 成功，`2` = 部分完成（核心签到成功、子项异常，积分已到账），`1` = 失败。

</details>

---

<a id="a8"></a>

## 对上游脚本做的改动

上游脚本假设在 GitHub Actions 私有仓库运行（会 `git add/commit/push` 回写状态、校验私有仓库环境变量）。CheckinDeck 只做**自托管最小适配**，业务逻辑未改：

| 文件 | 改动 |
| --- | --- |
| `app/platforms/workbuddy/daily.py` | 状态目录支持 `DAILY_STATE_DIR`；`credit-report.json` 写到状态目录；`auto_refresh()` 仅在 AT 7 天内过期、距上次刷新超 10 天或无法解析 AT 时续期（避免轮换 RT 顶掉桌面端会话）；收到 401 时用状态里的 RT 自动续期并重试一次（写回状态与 token 文件）；日志、摘要与报告优先显示账号手机号，取不到时退回 `账号N`；`refresh_one()` 对非 JSON 响应给出 HTTP 状态码；`session revoked` / `invalid_grant` 打印重新登录提示；退出码细化为 `0` / `2` / `1` |
| `app/platforms/workbuddy/credit_runtime.py` | `travel()` 先查 `/buddy/visible`，未开通 Buddy 直接 `skipped`，不再调用 depart 被拒；`api()` 收到 401 抛出带账号手机号的 `TokenExpired`（不再 `JSONDecodeError`），通过会话回调用 RT 自动续期并重试一次，续期失败时给出明确原因且后续调用直接报错；非 401 的 HTML/非 JSON 响应明确报 HTTP 状态码；`data()` 异常带业务 `code` / `msg`；`run_cycle()` 区分 `ok` 与 `partial`；余额查询失败保留具体原因 |
| `app/platforms/qoder-cn/qoder_daily.py` | `persist_state()` 去掉 git 提交 / 推送，只做本地原子写文件 |
| `app/platforms/trae-cn/daily.py` | `_save()` 去掉 git 回写，只做本地原子写文件 |
| `app/platforms/codearts/daily.py` | 未改动 |

运行器按平台注入与上游工作流等价的环境变量：

- WorkBuddy：`WORKBUDDY_REFRESH_TOKEN=<手机号:AT:RT 多行>`，参数 `--credit-only --no-desktop`
- Qoder：`QODER_REFRESH_TOKEN`、`QODER_PRIVATE_REPO=true`
- TRAE：`TRAE_ACCOUNTS=<JSON 数组>`、`TRAE_PRIVATE_REPO=true`、`GITHUB_ACTIONS=true`
- 码道：`CODEARTS_ACCOUNTS=[{"ak","sk"},...]`

跟进上游更新：把上游 `platforms/` 覆盖到 `app/platforms/`，再按上表重新打补丁即可。上游 MIT 许可证原文见 [`UPSTREAM-LICENSE.txt`](UPSTREAM-LICENSE.txt)。

---

<a id="a9"></a>

## 项目结构

```text
checkindeck/
├── docker-compose.yml          # 服务定义（镜像 checkindeck/server:1.0.0，端口 8787:8000）
├── Dockerfile                  # python:3.11-slim，非 root 用户运行
├── requirements.txt            # Python 依赖（fastapi / uvicorn / apscheduler / pytz / requests）
├── .env.example                # 环境变量模板 → 复制为 .env
├── .dockerignore / .gitignore
├── LICENSE                     # 本项目 MIT 许可证
├── UPSTREAM-LICENSE.txt        # 上游 MIT 许可证原文（gdemoni/Daily-Auto）
├── README.md                   # 本文档
├── verify.sh                   # 部署后冒烟验证脚本（7 项检查）
├── docs/screenshots/           # 界面预览截图（虚构演示数据）
│   ├── 01-login.png
│   ├── 02-dashboard.png
│   ├── 03-accounts.png
│   ├── 04-settings.png
│   └── 05-log.png
├── scripts/
│   ├── credentials-export.cmd  # Windows 凭据导出脚本（从客户端登录态解出 AT/RT）
│   ├── credential-export-ios.js # iOS / Scriptable 凭据配置脚本（手动输入 → 校验 → 生成 Secret）
│   └── workbuddy-isolated/     # WorkBuddy 独立窗口登录/导出工具（账号隔离，见其 README）
└── app/
    ├── server.py               # FastAPI 路由 + 登录会话 + 调度器 + 补跑巡检
    ├── runner.py               # 构造环境变量 / 写读状态文件 / 执行脚本 / 日志脱敏
    ├── store.py                # config.json、runs.json 持久化
    ├── importer.py             # 粘贴内容解析与字段校验
    ├── static/index.html       # 单页控制台（原生 JS，无前端构建步骤）
    └── platforms/              # 上游签到脚本（仅做自托管最小补丁，见上文）
        ├── workbuddy/
        ├── qoder-cn/
        ├── trae-cn/
        ├── codearts/
        └── UPSTREAM-LICENSE.txt
```

---

<a id="a10"></a>

## 数据持久化与备份

Docker 命名卷 `checkindeck_data` 挂载到容器 `/data`：

```text
/data/
├── config.json          # 面板账号配置、定时计划、PushPlus Token（权限 600）
├── runs.json            # 最近 200 条运行记录
├── state/               # 各平台状态文件（运行前由 config 生成，运行后回读更新 config）
│   ├── wb_refresh_tokens.json
│   ├── qoder_refresh_tokens.json
│   ├── trae_refresh_tokens.json
│   └── credit-report.json / WORKBUDDY_ACCESS_TOKEN.txt（脚本生成）
└── logs/<run_id>.log    # 每次运行日志
```

**令牌轮换流程**：运行前按 `config.json` 写出状态文件 → 脚本在容器内续期并写入状态文件 → 运行结束后台板读回并写回 `config.json`。因此容器重启 / 重建（不删卷）不会丢续期结果。

备份：

```bash
docker run --rm -v checkindeck_data:/data -v "$PWD":/backup alpine \
  tar czf /backup/checkindeck-data-$(date +%F).tgz -C /data .
```

恢复到新环境：先 `docker compose up -d` 启动一次生成卷，再

```bash
docker run --rm -v checkindeck_data:/data -v "$PWD":/backup alpine \
  tar xzf /backup/checkindeck-data-YYYY-MM-DD.tgz -C /data
docker compose restart
```

清空所有数据（**谨慎，不可恢复**）：`docker compose down -v`。

> 若改用 bind mount 挂宿主机目录，需给容器内 uid 1000 写权限：`chown -R 1000:1000 /path/to/data`。

**升级**：`git pull && docker compose up -d --build`（数据卷保留，账号与记录不丢）。

---

<a id="a11"></a>

## 验证清单

已在 Windows Docker（Docker 29.x + Compose）实测：

1. 镜像构建成功，容器 `healthy`，`GET /api/health` 返回 `{"ok":true,...}`
2. 未登录访问 `/api/config` 返回 401；错误密码被拒；正确密码 Cookie 登录成功
3. 四个平台粘贴解析接口对导出脚本格式均解析成功，非法输入有明确报错
4. 假凭据触发四平台运行：脚本真实执行，得到预期认证失败（退出码 1），日志脱敏无令牌泄漏
5. 状态文件 `wb/qoder/trae_refresh_tokens.json` 生成并回读，配置不丢
6. 修改定时立即重排，调到下一分钟后到点自动触发（`trigger=schedule`）
7. Playwright 无头浏览器验证：登录、粘贴导入、手动添加、删除、设置保存、立即运行、日志查看全部通过
8. 真实账号：AT/RT 导入后运行 `status=success exit_code=0`，签到 / 连登兑换 / 任务领奖正常，AT 未临近过期时不轮换 RT
9. 退出码 2 → 运行记录 `partial`，摘要「部分完成（核心签到成功；子任务异常：旅行）」
10. 漏跑补跑：把定时设为刚过去的时点并重启容器，启动即触发 `trigger=catchup` 且成功
11. `bash verify.sh http://127.0.0.1:8787 '你的密码'` → **PASS=7 FAIL=0**

自行复验：

```bash
bash verify.sh http://127.0.0.1:8787 '你的面板密码'
docker compose ps
docker compose logs --tail=30
```

---

<a id="a12"></a>

## 常见问题

<details>
<summary>导出脚本双击闪退 / 窗口一闪而过？</summary>

在文件所在目录打开 cmd，执行 `credentials-export.cmd` 看报错；或 `cmd /k credentials-export.cmd` 保留窗口。

</details>

<details>
<summary>提示 "Qoder CN needs PowerShell 7.4 or newer"？</summary>

本机只有 Windows PowerShell 5.1，没有 `pwsh`。安装 PowerShell 7.4+：`winget install --id Microsoft.PowerShell --source winget -e`，重开终端再运行。

</details>

<details>
<summary>WorkBuddy 导出仍是旧令牌？</summary>

客户端用自定义 `--user-data-dir` 时认证文件不在默认路径；脚本会自动探测，运行时看打印的「认证文件: ...」；也可设 `WORKBUDDY_AUTH_FILE` 手动指定。若打印的路径仍是旧文件，先在客户端**退出再重新登录**。

</details>

<details>
<summary>日志出现 "invalid_grant: session revoked (http 401)"？</summary>

该 RT 会话已被服务端吊销，与 Docker / 面板无关。新版收到 401 会先明确打印 `[手机号] AT 已失效（HTTP 401）…`，并自动用 RT 续期重试一次；只有 RT 本身也被吊销时才会报 `RT 已失效（会话被服务端吊销）`。此时用**独立的空白配置目录**单独登录该账号一次，导出 `手机号:AT:RT` 后覆盖导入同手机号那一行即可；Windows 上可直接使用 [`scripts/workbuddy-isolated/`](scripts/workbuddy-isolated/README.md) 的独立窗口工具完成隔离登录和导出。

注意：导出后请关闭该隔离窗口并不要再打开它（不要点「退出登录」）；同一份会话若同时留在某个客户端里使用，客户端刷新令牌或退出时会把它吊销。同一账号的多条**独立登录**会话可以共存，不会互相顶掉。

</details>

<details>
<summary>积分到账却显示失败？</summary>

看日志：退出码 2 是「部分完成」（子项异常，积分已到账）；退出码 1 才是真失败。未开通 Buddy 的账号「旅行」会显示 `skipped（未开通 Buddy）`，不再算失败。

</details>

<details>
<summary>是否需要一直开机？</summary>

部署在服务器 / NAS 上即可由容器定时执行；机器关停期间错过的时段，在补跑窗口内恢复后会自动补跑一次。

</details>

<details>
<summary>是否需要同时配置四个平台？</summary>

不需要。只导入你要用的平台即可，未配置账号的平台会自动跳过。

</details>

<details>
<summary>端口被占用 / 容器一直 unhealthy？</summary>

端口占用：改 `.env` 的 `PANEL_PORT` 后 `docker compose up -d`。 unhealthy：`docker compose logs --tail=50` 查看，确认容器内 `8000` 端口未被占用、`PANEL_PASSWORD` 已设置。

</details>

---

<a id="a13"></a>

## 欢迎贡献

欢迎通过 [Issue](https://github.com/bingfengxiyang/checkindeck/issues) 和 [Pull Request](https://github.com/bingfengxiyang/checkindeck/pulls) 参与维护：

- 单个平台的改动尽量集中在对应目录；
- 提交 PR 时说明问题、改动、验证结果，并关联对应 Issue；
- **不要提交真实账号凭证、Token、AK/SK 或私有账号状态**。

希望支持更多平台签到 / 奖励活动，也欢迎提 Issue，附上平台名称、官方链接、签到入口及活动规则。

---

<a id="a14"></a>

## 致谢与 License

**本项目强烈感谢 [gdemoni/Daily-Auto](https://github.com/gdemoni/Daily-Auto) 项目及其作者**（GitHub: [gdemoni](https://github.com/gdemoni)）。CheckinDeck 的核心签到脚本、平台适配思路、凭据导出脚本均借鉴并改造自该项目；没有上游的开源工作，就没有这个自托管版本。上游采用 MIT 许可证，原文完整保留在 [`UPSTREAM-LICENSE.txt`](UPSTREAM-LICENSE.txt)。

本项目自身代码采用 MIT 许可证，见 [`LICENSE`](LICENSE)。上游签到脚本的版权归原作者所有；对上游的修改已在 [对上游脚本做的改动](#a8) 逐条列明。

> 免责声明：本项目仅供你管理**自己已授权**的账号使用。请遵守各平台的服务条款；不要用于批量注册、刷量、盗用他人账号或任何违反平台规则 / 法律的用途。作者不对使用本项目产生的账号封禁、积分变化或数据损失负责。
