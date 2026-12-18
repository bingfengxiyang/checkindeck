"""CheckinDeck 自托管面板 - 配置与运行记录持久化."""
from __future__ import annotations

import copy
import json
import os
import re
import tempfile
import threading
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

TZ_CN = timezone(timedelta(hours=8))

PLATFORMS = ("workbuddy", "qoder", "trae", "codearts")
PLATFORM_LABELS = {
    "workbuddy": "WorkBuddy",
    "qoder": "Qoder CN",
    "trae": "TRAE CN",
    "codearts": "华为云码道",
}

DATA_DIR = Path(os.environ.get("DAILY_DATA_DIR", "/data")).resolve()
STATE_DIR = DATA_DIR / "state"
LOGS_DIR = DATA_DIR / "logs"
CONFIG_FILE = DATA_DIR / "config.json"
RUNS_FILE = DATA_DIR / "runs.json"

DEFAULT_SCHEDULE = {
    "workbuddy": {"enabled": True, "times": ["07:00", "12:00", "18:00", "23:30"]},
    "qoder": {"enabled": True, "times": ["08:05", "20:05"]},
    "trae": {"enabled": True, "times": ["08:10", "20:10"]},
    "codearts": {"enabled": True, "times": ["08:15", "20:15"]},
}

TIME_RE = re.compile(r"^([01]\d|2[0-3]):([0-5]\d)$")


def now_cn() -> datetime:
    return datetime.now(TZ_CN)


def iso_now() -> str:
    return now_cn().isoformat(timespec="seconds")


def ensure_dirs() -> None:
    for d in (DATA_DIR, STATE_DIR, LOGS_DIR):
        d.mkdir(parents=True, exist_ok=True)


def normalize_times(times) -> list[str]:
    """把 ['07:00', ...] 或 '07:00, 12:00' 规范化为去重排序的 HH:MM 列表."""
    if isinstance(times, str):
        times = re.split(r"[,，;；\s]+", times.strip())
    out: list[str] = []
    if isinstance(times, (list, tuple)):
        for item in times:
            if not isinstance(item, str):
                continue
            t = item.strip().replace("：", ":")
            if len(t) == 4 and t[1] == ":":
                t = "0" + t
            if TIME_RE.match(t) and t not in out:
                out.append(t)
    return sorted(out)


def default_config() -> dict:
    return {
        "pushplus_token": "",
        "schedule": {
            p: {"enabled": DEFAULT_SCHEDULE[p]["enabled"], "times": list(DEFAULT_SCHEDULE[p]["times"])}
            for p in PLATFORMS
        },
        "accounts": {p: [] for p in PLATFORMS},
        # 各平台最近一次配置账号的时间，用于判断某个定时点是否早于账号配置（避免首次导入就补跑）
        "accounts_since": {p: "" for p in PLATFORMS},
    }


def _atomic_write_json(path: Path, data, mode: int = 0o600) -> None:
    ensure_dirs()
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=str(path.parent), prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            try:
                os.unlink(tmp)
            except OSError:
                pass


class ConfigStore:
    def __init__(self) -> None:
        self._lock = threading.RLock()
        ensure_dirs()
        self._data = self._load()

    def _load(self) -> dict:
        cfg = default_config()
        if not CONFIG_FILE.exists():
            return cfg
        try:
            raw = json.loads(CONFIG_FILE.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return cfg
        if not isinstance(raw, dict):
            return cfg
        if isinstance(raw.get("pushplus_token"), str):
            cfg["pushplus_token"] = raw["pushplus_token"]
        schedule = raw.get("schedule")
        if isinstance(schedule, dict):
            for p in PLATFORMS:
                item = schedule.get(p)
                if isinstance(item, dict):
                    cfg["schedule"][p] = {
                        "enabled": bool(item.get("enabled", True)),
                        "times": normalize_times(item.get("times")),
                    }
        accounts = raw.get("accounts")
        if isinstance(accounts, dict):
            for p in PLATFORMS:
                accs = accounts.get(p)
                if isinstance(accs, list):
                    cfg["accounts"][p] = [a for a in accs if isinstance(a, dict)]
        since = raw.get("accounts_since")
        if isinstance(since, dict):
            for p in PLATFORMS:
                if isinstance(since.get(p), str):
                    cfg["accounts_since"][p] = since[p]
        return cfg

    def _save(self) -> None:
        _atomic_write_json(CONFIG_FILE, self._data)

    def snapshot(self) -> dict:
        with self._lock:
            return copy.deepcopy(self._data)

    def replace(self, cfg: dict) -> None:
        with self._lock:
            self._data = cfg
            self._save()

    def set_accounts(self, platform: str, accounts: list[dict]) -> None:
        with self._lock:
            self._data["accounts"][platform] = accounts
            self._data.setdefault("accounts_since", {})[platform] = iso_now() if accounts else ""
            self._save()


class RunStore:
    MAX_RUNS = 200

    def __init__(self) -> None:
        self._lock = threading.RLock()
        ensure_dirs()
        self._runs = self._load()

    def _load(self) -> list[dict]:
        if not RUNS_FILE.exists():
            return []
        try:
            raw = json.loads(RUNS_FILE.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return []
        return [r for r in raw if isinstance(r, dict)] if isinstance(raw, list) else []

    def _save(self) -> None:
        _atomic_write_json(RUNS_FILE, self._runs)

    def create(self, platform: str, trigger: str) -> dict:
        run = {
            "id": uuid.uuid4().hex[:12],
            "platform": platform,
            "trigger": trigger,
            "status": "running",
            "exit_code": None,
            "started_at": iso_now(),
            "finished_at": None,
            "duration_ms": None,
            "log_file": None,
            "summary": "运行中…",
        }
        run["log_file"] = run["id"] + ".log"
        with self._lock:
            self._runs.insert(0, run)
            if len(self._runs) > self.MAX_RUNS:
                del self._runs[self.MAX_RUNS:]
            self._save()
            return dict(run)

    def update(self, run_id: str, **fields) -> None:
        with self._lock:
            for run in self._runs:
                if run.get("id") == run_id:
                    run.update(fields)
                    break
            self._save()

    def get(self, run_id: str) -> dict | None:
        with self._lock:
            for run in self._runs:
                if run.get("id") == run_id:
                    return dict(run)
        return None

    def list(self, platform: str | None = None, limit: int = 50) -> list[dict]:
        with self._lock:
            items = [dict(r) for r in self._runs]
        if platform:
            items = [r for r in items if r.get("platform") == platform]
        return items[:limit]


CONFIG = ConfigStore()
RUNS = RunStore()
