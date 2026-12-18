# CheckinDeck · 多平台每日签到自托管面板

> 一个容器，跑在你自己的服务器 / NAS / 家用机器上：Web 面板录入账号、设置定时、Docker 内执行签到、令牌自动轮换与回写、日志在线查看。
>
> **不需要 GitHub 账号、不需要 Actions、不需要私有仓库、不需要付费服务。** 凭据只存在你自己的 Docker 数据卷里。

CheckinDeck 把 [gdemoni/Daily-Auto](https://github.com/gdemoni/Daily-Auto) 原本「靠 GitHub Actions + 私有仓库 Secrets 定时跑」的方案，改造成**完全自托管**的 Docker Compose 应用，并在上游脚本之上做了若干稳定性与可用性修补（见 [第 8 节](#8-对上游脚本做的改动)）。

---

## 目录

- [1. 功能特性](#1-功能特性)
- [2. 支持平台](#2-支持平台)
- [3. 目录结构](#3-目录结构)
- [4. 快速部署（Ubuntu / Debian）](#4-快速部署ubuntu--debian)
- [5. 获取凭据：Windows 导出脚本](#5-获取凭据windows-导出脚本)
- [6. 面板使用](#6-面板使用)
- [7. 数据持久化与备份](#7-数据持久化与备份)
- [8. 对上游脚本做的改动](#8-对上游脚本做的改动)
- [9. 验证清单](#9-验证清单)
- [10. 安全说明](#10-安全说明)
- [11. 常见问题排查](#11-常见问题排查)
- [12. 从源码构建 / 目录说明](#12-从源码构建--目录说明)
- [13. 致谢与许可](#13-致谢与许可)

---

## 1. 功能特性

| 特性 | 说明 |
| --- | --- |
| Web 控制台 | 密码登录，单页应用，四个平台卡片一目了然 |
| 凭据录入 | **粘贴导入**（兼容 Windows 导出脚本的输出）或**手动填写**；同账号自动覆盖，支持多账号 |
| 立即运行 | 单平台「立即运行」或顶部「立即运行全部」 |
| 运行记录 | 最近 200 条：时间、触发方式（手动 / 定时 / 补跑）、状态、耗时、退出码 |
| 在线日志 | 查看脚本完整输出；AT / RT / AK / SK 与 `::add-mask::` 内容统一脱敏为 `***` |
| 定时调度 | 容器内 APScheduler（Asia/Shanghai），每个平台可设置**多个时间点**互为兜底 |
| 漏跑补跑 | 容器停机 / 重启错过定时点后，在窗口内自动补跑一次 |
| 令牌轮换回写 | 运行前按配置生成状态文件 → 脚本续期 → 运行后把新 AT/RT 回写配置，重启不丢 |
| 状态分级 | `成功` / `部分完成`（核心签到成功、子项异常）/ `失败`，避免积分到账却误报失败 |
| 零外部依赖 | 只需 Docker，不需要 GitHub、数据库或反向代理（反代为可选安全加固） |

---

## 2. 支持平台

| 平台 | 凭据格式（面板粘贴） | Windows 脚本选取项 | 备注 |
| --- | --- | --- | --- |
| WorkBuddy | `手机号:AT:RT`（可多行 / JSON） | `[1]` → 首次配置 Secret | AT/RT 以 `eyJ` 开头；支持多账号 |
| Qoder CN | `手机号:AT:RT` | `[2] Qoder CN` | AT 以 `dt-` 开头、RT 以 `drt-` 开头 |
| TRAE CN | `UID:AT:RT:DeviceID:ReqSource` 或 JSON | `[3] TRAE CN` | ReqSource：`1`=TRAE CN，`2`=SOLO CN |
| 华为云码道 | `[{"ak":"...","sk":"..."}]` 或 `AK:SK` | `[4] Huawei CodeArts` | 支持多账号 |

> 每个平台的账号数量不限；导入时同一手机号 / UID / AK 会覆盖旧记录。

---

## 3. 目录结构

```text
checkindeck/
├── docker-compose.yml          # 服务定义（镜像 checkindeck/server:1.0.0，端口 8787:8000）
├── Dockerfile                  # python:3.11-slim，非 root 用户运行
├── requirements.txt            # Python 依赖（fastapi / uvicorn / apscheduler / pytz / requests）
├── .env.example                # 环境变量模板 → 复制为 .env
├── .dockerignore
├── .gitignore
├── LICENSE                     # 本项目 MIT 许可证
├── UPSTREAM-LICENSE.txt        # 上游 MIT 许可证原文（gdemoni/Daily-Auto）
├── README.md                   # 本文档
├── verify.sh                   # 部署后冒烟验证脚本（7 项检查）
├── scripts/
│   └── credentials-export.cmd  # Windows 凭据导出脚本（从客户端登录态解出 AT/RT）
└── app/
    ├── server.py               # FastAPI 路由 + 登录会话 + 调度器 + 补跑巡检
    ├── runner.py               # 构造环境变量 / 写读状态文件 / 执行脚本 / 日志脱敏
    ├── store.py                # config.json、runs.json 持久化
    ├── importer.py             # 粘贴内容解析与字段校验
    ├── static/index.html       # 单页控制台（原生 JS，无前端构建步骤）
    └── platforms/              # 上游签到脚本（仅做自托管最小补丁，见第 8 节）
        ├── workbuddy/
        ├── qoder-cn/
        ├── trae-cn/
        ├── codearts/
        └── UPSTREAM-LICENSE.txt
```

---

## 4. 快速部署（Ubuntu / Debian）

前置条件：

- 一台 Linux 服务器 / NAS / 常开的家用机器
- 已安装 Docker 与 Docker Compose 插件（`docker compose version` 能输出版本号）
- 开放一个端口（默认 8787）给本机或 reversed proxy 访问

```bash
# 1) 获取代码
git clone https://github.com/bingfengxiyang/checkindeck.git
cd checkindeck

# 2) 配置环境变量（重点：改密码）
cp .env.example .env
vi .env
#   PANEL_PORT=8787                 -> 宿主机映射端口，按需改
#   PANEL_PASSWORD=change-me-please -> 必须改成强密码
#   RUN_TIMEOUT=900                 -> 单平台一次运行最长秒数
#   CATCHUP_WINDOW_MINUTES=360      -> 漏跑补跑窗口（分钟），0 关闭
#   CATCHUP_SWEEP_SECONDS=300       -> 补跑巡检间隔（秒）

# 3) 构建并启动
docker compose up -d --build

# 4) 查看状态与日志
docker compose ps          # STATUS 应显示 (healthy)
docker compose logs --tail=50

# 5) 冒烟验证（7 项全部 PASS 即部署成功）
bash verify.sh http://127.0.0.1:8787 '你的面板密码'
```

浏览器打开 `http://<服务器IP>:8787`，输入 `PANEL_PASSWORD` 登录。

**公网服务器强烈建议**不要裸奔 8787：用 Nginx / Caddy 反代 + HTTPS，并叠加 IP 白名单或 Basic Auth；或只监听内网 / VPN。示例 Nginx 片段：

```nginx
location /checkindeck/ {
    proxy_pass http://127.0.0.1:8787/;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
}
```

常用运维命令：

```bash
docker compose restart                    # 重启（保留数据卷）
docker compose down                       # 停止并删除容器（保留数据卷）
docker compose down -v                    # 停止并删除数据卷（清空所有账号与记录，谨慎）
docker compose pull && up -d --build      # 重新构建镜像
docker exec -it checkindeck sh            # 进入容器排查
```

---

## 5. 获取凭据：Windows 导出脚本

仓库 `scripts/credentials-export.cmd` 是**脱敏后的凭据导出工具**：双击运行，按菜单选择平台，它从你本机已登录的客户端登录态里解出 AT/RT，打印成可直接粘贴到面板的一行文本。脚本本身不联网、不修改客户端登录状态。

### 5.1 运行方式

双击 `credentials-export.cmd`（或在 cmd 里执行），看到菜单：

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

> 如果双击窗口一闪而过，在文件所在目录打开 cmd，执行 `credentials-export.cmd` 再看报错；或 `cmd /k credentials-export.cmd` 保留窗口。

### 5.2 各平台前置要求

| 平台 | 前置要求 |
| --- | --- |
| WorkBuddy | 桌面客户端已登录。**若客户端用自定义 `--user-data-dir` 启动**（如 `E:\soft\codeBuddy\cli-data\app`），脚本会自动从运行中的 `WorkBuddy-app.exe` 命令行提取该目录，定位 `<父目录>\auth\workbuddy-desktop.info`；找不到时回退 `%LOCALAPPDATA%\CodeBuddyExtension\Data\Public\auth\`。也可用环境变量 `WORKBUDDY_AUTH_FILE` 手动指定。运行时会打印「认证文件: ...」确认路径 |
| Qoder CN | **必须安装 PowerShell 7.4+**（`pwsh`），且客户端已登录。原因：脚本使用 `AesGcm`，Windows 自带 PowerShell 5.1 的 .NET Framework 没有该类。安装：`winget install --id Microsoft.PowerShell --source winget -e`，装完重开终端再运行 |
| TRAE CN | 需安装 Git、Node.js 22+、npm（`where git` / `where node` / `where npm` 均要能找到） |
| 华为云码道 | 客户端已登录，脚本读取本地登录态导出 AK/SK |

### 5.3 输出与导入

选 `[1] WorkBuddy` → 再选输出用途（`1` 首次配置 Secret / `2` 维护 JSON），脚本会打印类似：

```text
认证文件: C:\...\auth\workbuddy-desktop.info
手机号:AT:RT
```

选 `[1]` 的 Secret 输出可直接复制到 GitHub Actions 的 Secret；本面板选 `[1]` 的 `手机号:AT:RT` 或 `[2]` 的 JSON 都能粘贴导入。

**重要：只导出你自己拥有、已获授权使用的账号凭据。** 不要把输出发给他人或提交到 Git 仓库。

---

## 6. 面板使用

### 6.1 配置账号

每个平台卡片点 **「管理账号」**，两种方式：

**方式 A：粘贴导入（推荐）** —— 把第 5 节脚本输出整段粘贴进来 → 点「解析」→ 确认解析条数 → 选择「追加 / 覆盖同账号」或「替换全部账号」→ 点「保存导入」。

**方式 B：手动添加** —— 弹窗下方按字段填写（手机号 / AT / RT / UID / DeviceID / AK / SK 等）→ 点「添加到账号」。

已保存账号以掩码显示（如 `eyJhbGci···ddyRT`），可单个删除；重新粘贴导入会覆盖同账号。解析阶段会校验手机号位数、Token 字符集、DeviceID 位数（12–20 位）、ReqSource（1/2）、重复账号等，格式不对会给出明确中文提示。

### 6.2 运行与查看日志

- 卡片 **「立即运行」**：只跑该平台；顶部 **「立即运行全部」**：依次触发有账号的平台
- 「运行记录」显示：时间、触发方式（手动 / 定时 / 补跑）、状态、耗时、退出码
- 「查看日志」显示脚本完整输出，令牌已脱敏
- 状态含义：
  - `成功`（退出码 0）：核心签到与子项全部正常
  - `部分完成`（退出码 2，橙色）：核心签到成功，但某个非核心子项（如旅行 / 抽奖）异常，日志顶部列出异常子项，**不影响已到账积分**
  - `失败`（退出码 1）：核心签到或账号处理失败

### 6.3 定时计划（北京时间 Asia/Shanghai）

| 平台 | 默认时间点 |
| --- | --- |
| WorkBuddy | 07:00、12:00、18:00、23:30 |
| Qoder CN | 08:05、20:05 |
| TRAE CN | 08:10、20:10 |
| 华为云码道 | 08:15、20:15 |

「设置」弹窗里可开关每个平台的定时；每个平台用**时间标签**管理时间点：选好时间后点「添加时间点」（或回车），点标签 `×` 移除。可添加任意多个时间点（如再加 `09:00`、`15:00` 做兜底），自动排序去重，保存后**立即重排调度，无需重启容器**。

同处可填 PushPlus Token（仅 WorkBuddy 的运行报告推送使用，留空关闭）。

**漏跑自动补跑**：

- 调度器每 `CATCHUP_SWEEP_SECONDS`（默认 300 秒）巡检一次，容器启动时也立即巡检一次
- 若某平台最近一个已到点的定时时段（如 09:00）之后**没有任何运行记录**（被并发锁跳过的不算），且当前时间距该时段不超过 `CATCHUP_WINDOW_MINUTES`（默认 360 分钟），自动以「补跑」触发一次，每个时段最多补一次
- 典型场景：09:00 容器正好停机 / 重启，或上一任务还在跑被并发锁跳过 → 恢复后自动补跑
- 该时段早于账号配置时间、或已有成功 / 失败运行记录时不补跑，避免误触发和反复重试
- 关闭补跑：`.env` 里设 `CATCHUP_WINDOW_MINUTES=0` 并重启容器

---

## 7. 数据持久化与备份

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

**令牌轮换流程**：运行前按 `config.json` 写出状态文件 → 脚本在容器内续期并把新 AT/RT 写入状态文件 → 运行结束后台板读回并写回 `config.json`。因此容器重启 / 重建（不删卷）不会丢续期结果。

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

---

## 8. 对上游脚本做的改动

上游脚本假设在 GitHub Actions 私有仓库里运行（会 `git add/commit/push` 回写状态、校验私有仓库环境变量）。CheckinDeck 只做**自托管最小适配**，业务逻辑未改：

| 文件 | 改动 |
| --- | --- |
| `app/platforms/workbuddy/daily.py` | 状态目录支持 `DAILY_STATE_DIR`（未设置时仍为仓库根）；`credit-report.json` 写到状态目录；`auto_refresh()` 仅在 AT 7 天内过期、距上次刷新超 10 天或无法解析 AT 时续期（新导入且 AT 充足时不强制刷新，避免轮换 RT 顶掉桌面端会话）；续期返回 `session revoked` / `invalid_grant` 时打印重新登录提示；`main_credits()` 退出码细化为 `0` 全成功 / `2` 核心成功但子项异常 / `1` 核心失败 |
| `app/platforms/workbuddy/credit_runtime.py` | `travel()` 先查 `/buddy/visible`，未开通 Buddy（`has_buddy=false` / `buddy_visible=false`）的账号直接 `skipped`，不再调用 depart 被业务拒绝；`data()` 异常信息带业务 `code` / `msg`；`run_cycle()` 区分 `ok` 与 `partial`，异常详情写入日志 |
| `app/platforms/qoder-cn/qoder_daily.py` | `persist_state()` 去掉 git 提交 / 推送，只做本地原子写文件；保留 `QODER_PRIVATE_REPO` 校验（运行器注入 `true`） |
| `app/platforms/trae-cn/daily.py` | `_save()` 去掉 git 回写，只做本地原子写文件；保留 `TRAE_PRIVATE_REPO` / `GITHUB_ACTIONS` 校验（运行器注入） |
| `app/platforms/codearts/daily.py` | 未改动 |

运行器按平台注入与上游工作流等价的环境变量：

- WorkBuddy：`WORKBUDDY_REFRESH_TOKEN=<手机号:AT:RT 多行>`，参数 `--credit-only --no-desktop`
- Qoder：`QODER_REFRESH_TOKEN`、`QODER_PRIVATE_REPO=true`
- TRAE：`TRAE_ACCOUNTS=<JSON 数组>`、`TRAE_PRIVATE_REPO=true`、`GITHUB_ACTIONS=true`
- 码道：`CODEARTS_ACCOUNTS=[{"ak","sk"},...]`

跟进上游更新：把上游 `platforms/` 覆盖到 `app/platforms/`，再按上表重新打补丁即可。上游 MIT 许可证原文见 `UPSTREAM-LICENSE.txt`。

---

## 9. 验证清单

已在 Windows Docker（Docker 29.x + Compose）实测：

1. 镜像构建成功，容器 `healthy`，`GET /api/health` 返回 `{"ok":true,...}`
2. 未登录访问 `/api/config` 返回 401；错误密码被拒；正确密码 Cookie 登录成功
3. 四个平台粘贴解析接口对导出脚本格式均解析成功，非法输入有明确报错
4. 假凭据触发四平台运行：脚本真实执行，得到预期认证失败（退出码 1），日志脱敏无令牌泄漏
5. 状态文件 `wb/qoder/trae_refresh_tokens.json` 生成并回读，配置不丢
6. 修改定时立即重排（10 个 job），把某平台调到下一分钟，到点自动触发（`trigger=schedule`）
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

## 10. 安全说明

- `.env` 中的 `PANEL_PASSWORD` 必须改成强密码；`.env` 已被 `.dockerignore` 排除，不会打进镜像，也已在 `.gitignore` 中忽略
- `config.json` 含真实 Token，位于数据卷内，容器内以非 root 用户（uid 1000）运行，文件权限 600
- 日志落盘前统一脱敏：账号里的 AT / RT / AK / SK 及脚本输出的 `::add-mask::xxx` 全部替换为 `***`
- **同一账号请只在一处使用刷新令牌**：WorkBuddy / Qoder / TRAE 续期会轮换 RT；若桌面客户端或 GitHub Actions 还拿旧 RT，可能一端失效（重新登录 / 重新导入即可）
- 用假凭据验证时脚本必然认证失败（状态「失败」、退出码 1），属预期；换真实凭据即可成功
- 不要把导出的凭据、`.env`、`config.json` 提交到 Git 或发给他人

---

## 11. 常见问题排查

| 现象 | 原因与处理 |
| --- | --- |
| 导出脚本双击闪退 | 在 cmd 里手动执行 `credentials-export.cmd` 看报错；或 `cmd /k credentials-export.cmd` 保留窗口 |
| `Qoder CN needs PowerShell 7.4 or newer.` | 本机只有 Windows PowerShell 5.1，没有 `pwsh`。安装 PowerShell 7.4+：`winget install --id Microsoft.PowerShell --source winget -e`，重开终端再运行 |
| WorkBuddy 导出仍是旧令牌 | 客户端用自定义 `--user-data-dir` 时认证文件不在默认路径；修补版脚本会自动探测，运行时看打印的「认证文件: ...」；也可设 `WORKBUDDY_AUTH_FILE` 手动指定。若打印的路径仍是旧文件，先在客户端**退出再重新登录** |
| `invalid_grant: session revoked (http 401)` | 该 RT 会话已被服务端吊销，与 Docker / 面板无关。在客户端重新登录 → 重新导出 → 覆盖导入。AT 距过期超过 7 天时面板不会主动续期 |
| 积分到账却显示失败 | 看日志：退出码 2 是「部分完成」（子项异常，积分已到账）；退出码 1 才是真失败。未开通 Buddy 的账号「旅行」会显示 `skipped（未开通 Buddy）`，不再算失败 |
| 端口被占用 | 改 `.env` 的 `PANEL_PORT` 后 `docker compose up -d` |
| 构建拉镜像 / 装依赖慢 | 给 Docker 配镜像加速或代理后重试 `docker compose build` |
| 想确认调度是否生效 | 卡片「下次」显示最近自动运行时间；临时把某平台调到下一分钟，观察运行记录出现「定时」触发后改回 |
| 容器一直 unhealthy | `docker compose logs --tail=50` 查看；确认面板端口 `8000` 在容器内未被占用、`PANEL_PASSWORD` 已设置 |

---

## 12. 从源码构建 / 目录说明

```bash
git clone https://github.com/bingfengxiyang/checkindeck.git
cd checkindeck
cp .env.example .env && vi .env       # 设置 PANEL_PASSWORD
docker compose up -d --build
bash verify.sh http://127.0.0.1:8787 '你的面板密码'
```

- 后端：Python 3.11 + FastAPI + Uvicorn，单进程 APScheduler 后台调度
- 前端：单文件原生 HTML/JS（`app/static/index.html`），无 Node 构建产物
- 运行器：`subprocess` 调用各平台 Python 脚本，注入环境变量、写状态文件、超时控制、日志脱敏
- 持久化：`store.py` 用 JSON 原子写入，无需数据库

---

## 13. 致谢与许可

**本项目强烈感谢 [gdemoni/Daily-Auto](https://github.com/gdemoni/Daily-Auto) 项目及其作者 L0NE-6（GitHub: gdemoni）**。CheckinDeck 的核心签到脚本、平台适配思路、凭据导出脚本均借鉴并改造自该项目；没有上游的开源工作，就没有这个自托管版本。上游项目采用 MIT 许可证，原文完整保留在 [`UPSTREAM-LICENSE.txt`](UPSTREAM-LICENSE.txt)。

本项目自身代码采用 MIT 许可证，见 [`LICENSE`](LICENSE)。上游签到脚本的版权归原作者所有；对上游的修改已在 [第 8 节](#8-对上游脚本做的改动) 逐条列明。

> 免责声明：本项目仅供你管理**自己已授权**的账号使用。请遵守各平台的服务条款；不要用于批量注册、刷量、盗用他人账号或任何违反平台规则 / 法律的用途。作者不对使用本项目产生的账号封禁、积分变化或数据损失负责。
