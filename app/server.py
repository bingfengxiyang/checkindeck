"""CheckinDeck 自托管面板 - Web 服务 + 定时调度."""
from __future__ import annotations

import asyncio
import hashlib
import hmac
import os
from contextlib import asynccontextmanager
from datetime import datetime, timedelta
from pathlib import Path

import pytz
from apscheduler.schedulers.background import BackgroundScheduler
from apscheduler.triggers.cron import CronTrigger
from apscheduler.triggers.interval import IntervalTrigger
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse, Response

import importer
import runner
from store import (
    CONFIG,
    PLATFORMS,
    PLATFORM_LABELS,
    RUNS,
    STATE_DIR,
    TZ_CN,
    iso_now,
    normalize_times,
)

APP_DIR = Path(__file__).resolve().parent
INDEX_HTML = APP_DIR / "static" / "index.html"

TZ_NAME = "Asia/Shanghai"
TZ = pytz.timezone(TZ_NAME)
PASSWORD = os.environ.get("PANEL_PASSWORD") or "change-me-please"
# 漏跑补跑窗口（分钟）：容器在定时点停机、或定时点与正在运行的任务冲突被跳过后，
# 在该窗口内启动/巡检发现最近一个定时段没有任何运行记录，就自动补跑一次。0 表示关闭。
CATCHUP_WINDOW_MIN = int(os.environ.get("CATCHUP_WINDOW_MINUTES", "360"))
CATCHUP_SWEEP_SEC = int(os.environ.get("CATCHUP_SWEEP_SECONDS", "300"))
SECRET = hashlib.sha256(("checkindeck-panel|" + PASSWORD).encode("utf-8")).digest()
SESSION_TOKEN = hmac.new(SECRET, b"panel-session-v1", hashlib.sha256).hexdigest()
COOKIE_NAME = "da_session"

scheduler = BackgroundScheduler(timezone=TZ)


def _job_run(platform: str) -> None:
    try:
        runner.start_run(platform, "schedule")
    except Exception:  # noqa: BLE001
        pass


def _slot_time(now: datetime, day_offset: int, time_text: str) -> datetime:
    hour, minute = (int(x) for x in time_text.split(":"))
    base = (now + timedelta(days=day_offset)).replace(hour=hour, minute=minute, second=0, microsecond=0)
    return base


def catch_up_missed() -> list[str]:
    """补跑漏掉的定时时段：只看最近一个 <= 当前时间且在窗口内的 slot，且该 slot 之后没有任何运行记录（skipped 不算）。"""
    if CATCHUP_WINDOW_MIN <= 0:
        return []
    now = datetime.now(TZ)
    window = timedelta(minutes=CATCHUP_WINDOW_MIN)
    cfg = CONFIG.snapshot()
    started: list[str] = []
    for platform in PLATFORMS:
        sched = cfg["schedule"].get(platform) or {}
        if not sched.get("enabled", True) or not cfg["accounts"].get(platform):
            continue
        if runner.is_running(platform):
            continue
        slots: list[datetime] = []
        for day_offset in (-1, 0):
            for t in sched.get("times", []):
                try:
                    slots.append(_slot_time(now, day_offset, t))
                except ValueError:
                    continue
        last_slot = max((s for s in slots if s <= now), default=None)
        if last_slot is None or (now - last_slot) > window:
            continue
        slot_iso = last_slot.isoformat(timespec="seconds")
        since = (cfg.get("accounts_since") or {}).get(platform) or ""
        if since and since > slot_iso:
            continue  # 这个定时点早于账号配置时间，不属于漏跑
        covered = any(
            r.get("status") != "skipped" and str(r.get("started_at") or "") >= slot_iso
            for r in RUNS.list(platform=platform, limit=200)
        )
        if covered:
            continue
        try:
            runner.start_run(platform, "catchup")
            started.append(platform)
        except Exception:  # noqa: BLE001
            continue
    return started


def _job_catchup() -> None:
    try:
        catch_up_missed()
    except Exception:  # noqa: BLE001
        pass


def reschedule() -> None:
    for job in list(scheduler.get_jobs()):
        if job.id == "catchup-sweep":
            continue
        job.remove()
    if not scheduler.running:
        return
    cfg = CONFIG.snapshot()
    for platform in PLATFORMS:
        sched = cfg["schedule"].get(platform) or {}
        if not sched.get("enabled", True):
            continue
        for t in sched.get("times", []):
            try:
                hour, minute = (int(x) for x in t.split(":"))
            except ValueError:
                continue
            scheduler.add_job(
                _job_run,
                CronTrigger(hour=hour, minute=minute, timezone=TZ),
                args=[platform],
                id=f"{platform}@{t}",
                replace_existing=True,
                coalesce=True,
                max_instances=1,
                misfire_grace_time=3600,
            )
    if CATCHUP_WINDOW_MIN > 0 and CATCHUP_SWEEP_SEC > 0:
        scheduler.add_job(
            _job_catchup,
            IntervalTrigger(seconds=CATCHUP_SWEEP_SEC, timezone=TZ),
            id="catchup-sweep",
            replace_existing=True,
            coalesce=True,
            max_instances=1,
        )


@asynccontextmanager
async def lifespan(_app: FastAPI):
    scheduler.start()
    reschedule()
    try:
        catch_up_missed()
    except Exception:  # noqa: BLE001
        pass
    try:
        yield
    finally:
        scheduler.shutdown(wait=False)


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


@app.middleware("http")
async def auth_guard(request: Request, call_next):
    path = request.url.path
    if path.startswith("/api/") and path not in ("/api/login", "/api/health"):
        cookie = request.cookies.get(COOKIE_NAME, "")
        if not hmac.compare_digest(cookie, SESSION_TOKEN):
            return JSONResponse({"detail": "未登录或会话已过期"}, status_code=401)
    response = await call_next(request)
    if path == "/" or path.startswith("/api/"):
        response.headers["Cache-Control"] = "no-store"
    return response


async def _json(request: Request) -> dict:
    try:
        body = await request.json()
    except Exception:  # noqa: BLE001
        raise HTTPException(400, "请求体不是合法 JSON") from None
    if not isinstance(body, dict):
        raise HTTPException(400, "请求体必须是 JSON 对象")
    return body


# ------------------------------------------------------------------ pages
@app.get("/")
def index():
    return FileResponse(INDEX_HTML)


@app.get("/favicon.ico")
def favicon():
    return Response(status_code=204)


@app.get("/api/health")
def health():
    return {"ok": True, "time": iso_now()}


# ------------------------------------------------------------------- auth
@app.post("/api/login")
async def login(request: Request):
    body = await _json(request)
    password = str(body.get("password") or "")
    if not hmac.compare_digest(password.encode("utf-8"), PASSWORD.encode("utf-8")):
        await asyncio.sleep(0.6)
        raise HTTPException(401, "面板密码错误")
    resp = JSONResponse({"ok": True})
    resp.set_cookie(
        COOKIE_NAME, SESSION_TOKEN, max_age=30 * 86400,
        httponly=True, samesite="lax", path="/",
    )
    return resp


@app.post("/api/logout")
def logout():
    resp = JSONResponse({"ok": True})
    resp.delete_cookie(COOKIE_NAME, path="/")
    return resp


# ----------------------------------------------------------------- config
@app.get("/api/config")
def get_config():
    cfg = CONFIG.snapshot()
    return {
        "accounts": cfg["accounts"],
        "schedule": cfg["schedule"],
        "pushplus_token": cfg["pushplus_token"],
        "platforms": [{"id": p, "label": PLATFORM_LABELS[p]} for p in PLATFORMS],
        "timezone": TZ_NAME,
        "run_timeout": runner.RUN_TIMEOUT,
        "catchup_window_minutes": CATCHUP_WINDOW_MIN,
    }


@app.get("/api/overview")
def get_overview():
    cfg = CONFIG.snapshot()
    runs = RUNS.list(limit=200)
    last_by: dict[str, dict] = {}
    for run in runs:
        last_by.setdefault(run["platform"], run)
    jobs_by: dict[str, list[dict]] = {}
    if scheduler.running:
        for job in scheduler.get_jobs():
            platform = job.args[0] if job.args else None
            if platform not in PLATFORMS:
                continue
            time_label = job.id.split("@", 1)[1] if "@" in job.id else ""
            jobs_by.setdefault(platform, []).append({
                "time": time_label,
                "next_run": job.next_run_time.isoformat(timespec="seconds") if job.next_run_time else None,
            })
    platforms: dict[str, dict] = {}
    for p in PLATFORMS:
        state_info: dict = {"exists": False}
        fname = runner.PLATFORM_SPEC[p]["state_file"]
        if fname:
            fp = STATE_DIR / fname
            if fp.exists():
                st = fp.stat()
                state_info = {
                    "exists": True,
                    "file": fname,
                    "size": st.st_size,
                    "mtime": datetime.fromtimestamp(st.st_mtime, TZ_CN).isoformat(timespec="seconds"),
                }
        platforms[p] = {
            "id": p,
            "label": PLATFORM_LABELS[p],
            "account_count": len(cfg["accounts"].get(p, [])),
            "schedule": cfg["schedule"].get(p, {"enabled": False, "times": []}),
            "jobs": sorted(jobs_by.get(p, []), key=lambda j: j["time"]),
            "last_run": last_by.get(p),
            "state": state_info,
            "running": runner.is_running(p),
        }
    return {
        "platforms": platforms,
        "server_time": iso_now(),
        "scheduler_running": scheduler.running,
    }


@app.put("/api/accounts/{platform}")
async def save_accounts(platform: str, request: Request):
    if platform not in PLATFORMS:
        raise HTTPException(404, "未知平台")
    body = await _json(request)
    raw = body.get("accounts")
    if not isinstance(raw, list):
        raise HTTPException(400, "accounts 必须是数组")
    normalized: list[dict] = []
    errors: list[str] = []
    for i, item in enumerate(raw, 1):
        try:
            normalized.append(importer.normalize_account(platform, item))
        except ValueError as exc:
            errors.append(f"第 {i} 个账号：{exc}")
    if errors:
        raise HTTPException(400, "；".join(errors))
    CONFIG.set_accounts(platform, normalized)
    return {"ok": True, "accounts": normalized}


@app.post("/api/parse/{platform}")
async def parse_accounts(platform: str, request: Request):
    if platform not in PLATFORMS:
        raise HTTPException(404, "未知平台")
    body = await _json(request)
    text = body.get("text")
    if not isinstance(text, str) or not text.strip():
        raise HTTPException(400, "请粘贴需要解析的内容")
    try:
        accounts, warnings = importer.parse_accounts(platform, text)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from None
    return {"accounts": accounts, "warnings": warnings}


# ------------------------------------------------------------------- runs
@app.post("/api/run/{platform}")
def run_platform(platform: str):
    if platform not in PLATFORMS:
        raise HTTPException(404, "未知平台")
    cfg = CONFIG.snapshot()
    if not cfg["accounts"].get(platform):
        raise HTTPException(400, f"{PLATFORM_LABELS[platform]} 尚未配置账号")
    run = runner.start_run(platform, "manual")
    return {"run": run}


@app.post("/api/run-all")
def run_all():
    cfg = CONFIG.snapshot()
    started: list[dict] = []
    skipped: list[str] = []
    for p in PLATFORMS:
        if cfg["accounts"].get(p):
            started.append(runner.start_run(p, "manual"))
        else:
            skipped.append(PLATFORM_LABELS[p])
    if not started:
        raise HTTPException(400, "所有平台都还没有配置账号")
    return {"runs": started, "skipped": skipped}


@app.get("/api/runs")
def list_runs(platform: str | None = None, limit: int = 50):
    if platform and platform not in PLATFORMS:
        raise HTTPException(404, "未知平台")
    limit = max(1, min(int(limit), 200))
    return {"runs": RUNS.list(platform=platform, limit=limit)}


@app.get("/api/runs/{run_id}")
def get_run(run_id: str):
    run = RUNS.get(run_id)
    if not run:
        raise HTTPException(404, "运行记录不存在")
    return {"run": run, "log": runner.read_log(run_id)}


# --------------------------------------------------------------- settings
@app.put("/api/settings")
async def save_settings(request: Request):
    body = await _json(request)
    cfg = CONFIG.snapshot()
    if "pushplus_token" in body:
        token = body.get("pushplus_token")
        if not isinstance(token, str):
            raise HTTPException(400, "PushPlus Token 必须是字符串")
        cfg["pushplus_token"] = token.strip()
    schedule = body.get("schedule")
    if schedule is not None:
        if not isinstance(schedule, dict):
            raise HTTPException(400, "schedule 必须是对象")
        for platform, item in schedule.items():
            if platform not in PLATFORMS:
                raise HTTPException(400, f"未知平台：{platform}")
            if not isinstance(item, dict):
                raise HTTPException(400, "schedule 配置格式错误")
            enabled = bool(item.get("enabled", cfg["schedule"][platform].get("enabled", True)))
            raw_times = item.get("times", cfg["schedule"][platform].get("times", []))
            times = normalize_times(raw_times)
            if enabled and not times:
                raise HTTPException(400, f"{PLATFORM_LABELS[platform]} 启用定时时至少需要一个 HH:MM 时间")
            cfg["schedule"][platform] = {"enabled": enabled, "times": times}
    CONFIG.replace(cfg)
    reschedule()
    return {"ok": True, "schedule": cfg["schedule"], "pushplus_token": cfg["pushplus_token"]}


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host="0.0.0.0", port=int(os.environ.get("PANEL_PORT", "8000")))
