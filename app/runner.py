"""CheckinDeck 自托管面板 - 平台脚本运行器."""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

from store import (
    CONFIG,
    LOGS_DIR,
    PLATFORMS,
    PLATFORM_LABELS,
    RUNS,
    STATE_DIR,
    iso_now,
)

APP_DIR = Path(__file__).resolve().parent
SCRIPTS_DIR = APP_DIR / "platforms"
RUN_TIMEOUT = int(os.environ.get("RUN_TIMEOUT", "900"))

PLATFORM_SPEC = {
    "workbuddy": {
        "script": "workbuddy/daily.py",
        "args": ["--credit-only", "--no-desktop"],
        "state_file": "wb_refresh_tokens.json",
    },
    "qoder": {
        "script": "qoder-cn/qoder_daily.py",
        "args": [],
        "state_file": "qoder_refresh_tokens.json",
    },
    "trae": {
        "script": "trae-cn/daily.py",
        "args": [],
        "state_file": "trae_refresh_tokens.json",
    },
    "codearts": {
        "script": "codearts/daily.py",
        "args": [],
        "state_file": None,
    },
}

_locks = {p: threading.Lock() for p in PLATFORMS}


def is_running(platform: str) -> bool:
    lock = _locks.get(platform)
    return bool(lock and lock.locked())


def _write_json(path: Path, data, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def _write_state(platform: str, accounts: list[dict]) -> None:
    if platform == "workbuddy":
        store = {}
        for a in accounts:
            entry = {"refresh_token": a.get("refresh_token", ""), "access_token": a.get("access_token", "")}
            if a.get("updated"):
                entry["updated"] = a["updated"]
            store[a["phone"]] = entry
        _write_json(STATE_DIR / "wb_refresh_tokens.json", store, 0o600)
        # 旧 AT 缓存文件删除，让脚本按 store 最新令牌重建
        try:
            (STATE_DIR / "WORKBUDDY_ACCESS_TOKEN.txt").unlink()
        except OSError:
            pass
    elif platform == "qoder":
        store = {}
        for a in accounts:
            entry = {"access_token": a.get("access_token", ""), "refresh_token": a.get("refresh_token", "")}
            if isinstance(a.get("expires"), (int, float)):
                entry["expires"] = int(a["expires"])
            store[a["phone"]] = entry
        _write_json(STATE_DIR / "qoder_refresh_tokens.json", store, 0o600)
    elif platform == "trae":
        _write_json(STATE_DIR / "trae_refresh_tokens.json", accounts, 0o600)


def _sync_from_state(platform: str) -> None:
    spec = PLATFORM_SPEC[platform]
    fname = spec["state_file"]
    if not fname:
        return
    path = STATE_DIR / fname
    if not path.exists():
        return
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return
    accounts = CONFIG.snapshot()["accounts"].get(platform, [])
    if platform in ("workbuddy", "qoder"):
        if not isinstance(data, dict) or not data:
            return
        by_key = {a.get("phone"): a for a in accounts}
        merged: list[dict] = []
        for phone, ent in data.items():
            if not isinstance(ent, dict):
                continue
            base = dict(by_key.get(phone, {}))
            base["phone"] = phone
            for key in ("access_token", "refresh_token", "updated", "expires"):
                if key in ent:
                    base[key] = ent[key]
            merged.append(base)
        seen = {a.get("phone") for a in merged}
        merged.extend(a for a in accounts if a.get("phone") not in seen)
        CONFIG.set_accounts(platform, merged)
    elif platform == "trae":
        if not isinstance(data, list) or not data:
            return
        norm = [item for item in data if isinstance(item, dict)]
        if norm:
            CONFIG.set_accounts(platform, norm)


def _collect_secrets(accounts: list[dict]) -> list[str]:
    keys = ("access_token", "refresh_token", "accessToken", "refreshToken", "ak", "sk")
    values: list[str] = []
    for acc in accounts:
        for key in keys:
            v = acc.get(key)
            if isinstance(v, str) and len(v) >= 6:
                values.append(v)
    return values


def _sanitize(text: str, secrets: list[str]) -> str:
    for value in sorted(set(secrets), key=len, reverse=True):
        if value:
            text = text.replace(value, "***")
    text = re.sub(r"::add-mask::(\S+)", r"::add-mask::***", text)
    return text


def _build_env(platform: str, cfg: dict) -> dict:
    env = os.environ.copy()
    env["DAILY_STATE_DIR"] = str(STATE_DIR)
    env["PYTHONIOENCODING"] = "utf-8"
    env["PYTHONUNBUFFERED"] = "1"
    env.setdefault("LANG", "C.UTF-8")
    push = (cfg.get("pushplus_token") or "").strip()
    if push:
        env["PUSHPLUS_TOKEN"] = push
    else:
        env.pop("PUSHPLUS_TOKEN", None)
    accounts = cfg["accounts"].get(platform) or []
    if platform == "workbuddy":
        env["WORKBUDDY_REFRESH_TOKEN"] = "\n".join(
            f'{a["phone"]}:{a["access_token"]}:{a["refresh_token"]}' for a in accounts
        )
    elif platform == "qoder":
        env["QODER_REFRESH_TOKEN"] = "\n".join(
            f'{a["phone"]}:{a["access_token"]}:{a["refresh_token"]}' for a in accounts
        )
        env["QODER_PRIVATE_REPO"] = "true"
        env["GITHUB_REF_NAME"] = "main"
    elif platform == "trae":
        env["TRAE_ACCOUNTS"] = json.dumps(accounts, ensure_ascii=False)
        env["TRAE_PRIVATE_REPO"] = "true"
        env["GITHUB_ACTIONS"] = "true"
        env["GITHUB_REF_NAME"] = "main"
        env["GITHUB_REF"] = "refs/heads/main"
    elif platform == "codearts":
        env["CODEARTS_ACCOUNTS"] = json.dumps(
            [{"ak": a["ak"], "sk": a["sk"]} for a in accounts], ensure_ascii=False
        )
    return env


def start_run(platform: str, trigger: str = "manual") -> dict:
    if platform not in PLATFORMS:
        raise ValueError("未知平台")
    run = RUNS.create(platform, trigger)
    thread = threading.Thread(target=_execute, args=(run["id"], platform, trigger), daemon=True)
    thread.start()
    return run


def _write_log(run_id: str, text: str) -> None:
    LOGS_DIR.mkdir(parents=True, exist_ok=True)
    target = LOGS_DIR / f"{run_id}.log"
    tmp = target.with_name(target.name + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, target)


def _finish(run_id: str, status: str, code, summary: str, lines: list[str],
            started: float, secrets: list[str] | None = None) -> None:
    duration_ms = int((time.time() - started) * 1000)
    text = "\n".join(str(x) for x in lines)
    if secrets:
        text = _sanitize(text, secrets)
    text += (
        f"\n[{iso_now()}] 结束 status={status} exit_code={code} "
        f"duration={duration_ms / 1000:.1f}s\n"
    )
    _write_log(run_id, text)
    RUNS.update(
        run_id,
        status=status,
        exit_code=code,
        finished_at=iso_now(),
        duration_ms=duration_ms,
        summary=summary,
    )


def _execute(run_id: str, platform: str, trigger: str) -> None:
    lock = _locks[platform]
    if not lock.acquire(blocking=False):
        _write_log(run_id, "该平台已有正在运行的任务，本次跳过。\n")
        RUNS.update(
            run_id,
            status="skipped",
            finished_at=iso_now(),
            duration_ms=0,
            summary="已有运行中的任务，已跳过",
        )
        return
    started = time.time()
    try:
        cfg = CONFIG.snapshot()
        accounts = cfg["accounts"].get(platform) or []
        lines: list[str] = []

        def log(msg: str = "") -> None:
            lines.append(msg)

        log(f"[{iso_now()}] CheckinDeck 运行开始 platform={platform} trigger={trigger} accounts={len(accounts)}")
        if not accounts:
            log("未配置账号，已跳过本次运行。")
            _finish(run_id, "skipped", None, "未配置账号，已跳过", lines, started)
            return
        spec = PLATFORM_SPEC[platform]
        script = SCRIPTS_DIR / spec["script"]
        if not script.exists():
            log(f"找不到脚本文件: {script}")
            _finish(run_id, "failed", None, "找不到平台脚本文件", lines, started)
            return
        try:
            _write_state(platform, accounts)
        except Exception as exc:  # noqa: BLE001
            log(f"写入状态文件失败: {exc}")
            _finish(run_id, "failed", None, f"写入状态文件失败: {exc}", lines, started)
            return
        env = _build_env(platform, cfg)
        secrets = _collect_secrets(accounts)
        rel_script = "platforms/" + spec["script"]
        log("命令: python3 " + " ".join([rel_script, *spec["args"]]))
        log("-" * 64)
        status, code, summary = "failed", None, ""
        out = ""
        try:
            proc = subprocess.run(
                [sys.executable, str(script), *spec["args"]],
                cwd=str(STATE_DIR),
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                timeout=RUN_TIMEOUT,
            )
            code = proc.returncode
            out = proc.stdout.decode("utf-8", errors="replace") if proc.stdout else ""
            if code == 0:
                status = "success"
                summary = "运行成功"
            elif code == 2:
                status = "partial"
                m = re.search(r"^\[WARN\] 部分子任务异常:\s*(.+)$", out, re.M)
                ops = m.group(1).strip() if m else ""
                summary = "部分完成（核心签到成功" + ("；子任务异常：" + ops if ops else "") + "）"
            else:
                status = "failed"
                summary = f"运行失败（退出码 {code}）"
        except subprocess.TimeoutExpired as exc:
            raw = exc.stdout or b""
            out = raw.decode("utf-8", errors="replace") if isinstance(raw, bytes) else str(raw)
            status, summary = "timeout", f"运行超时（超过 {RUN_TIMEOUT}s）"
        except Exception as exc:  # noqa: BLE001
            out = ""
            log(f"启动脚本失败: {exc}")
            status, summary = "failed", f"启动失败: {exc}"
        if out.strip():
            lines.append(out.rstrip("\n"))
        log("-" * 64)
        try:
            _sync_from_state(platform)
        except Exception as exc:  # noqa: BLE001
            log(f"同步状态文件失败: {exc}")
        _finish(run_id, status, code, summary, lines, started, secrets)
    finally:
        lock.release()


def read_log(run_id: str, limit: int = 262144) -> str:
    path = LOGS_DIR / f"{run_id}.log"
    if not path.exists():
        return ""
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""
    return text[-limit:] if len(text) > limit else text
