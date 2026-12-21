"""Credit-only automation. Remote task text is data, never executable code."""
from datetime import datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation
import uuid

BASE = "https://www.workbuddy.cn"
BEIJING = timezone(timedelta(hours=8))


def number(value):
    if value is None or isinstance(value, bool):
        return None
    try:
        result = Decimal(str(value))
        return result if result.is_finite() else None
    except (InvalidOperation, ValueError):
        return None


def display(value):
    value = number(value)
    if value is None:
        return "未知"
    text = format(value, "f")
    return text.rstrip("0").rstrip(".") if "." in text else text


class TokenExpired(RuntimeError):
    """AT 已失效（HTTP 401），且无法通过 RT 自动续期。"""


def _auth_error(session, detail):
    label = getattr(session, "wb_label", "")
    message = ("账号 %s " % label if label else "") + detail
    session.wb_auth_error = message
    return TokenExpired(message)


def api(session, path, payload=None):
    cached = getattr(session, "wb_auth_error", None)
    if cached:
        raise TokenExpired(cached)

    def send():
        if payload is None:
            return session.get(BASE + path, timeout=25)
        return session.post(BASE + path, json=payload, timeout=25)

    response = send()
    if response.status_code == 401:
        renew = getattr(session, "wb_renew", None)
        if not callable(renew):
            raise _auth_error(session, "AT 已失效（HTTP 401），未提供 RT 自动续期，请重新登录并导入账号")
        try:
            new_token = renew()
        except Exception as exc:
            detail = " ".join(str(exc).split())[:160] or type(exc).__name__
            raise _auth_error(session, "AT 已失效（HTTP 401），RT 自动续期失败：%s" % detail) from exc
        if not isinstance(new_token, str) or not new_token:
            raise _auth_error(session, "AT 已失效（HTTP 401），RT 自动续期未返回新 AT")
        session.headers["Authorization"] = "Bearer " + new_token
        response = send()
        if response.status_code == 401:
            raise _auth_error(session, "AT 已失效（HTTP 401），RT 自动续期后仍被拒绝，请重新登录并导入账号")
    try:
        result = response.json()
    except ValueError as exc:
        # 401/5xx 等网关错误页可能直接返回 HTML，明确报状态码而不是 JSONDecodeError。
        raise RuntimeError("服务返回非 JSON 响应（HTTP %s）" % response.status_code) from exc
    if not isinstance(result, dict):
        raise ValueError("invalid response")
    # The service also uses HTTP 400/403/409 for expected business outcomes,
    # including already checked-in, already redeemed and insufficient streak.
    if response.status_code not in (400, 403, 409) or result.get("code") in (None, 0, 200):
        response.raise_for_status()
    return result


def data(result):
    code = result.get("code")
    if code not in (0, 200, None):
        message = " ".join(str(result.get("msg", "")).split())[:80]
        raise ValueError("service rejected request (code=%s%s)" % (
            code, ", msg=" + message if message else ""))
    value = result.get("data")
    if not isinstance(value, dict):
        raise ValueError("missing response data")
    return value


def balance(session):
    """Missing/invalid capacities remain unknown; do not silently turn them into zero."""
    try:
        result = data(api(session, "/billing/meter/get-user-resource-summary", {}))
        packages = result.get("Packages")
        if not isinstance(packages, list) or not packages:
            raise ValueError("missing packages")
        rows = []
        for package in packages:
            if not isinstance(package, dict):
                raise ValueError("invalid package")
            if package.get("CapacityUnit", "credits") != "credits":
                continue
            row = {}
            for field, key in (("CycleRemainCapacity", "remaining"), ("CycleTotalCapacity", "total"), ("CycleUsedCapacity", "used")):
                row[key] = display(package.get(field))
            rows.append(row)
        remaining = [number(row["remaining"]) for row in rows]
        if not rows or any(v is None for v in remaining):
            raise ValueError("missing or invalid remaining capacity")
        total = sum(remaining, Decimal(0))
        return {"at": datetime.now(BEIJING).isoformat(), "remaining": display(total), "packages": rows}
    except Exception as exc:
        detail = " ".join(str(exc).split())[:160]
        return {"at": datetime.now(BEIJING).isoformat(), "remaining": "未知", "packages": [], "error": "余额查询失败", "detail": detail}


def task_list(session):
    tasks = data(api(session, "/v2/activity/growth/tasks")).get("tasks")
    if not isinstance(tasks, list):
        raise ValueError("invalid task list")
    seen = set()
    for task in tasks:
        code = task.get("task_code") if isinstance(task, dict) else None
        if not isinstance(code, str) or not code or len(code) > 100 or not code[0].isalnum() or any(not (c.isascii() and (c.isalnum() or c in "_.-")) for c in code) or code in seen:
            raise ValueError("invalid or duplicate task code")
        if not isinstance(task.get("accept_status"), str):
            raise ValueError("missing task status")
        seen.add(code)
    return tasks


def available(task):
    if task.get("locked"):
        return False
    now = datetime.now(BEIJING).timestamp()
    for field, end in (("valid_start", False), ("valid_end", True)):
        raw = task.get(field)
        if raw in (None, "", 0):
            continue
        try:
            stamp = number(raw)
            if stamp is not None:
                stamp = float(stamp)
                if stamp > 1e11:
                    stamp /= 1000
            else:
                date = datetime.fromisoformat(str(raw).replace("Z", "+00:00"))
                if date.tzinfo is None:
                    date = date.replace(tzinfo=BEIJING)
                if len(str(raw)) == 10 and end:
                    date += timedelta(days=1)
                stamp = date.timestamp()
            if (end and now >= stamp) or (not end and now < stamp):
                return False
        except (ValueError, TypeError, OverflowError):
            return False
    return True


def reward(result, field):
    value = data(result)
    amount = number(value.get(field))
    return {"status": "success", "credits": display(amount) if amount is not None and amount >= 0 else "未知"}


def sign_in(session):
    result = api(session, "/v2/billing/meter/daily-checkin", {})
    inner = result.get("data") or {}
    if isinstance(inner, dict) and (inner.get("already_checked_in") or inner.get("already_claimed")):
        return {"status": "already", "credits": "0"}
    if result.get("code") not in (0, 200) and "已签到" in str(result.get("msg", "")):
        return {"status": "already", "credits": "0"}
    return reward(result, "credit")


def travel(session):
    # Accounts without a Buddy reject the travel endpoints with a business error.
    # Check visibility first and report them as skipped, not as a failed operation.
    try:
        visible = data(api(session, "/v2/activity/growth/buddy/visible"))
    except Exception:
        visible = {}
    if visible.get("has_buddy") is False or visible.get("buddy_visible") is False:
        return {"status": "skipped", "credits": "0", "note": "未开通 Buddy"}
    status = data(api(session, "/v2/activity/growth/buddy/travel/status"))
    if status.get("state") == "arrived":
        return reward(api(session, "/v2/activity/growth/buddy/travel/claim", {}), "reward_credit")
    if status.get("state") == "traveling":
        return {"status": "waiting", "credits": "0", "note": "旅行中"}
    if status.get("daily_limit_reached"):
        return {"status": "waiting", "credits": "0", "note": "今日次数已用尽"}
    if status.get("state") != "idle":
        return {"status": "skipped", "credits": "0"}
    locations = data(api(session, "/v2/activity/growth/buddy/travel/config")).get("locations") or []
    if locations and isinstance(locations[0], dict) and locations[0].get("id"):
        data(api(session, "/v2/activity/growth/buddy/travel/depart", {"location_id": locations[0]["id"]}))
        return {"status": "departed", "credits": "0", "note": "已出发"}
    return {"status": "skipped", "credits": "0", "note": "无目的地"}


def redeem(session):
    streak = data(api(session, "/v2/activity/growth/streak")).get("streak") or {}
    days = number(streak.get("days"))
    amount = Decimal(0)
    complete = True
    for tier, minimum in (("7d", 7), ("14d", 14), ("28d", 28)):
        if days is None or days < minimum:
            continue
        result = api(session, "/v2/activity/growth/redeem", {"tier": tier, "client_token": "redeem-" + str(uuid.uuid4())})
        if result.get("code") in (403, 409):
            continue
        value = reward(result, "credit_granted")
        credits = number(value["credits"])
        if credits is None:
            complete = False
        else:
            amount += credits
    return {"status": "success", "credits": display(amount) if complete else "未知"}


def lottery(session):
    quota = data(api(session, "/v2/activity/growth/lottery/chances"))
    count = number(quota.get("balance", quota.get("chances", quota.get("remaining"))))
    if count is None or count <= 0:
        return {"status": "skipped", "credits": "0"}
    amount, complete = Decimal(0), True
    # Only consume server-issued free chances, at most 10 per run. Never buy chances.
    for _ in range(min(10, int(count))):
        result = data(api(session, "/v2/activity/growth/lottery/draw", {"client_token": "draw-" + str(uuid.uuid4())}))
        credits = next((number(result[key]) for key in ("credit_granted", "reward_credit", "credit") if key in result), None)
        if credits is None:
            complete = False
        else:
            amount += credits
    return {"status": "success", "credits": display(amount) if complete else "未知"}


def collect_tasks(session):
    """Discover all tasks; only claim completion already confirmed by the server."""
    manual, claimed, errors = [], [], []
    for task in task_list(session):
        code, status = task["task_code"], task["accept_status"]
        if status == "claimed" or not available(task):
            continue
        if status == "completed":
            # Recheck the live state before every claim.
            current = next((t for t in task_list(session) if t["task_code"] == code), None)
            if current is None or current["accept_status"] != "completed" or not available(current):
                continue
            try:
                result = data(api(session, "/v2/activity/growth/tasks/" + code + "/claim", {}))
                amount = "0" if result.get("already_claimed") else display(result.get("credit"))
                claimed.append({"task_code": code, "credits": amount})
            except Exception:
                errors.append(code)
        elif available(task):
            manual.append({"task_code": code, "title": " ".join(str(task.get("title", "")).split())[:120],
                           "reason": "没有已验证的免对话执行器，仅发现，不执行"})
    return {"status": "partial" if errors else "success", "claimed": claimed, "manual": manual, "errors": errors,
            "credits": display(sum((number(t["credits"]) or Decimal(0) for t in claimed), Decimal(0))) if not errors and all(number(t["credits"]) is not None for t in claimed) else "未知"}


def run_cycle(session, index, log, query_only=False):
    report = {"account_index": index, "before": balance(session), "operations": []}
    log("运行前可用积分：%s" % report["before"]["remaining"])
    if not query_only:
        for name, operation in (("签到", sign_in), ("旅行", travel), ("连登兑换", redeem), ("免费抽奖", lottery), ("任务发现与领奖", collect_tasks)):
            try:
                value = operation(session)
            except Exception as exc:
                detail = " ".join(str(exc).split())[:120]
                value = {"status": "failed", "credits": "未知", "error": type(exc).__name__, "detail": detail}
            report["operations"].append({"name": name, **value})
            extra = ""
            if value.get("error"):
                extra = "，错误 " + value["error"] + ("（" + value["detail"] + "）" if value.get("detail") else "")
            elif value.get("note"):
                extra = "（" + value["note"] + "）"
            log("%s：%s，本次积分 %s%s" % (name, value["status"], value.get("credits", "未知"), extra))
    report["after"] = balance(session)
    before, after = number(report["before"]["remaining"]), number(report["after"]["remaining"])
    report["delta"] = display(after - before) if before is not None and after is not None else "未知"
    values = [number(item.get("credits")) for item in report["operations"]]
    report["confirmed_rewards"] = display(sum((v for v in values if v is not None), Decimal(0)))
    report["rewards_complete"] = all(v is not None for v in values)
    failed_ops = [item["name"] for item in report["operations"] if item["status"] in ("failed", "partial")]
    sign = next((item for item in report["operations"] if item["name"] == "签到"), None)
    core_ok = True if query_only else bool(sign and sign["status"] not in ("failed", "partial"))
    balance_ok = not report["before"].get("error") and not report["after"].get("error")
    report["failed_operations"] = failed_ops
    # ok = 核心流程（余额查询 + 签到）成功；partial = 核心成功但有非核心子项异常；complete = 全部成功
    report["ok"] = bool(balance_ok and core_ok)
    report["partial"] = bool(report["ok"] and failed_ops)
    log("运行前 %s → 运行后 %s；余额变化 %s；已确认奖励 %s%s" %
        (report["before"]["remaining"], report["after"]["remaining"], report["delta"], report["confirmed_rewards"], "" if report["rewards_complete"] else "（部分奖励金额未知）"))
    if report["partial"]:
        log("⚠️ 核心签到正常完成，但以下子项异常：%s（详见上方日志）" % "、".join(failed_ops))
    log("余额变化为两个查询时点之差，可能包含过期、其他使用及异步到账，不等于本脚本收入。")
    return report
